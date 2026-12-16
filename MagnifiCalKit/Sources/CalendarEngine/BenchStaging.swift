// Bench payload staging: wipe a throwaway store dir and drop the fixture at <dir>/data.json —
// the same root-file contract bench-year.sh stages on the Mac, which the store's legacy
// single-file migration picks up on load. The phone app calls this in init() BEFORE the
// engine is constructed (staging after the store loads would be too late).

import CalendarGeometry
import Foundation

public enum BenchStaging {
    public static func stage(fixture: URL, into dir: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.copyItem(at: fixture, to: dir.appendingPathComponent("data.json"))
    }
}

extension BenchStaging {
    #if DEBUG && os(macOS)
        /// A cached preview can also be opened from Finder. Never inherit a calendar
        /// folder from the launching shell, or fall through to a development store.
        public static let previewIdentifier = "dev.magnifical.calendar.preview"

        public static func prepareMacPreview() throws -> URL {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("MagnifiCalPreview-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try seedPreview(in: directory)
            guard setenv("CC_DEMO", "idle", 1) == 0,
                  setenv("CC_DEMO_DATADIR", directory.path, 1) == 0,
                  calendarKitBaseDir().standardizedFileURL == directory.standardizedFileURL,
                  ProcessInfo.processInfo.environment["CC_DEMO"] == "idle" else {
                throw CocoaError(.fileWriteUnknown)
            }
            return directory
        }
    #endif

    /// Reproducible, public-safe workloads. Only built on an explicit demo launch.
    public static func synthetic(_ spec: String, year: Int) throws -> PersistedState {
        var state = PersistedState(events: [], bands: [], deadlines: [])
        guard spec != "empty" else { return state }
        if spec == "bands" {
            state.bands = try synthetic("display", year: year).bands
            return state
        }
        guard ["display", "dense", "todos"].contains(spec) else { throw CocoaError(.fileReadUnknown) }
        let dense = spec == "dense"
        let titles = ["Design review", "Writing", "Planning", "Studio", "Lunch", "Office hours", "Lab meeting"]
        let colors = ["green", "blue", "purple", "yellow", "red"]
        let plans = ["Workshop", "Field trip", "Conference", "Retreat"]
        for m in 0 ..< 12 {
            let count = daysInMonth(year, m)
            for d in 1 ... count {
                for n in 0 ..< (dense ? 9 : 2) {
                    let i = state.events.count
                    let hour = CGFloat(8 + (n * 5 + d) % 11) + CGFloat(i % 4) / 4
                    state.events.append(TimedEvent(id: "sample-t-\(i)", year: year, month: m, day: d,
                                                   startHour: hour, endHour: hour + (i % 3 == 0 ? 1.5 : 0.75),
                                                   title: titles[i % titles.count], color: colors[i % colors.count],
                                                   anchorTz: "America/New_York"))
                }
                if d % (dense ? 7 : 14) == 0 {
                    state.deadlines.append(Deadline(id: "sample-d-\(m)-\(d)", year: year, month: m, day: d,
                                                    hour: 17, title: "Submit draft", color: "red",
                                                    anchorTz: "America/New_York"))
                }
            }
            for track in 0 ..< 4 {
                for day in stride(from: 1 + (track + m) % 3, through: count, by: dense ? 3 : 13) {
                    state.bands.append(BandEvent(id: "sample-b-\(m)-\(track)-\(day)", year: year,
                                                 month: m, track: track, startDay: day, endDay: min(
                                                     count,
                                                     day + (dense ? 1 : 4)
                                                 ),
                                                 title: plans[track], color: colors[(m + track) % colors.count]))
                }
            }
        }
        var notes: [String: String] = [:]
        for m in 1 ... 12 {
            notes[String(format: "%04d-%02d-15", year, m)] = "## Planning\n- [ ] Check dates for the workshop"
        }
        if spec == "todos" {
            for day in 1 ... 25 {
                notes[String(format: "%04d-07-%02d", year, day)] = (1 ... 20).map {
                    "- [ ] Review draft \(day)-\($0) #proj-studio"
                }.joined(separator: "\n")
            }
        }
        state.dailyNotes = notes
        return state
    }

    /// A manual Mac preview may receive an arbitrary path from a shell. Never
    /// remove the supplied directory or replace an existing calendar.
    public static func seedPreview(in dir: URL) throws {
        guard try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty else {
            throw CocoaError(.fileWriteFileExists)
        }
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        var state = try synthetic("display", year: year)
        // Keep the invitation example out of the benchmark workloads.
        let id = "sample-roundtable"
        state.events.append(TimedEvent(id: id, year: year, month: 5, day: 8, startHour: 15, endHour: 16,
                                       title: "Design roundtable", color: "blue", anchorTz: "America/New_York"))
        let repeatRule = Repeat(kind: "weekly", until: "\(year)-12-07")
        let rule = try JSONEncoder().encode(repeatRule)
        state.rich = [id: RichFields(notes: """
        Zoom link: https://zoom.us/j/9876-demo
        Location: Studio 2, west
        Private reminder to bring the sketchbook.
        """, repeatJSON: String(decoding: rule, as: UTF8.self))]
        let data = try JSONEncoder().encode(state)
        try data.write(to: dir.appendingPathComponent("data.json"), options: .withoutOverwriting)
    }

    public static func stageSynthetic(_ spec: String, into dir: URL) throws {
        let state = try synthetic(spec, year: Calendar(identifier: .gregorian).component(.year, from: Date()))
        let data = try JSONEncoder().encode(state)
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.path) {
            try fm.removeItem(at: dir)
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent("data.json"), options: .atomic)
    }
}
