import Foundation

/// Only the four values Apple Mail needs. Preparing a draft never submits an
/// invitation, reserves a revision, looks up an account or reads private notes.
public struct InvitationMailDraft: Sendable {
    public static let filename = "invite.ics"
    public let recipients: [String]
    public let subject: String
    public let body: String
    public let attachment: Data

    /// Keep the precise bytes of a reviewed request, update or cancellation.
    public init(invitation: InvitationMessage) {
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
