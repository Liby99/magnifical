import Foundation

/// One set of sections drives rich Mail on iOS, editable paragraphs in Mac
/// Mail, the in-app review and plain-text readers. No images or tracking URLs.
struct InvitationLetter {
    let subject: String
    let plain: String
    let html: String
    let headings: [Int]

    init(event: InvitationOccurrence, organizer: InvitationFormat.Guest?, guests: [InvitationFormat.Guest],
         method: InvitationMessage.Method, sequence: Int, removesGuests: Bool) throws {
        let purpose = removesGuests ? "Invitation withdrawn" :
            method == .cancel ? "Cancelled invitation" : sequence == 0 ? "Invitation" : "Updated invitation"
        let schedule = event.schedule
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard InvitationFormat.singleLine(title) else { throw InvitationError.subject }
        subject = purpose + ": " + title + " @ " + schedule + (organizer.map { " (\($0.address))" } ?? "")
        var lines = [title, purpose]
        var styled = [1]
        let accent = method == .cancel ? "#ae342b" : "#325a9a"
        var markup = """
        <div style="font:16px/1.45 -apple-system,Helvetica,Arial,sans-serif;max-width:580px;padding:4px 0 12px">
        <div style="border-left:4px solid \(accent);padding-left:14px;margin:0 0 22px">
        <div style="font-size:13px;font-weight:600;color:\(accent)">\(purpose)</div>
        <div style="font-size:23px;font-weight:700;line-height:1.3">\(title.htmlEscaped)</div></div>
        """

        func section(_ heading: String, _ text: String, html: String? = nil) {
            styled.append(lines.count + 2)
            lines += ["", heading + ":"] + text.components(separatedBy: "\n")
            markup += """
            <div style="margin-bottom:18px">
            <div style="font-size:13px;font-weight:600;margin-bottom:3px;color:\(accent)">\(heading.htmlEscaped)</div>
            <div style="overflow-wrap:anywhere">\(html ?? text.htmlEscaped)</div></div>
            """
        }

        if let link = event.details.link, let label = event.details.linkLabel {
            let url = link.absoluteString.htmlEscaped
            section(label, link.absoluteString, html: "<a href=\"\(url)\" style=\"word-break:break-all\">\(url)</a>")
        }
        if let room = event.details.location {
            section("Location", room)
        }
        section("When", schedule)
        if let exceptions = event.exceptions {
            section("Except", exceptions)
        }

        var names = [String]()
        var rows = [String]()
        func person(_ guest: InvitationFormat.Guest, owner: Bool = false) {
            let role = owner ? " – organizer" : ""
            let name = guest.name.map { $0 + role + " · " } ?? ""
            let address = guest.address
            names.append(name + address + (guest.name == nil ? role : ""))
            let display = guest.name.map { "<strong>\($0.htmlEscaped)</strong> " } ?? ""
            let email = "<a href=\"\(InvitationFormat.mailto(address).htmlEscaped)\">\(address.htmlEscaped)</a>"
            rows.append("<div style=\"margin-bottom:5px\">\(display)\(email)\(role)</div>")
        }
        if let organizer {
            person(organizer, owner: true)
        }
        for guest in guests {
            person(guest)
        }
        section("Guests", names.joined(separator: "\n"), html: rows.joined())
        plain = lines.joined(separator: "\n") + "\n\n"
        html = markup + "</div>"
        headings = styled
    }
}

private extension String {
    var htmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
