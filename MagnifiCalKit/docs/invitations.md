# Invite guests

Open a saved local event and choose **Invite guests**. On Mac, right-click the event or click the envelope in the event drawer. The separate **Export .ics** action in the context menu saves a full copy that can include notes.

1. Enter an address or a name and address together, such as `Alex Chen <alex@example.invalid>`. Use commas between guests. Each guest sees the list.
2. For a repeating event, check **Entire series** or **This date**. MagnifiCal starts with the series unless that date has different meeting details or an earlier direct submission.
3. Choose **Compose**. Check the sender, guests and **invite.ics** in Apple Mail. Edit the subject or message there. You decide whether to send or discard it.

MagnifiCal generates a subject with the event title, schedule, time zone and organizer address when known. The draft lists the time, organizer and invited guests. It includes a meeting link, location and skipped dates when applicable. An update starts with **Updated invitation**. MagnifiCal never infers that you sent a draft you opened.

The attachment is a snapshot. Editing text in Mail leaves it unchanged. For a change to the event, guest list, series scope or organizer, discard the draft and compose again from MagnifiCal. Imported meetings stay under the control of their organizer.

## Include a room and a meeting link

In the local event’s notes, put each detail on its own line. Both will appear above the guest field before you compose.

    Location: Studio 2, west
    Zoom link: https://zoom.us/j/9876-demo

Use an HTTPS meeting link. Zoom, Google Meet, Teams and Webex have their own labels. For another service use **Meeting link**. The entire labeled value, including any meeting passcode in the link, is shared. Use **Review** to inspect it. Other note text, tags, attachments and imported information stay private. A date-specific meeting detail overrides the series value when inviting guests to that date.

## Organizer and Apple Mail

**Mac.** The first time you choose Compose, macOS may ask you to allow MagnifiCal to control Mail. It uses Mail’s primary address and matching display name for the invitation. To use a different account, set **Settings → Account → Invitation organizer**. Check that the sending address in Mail matches the organizer. MagnifiCal creates a new draft, attaches the file after the text and checks for the attachment before opening the draft. It does not read your inbox or send anything through Mail.

If you declined permission, open **System Settings → Privacy & Security → Automation** and allow MagnifiCal to control Mail. If Mail cannot verify the attachment, the guest list stays in MagnifiCal. Choose **Review → Export .ics** to save the file manually.

**iPhone and iPad.** Choose **More → Calendars and sync → Invitation organizer** to save your name and address for calendar replies. Compose uses the system Mail editor with rich text and the calendar attachment. If Mail is unavailable, use Review to export the file.

The optional organizer settings stay on the device. Without an organizer, a new invitation includes an importable calendar copy. The same fallback applies if Mail’s automatic address is also on the guest list. Updates and cancellations require a valid organizer. MagnifiCal does not import your address book.

## Review and export

Choose **Review** to check the invitation without contacting Mail. Review can only use an organizer already set in MagnifiCal. With automatic sender selection on Mac, Compose adds the Mail identity later.

- **Export .ics** saves the calendar attachment.
- **Export .eml** appears when an organizer is available. It saves the complete message with text, HTML and calendar parts.
- **Send** is available after you enable a separate outgoing account in **Updates and delivery** and the app can verify the current account. It requires confirmation. This is the only action that submits mail directly from MagnifiCal.

## Send through your own mail service

Use an SMTP submission server that authorizes the organizer address, supports implicit TLS (typically port 465) and offers AUTH PLAIN or LOGIN over the encrypted connection. Enter its host name, port, username and app password. MagnifiCal does not use the Google Calendar or Microsoft Graph APIs to send invitations and does not run a relay. The chosen mail service and recipient mail systems process the message. Choose an independent provider if you want to avoid using Google or Microsoft for submission.

**Save in this device’s Keychain** is optional. Saving occurs on a send attempt. **Load saved account** and **Forget saved account** manage credentials for the current account on that device. The server must pass the system’s certificate checks. There is no cleartext or STARTTLS fallback. Direct submission is disabled in demo and test sessions. Choosing Compose can still open a real draft in Mail.

If the server rejects a recipient, the app stops before submitting the body. A final acceptance only confirms that the server accepted the message for processing. If a connection is lost after submission starts, check with your mail service before retrying. MagnifiCal never automatically resends invitations.

## Update the meeting or remove guests

Reopen the same saved event and choose the same series or date. Open **Updates and delivery** (the **…** button on Mac). Choose **Updated invitation**, **Remove guests** or **Cancel meeting**. Use the same organizer address and a higher **Revision** for each change. Editing or deleting the event by itself sends no email. Send any cancellations before deleting the original event.

- **Updated invitation** sends a revised invitation to everyone still invited. You can include new guests. To drop an existing guest, send a removal first.
- **Remove guests** sends a cancellation only to the selected guests. Select them from the previous guest list, or enter only their addresses if there is no list. The meeting continues for the other guests. When only one known guest remains, use **Cancel meeting**.
- **Cancel meeting** sends a cancellation to everyone still invited. Check the addresses before confirming.

For direct server submissions, MagnifiCal remembers the most recent organizer, guest list, revision and submission status on the sending device. Once the server confirms a removal, the next update uses the remaining guests. An unconfirmed removal preserves the previous list and reserves the revision. Check delivery before trying again.

Delivery history stays on that device. Opening a Mail draft or exporting files leaves it unchanged. When using files or switching devices, keep your own record of the organizer, active guests and last revision. Enter the next revision and the appropriate recipients yourself. If a device has an older submission record, its checks use that local list. For consistency, finish changes on the original sending device using the same delivery method.

## Calendar and mail compatibility

A meeting keeps its UID across revisions. For an RSVP request, the attachment and the calendar part in the exported email use the same bytes. A calendar copy without an organizer omits METHOD, ORGANIZER and ATTENDEE. Single timed events use UTC instants. Recurring events keep their local clock time and use a recurrence rule, time zone definition and any excluded dates. A series that crosses a clock change uses a general zone label such as ET. Within a single meeting that spans a clock change, each end shows its own zone. All-day events use dates with an exclusive end date. [iCalendar content lines](https://www.rfc-editor.org/rfc/rfc5545.html#section-3.1) fold at up to 75 UTF-8 bytes.

The exported .eml file and direct submissions contain plain text, HTML and an inline [iMIP calendar part](https://www.rfc-editor.org/rfc/rfc6047.html#section-2.4) with a matching method. An invitation or update requests an RSVP. Both kinds of cancellation use the CANCEL method. [Guest removal](https://www.rfc-editor.org/rfc/rfc5546.html#section-3.2.5) names only the removed attendees and omits STATUS. A full cancellation includes STATUS:CANCELLED. [Replies](https://www.rfc-editor.org/rfc/rfc5546.html#section-3.2.3) go to the organizer. MagnifiCal does not read or authenticate incoming replies.

[Submission over TLS](https://www.rfc-editor.org/rfc/rfc8314) protects the connection to the sending server. MagnifiCal does not sign or encrypt the message with [S/MIME](https://www.rfc-editor.org/rfc/rfc6047.html#section-3). The receiving mail service and client decide whether to show RSVP controls or add an event automatically. Opening a saved file can behave differently from receiving an invitation by email.

## Verification

From the directory containing MagnifiCalKit, run the isolated Swift tests. The optional fixture directory contains only synthetic messages and addresses.

    fixtures=$(mktemp -d)
    MGC_INVITATION_FIXTURE_DIR="$fixtures" swift test --package-path MagnifiCalKit -j 2 --filter Invitation
    uv run --offline --no-project --with icalendar==7.3.3 python MagnifiCalKit/scripts/tests/check_invitations.py "$fixtures"

The independent offline check requires a cached copy of the Python icalendar package and its dependencies. You can also run the script with Python in an environment that already has icalendar 7.3.3 installed. It decodes eight paired email and calendar exports and two organizer-free Mail attachments, then models accepted, tentative and declined replies to each timed and all-day request and update. The checker also expands a weekly meeting across a daylight saving change, verifies its excluded date, compares the HTML and plain text and checks the exact attachment bytes. Neither check submits email. These fixtures do not demonstrate delivery or client behavior.

With authorized test accounts on signed builds, check [Apple Calendar](https://support.apple.com/guide/calendar/send-and-receive-invitations-to-events-icl1016/27.0/mac/27), [Google Calendar](https://support.google.com/calendar/answer/13159188?hl=en) and [Outlook](https://support.microsoft.com/en-us/outlook/rsvp-instantly-in-outlook-on-the-web) separately.

1. Confirm a two-guest invitation, including a custom message, arrives with RSVP controls. Record sender-trust settings and check each response reaches the organizer.
2. Check a timed event across a daylight-saving transition from two time zones and a two-day all-day event. Verify the rescheduled meeting replaces the original without a duplicate.
3. Remove one guest. Confirm only that guest receives a cancellation and the second guest still has the meeting. Cancel the meeting and verify the remaining guest receives the cancellation.
4. Test lost submission confirmation and reopening on a different device. Verify the warning and revision behavior before attempting a resend.
