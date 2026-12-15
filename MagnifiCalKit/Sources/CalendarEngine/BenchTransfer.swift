#if DEBUG && (os(macOS) || targetEnvironment(simulator))
    import CalendarGeometry
    import CloudKit
    import Foundation

    /// Offline transfer between the Mac test process and isolated mobile simulators.
    /// Only the four public display-record fields and its id are transported.
    extension BenchStaging {
        private struct Transfer: Codable {
            let name: String
            let schema: Int
            let revision: String
            let digest: Data
            let payload: Data
        }

        static func sampleTransfers() throws -> Data {
            typealias Source = ExternalCalendarSnapshot
            let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: work) }
            var sender = ExternalMirrorStore(folder: work.appendingPathComponent("sender"))
            let start = DeadlineTZ.instant(2026, 0, 1, 0)
            let end = DeadlineTZ.instant(2028, 0, 1, 0)
            let first = DeadlineTZ.instant(2026, 11, 15, 15)
            let trip = DeadlineTZ.instant(2026, 11, 31, 0)
            var messages: [Transfer] = []
            for provider in [Source.Provider.google, .microsoft] {
                let account = Source.opaqueID("synthetic", provider.rawValue)
                let calendar = Source.opaqueID("sample", account)
                let timed = provider == .google
                let events: [Source.Event] = timed ? [
                    .init(id: Source.opaqueID(calendar, "a"), title: "Harbor rehearsal",
                          start: first, end: first.addingTimeInterval(3600), location: "Pier 3"),
                    .init(id: Source.opaqueID(calendar, "b"), title: "Harbor encore",
                          start: first.addingTimeInterval(604_800), end: first.addingTimeInterval(610_200)),
                ] : [
                    .init(id: Source.opaqueID(calendar, "c"), title: "Winter crossing", start: trip,
                          end: DeadlineTZ.instant(2027, 0, 3, 0), allDay: true, color: "purple"),
                ]
                let copy = Source(provider: provider, accountID: account, calendarID: calendar,
                                  title: timed ? "Studio schedule" : "Field trips",
                                  receivedAt: first, from: start, to: end, events: events)
                guard let value = sender.publish(copy) else { throw CocoaError(.fileWriteUnknown) }
                let record = CKRecord(recordType: ExternalMirrorAsset.type, recordID: .init(recordName: value.name))
                try ExternalMirrorAsset.encode(value, into: record, folder: work)
                guard let schema = record["schema"] as? NSNumber,
                      let revision = record["revision"] as? String,
                      let digest = record["digest"] as? Data, let file = (record["payload"] as? CKAsset)?.fileURL
                else { throw CocoaError(.fileReadCorruptFile) }
                try messages.append(Transfer(
                    name: value.name,
                    schema: schema.intValue,
                    revision: revision,
                    digest: digest,
                    payload: Data(contentsOf: file)
                ))
            }
            return try JSONEncoder().encode(messages)
        }

        /// Use the same asset checks and durable store as a receiving device.
        /// The demo never creates a CloudKit container, connects to a provider or sends a write.
        public static func stageDisplayCopies(_ packet: Data?, into dir: URL) throws {
            let bytes = try packet ?? sampleTransfers()
            let transfers = try JSONDecoder().decode([Transfer].self, from: bytes)
            guard transfers.count == 2, transfers.allSatisfy({ ExternalMirrorRecord.validName($0.name) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try stageSynthetic("empty", into: dir)
            let folder = dir.appendingPathComponent("calendars/\(CalendarRegistry.mainId)/display-copies")
            var receiver = ExternalMirrorStore(folder: folder)
            for transfer in transfers {
                let file = dir.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: file) }
                try transfer.payload.write(to: file)
                let record = CKRecord(recordType: ExternalMirrorAsset.type, recordID: .init(recordName: transfer.name))
                record["schema"] = transfer.schema as NSNumber
                record["revision"] = transfer.revision as NSString
                record["digest"] = transfer.digest as NSData
                record["payload"] = CKAsset(fileURL: file)
                guard receiver.receiveAsset(record), !receiver.receiveAsset(record),
                      !receiver.storageIssue, receiver.pending.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }
#endif
