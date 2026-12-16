#if os(iOS)
    import CalendarEngine
    import MessageUI
    import SwiftUI

    /// Apple Mail's system composer presents the attachment after the text.
    /// No access to the device's mail accounts or messages is required.
    struct InvitationMailController: UIViewControllerRepresentable {
        let draft: InvitationMailDraft
        let sender: String?
        let finish: (MFMailComposeResult) -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(finish: finish)
        }

        func makeUIViewController(context: Context) -> MFMailComposeViewController {
            let mail = MFMailComposeViewController()
            mail.mailComposeDelegate = context.coordinator
            if let sender {
                mail.setPreferredSendingEmailAddress(sender)
            }
            mail.setToRecipients(draft.recipients)
            mail.setSubject(draft.subject)
            mail.setMessageBody(draft.html ?? draft.body, isHTML: draft.html != nil)
            mail.addAttachmentData(draft.attachment, mimeType: "text/calendar", fileName: InvitationMailDraft.filename)
            return mail
        }

        func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

        final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
            let finish: (MFMailComposeResult) -> Void

            init(finish: @escaping (MFMailComposeResult) -> Void) {
                self.finish = finish
            }

            func mailComposeController(_ controller: MFMailComposeViewController,
                                       didFinishWith result: MFMailComposeResult, error: Error?) {
                finish(error == nil ? result : .failed)
            }
        }
    }
#endif
