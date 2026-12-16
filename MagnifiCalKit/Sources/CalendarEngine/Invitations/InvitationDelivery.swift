import Foundation
import Security

/// The last organizer, active guest list and submission state on the sending device,
/// outside item backups. Never store mail credentials, message body or notes.
public struct InvitationReceipt: Codable, Sendable, Equatable {
    public let sender: String
    public let guests: [String]
    public let sequence: Int
    public let cancelled: Bool
    public let accepted: Bool
    let transaction: UUID
}

public extension InvitationMessage {
    /// Review and submission use the same recipient rules. Without a local
    /// receipt (export or another device), the organizer supplies the list.
    func validate(previous: InvitationReceipt?) throws {
        guard let previous else { return }
        guard sequence > previous.sequence else { throw InvitationError.revision }
        guard sender.lowercased() == previous.sender.lowercased() else { throw InvitationError.organizerChanged }
        if previous.cancelled, removesGuests {
            throw InvitationError.removeGuests
        }
        guard !previous.cancelled, !previous.guests.isEmpty else { return }
        let known = Set(previous.guests.map { $0.lowercased() })
        let selected = Set(recipients.map { $0.lowercased() })
        if removesGuests {
            guard selected.isStrictSubset(of: known) else { throw InvitationError.removeGuests }
        } else if method == .cancel {
            guard selected == known else { throw InvitationError.cancelGuests }
        } else {
            guard known.isSubset(of: selected) else { throw InvitationError.updateGuests }
        }
    }
}

/// Reserve the sequence before handing the message to the transport. A lost
/// acknowledgement or restart must be apparent before someone presses Send again.
@MainActor
struct InvitationHistory {
    let file: URL

    func read() throws -> InvitationReceipt? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            let receipt = try JSONDecoder().decode(InvitationReceipt.self, from: Data(contentsOf: file))
            guard (0 ... Int(Int32.max)).contains(receipt.sequence) else { throw InvitationError.storage }
            return receipt
        } catch { throw InvitationError.storage }
    }

    func write(_ value: InvitationReceipt) throws {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
        } catch { throw InvitationError.storage }
    }

    func deliver(_ mail: InvitationMessage, previous: InvitationReceipt?,
                 submit: () async throws -> Void) async throws -> InvitationReceipt {
        guard try read() == previous, mail.sequence > (previous?.sequence ?? -1),
              previous.map({ $0.sender.lowercased() == mail.sender.lowercased() }) ?? true else {
            throw InvitationError.changed
        }
        try mail.validate(previous: previous)
        let transaction = UUID()
        func receipt(accepted: Bool) -> InvitationReceipt {
            var guests = mail.recipients
            if mail.removesGuests {
                // An interrupted removal must keep the original list until delivery
                // is confirmed. Never replace it with the people being removed.
                let removed = Set(mail.recipients.map { $0.lowercased() })
                guests = (previous?.guests ?? []).filter { !accepted || !removed.contains($0.lowercased()) }
            }
            return InvitationReceipt(sender: mail.sender, guests: guests, sequence: mail.sequence,
                                     cancelled: mail.method == .cancel && !mail.removesGuests,
                                     accepted: accepted, transaction: transaction)
        }
        let pending = receipt(accepted: false)
        try write(pending)
        do {
            try await submit()
        } catch {
            if (error as? InvitationError) != .uncertain, (try? read()) == pending {
                if let previous {
                    try write(previous)
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            }
            throw error
        }
        let delivered = receipt(accepted: true)
        do {
            guard try read() == pending else { throw InvitationError.uncertain }
            try write(delivered)
        } catch { throw InvitationError.uncertain }
        return delivered
    }
}

public extension CalendarEngine {
    private func invitationHistory(_ occurrence: InvitationOccurrence) -> InvitationHistory {
        let path = calendarDir(activeCalendarId).appendingPathComponent("invitation-receipts", isDirectory: true)
            .appendingPathComponent(occurrence.uid + ".json")
        return InvitationHistory(file: path)
    }

    func lastInvitation(for occurrence: InvitationOccurrence) throws -> InvitationReceipt? {
        try invitationHistory(occurrence).read()
    }

    func sendInvitation(_ message: InvitationMessage, from account: InvitationMailAccount,
                        occurrence: InvitationOccurrence, boxID: String, expectedScope: String?,
                        previous: InvitationReceipt?, remember: Bool) async throws -> InvitationReceipt {
        guard !CalendarTestSession.isolated,
              let expectedScope, expectedScope == cloudAccountScope, !cloudReadOnly else {
            throw InvitationError.disabled
        }
        guard occurrence == invitationOccurrence(for: boxID, series: occurrence.series != nil),
              message.eventUID == occurrence.uid else {
            throw InvitationError.changed
        }
        guard account.usable, account.address == message.sender else { throw InvitationError.invalidSettings }
        if remember {
            try await InvitationKeychain.shared.save(account, scope: expectedScope)
        }
        guard expectedScope == cloudAccountScope, occurrence == invitationOccurrence(
            for: boxID,
            series: occurrence.series != nil
        ) else {
            throw InvitationError.changed
        }
        return try await invitationHistory(occurrence).deliver(message, previous: previous) {
            try await account.send(message)
        }
    }
}

/// Opt-in device-only storage. Never request a credential until the user opens
/// the outgoing mail settings, and never share it through iCloud Keychain.
public actor InvitationKeychain {
    public static let shared = InvitationKeychain()

    private func query(_ scope: String) throws -> [String: Any] {
        guard !CalendarTestSession.isolated else { throw InvitationError.disabled }
        #if DEBUG
            let key = PrefKeys.storePrefix + "dev." + scope
        #else
            let key = scope
        #endif
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.magnifical.calendar.mail-submission.v1",
            kSecAttrAccount as String: key,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
        ]
    }

    public func load(scope: String) throws -> InvitationMailAccount? {
        var search = try query(scope)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data,
              let account = try? JSONDecoder().decode(InvitationMailAccount.self, from: data)
        else { throw InvitationError.keychain }
        return account
    }

    func save(_ account: InvitationMailAccount, scope: String) throws {
        let key = try query(scope)
        let values: [String: Any] = try [
            kSecValueData as String: JSONEncoder().encode(account),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(key as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = key.merging(values) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw InvitationError.keychain }
        } else if status != errSecSuccess {
            throw InvitationError.keychain
        }
    }

    public func forget(scope: String) throws {
        let status = try SecItemDelete(query(scope) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw InvitationError.keychain }
    }
}
