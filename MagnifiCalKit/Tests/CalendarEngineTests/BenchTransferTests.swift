#if DEBUG && (os(macOS) || targetEnvironment(simulator))
    @testable import CalendarEngine
    import XCTest

    @MainActor
    final class BenchTransferTests: XCTestCase {
        func testMacDisplayTransfer() async throws {
            redirectStoreToTemp()
            defer {
                try? FileManager.default.removeItem(at: calendarKitBaseDir())
                unsetenv("CC_DEMO_DATADIR")
            }
            let packet = try BenchStaging.sampleTransfers()
            try BenchStaging.stageDisplayCopies(packet, into: calendarKitBaseDir())
            let receiving = CalendarEngine()
            let report = try await receiving.calendarComparison()
            XCTAssertEqual(report.copies.map(\.count).sorted(), [1, 2])
            XCTAssertEqual(report.local.map(\.count).reduce(0, +), 0)
            XCTAssertEqual(receiving.pendingUploadCount, 0)
            XCTAssertFalse(receiving.providerCalendars.available)
            XCTAssertEqual(receiving.displayEvents(for: 2026).count, 2)
            XCTAssertEqual(receiving.displayBands(for: 2026).first?.title, "Winter crossing")
            XCTAssertEqual(receiving.displayBands(for: 2027).first?.title, "Winter crossing")
            let timed = try XCTUnwrap(receiving.displayEvents(for: 2026).first { $0.title == "Harbor rehearsal" })
            let details = try XCTUnwrap(receiving.externalEvent(for: timed.id))
            XCTAssertEqual(details.calendar.title, "Studio schedule")
            XCTAssertEqual(details.event.location, "Pier 3")
            XCTAssertNil(receiving.entryDraft(for: timed.id))
            XCTAssertThrowsError(try receiving.providerCalendars.editEvent(boxID: timed.id))
            let tail = try XCTUnwrap(receiving.displayBands(for: 2027).first)
            let trip = try XCTUnwrap(receiving.externalEvent(for: tail.id))
            XCTAssertTrue(trip.event.allDay)
            XCTAssertEqual(trip.calendar.title, "Field trips")
            XCTAssertEqual(trip.event.end.timeIntervalSince(trip.event.start), 3 * 86400)
            let again = CalendarEngine()
            let reopened = try await again.calendarComparison()
            XCTAssertEqual(report, reopened)
            let matches = await again.search("Harbor")
            XCTAssertEqual(matches.hits.count, 2)
            XCTAssertEqual(report.code, "4C91 20A1 1F14")
            if let dir = ProcessInfo.processInfo.environment["MGC_TRANSFER_FIXTURE_DIR"] {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("provider-transfer.json")
                try packet.write(to: url, options: [.atomic])
            }
        }
    }
#endif
