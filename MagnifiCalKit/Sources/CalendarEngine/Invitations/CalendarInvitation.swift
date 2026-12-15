import CalendarGeometry
import Foundation

/// One selected local occurrence. No note, attachment, tag or provider
/// credential is copied into a meeting invitation.
public struct InvitationOccurrence: Equatable, Sendable {
    public let uid: String
    public let title: String
    public let start: Date
    public let end: Date?
    public let allDay: Bool
    public let singleOccurrence: Bool
    public let zone: String

    public var when: String {
        let timeZone = allDay ? TimeZone.gmt : TimeZone(identifier: DeadlineTZ.iana(zone)) ?? .gmt
        let style = Date.FormatStyle(date: .abbreviated, time: allDay ? .omitted : .shortened,
                                     calendar: Calendar(identifier: .gregorian), timeZone: timeZone)
        let offsetChanges = !allDay && end
            .map { timeZone.secondsFromGMT(for: $0) != timeZone.secondsFromGMT(for: start) } == true
        func label(_ date: Date) -> String {
            let text = date.formatted(style)
            guard offsetChanges else { return text }
            let seconds = timeZone.secondsFromGMT(for: date)
            return text + String(format: " (UTC%@%02d:%02d)", seconds < 0 ? "-" : "+", abs(seconds) / 3600,
                                 abs(seconds) / 60 % 60)
        }
        var text = label(start)
        if let end {
            let through = allDay ? end.addingTimeInterval(-86400) : end
            if through > start {
                text += " – " + label(through)
            }
        }
        return text + (allDay ? " · All day" : " · " + timeZone.identifier)
    }
}

public extension CalendarEngine {
    /// An occurrence is invited separately so a local repeat rule is never
    /// silently expanded into an invitation for a whole series.
    func invitationOccurrence(for boxID: String) -> InvitationOccurrence? {
        guard let draft = entryDraft(for: boxID), let source = draft.source else { return nil }
        let cal = CalendarEntryDraft.calendar
        var start = draft.start
        let key = occurrenceKey(of: boxID)
        if draft.recurrence != nil, key.hasPrefix(source + "@") {
            let parts = key.dropFirst(source.count + 1).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let base = DeadlineTZ.instant(parts[0], parts[1], parts[2], 0)
            start = base.addingTimeInterval(draft.start.timeIntervalSince(cal.startOfDay(for: draft.start)))
        }
        let identifier = draft.recurrence == nil ? source : source + "/" + InvitationFormat.date(start)
        let uid = ExternalCalendarSnapshot.opaqueID(activeCalendarId, identifier) + "@magnifical.app"
        let end = start.addingTimeInterval(draft.end.timeIntervalSince(draft.start))
        let allDay = draft.kind == .band
        var realStart = cal.startOfDay(for: start)
        var realEnd: Date? = cal.startOfDay(for: end).addingTimeInterval(86400)
        if !allDay {
            guard let value = DeadlineTZ.resolvedInstant(start, in: draft.zone) else { return nil }
            realStart = value
            if draft.kind == .timed {
                guard let until = DeadlineTZ.resolvedInstant(end, in: draft.zone), until > realStart else { return nil }
                realEnd = until
            } else {
                realEnd = nil
            }
        }
        return InvitationOccurrence(uid: uid, title: draft.title, start: realStart, end: realEnd, allDay: allDay,
                                    singleOccurrence: draft.recurrence != nil, zone: draft.zone)
    }
}

public enum InvitationError: LocalizedError, Equatable {
    case sender, recipients, subject, invalidText, invalidDate, invalidSettings, changed, storage
    case keychain, organizerChanged, removeGuests, cancelGuests, updateGuests, revision
    case connection, unsupportedAuth, login, declined, uncertain, disabled

    public var errorDescription: String? {
        switch self {
        case .sender: "Enter the organizer’s email address."
        case .recipients: "Enter valid guest email addresses, separated by commas. Leave out the organizer."
        case .subject: "Enter a single-line subject."
        case .invalidText: "Remove control characters from the invitation."
        case .invalidDate: "Check the date, time and time zone."
        case .invalidSettings: "Enter your outgoing server, port, username and password."
        case .changed: "The event or account has changed. Reopen this invitation before sending."
        case .storage: "Couldn’t save this invitation’s delivery state. Check device storage."
        case .organizerChanged: "Use the same organizer address as the original invitation."
        case .removeGuests: "Enter only the guests to remove. To cancel for everyone, choose Cancel meeting."
        case .cancelGuests: "Cancel the meeting for the complete guest list. To remove a few guests, choose Remove guests."
        case .updateGuests: "To remove guests, send them a removal first. Include everyone still invited in an update."
        case .revision: "Choose a higher revision for an update or cancellation."
        case .keychain: "Couldn’t access the device Keychain. Enter the account without saving, or try again after unlocking."
        case .connection: "Couldn’t connect to the mail server using implicit TLS. Check the host and port."
        case .unsupportedAuth: "Use a mail server offering password authentication over implicit TLS."
        case .login: "The mail server rejected the login. Check the account or app password."
        case .declined: "The mail server declined this submission. Check the sender and guests."
        case .uncertain: "The connection closed before confirmation. Check delivery before retrying."
        case .disabled: "Sending is unavailable in a test session."
        }
    }
}

public struct InvitationMessage: Equatable, Sendable {
    public enum Method: String, Sendable { case request = "REQUEST", cancel = "CANCEL" }
    public enum CancellationScope: Sendable { case entireMeeting, selectedGuests }
    public let removesGuests: Bool
    public let sender: String
    public let recipients: [String]
    public let subject: String
    public let text: String
    public let calendar: String
    public let email: String
    public let eventUID: String
    public let method: Method
    public let sequence: Int

    public init(occurrence: InvitationOccurrence, sender: String, guests: String,
                subject: String, body: String, location: String = "", method: Method = .request,
                sequence: Int = 0, scope: CancellationScope = .entireMeeting, now: Date = Date()) throws {
        let from = sender.trimmingCharacters(in: .whitespaces)
        guard InvitationFormat.mailbox(from) else { throw InvitationError.sender }
        let addresses = try InvitationFormat.guests(guests, sender: from)
        let cleanSubject = subject.trimmingCharacters(in: .whitespaces)
        guard InvitationFormat.singleLine(cleanSubject) else { throw InvitationError.subject }
        guard InvitationFormat.singleLine(occurrence.uid) else { throw InvitationError.invalidText }
        guard sequence >= (method == .cancel ? 1 : 0), sequence <= Int(Int32.max) else {
            throw InvitationError.revision
        }
        guard method == .cancel || scope == .entireMeeting else { throw InvitationError.removeGuests }
        guard occurrence.start.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              occurrence.end.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 > occurrence.start }) ?? true
        else { throw InvitationError.invalidDate }
        if occurrence.allDay {
            let utc = CalendarEntryDraft.calendar
            guard let end = occurrence.end, utc.startOfDay(for: occurrence.start) == occurrence.start,
                  utc.startOfDay(for: end) == end else { throw InvitationError.invalidDate }
        } else if TimeZone(identifier: DeadlineTZ.iana(occurrence.zone)) == nil {
            throw InvitationError.invalidDate
        }
        removesGuests = scope == .selectedGuests
        eventUID = occurrence.uid
        self.sender = from
        self.recipients = addresses
        self.method = method
        self.sequence = sequence
        self.subject = cleanSubject
        let crlf = "\r\n"
        let title = try InvitationFormat.escape(occurrence.title)
        let uid = try InvitationFormat.escape(occurrence.uid)
        var lines = ["BEGIN:VCALENDAR", "PRODID:-//MagnifiCal//Calendar Invitations//EN",
                     "VERSION:2.0", "CALSCALE:GREGORIAN", "METHOD:" + method.rawValue,
                     "BEGIN:VEVENT", "UID:" + uid, "DTSTAMP:" + InvitationFormat.timestamp(now),
                     "SEQUENCE:\(sequence)", "ORGANIZER:" + InvitationFormat.mailto(from)]
        let attendee = method == .cancel ? "ATTENDEE" : "ATTENDEE;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=TRUE"
        lines += addresses.map { attendee + ":" + InvitationFormat.mailto($0) }
        func value(_ date: Date) -> String {
            occurrence.allDay ? ";VALUE=DATE:" + InvitationFormat.date(date) : ":" + InvitationFormat.timestamp(date)
        }
        lines.append("DTSTART" + value(occurrence.start))
        if let end = occurrence.end {
            lines.append("DTEND" + value(end))
        }
        lines.append("SUMMARY:" + title)
        if !location.isEmpty {
            try lines.append("LOCATION:" + (InvitationFormat.escape(location)))
        }
        if !body.isEmpty {
            try lines.append("DESCRIPTION:" + (InvitationFormat.escape(body)))
        }
        // RFC 5546 §3.2.5 requires CANCELLED only for the meeting itself.
        // A targeted removal must omit STATUS and name just the removed guests.
        if !removesGuests {
            lines.append(method == .cancel ? "STATUS:CANCELLED" : "STATUS:CONFIRMED")
        }
        lines += ["END:VEVENT", "END:VCALENDAR"]
        let ics = lines.map(InvitationFormat.fold).joined(separator: crlf) + crlf
        calendar = ics
        let prefix: String = if removesGuests {
            "Your invitation was withdrawn"
        } else if method == .cancel {
            "Meeting cancelled"
        } else {
            sequence == 0 ? "Invitation" : "Updated invitation"
        }
        let parts = [prefix + " · " + occurrence.title, occurrence.when, location, body]
        let text = InvitationFormat.normalized(parts.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n")
            .replacingOccurrences(of: "\n", with: crlf)
        self.text = text
        let boundary = "MagnifiCal-" + UUID().uuidString
        let fields = [
            "From: <" + from + ">",
            "To: " + addresses.map { "<" + $0 + ">" }.joined(separator: ",\r\n "),
            "Date: " + InvitationFormat.mailDate(now),
            "Message-ID: <" + UUID().uuidString + "@" + String(from.split(separator: "@").last!) + ">",
            "Subject: " + InvitationFormat.encodedSubject(cleanSubject),
            "MIME-Version: 1.0", "Content-Type: multipart/alternative;",
            " boundary=\"" + boundary + "\"", "",
            "--" + boundary, "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64", "", InvitationFormat.base64(text),
            "--" + boundary, "Content-Type: text/calendar; charset=UTF-8; method=" + method.rawValue + ";",
            " component=VEVENT; name=\"invite.ics\"", "Content-Disposition: inline; filename=\"invite.ics\"",
            "Content-Transfer-Encoding: base64", "", InvitationFormat.base64(ics),
            "--" + boundary + "--", "",
        ]
        email = fields.joined(separator: crlf)
    }
}

enum InvitationFormat {
    static func singleLine(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            $0.properties.generalCategory != .control && !$0.properties.isBidiControl &&
                !CharacterSet.newlines.contains($0)
        }
    }

    /// RFC 6068 reserves several characters that are legal in the local part
    /// of a bare mailbox. Encode those in calendar URIs only, never in headers.
    static func mailto(_ mailbox: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~!$'()*+@"))
        return "mailto:" + (mailbox.addingPercentEncoding(withAllowedCharacters: safe) ?? mailbox)
    }

    static func mailbox(_ address: String) -> Bool {
        guard address.utf8.count <= 254 else { return false }
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, (1 ... 64).contains(parts[0].utf8.count),
              parts[0].first != ".", parts[0].last != ".", !parts[0].contains("..") else { return false }
        func alphanumeric(_ c: Character) -> Bool {
            c.isASCII && (c.isLetter || c.isNumber)
        }
        guard parts[0].allSatisfy({ alphanumeric($0) || ".!#$%&'*+-/=?^_`{|}~".contains($0) }) else { return false }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return labels.count >= 2 && labels.allSatisfy {
            (1 ... 63).contains($0.count) && $0.first != "-" && $0.last != "-"
                && $0.allSatisfy { alphanumeric($0) || $0 == "-" }
        }
    }

    static func guests(_ value: String, sender: String) throws -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for part in value.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let address = part.trimmingCharacters(in: .whitespaces)
            guard mailbox(address), sender.lowercased() != address.lowercased() else {
                throw InvitationError.recipients
            }
            if seen.insert(address.lowercased()).inserted {
                result.append(address)
            }
        }
        guard !result.isEmpty else { throw InvitationError.recipients }
        return result
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{85}", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    static func escape(_ text: String) throws -> String {
        let normal = normalized(text)
        guard normal.unicodeScalars.allSatisfy({
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        }) else { throw InvitationError.invalidText }
        return normal.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// RFC 5545 counts UTF-8 octets, including the continuation space.
    static func fold(_ line: String) -> String {
        var result = ""
        var count = 0
        for scalar in line.unicodeScalars {
            let width = scalar.utf8.count
            if count + width > 75 {
                result += "\r\n "
                count = 1
            }
            result.unicodeScalars.append(scalar)
            count += width
        }
        return result
    }

    static func encodedSubject(_ text: String) -> String {
        var words = [String]()
        var bytes = Data()
        func flush() {
            if !bytes.isEmpty {
                words.append("=?UTF-8?B?" + bytes.base64EncodedString() + "?=")
                bytes.removeAll(keepingCapacity: true)
            }
        }
        for scalar in text.unicodeScalars {
            if bytes.count + scalar.utf8.count > 39 {
                flush()
            }
            bytes.append(contentsOf: scalar.utf8)
        }
        flush()
        return words.joined(separator: "\r\n ")
    }

    static func base64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString(options: [
            .lineLength76Characters,
            .endLineWithCarriageReturn,
            .endLineWithLineFeed,
        ])
    }

    static func timestamp(_ date: Date) -> String {
        format(date, "yyyyMMdd'T'HHmmss'Z'")
    }

    static func date(_ date: Date) -> String {
        format(date, "yyyyMMdd")
    }

    static func mailDate(_ date: Date) -> String {
        format(date, "EEE, dd MMM yyyy HH:mm:ss Z")
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .gmt
        f.dateFormat = pattern
        return f.string(from: date)
    }
}
