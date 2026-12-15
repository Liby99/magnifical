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

## Editing and recovery

- Choose **New event** beside a selected writable calendar. Open an event and choose **Edit original** to update or delete it. Deletion requires confirmation. All-day **Through** dates are inclusive in the editor and become exclusive in requests.
- Changes to an expanded recurring event apply only to the selected occurrence. Use the original calendar app for series changes, special event types and meetings with guests. This editor never creates an invitation or adds attendees.
- Refresh makes a complete initial pull for the current year and the surrounding two years, preserving previous coverage. Later refreshes use [Google changes](https://developers.google.com/workspace/calendar/api/guides/sync) or [Graph default-calendar deltas](https://learn.microsoft.com/en-us/graph/api/event-delta?view=graph-rest-1.0) while the matching window is in memory. Other Outlook calendars use [paged calendar views](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0). A relaunch or expired cursor performs a fresh pull. No connected device running means no new provider updates.
- Check **Updated** and the covered dates in the picker if events appear stale. A failed page keeps the last complete copy. For lost permission or an expired grant choose **Reconnect** with the same account. Check with the owner if a calendar is read-only.
- Before saving, MagnifiCal rechecks calendar rights and the original event version. A conflict requires refreshing and reopening the event. Changes use [conditional requests](https://developers.google.com/workspace/calendar/api/guides/version-resources), [Graph immutable IDs](https://learn.microsoft.com/en-us/graph/outlook-immutable-id) and draft-specific create identifiers. If the provider fails to confirm a write, refresh before trying again.
- **Sign out here** deletes this device’s grant for the active MagnifiCal calendar and retains the displayed copy. **Remove display copy** removes that source from MagnifiCal across synced devices. Neither action deletes the original events. Revoke app access in the provider’s own settings to invalidate its grant independently.

## Testing

From the directory containing `MagnifiCalKit` run `swift test --package-path MagnifiCalKit --filter Provider`. The synthetic transport and in-memory vault exercise both clients, OAuth callbacks, refresh-token rotation, partial pages, date boundaries, grants and account switching. They never contact a calendar provider. Separately verify signed-device sign-in, tenant policy, Keychain persistence, provider changes and iCloud convergence with approved disposable accounts and calendars before distributing a build.

To capture Mac account selection, connected and disconnected copies, both registration forms, creation, editing and the signed-out state, run this from the directory containing `MagnifiCalKit`. Captures are optional, use fictional events and stay outside the source tree.

```sh
MGC_PROVIDER_CAPTURE_DIR=/tmp/magnifical-provider-screens \
    swift test --package-path MagnifiCalKit -j 2 --filter ProviderScreenTests
```

The fixture renders native controls in offscreen windows. It checks sheet sizing and the selected calendar and event. Inspect the PNGs for clipping, date and time labels, access messages, and visible Refresh, Done, Cancel and Save controls. This test does not exercise browser authorization, iOS layout or signed CloudKit behavior.
