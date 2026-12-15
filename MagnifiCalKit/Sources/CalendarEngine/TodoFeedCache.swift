import CalendarGeometry
import Foundation

enum TodoNoteWrite {
    case item(String)
    case scope(String)
}

/// A value snapshot of just the feed inputs. No engine or store crosses to
/// the background worker. The next refresh only retains its own snapshot.
struct TodoFeedInput: Sendable {
    enum Dates: Equatable, Sendable {
        case timed(Int, Int, Int, CGFloat, CGFloat, String?)
        case band(Int, Int, Int, Int)
        case deadline(Int, Int, Int, CGFloat, String?)
    }

    let calendar: String
    let zone: String
    let today: String
    let gen: Int
    var noteGen: Int
    var mutation: Int
    var notes: [String: String]
    var dates: [Dates] = []
    var sources: [TodoSource] = []
    var deadlines: [Deadline] = []
}

/// Immutable publication shared by the dashboard and the next refresh. The
/// source positions and ranges reference rows in todos, avoiding another
/// retained copy of every ParsedTodo.
final class TodoFeedCache: Sendable {
    let input: TodoFeedInput
    let todos: [ParsedTodo]
    let projects: [Project]
    private let eventSources: [Int]
    private let noteRanges: [String: Range<Int>]

    var gen: Int {
        input.gen
    }

    var noteGen: Int {
        input.noteGen
    }

    var today: String {
        input.today
    }

    /// Called only when the engine can account for every generation since
    /// this snapshot. The old snapshot may still be used by a background job.
    func replacingNote(_ write: TodoNoteWrite, in items: CalendarItems) -> TodoFeedCache? {
        var next = input
        next.noteGen &+= 1
        next.mutation &+= 1
        switch write {
        case let .scope(key):
            guard let range = noteRanges[key], let old = input.notes.index(forKey: key),
                  let i = items.dailyNotes.index(forKey: key),
                  input.notes[old].key.utf8.elementsEqual(items.dailyNotes[i].key.utf8) else { return nil }
            let entry = items.dailyNotes[i]
            let parsed = CalendarEngine.parseFeedNote(key: entry.key, text: entry.value, today: today)
            // Daily rows stay in key and line order. If the number of rows
            // changed, let the normal builder update all following ranges.
            guard range.count == parsed.count else { return nil }
            next.notes = items.dailyNotes
            return TodoFeedCache(input: next, prior: self, replacing: range, with: parsed)
        case let .item(id):
            // A band or deadline note can also change the project chart's
            // bars or milestones independently of the tasks it contains.
            guard let i = input.sources.firstIndex(where: { $0.id == id }),
                  input.sources[i].kind == "timed",
                  !input.sources[(i + 1)...].contains(where: { $0.id == id }) else { return nil }
            let fields = items.richById[id]
            next.sources[i].notes = fields?.notes
            next.sources[i].occurrenceNotes = fields?.occurrenceNotes
            return TodoFeedCache(input: next, previous: self, changedEvent: i)
        }
    }

    private init(input: TodoFeedInput, prior: TodoFeedCache, replacing range: Range<Int>, with parsed: [ParsedTodo]) {
        self.input = input
        eventSources = prior.eventSources
        noteRanges = prior.noteRanges
        var keys = Set<String>()
        for row in prior.todos[range] {
            keys.formUnion(row.projects)
        }
        for row in parsed {
            keys.formUnion(row.projects)
        }
        var rows = prior.todos
        rows.replaceSubrange(range, with: parsed)
        todos = rows
        projects = Self.refreshProjects(keys, previous: prior.projects, rows: rows, input: input)
    }

    convenience init(input: TodoFeedInput, previous: TodoFeedCache?) {
        self.init(input: input, previous: previous, changedEvent: nil)
    }

    private init(input: TodoFeedInput, previous: TodoFeedCache?, changedEvent: Int?) {
        self.input = input
        let prior = previous?.input.calendar == input.calendar && previous?.today == input.today ? previous : nil
        // Only note edits can use the project shortcut. A change to the
        // calendar, day, zone, source ordering, bars or milestones rebuilds it.
        var noteEdit = prior?.gen == input.gen && prior?.input.zone == input.zone &&
            prior?.input.sources.count == input.sources.count && prior?.input.deadlines == input.deadlines
        var affected = Set<String>()
        var retained = [Bool](repeating: changedEvent != nil, count: input.sources.count)
        var additions: [(index: Int, task: ParsedTodo)] = []
        let indices = changedEvent.map { $0 ..< $0 + 1 } ?? input.sources.indices
        for i in indices {
            let source = input.sources[i]
            if let prior, prior.input.sources.indices.contains(i),
               source.matches(prior.input.sources[i]) {
                retained[i] = true
            } else {
                retained[i] = false
                if noteEdit, let prior {
                    noteEdit = source.kind == "timed" && source.matchesContext(prior.input.sources[i])
                }
                for task in TodoIndex.parseTodos(source, today: input.today) {
                    if noteEdit {
                        affected.formUnion(task.projects)
                    }
                    additions.append((i, task))
                }
            }
        }

        // indexTodos uses a stable sort of the source-ordered task lines.
        // Keep that order across equal comparisons by merging on source index.
        additions.sort { TodoIndex.orderedBefore($0.task, $1.task) }
        var rows = [ParsedTodo]()
        var origins = [Int]()
        rows.reserveCapacity(prior?.todos.count ?? additions.count)
        origins.reserveCapacity(prior?.eventSources.count ?? additions.count)
        var next = 0
        if let prior {
            for (row, source) in prior.eventSources.enumerated() {
                let old = prior.todos[row]
                guard source < retained.count, retained[source] else {
                    if noteEdit {
                        affected.formUnion(old.projects)
                    }
                    continue
                }
                while next < additions.count {
                    let new = additions[next]
                    if TodoIndex.orderedBefore(old, new.task) ||
                        (source < new.index && !TodoIndex.orderedBefore(new.task, old)) {
                        break
                    }
                    rows.append(new.task)
                    origins.append(new.index)
                    next += 1
                }
                rows.append(old)
                origins.append(source)
            }
        }
        for new in additions.dropFirst(next) {
            rows.append(new.task)
            origins.append(new.index)
        }
        eventSources = origins

        // A single event edit leaves the sorted daily suffix and its ranges
        // intact if the event prefix has the same length.
        if changedEvent != nil, let prior, rows.count == prior.eventSources.count {
            rows.append(contentsOf: prior.todos[prior.eventSources.count...])
            noteRanges = prior.noteRanges
            todos = rows
            projects = Self.refreshProjects(affected, previous: prior.projects, rows: rows, input: input)
            return
        }

        // Daily and scope notes follow the event sort, in storage-key and line
        // order. Reparse the entire changed note so indentation stays correct.
        var ranges = [String: Range<Int>](minimumCapacity: input.notes.count)
        for (key, text) in input.notes.sorted(by: { $0.key < $1.key }) {
            let start = rows.count
            if let prior, let i = prior.input.notes.index(forKey: key),
               key.utf8.elementsEqual(prior.input.notes[i].key.utf8),
               text.utf8.elementsEqual(prior.input.notes[i].value.utf8), let range = prior.noteRanges[key] {
                rows.append(contentsOf: prior.todos[range])
            } else {
                let parsed = CalendarEngine.parseFeedNote(key: key, text: text, today: input.today)
                if noteEdit, let prior {
                    if let old = prior.noteRanges[key] {
                        for row in prior.todos[old] {
                            affected.formUnion(row.projects)
                        }
                    }
                    for row in parsed {
                        affected.formUnion(row.projects)
                    }
                }
                rows.append(contentsOf: parsed)
            }
            ranges[key] = start ..< rows.count
        }
        noteRanges = ranges
        todos = rows
        if noteEdit, let prior {
            for (key, range) in prior.noteRanges where input.notes[key] == nil {
                for row in prior.todos[range] {
                    affected.formUnion(row.projects)
                }
            }
            projects = Self.refreshProjects(affected, previous: prior.projects, rows: rows, input: input)
        } else {
            projects = ProjIndex.build(
                todos: rows,
                sources: input.sources,
                deadlines: input.deadlines,
                today: input.today
            )
        }
    }

    private static func refreshProjects(_ keys: Set<String>, previous: [Project], rows: [ParsedTodo],
                                        input: TodoFeedInput) -> [Project] {
        guard !keys.isEmpty else { return previous }
        guard keys.count < previous.count else {
            return ProjIndex.build(todos: rows, sources: input.sources, deadlines: input.deadlines, today: input.today)
        }
        // The chart also shows bars and milestones without a task. The
        // note-edit guard ensures their source notes and dates did not change.
        let tasks = rows.filter { $0.projects.contains(where: keys.contains) }
        var ids = Set(tasks.lazy.filter { $0.source == "event" }.map(\.eventId))
        for project in previous where keys.contains(project.key) {
            ids.formUnion(project.events.map(\.id))
            ids.formUnion(project.deadlines.map(\.id))
        }
        let changed = ProjIndex.build(todos: tasks, sources: input.sources.filter { ids.contains($0.id) },
                                      deadlines: input.deadlines, today: input.today)
        let all = previous.filter { !keys.contains($0.key) } + changed.filter { keys.contains($0.key) }
        return ProjIndex.ranked(all, today: input.today)
    }
}

private extension TodoSource {
    func matchesContext(_ old: TodoSource) -> Bool {
        kind == old.kind && sameUTF8(id, old.id) && sameUTF8(title, old.title) && sameUTF8(color, old.color)
            && start == old.start && end == old.end && sameUTF8(originTz, old.originTz)
            && tags.elementsEqual(old.tags, by: sameUTF8)
    }

    /// Swift String equality accepts canonically equivalent text. The editor
    /// needs the actual raw UTF-8 of each line, including titles and tag casing.
    func sameUTF8(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    func sameUTF8(_ a: String?, _ b: String?) -> Bool {
        if let a, let b {
            return sameUTF8(a, b)
        }
        return a == nil && b == nil
    }

    func matches(_ old: TodoSource) -> Bool {
        guard matchesContext(old), sameUTF8(notes, old.notes),
              occurrenceNotes?.count == old.occurrenceNotes?.count else { return false }
        if let occurrences = occurrenceNotes, let previous = old.occurrenceNotes {
            for (key, value) in occurrences {
                guard let i = previous.index(forKey: key), sameUTF8(key, previous[i].key),
                      sameUTF8(value, previous[i].value) else { return false }
            }
        }
        return true
    }
}
