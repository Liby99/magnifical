import CalendarEngine
import SwiftUI

/// An optional device-local override for the address embedded in RSVP
/// requests. Never prompt for credentials or read Contacts.
public struct InvitationOrganizerSection: View {
    @AppStorage(PrefKeys.invitationAddress) private var address = ""
    @AppStorage(PrefKeys.invitationName) private var name = ""
    @State private var expanded = false

    public init() {}

    public var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                TextField("Name", text: $name, prompt: Text("Your name"))
                    .accessibilityIdentifier("organizer-name")
                TextField("Email", text: $address, prompt: Text("Organizer email"))
                    .accessibilityIdentifier("organizer-email")
                    .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                #endif
                #if os(macOS)
                    Text(
                        "Use the address you send from in Apple Mail. Leave it blank to use Mail’s primary address when composing. These settings stay on this Mac."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                #else
                    Text(
                        "Use your Mail address for calendar replies. Leave it blank to attach an event guests can add to their calendar. These settings stay on this device."
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            } label: {
                Label("Invitation organizer", systemImage: "envelope")
            }
            .accessibilityIdentifier("invitation-organizer")
        }
    }
}
