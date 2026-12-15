# Invite guests

Open a saved event in MagnifiCal on Mac, iPhone or iPad and choose **Invite guests**. Choose one occurrence of a repeating event. The invitation covers that occurrence only. Imported events remain under the control of their original organizer.

Enter the organizer address in **From** and the guests’ email addresses in **To**, separated by commas. Everyone sees the guest list. You can change the email subject, location and message. The event title and time come from the saved event. Calendar notes and attachments stay private.

Choose **Review** and check the organizer, guests, date, time zone and message.

- **Export .ics** saves a calendar request for a calendar app.
- **Export .eml** saves the complete email with its plain text and calendar parts. Use a mail tool that can send the original message without rewriting its calendar part.
- **Send** appears when you enable outgoing mail and the app has verified the current account. Review the server and recipients before confirming. Export never submits mail.

## Send through your own mail service

Use an SMTP submission server that authorizes the organizer address, supports implicit TLS (typically port 465) and offers AUTH PLAIN or LOGIN over the encrypted connection. Enter its host name, port, username and app password. MagnifiCal does not use the Google Calendar or Microsoft Graph APIs to send invitations and does not run a relay. The chosen mail service and recipient mail systems process the message. Choose an independent provider if you want to avoid using Google or Microsoft for submission.

**Save in this device’s Keychain** is optional. Saving occurs on a send attempt. **Load saved account** and **Forget saved account** manage credentials for the current account on that device. The server must pass the system’s certificate checks. There is no cleartext or STARTTLS fallback. Sending is disabled in demo and test sessions.

If the server rejects a recipient, the app stops before submitting the body. A final acceptance only confirms that the server accepted the message for processing. If a connection is lost after submission starts, check with your mail service before retrying. MagnifiCal never automatically resends invitations.

## Updates and cancellations

Reopen the same local event or occurrence on the sending device. Keep the same organizer, review the recipients and use a higher **Revision**. Choose **Cancellation** to cancel the invitation. Send a cancellation to guests removed from the meeting. Editing or deleting an event by itself sends no email.

MagnifiCal stores the last sender, guest list, revision and submission status locally. It does not synchronize this delivery history. If you exported a file or changed devices, set the revision yourself. Keep track of your guest list and send any necessary cancellation before deleting the original event.

The calendar uses a stable UID and SEQUENCE, UTC for timed events and an exclusive end date for all-day events. See [iCalendar](https://www.rfc-editor.org/rfc/rfc5545), [iTIP](https://www.rfc-editor.org/rfc/rfc5546), [iMIP](https://www.rfc-editor.org/rfc/rfc6047) and [submission over TLS](https://www.rfc-editor.org/rfc/rfc8314). A recipient’s mail and calendar settings determine whether the request displays an RSVP prompt or requires manual import. MagnifiCal does not read RSVP email or automatically place events on other people’s calendars.

## Verification

Run the isolated tests from the source root.

    swift test --package-path MagnifiCalKit --filter Invitation

The tests cover message formatting, calendar import, a simulated mail exchange and receipt recovery. They do not contact a mail service. Before relying on a particular mail client, verify initial requests, updates, cancellations, guest privacy and time zone handling with authorized test accounts.
