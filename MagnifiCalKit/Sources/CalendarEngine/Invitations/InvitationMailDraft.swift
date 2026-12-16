import Foundation

/// Preparing a draft never submits a message or changes delivery history.
/// The Mac may resolve the organizer from Apple Mail when Compose is pressed.
public struct InvitationMailDraft: Sendable {
    public static let filename = "invite.ics"
    public let recipients: [String]
    public let subject: String
    public let body: String
    public let attachment: Data
    public private(set) var html: String?
    public private(set) var headingParagraphs: [Int] = []
    public private(set) var message: InvitationMessage?
    private var pending: Pending?

    private struct Pending: Sendable {
        let event: InvitationOccurrence
        let guests: String
        let method: InvitationMessage.Method
        let sequence: Int
        let scope: InvitationMessage.CancellationScope
        let now: Date
    }

    public var needsMailIdentity: Bool {
        pending != nil
    }

    public var requiresOrganizer: Bool {
        guard let pending else { return false }
        return pending.method == .cancel || pending.sequence != 0
    }

    public init(event: InvitationOccurrence, guests: String, organizer: String = "", name: String = "",
                method: InvitationMessage.Method = .request, sequence: Int = 0,
                scope: InvitationMessage.CancellationScope = .entireMeeting, now: Date = Date()) throws {
        let address = organizer.trimmingCharacters(in: .whitespaces)
        let label = name.trimmingCharacters(in: .whitespaces)
        guard address.isEmpty || InvitationFormat.mailbox(address) else { throw InvitationError.sender }
        guard label.isEmpty || InvitationFormat.singleLine(label) else { throw InvitationError.invalidText }
        let people = try InvitationFormat.guests(guests, sender: address)
        let owner = address.isEmpty ? nil : InvitationFormat.Guest(name: label.isEmpty ? nil : label, address: address)
        let letter = try InvitationLetter(event: event, organizer: owner, guests: people, method: method,
                                          sequence: sequence, removesGuests: scope == .selectedGuests)
        let location = event.details.location ?? ""
        let description = event.details.joinDescription
        if let owner {
            let mail = try InvitationMessage(
                occurrence: event,
                sender: address,
                guests: guests,
                subject: letter.subject,
                body: description,
                location: location,
                method: method,
                sequence: sequence,
                scope: scope,
                now: now,
                organizerName: owner.name,
                letter: letter
            )
            message = mail
            attachment = Data(mail.calendar.utf8)
        } else {
            pending = Pending(event: event, guests: guests, method: method, sequence: sequence, scope: scope, now: now)
            let calendar = try InvitationFormat.calendar(event, now: now, body: description, location: location)
            attachment = Data(calendar.utf8)
        }
        recipients = people.map(\.address)
        subject = letter.subject
        body = letter.plain
        html = letter.html
        headingParagraphs = letter.headings
    }

    /// An anonymous copy can be added to a calendar. It must never pretend to
    /// be an update or cancellation, or request an RSVP from the sender.
    public func usingMailOrganizer(address: String, name: String) throws -> Self {
        guard let pending else { return self }
        guard InvitationFormat.mailbox(address),
              !recipients.contains(where: { $0.lowercased() == address.lowercased() }) else {
            guard !requiresOrganizer else { throw InvitationError.sender }
            return self
        }
        return try Self(event: pending.event, guests: pending.guests, organizer: address,
                        name: InvitationFormat.singleLine(name) ? name : "", method: pending.method,
                        sequence: pending.sequence, scope: pending.scope, now: pending.now)
    }

    /// Keep the precise bytes of a reviewed request, update or cancellation.
    public init(invitation: InvitationMessage) {
        message = invitation
        recipients = invitation.recipients
        subject = invitation.subject
        body = InvitationFormat.normalized(invitation.text)
        attachment = Data(invitation.calendar.utf8)
    }

    /// Apple Mail chooses the sending account. Without an explicit organizer
    /// address, share an importable event instead of inventing an RSVP address.
    public init(copyOf event: InvitationOccurrence, guests: String, subject: String,
                body: String, location: String = "", now: Date = Date()) throws {
        let people = try InvitationFormat.guests(guests)
        recipients = people.map(\.address)
        self.subject = subject.trimmingCharacters(in: .whitespaces)
        guard InvitationFormat.singleLine(self.subject) else { throw InvitationError.subject }
        let calendar = try InvitationFormat.calendar(event, now: now, body: body, location: location)
        attachment = Data(calendar.utf8)
        self.body = InvitationFormat.message(
            event,
            prefix: "Invitation",
            location: location,
            body: body,
            guests: people
        )
    }
}
