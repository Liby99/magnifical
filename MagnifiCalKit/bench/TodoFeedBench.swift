// By default the timer starts after the local note has changed. MEASURE_EDITS=1
// includes the write and a separate repeated-edit probe. UI, persistence and
// hashing stay outside the sample. All items and notes are synthetic.
@testable import CalendarEngine
import CalendarGeometry
import CryptoKit
import Foundation

@MainActor @main
enum TodoFeedBench {
    static let today = "2026-07-15"
    static let stamp = "2026-07-15T13:45"
    static let occurrence = "event-0@2026-6-22"

    static func main() throws {
        guard CalendarEngine.demoScene == "bench-todo-feed",
              ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]?.isEmpty == false,
              let repeats = CommandLine.arguments.dropFirst().first.flatMap(Int.init), repeats >= 3 else {
            print("Run scripts/bench-todo-feed.sh with RUNS of at least 3")
            exit(2)
        }
        print("stage,items,notes,tasks,projects,repeats,first_ms,median_ms,worst_ms,sha256")
        let edits = ProcessInfo.processInfo.environment["MEASURE_EDITS"] == "1"
        for count in [250, 1000, 2500] {
            let engine = CalendarEngine(cloudReadOnly: true)
            engine.mainTz = "America/New_York"
            engine.items = fixture(count)
            let sources = engine.todoSources()
            let deadlines = engine.items.deadlines.map { engine.displayDeadline($0) }
            let notes = engine.items.dailyNotes
            let todos = engine.todoFeed(today: today)
            let projects = engine.projFeed(today: today)
            let counts = [sources.count, notes.count, todos.count, projects.count, repeats].map(String.init)
            func report<T>(_ name: String, prepare: () -> Void = {}, run: () -> T) throws {
                var times = [Double]()
                for _ in 0 ... repeats {
                    prepare()
                    let begin = DispatchTime.now().uptimeNanoseconds
                    let result = run()
                    times.append(withExtendedLifetime(result) {
                        Double(DispatchTime.now().uptimeNanoseconds - begin) / 1_000_000
                    })
                }
                let warm = times.dropFirst().sorted()
                let values = [times[0], warm[warm.count / 2], warm.last!].map { String(format: "%.3f", $0) }
                // For toggle rows capture the checked state even with an odd
                // number of repeats. Compare both feeds and complete raw lines.
                let signature: String
                if name.hasPrefix("toggle") {
                    if repeats % 2 == 1 {
                        prepare(); _ = run()
                    }
                    signature = try digest(engine)
                    prepare(); _ = run()
                } else {
                    signature = "-"
                }
                print(([name] + counts + values + [signature]).joined(separator: ","))
            }

            try report("sources") { engine.todoSources() }
            try report("parse") { CalendarEngine.buildFeedPure(sources: sources, dailyNotes: notes, today: today) }
            try report("projects") {
                ProjIndex.build(todos: todos, sources: sources, deadlines: deadlines, today: today)
            }
            for name in ["event", "occurrence", "daily"] {
                let prefix = edits ? "toggle-edit-" : "toggle-"
                try report(prefix + name, prepare: {
                    if !edits {
                        toggle(name, engine: engine)
                    }
                }) {
                    if edits {
                        toggle(name, engine: engine)
                    }
                    engine.todoFeedRefreshNow(today: today)
                }
            }
            if edits {
                // An observer on the item store should not make array writeback
                // copy every event on each successive mutation in a transaction.
                try report("move-100") {
                    for i in 0 ..< 100 {
                        engine.update("event-0") { event in
                            event.startHour = i.isMultiple(of: 2) ? 9.25 : 9
                            event.endHour = event.startHour + 1
                        }
                    }
                }
            }
        }
    }

    private static func toggle(_ target: String, engine: CalendarEngine) {
        func changed(_ text: String) -> String {
            TodoIndex.toggleTodoLine(text, line: 1, stamp: stamp)!
        }
        // Use the dashboard's setters, including their normal generation bumps.
        // The synchronous benchmark exits before deferred persistence runs.
        let previous = engine.caches.noteGen
        if target == "daily" {
            let key = "2026-01-01"
            engine.setDailyNote(key, changed(engine.dailyNote(key)))
        } else {
            let key = target == "occurrence" ? occurrence : nil
            let text = key.map { engine.occNote("event-0", $0) } ?? engine.notes("event-0")
            engine.applyTodoNote(eventId: "event-0", occKey: key, value: changed(text))
        }
        precondition(engine.caches.noteGen == previous + 1)
    }

    private static func fixture(_ count: Int) -> CalendarItems {
        var items = CalendarItems()
        for i in 0 ..< count {
            let id = "event-\(i)", project = "@project:group\(i % 17)"
            let month = i % 12, day = 1 + i % 27
            let anchor = i % 3 == 0 ? "Asia/Tokyo" : "America/New_York"
            switch i % 10 {
            case 8:
                items.bands.append(BandEvent(id: id, year: 2026, month: month, track: 0, startDay: day,
                                             endDay: day + 5, title: "Trip \(i)", color: "green"))
            case 9:
                items.deadlines.append(Deadline(id: id, year: 2026, month: month, day: day, hour: 1.5,
                                                title: "Cutoff \(i)", color: "red", anchorTz: anchor))
            default:
                items.events.append(TimedEvent(id: id, year: 2026, month: month, day: day, startHour: 9,
                                               endHour: 10, title: "Meeting \(i)", color: "blue", anchorTz: anchor))
            }
            if i % 2 == 0 || i % 10 == 9 {
                let occurrenceNotes = i % 10 == 0 ? ["\(id)@2026-6-22": "- [ ] Revisit \(i) #docs \(project)"] : nil
                let text = """
                - [ ] Prepare \(i) p:!! #work due:today \(project)
                    - [ ] Review with @alex followup:7d
                - [x] Read [brief](https://example.com/\(i)) done:2026-06-13
                \(project)
                """
                items.richById[id] = RichFields(notes: text, tags: ["Work", "Status"], occurrenceNotes: occurrenceNotes)
            }
        }
        for i in 0 ..< (count / 2) {
            let date = TodoIndex.addDuration("2026-01-01", i, "d")
            items.dailyNotes[date] = """
            - [ ] Record notes \(i) due:today @project:group\(i % 17)
            - [ ] Discuss #planning @alex start:\(date)
            - [x] Send update done:\(date)
            """
            if i % 7 == 0 {
                items.dailyNotes["week:" + date] = "- [ ] Check week @project:weekly"
            }
            if date.hasSuffix("-01") {
                items.dailyNotes["month:" + date.prefix(7)] = "- [ ] Check month"
            }
        }
        return items
    }

    private struct Chart: Encodable {
        struct Task: Encodable {
            let todo: ParsedTodo
            let dates: [String?]
            let color: String
        }

        let key: String
        let tasks: [Task]
        let bars: [[String]]
        let deadlines: [Deadline]
        let lastActivity: String
        init(_ project: Project) {
            key = project.key
            tasks = project.tasks.map { Task(todo: $0.todo, dates: [$0.start, $0.end, $0.due], color: $0.color) }
            bars = project.events.map { [$0.id, $0.title, $0.color, $0.start, $0.end] }
            deadlines = project.deadlines
            lastActivity = project.lastActivity
        }
    }

    private static func digest(_ engine: CalendarEngine) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let tasks = try encoder.encode(engine.todoFeed(today: today))
        let projects = try encoder.encode(engine.projFeed(today: today).map(Chart.init))
        return SHA256.hash(data: tasks + projects).map { String(format: "%02x", $0) }.joined()
    }
}
