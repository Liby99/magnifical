<p align="center">
  <img src="MagnifiCalApp/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="96" alt="">
</p>

<h1 align="center">MagnifiCal</h1>

<p align="center">MagnifiCal is a calendar for Mac, iPhone and iPad that you navigate by zooming.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="MagnifiCalKit/media/readme/pinch-zoom-dark.gif">
    <img src="MagnifiCalKit/media/readme/pinch-zoom-light.gif" width="720" alt="Zooming from a year to a single day on one canvas">
  </picture>
</p>

## What it does

- **One continuous canvas.** Pinch to glide from the whole year down to a single day — the calendar re-forms as you zoom instead of switching between separate screens.
- **The big picture and the small one.** Trips, deadlines, and long-running plans stretch across the year view; your day's schedule sits on an hourly timeline.
- **Notes and to-dos, everywhere.** Every event and every day can hold notes and checklists, and dashboards gather them up: a to-do list, a notepad, and a timeline for each of your projects.
- **Your calendar stays yours.** Keep local calendars on your device and sync them through your private iCloud database in an entitled build.
- **Plays well with your other calendars.** See your Apple Calendar, Google Calendar, and Outlook events alongside your own — hide, recolor, or annotate them without changing the originals.
- **An optional AI assistant.** Ask questions about your schedule or have it make changes for you. It's entirely optional and off until you set it up.
- **At home on your devices.** The source tree includes macOS 15+ and iOS and iPadOS 26+ apps. On a wide iPad, open the dashboard alongside the calendar.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="MagnifiCalKit/media/readme/band-year-dark.gif">
    <img src="MagnifiCalKit/media/readme/band-year-light.gif" width="49%" alt="Multi-day events across the year view">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="MagnifiCalKit/media/readme/markdown-notes-dark.gif">
    <img src="MagnifiCalKit/media/readme/markdown-notes-light.gif" width="49%" alt="Notes and to-dos on an event">
  </picture>
</p>

## Getting MagnifiCal

- Download it free from the [releases page](../../releases/latest) — it keeps itself up to date.
- Or get it on the Mac App Store — the same app; buying it is a way to support development.
- The iPhone companion is available through TestFlight.

## Building the latest source

The main branch can include changes ahead of the published downloads. The mobile app supports creating and editing events, deadlines, and dashboard notes. Open the More menu to search, jump to a day, undo a change, or switch calendars. The iPad layout adjusts as the window resizes.

On **iPhone Duo**, the calendar follows you from the cover to either orientation of the inner display. Fold into a book to put details beside the calendar, or into tabletop mode to put them below it. A full date path in the upper left expands when space permits. The fold layouts and two hinge tests use the iOS 27.1 APIs with Swift 6.4 or newer. Select the **MagnifiCalPhoneDebug** scheme and an iPhone Duo simulator. The other iPhone and iPad layouts remain available on iOS 26.

Run `scripts/preview-mac.sh` from the repository root to build **MagnifiCal Preview**. Use `scripts/preview-mac.sh --open` to reopen that build. The preview has its own preferences and starts with a fresh sample calendar on each launch, including from Finder. Imports and cloud sync are disabled. The Debug build label in Account identifies the source revision.

This source also includes a **watchOS 26+ companion**. The dark calendar opens on the current day. Turn the Digital Crown to zoom out through Week, Month and Year. Swipe to move through time. The paired iPhone supplies a read-only copy of the selected calendar. Missing coverage and stale copies have distinct warnings.

Choose the `MagnifiCalWatch` scheme and a watchOS simulator in Xcode to run the Crown checks. For a local demo, add `-WatchCalendarFixture` to the Debug launch arguments. For a paired run, remove the flag and install the matching iPhone and Watch builds. A developer signing team needs its own paired app identifiers and iCloud configuration.

The Google and Microsoft integrations require [installed-app client registrations and calendar permissions](MagnifiCalKit/docs/provider-calendars.md). Use Calendar accounts to select calendars and authorize changes. The provider login stays on that device. Private iCloud display copies require a signed build with the correct CloudKit container and schema. A connected device must refresh the calendar before other devices can see new changes.

To [invite guests](MagnifiCalKit/docs/invitations.md), enter their names and email addresses and choose **Compose**. Apple Mail opens an editable draft with the event details and invite.ics. You can invite guests to one date or the whole series. On Mac, Compose asks for permission to control Mail and checks for the attachment. **Review** also supports file exports and optional direct delivery.

Run the package tests from the repository root with `swift test --package-path MagnifiCalKit`. To run the isolated mobile UI tests, select the shared `MagnifiCalPhoneDebug` scheme and an iPhone or iPad simulator in Xcode. The UI tests use a throwaway synthetic calendar. See [the benchmark guide](MagnifiCalKit/bench/PHONE.md) for reproducible motion tests.

## Contributing

MagnifiCal is free, open-source software, and contributions are always welcome — bug reports, ideas, or code. See [CONTRIBUTING.md](CONTRIBUTING.md) to get started; issues labeled [`good first issue`](../../labels/good%20first%20issue) are a good place to begin.

## License

MagnifiCal is released under [GPL-3.0](LICENSE).
