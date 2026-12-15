# Invite guests

Open a saved local event on Mac, iPhone or iPad and choose **Invite guests**. On Mac, click the envelope in the event drawer. If you open a repeating event, only the selected occurrence is attached. Imported meetings stay under the control of their organizer.

## Compose in Apple Mail

1. Enter a guest in **To**. Use `alex@example.invalid` or `Alex Chen <alex@example.invalid>`. Separate guests with commas. All recipients see the addresses. When every guest has a name, the draft includes a greeting. MagnifiCal does not import your address book.
2. Edit **Subject**, **Location** and **Message** as needed. MagnifiCal adds the saved title and time. Private calendar notes and other files stay out of the invitation.
3. Leave **From** blank to share an event guests can add to a calendar. For an RSVP request, enter the organizer’s address in **From** and choose the matching sending account in Mail. Updates and cancellations require this address.
4. Choose **Compose**. Check the recipients, text and attached **invite.ics** in Apple Mail. You can edit, discard or send the draft there. No outgoing server settings are needed in MagnifiCal.

The file is a snapshot. Changing the message or recipients in Mail leaves the attached calendar file unchanged. For a change to the event, guest list or organizer, discard the draft and compose again from MagnifiCal. A draft or export never marks the event as sent or advances its revision. For an invitation you already sent via Mail, keep track of the recipients and increase the revision under **Updates and outgoing mail** before preparing an update.

On Mac, Compose uses the system email sharing service with Apple Mail. On iPhone and iPad, it presents Apple’s Mail composer. Apple Mail controls how it displays the attachment. If Mail is unavailable, choose **Review → Export .ics**. A recipient’s calendar app may offer to import the event without showing RSVP buttons.

## Review and export

Choose **Review** to check the date, guests and message without opening Mail.

- **Export .ics** saves the calendar attachment.
- **Export .eml** appears when an organizer is specified. It saves the complete message with its text and calendar parts.
- **Send** is available after you enable a separate outgoing account in **Updates and outgoing mail** and the app can verify the current account. It requires confirmation. This is the only action that submits mail directly from MagnifiCal.

## Send through your own mail service

Use an SMTP submission server that authorizes the organizer address, supports implicit TLS (typically port 465) and offers AUTH PLAIN or LOGIN over the encrypted connection. Enter its host name, port, username and app password. MagnifiCal does not use the Google Calendar or Microsoft Graph APIs to send invitations and does not run a relay. The chosen mail service and recipient mail systems process the message. Choose an independent provider if you want to avoid using Google or Microsoft for submission.

**Save in this device’s Keychain** is optional. Saving occurs on a send attempt. **Load saved account** and **Forget saved account** manage credentials for the current account on that device. The server must pass the system’s certificate checks. There is no cleartext or STARTTLS fallback. Direct submission is disabled in demo and test sessions. Choosing Compose can still open a real draft in Mail.

If the server rejects a recipient, the app stops before submitting the body. A final acceptance only confirms that the server accepted the message for processing. If a connection is lost after submission starts, check with your mail service before retrying. MagnifiCal never automatically resends invitations.

## Update the meeting or remove guests

Reopen the same saved event or occurrence. Use the same organizer address and a higher **Revision** for each change. Editing or deleting the event by itself sends no email. Send any cancellations before deleting the original event.

- **Update** sends a revised invitation to everyone still invited. You can include new guests. To drop an existing guest, send a removal first.
- **Remove guests** sends a cancellation only to the selected guests. Select them from the previous guest list, or enter only their addresses if there is no list. The meeting continues for the other guests. When only one known guest remains, use **Cancel meeting**.
- **Cancel meeting** sends a cancellation to everyone still invited. Check the addresses before confirming.

MagnifiCal remembers the most recent organizer, guest list, revision and submission status on the sending device. Once the server confirms a removal, the next update uses the remaining guests. An unconfirmed removal preserves the previous list and reserves the revision. Check delivery before trying again.

Delivery history stays on that device. Exporting files does not change it. When using files or switching devices, keep your own record of the organizer, active guests and last revision. Enter the next revision and the appropriate recipients yourself. If a device has an older submission record, its checks use that local list. For consistency, finish changes on the original sending device using the same delivery method.

## Calendar and mail compatibility

A meeting keeps its UID across revisions. For an RSVP request, the attachment and the calendar part in the exported email use the same bytes. A calendar copy without an organizer omits METHOD, ORGANIZER and ATTENDEE. Timed events use UTC instants. If an offset changes during the meeting, the preview and plain-text message show the offset at each end. All-day events use dates with an exclusive end date. [iCalendar content lines](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.1) fold at up to 75 UTF-8 bytes.

The exported .eml file and direct submissions contain plain text and an inline [iMIP calendar part](https://www.rfc-editor.org/rfc/rfc6047.html#section-2.4) with a matching method. An invitation or update requests an RSVP. Both kinds of cancellation use the CANCEL method. [Guest removal](https://www.rfc-editor.org/rfc/rfc5546.html#section-3.2.5) names only the removed attendees and omits STATUS. A full cancellation includes STATUS:CANCELLED. [Replies](https://www.rfc-editor.org/rfc/rfc5546.html#section-3.2.3) go to the organizer. MagnifiCal does not read or authenticate incoming replies.

[Submission over TLS](https://www.rfc-editor.org/rfc/rfc8314) protects the connection to the sending server. MagnifiCal does not sign or encrypt the message with [S/MIME](https://www.rfc-editor.org/rfc/rfc6047.html#section-3). The receiving mail service and client decide whether to show RSVP controls or add an event automatically. Opening a saved file can behave differently from receiving an invitation by email.

## Verification

From the directory containing MagnifiCalKit, run the isolated Swift tests. The optional fixture directory contains only synthetic messages and addresses.

    fixtures=$(mktemp -d)
    MGC_INVITATION_FIXTURE_DIR="$fixtures" swift test --package-path MagnifiCalKit -j 2 --filter Invitation
    uv run --offline --no-project --with icalendar==7.3.3 python MagnifiCalKit/scripts/tests/check_invitations.py "$fixtures"

The independent offline check requires a cached copy of the Python icalendar package and its dependencies. You can also run the script with Python in an environment that already has icalendar 7.3.3 installed. It decodes eight paired email and calendar exports and two organizer-free Mail attachments, then models accepted, tentative and declined replies to each timed and all-day request and update. Neither check submits email. These fixtures do not demonstrate delivery or client behavior.

With authorized test accounts on signed builds, check [Apple Calendar](https://support.apple.com/guide/calendar/send-and-receive-invitations-to-events-icl1016/27.0/mac/27), [Google Calendar](https://support.google.com/calendar/answer/13159188?hl=en) and [Outlook](https://support.microsoft.com/en-us/outlook/rsvp-instantly-in-outlook-on-the-web) separately.

1. Confirm a two-guest invitation, including a custom message, arrives with RSVP controls. Record sender-trust settings and check each response reaches the organizer.
2. Check a timed event across a daylight-saving transition from two time zones and a two-day all-day event. Verify the rescheduled meeting replaces the original without a duplicate.
3. Remove one guest. Confirm only that guest receives a cancellation and the second guest still has the meeting. Cancel the meeting and verify the remaining guest receives the cancellation.
4. Test lost submission confirmation and reopening on a different device. Verify the warning and revision behavior before attempting a resend.
