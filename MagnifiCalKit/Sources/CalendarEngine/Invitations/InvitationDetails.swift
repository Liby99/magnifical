import Foundation

/// Local events have a notes editor, not dedicated meeting fields. Only
/// explicit, visible meeting fields may leave it. Never copy the note itself.
public struct InvitationDetails: Equatable, Sendable {
    public private(set) var location: String?
    public private(set) var link: URL?
    public private(set) var linkLabel: String?

    init(notes: String = "", occurrenceNotes: String = "") {
        read(occurrenceNotes)
        read(notes)
    }

    private mutating func read(_ notes: String) {
        let user = ManagedNote.splitNote(notes).user
        var inCode = false
        var inComment = false
        for raw in user.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !inCode, inComment || line.contains("<!--") {
                inComment = !line.contains("-->")
                continue
            }
            if line.hasPrefix("~~~") || line.hasPrefix("```") {
                inCode.toggle()
                continue
            }
            guard !inCode, !raw.hasPrefix("    "), !raw.hasPrefix("\t"),
                  let split = line.firstIndex(of: ":") else { continue }
            let key = line[..<split].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
            guard InvitationFormat.singleLine(value) else { continue }
            if key == "location" || key == "where" {
                if !value.contains("://"), !value.contains("]("), !value.hasPrefix("attachment:") {
                    if location == nil {
                        location = value
                    }
                    continue
                }
            } else if !["zoom", "zoom link", "google meet", "meet", "meet link", "teams", "microsoft teams",
                        "teams link", "webex", "meeting link", "join link", "video call"].contains(key) {
                continue
            }
            guard link == nil, let url = Self.joinURL(value),
                  let host = url.host?.lowercased() else { continue }
            func matches(_ domain: String) -> Bool {
                host == domain || host.hasSuffix("." + domain)
            }
            if matches("zoom.us") || matches("zoom.com") {
                linkLabel = "Zoom link"
            } else if matches("meet.google.com") {
                linkLabel = "Google Meet"
            } else if matches("teams.microsoft.com") || matches("teams.live.com") || matches("teams.cloud.microsoft") {
                linkLabel = "Microsoft Teams"
            } else if matches("webex.com") {
                linkLabel = "Webex"
            } else if key == "meeting link" || key == "join link" || key == "video call" {
                linkLabel = "Meeting link"
            } else {
                continue
            }
            link = url
        }
    }

    private static func joinURL(_ value: String) -> URL? {
        var text = value
        if text.hasPrefix("["), let start = text.range(of: "]("), text.hasSuffix(")") {
            text = String(text[start.upperBound...].dropLast())
        } else if text.hasPrefix("<"), text.hasSuffix(">") {
            text = String(text.dropFirst().dropLast())
        }
        guard let url = URL(string: text, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.pathExtension.lowercased() != "ics" else { return nil }
        return url
    }

    var joinDescription: String {
        guard let linkLabel, let link else { return "" }
        return linkLabel + ": " + link.absoluteString
    }
}
