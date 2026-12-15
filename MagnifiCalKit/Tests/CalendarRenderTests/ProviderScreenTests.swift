#if os(macOS)
    import AppKit
    @testable import CalendarEngine
    @testable import CalendarRender
    import SwiftUI
    import XCTest

    /// An offline, device-isolated screen fixture. The only requests accepted by this
    /// transport are refresh, list calendars and read events. No browser or live grant.
    private struct ScreenVault: ProviderVault {
        func read(scope: String) async throws -> [ProviderConnection] {
            let id = ExternalCalendarSnapshot.opaqueID("google", "studio")
            return [.init(
                id: id,
                registration: .init(provider: .google, clientID: "fixture.apps.googleusercontent.com"),
                label: "taylor@example.invalid",
                refreshToken: "sample",
                selected: [
                    ExternalCalendarSnapshot.opaqueID(id, "work"): "Studio",
                ]
            )]
        }

        func write(_ connections: [ProviderConnection], scope: String) async throws {
            XCTFail("Screen capture must never save credentials")
        }
    }

    private struct ScreenTransport: ProviderTransport {
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let response: [String: Any]
            switch (request.httpMethod, request.url?.lastPathComponent) {
            case ("POST", "token"):
                response = ["access_token": "fixture", "expires_in": 3600, "token_type": "Bearer"]
            case ("GET", "calendarList"):
                response = ["items": [["id": "work", "summary": "Studio", "accessRole": "owner", "primary": true],
                                      ["id": "club", "summary": "Community", "accessRole": "reader"]]]
            case ("GET", "events"):
                response = [
                    "nextSyncToken": "cursor",
                    "items": [["id": "review", "etag": "\"v1\"", "organizer": ["self": true],
                               "summary": "Design review",
                               "location": "Reading room",
                               "start": ["dateTime": "2026-03-12T13:30:00Z"],
                               "end": ["dateTime": "2026-03-12T14:30:00Z"],
                               "recurringEventId": "series"]],
                ]
            default:
                XCTFail("Unexpected request in screen capture")
                throw ProviderFailure.offline
            }
            return try (JSONSerialization.data(withJSONObject: response), 200)
        }
    }

    @MainActor
    final class ProviderScreenTests: XCTestCase {
        func testProviderScreens() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("provider-ui-\(UUID())")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let previous = ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]
            setenv("CC_DEMO_DATADIR", root.path, 1)
            defer {
                if let previous {
                    setenv("CC_DEMO_DATADIR", previous, 1)
                } else {
                    unsetenv("CC_DEMO_DATADIR")
                }
                try? FileManager.default.removeItem(at: root)
            }
            let engine = CalendarEngine()
            engine.year = 2026
            engine.mainTz = "America/New_York"
            engine.syncMonitor.account = .connected("fixture")
            let session = ProviderCalendarSession(engine: engine, vault: ScreenVault(), transport: ScreenTransport())
            engine.providerCalendars = session
            let received = try ProviderDates.instant("2026-03-12T11:00:00Z")
            let disconnected = ExternalCalendarSnapshot(provider: .microsoft, accountID: "opaque", calendarID: "copy",
                                                        title: "Travel", receivedAt: received, from: received,
                                                        to: received.addingTimeInterval(86400), events: [])
            engine.onExternalCalendarSnapshot = { [weak engine] snapshot in
                engine?.syncMonitor.externalSnapshots = [snapshot, disconnected]
            }
            await session.refresh()
            let calendar = try XCTUnwrap(session.accounts.first?.calendars.first)
            let event = try XCTUnwrap(engine.externalSnapshots.first?.events.first)
            XCTAssertTrue(calendar.canEdit)
            XCTAssertEqual(try session.editEvent(boxID: event.boxID).draft.title, "Design review")
            try await capture("accounts", ProviderCalendarsView(engine: engine))
            try await capture("compare", CalendarComparisonView(engine: engine))
            try await capture("years", ProviderYearRefreshView(engine: engine, calendar: calendar))
            try await capture("editor", ProviderEventEditor(engine: engine, boxID: event.boxID))
            try await capture(
                "creation",
                ProviderEventEditor(engine: engine, edit: session.newEvent(in: calendar, start: received))
            )
            try await capture("locked", ProviderEventEditor(engine: engine, boxID: "external-copy"))
            for provider in CalendarProvider.allCases {
                try await capture(provider.rawValue, ConnectProviderView(provider: provider, session: session))
            }
            engine.syncMonitor.account = .signedOut
            try await capture("signed-out", ProviderCalendarsView(engine: engine))
        }

        /// Use the native hosting view so AppKit-backed forms and date pickers are
        /// present in the capture. The window is never ordered onto the user's screen.
        private func capture<V: View>(_ name: String, _ view: V) async throws {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor))
                .allowsHitTesting(false))
            let size = host.fittingSize
            XCTAssertGreaterThan(size.width, 400)
            XCTAssertGreaterThan(size.height, name == "years" ? 240 : 400)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: true)
            window.contentView = host
            defer { window.contentView = nil }
            // Let the view's initial refresh and any deferred list layout complete.
            for _ in 0 ..< 8 {
                await Task.yield()
            }
            host.layoutSubtreeIfNeeded()
            guard let path = ProcessInfo.processInfo.environment["MGC_PROVIDER_CAPTURE_DIR"] else { return }
            let output = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("\(name).png"), options: .atomic)
        }
    }
#endif
