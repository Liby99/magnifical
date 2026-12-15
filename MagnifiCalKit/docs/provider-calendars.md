# Google Calendar and Microsoft Outlook in MagnifiCal

In Mac Settings → Account → **Manage calendar accounts**, connect an account and select **Show** on each calendar you want. The account picker and provider editor are shared with the phone and tablet app. Published iCalendar feeds remain read-only. Connecting the same calendar again through a feed or Apple Calendar can produce duplicate entries.

The system browser handles sign-in. MagnifiCal stores the refresh grant in the local device’s [data-protection Keychain](https://developer.apple.com/documentation/security/keychain_services) and keeps access tokens in memory. A signed build with access to the Keychain is required. An unsigned development shell can build the screens and run the test fixtures.

Selecting **Show** saves the calendar name and event titles, locations, times, all-day dates and colors for display. When iCloud sync is active, other devices on that iCloud account can show the copy. Only enable this for calendars whose policies permit it. Sign in on a second device and choose the same calendar to change events from that device.

## Existing Apple calendars and calendar feeds

On the connected device, open Manage calendar accounts and enable **Save subscription copies in iCloud** for the current MagnifiCal calendar. This is optional and applies to all selected Apple calendars and subscribed feeds on that device. The receiving device needs only the same private iCloud account. Feed addresses, organizer details, attendee lists and raw identifiers stay out of the display copy. An incomplete iCalendar response leaves the last complete copy visible.

Turning the switch off stops publishing from this device. **Remove display copy** removes a copy from synced devices without deleting the original or disabling an existing live subscription. Enabling the switch again explicitly restores connected sources after successful refresh.

## Register a build

Use your own public client registrations when building from source. No client secret or server is needed. Enter a public client ID in the account picker or supply the corresponding Info.plist value in your build configuration. Keep production registrations separate from development.

| | Google Calendar | Microsoft Outlook |
|---|---|---|
| Registration | [iOS OAuth client](https://developers.google.com/identity/sign-in/ios/start-integrating) with Calendar API enabled and allowed consent-screen test accounts | [Microsoft Entra mobile public client](https://learn.microsoft.com/en-us/entra/identity-platform/scenario-mobile-app-registration) with the iOS/macOS platform and the appropriate personal and organization account types |
| Bundle identifier | `dev.magnifical.calendar` | `dev.magnifical.calendar` |
| Redirect | `com.googleusercontent.apps.<client-prefix>:/oauth2redirect` from `<client-prefix>.apps.googleusercontent.com` | `msauth.dev.magnifical.calendar://auth` |
| Optional Info.plist key | `MagnifiCalGoogleClientID` | `MagnifiCalMicrosoftClientID` |
| Access | `openid`, `email`, `https://www.googleapis.com/auth/calendar.calendarlist.readonly`, `https://www.googleapis.com/auth/calendar.events` | Delegated `User.Read`, `Calendars.ReadWrite`, `offline_access` |

The app uses the [system web authentication session](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) with an explicit callback scheme. If you change the bundle identifier, register the new ID with both providers and adjust the Microsoft redirect in `ProviderOAuth.swift`. The [Google installed-app flow](https://developers.google.com/identity/protocols/oauth2/native-app) and [Microsoft authorization-code flow](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow) use S256 PKCE and a fresh state value. The code verifies the callback URI and state before making the exchange. Access to a tenant can require administrator consent.

## Find events in other years

MagnifiCal initially loads the year on screen, the current year and the years on either side of each. When you visit a different year on a connected device, MagnifiCal updates the range after you stop navigating. It requests every intervening year and keeps the previous date range in future refreshes. Coverage uses January 1 at 00:00 UTC as the start of each year. All-day events keep their calendar dates.

For a complete download of one selected calendar, open **Calendar accounts** and choose **Refresh by year…** under that calendar. Choose a year and review **Full refresh**. The menu includes the current year, the twenty years on either side and the year on screen. The preview includes the year before and after your choice. For example, if today and your view are in 2026 and the saved dates are 2025–2027, choosing 2021 requests 2020–2027. Choosing an already loaded year also downloads the entire range again. The view stays on the same date. This works on read-only provider calendars with a local connection.

A longer range takes more time and storage. Choose **Cancel** to stop a manual download. The displayed dates change only after the entire request succeeds. If a page fails, the provider limits requests or another device updates this copy during the download, check the dates and retry **Refresh by year…**. The saved range remains intact. A device with only a display copy can see the additional events after iCloud sync. To download more dates, use a device already connected to the provider or sign in and choose the calendar here.

Ordinary refreshes use [Google changes](https://developers.google.com/workspace/calendar/api/guides/sync) or [Graph default-calendar deltas](https://learn.microsoft.com/en-us/graph/api/event-delta?view=graph-rest-1.0) while the exact display copy and date range match the in-memory cursor. Other Outlook calendars use [paged calendar views](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0). A relaunch, expired cursor or new display copy from another device triggers a full download on the next refresh. Provider changes arrive only while a connected device is updating.

[Graph can replay changes across pages](https://learn.microsoft.com/en-us/graph/delta-query-overview). A [Google recurring exception](https://developers.google.com/workspace/calendar/api/v3/reference/events) can retain its original scheduled time even after it moves. MagnifiCal matches these occurrences by their original slot when available and checks provider modification times before accepting older changes. If the same event arrives in conflicting versions, a cancellation might refer to a replacement, or the provider expires a cursor, MagnifiCal tries one complete read of the covered dates. If the replacement is incomplete or still ambiguous, the last complete copy stays on screen.

A provider may omit a modification time or send only the ID of a deleted event. If a recent move or cancellation looks wrong, check the original calendar and use **Refresh by year…** on the connected device. Choosing a year already covered also forces a fresh read.

## Editing and recovery

- Choose **New event** beside a selected writable calendar. Open an event and choose **Edit original** to update or delete it. Deletion requires confirmation. All-day **Through** dates are inclusive in the editor and become exclusive in requests.
- Only changed fields are sent. Editing the end time leaves the start and its zone alone. Outlook replaces its entire [locations list when the location field changes](https://learn.microsoft.com/en-us/graph/api/event-update?view=graph-rest-1.0). For events with several locations, a room or a saved address, change the location in Outlook. You can still change the title and times here when the event is otherwise editable.
- Timed edits respect the original [Google time zone](https://developers.google.com/workspace/calendar/api/v3/reference/events) or [Outlook zone](https://learn.microsoft.com/en-us/graph/api/resources/datetimetimezone?view=graph-rest-1.0) when available. A time without an offset must identify a single instant. If a clock change skips or repeats that local time, check the event in the original calendar. [Outlook all-day events](https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-1.0) use one time zone and exclusive midnight ends even on 23- and 25-hour days.
- Changes to an expanded recurring event apply only to the selected occurrence. Use the original calendar app for series changes, special event types and meetings with guests. This editor never creates an invitation or adds attendees.
- Check **Updated** and the covered dates in the picker if events appear stale. A failed page keeps the last complete copy. For lost permission or an expired grant choose **Reconnect** with the same account. Check with the owner if a calendar is read-only.
- Before saving, MagnifiCal rechecks calendar rights, the original event version and the displayed event. If another device changes or removes the event during this check, the edit stops. Refresh and reopen the event after a conflict. Changes use [conditional requests](https://developers.google.com/workspace/calendar/api/guides/version-resources), [Graph immutable IDs](https://learn.microsoft.com/en-us/graph/outlook-immutable-id) and draft-specific create identifiers. If the provider fails to confirm a write, refresh before trying again.
- On iPhone and iPad, saving an edit returns to the saved event after the editor and detail sheets close. This also works when a move removes the overnight continuation you opened. If a provider accepts a change but its next refresh still shows old data, MagnifiCal keeps the previous copy and asks you to refresh. Wait for that update before editing again.
- **Sign out here** deletes this device’s grant for the active MagnifiCal calendar and retains the displayed copy. **Remove display copy** removes that source from MagnifiCal across synced devices. Neither action deletes the original events. Revoke app access in the provider’s own settings to invalidate its grant independently.

## Testing

From the directory containing `MagnifiCalKit` run `swift test --package-path MagnifiCalKit --filter Provider`. The synthetic transport and in-memory vault exercise both clients, OAuth callbacks, refresh-token rotation, expired cursors, conflicting and incomplete pages, cancelled and moved occurrences, simultaneous edits, date boundaries, grants and account switching. They never contact a calendar provider. Separately verify signed-device sign-in, tenant policy, Keychain persistence, provider changes and iCloud convergence with approved disposable accounts and calendars before distributing a build.

To capture Mac account selection, connected and disconnected copies, year selection, both registration forms, creation, editing and the signed-out state, run this from the directory containing `MagnifiCalKit`. Captures are optional, use fictional events and stay outside the source tree.

```sh
MGC_PROVIDER_CAPTURE_DIR=/tmp/magnifical-provider-screens \
    swift test --package-path MagnifiCalKit -j 2 --filter ProviderScreenTests
```

The fixture renders native controls in offscreen windows. It checks sheet sizing and the selected calendar and event. Inspect the PNGs for clipping, date and time labels, access messages, and visible Refresh, Done, Cancel and Save controls. This test does not exercise browser authorization, iOS layout or signed CloudKit behavior.
