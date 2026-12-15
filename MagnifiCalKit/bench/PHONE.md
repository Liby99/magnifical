# iPhone and iPad benchmark protocol

The phone twin of the Mac's `scripts/bench-year.sh` harness. Same stats math (`BenchStats`,
golden-tested), same results-log line format, phone-shaped scenes driving the exact engine
mirrors the touch drivers use (`PhonePagers.swift`). Runner: `CalendarRender/PhoneBench.swift`;
app wiring: `MagnifiCalApp/iOS/CalendarApp_iOS.swift` + `PhoneCalendarView.swift`.

**Results are only meaningful from a Release build on a physical device.**
- The Simulator uses the host's CPU/GPU with no real display pacing or thermals — use it for
  correctness only, never for fps numbers.
- Debug SwiftUI is dramatically slower; its numbers are meaningless. The `MagnifiCalPhoneBench`
  scheme is already Release — also uncheck "Debug executable" (Edit Scheme ▸ Run) for HUD runs.
- The baseline device is a non-Pro iPhone: 60 Hz, one frame = **16.67 ms**. `bench.json` adds
  `budget_ms` + `frames_over_budget` (device-relative); `hitches_over_33ms` keeps the Mac's
  threshold so lines stay comparable across logs.

## Running a scripted scene

1. Xcode: scheme **MagnifiCalPhoneBench**, destination = the physical iPhone.
2. Preflight: > 30% charge, Low Power Mode OFF, device cool (Xcode ▸ Devices shows thermal
   state), fixed brightness, other apps closed.
3. Edit Scheme ▸ Run ▸ Arguments: set `CC_DEMO` to a scene below, `CC_BENCH_PAYLOAD`, and
   `CC_BENCH_TAG` to the current git branch (the device can't know it). Enable a kill switch
   if A/B-ing.
4. ⌘R. The app stages the payload into a throwaway `Documents/bench-store` (demo mode also
   disables sync/import/notifications — the real store is untouched), runs the scene, and
   prints `== bench ==` + the log line + pretty JSON to the Xcode console.
5. Copy the log line into `bench/results-ios.log` (append; at least 3 runs per config, keep all).
   `bench.json`/`results.log` also land in **Files ▸ MagnifiCal ▸ bench** on the device.

Manual sessions: `CC_DEMO=bench-idle` + `CC_FPS_HUD=1` (or Menu ▸ Developer ▸ Frame rate
HUD), drive by hand. 60 Hz tints: green ≤ 19 ms p95, yellow > 19, red > 33.

## Scenes (`CC_DEMO=`)

| Scene | What it drives | Knobs |
|---|---|---|
| `bench-idle` | nothing — manual mode | |
| `bench-year-scroll` | vertical year fling (`setYearScroll` 0→max→0) | `CC_BENCH_FLING_STEPS` (120) |
| `bench-quarter-scroll` | horizontal quarter strips — the phone's primary year gesture; leg 1 focus quarter, leg 2 all four | `CC_BENCH_FLING_STEPS` |
| `bench-month-swipe` | vertical month page turns, Jun→Sep tour + revisits | `CC_BENCH_MONTHS`, `CC_BENCH_SWIPE_STEPS` (40), `CC_BENCH_SWIPE_GAP` (0.15) |
| `bench-month-hscroll` | focused month's horizontal day-column scroll | `CC_BENCH_FLING_STEPS` |
| `bench-week-swipe` | 3-day week-window turns + a timeline scroll leg | `CC_BENCH_WEEK_MONTH` (0), `CC_BENCH_WEEKS` (2,3), swipe knobs |
| `bench-day-swipe` | day page turns 15→17→15 ×2 | swipe knobs |
| `bench-pinch-zoom` | continuous pinch year→day→year ×3 (`demoMagnify`) | |
| `bench-pinch-interrupt` | fractional pinch toward week, release and reverse after 55 ms, repeated three times | |

Fewer `*_STEPS` = a faster, more violent gesture (8–12 ≈ a hard flick).

## Payloads (`CC_BENCH_PAYLOAD=`)

| Value | Store |
|---|---|
| `display` (default) | Synthetic meetings, deadlines and trips throughout this year |
| `dense` | Synthetic stress load of over 3,000 events and about 500 bands |
| `todos` | Synthetic display load and 500 July tasks |
| `bands` | The bands from the synthetic display calendar |
| `empty` | No events |
| `documents:<name>` | `Files ▸ MagnifiCal ▸ bench-payloads/<name>.json` — drop your Mac's `CC_DUMP_DISPLAY` dump here for the true production load |

## A/B kill switches (same binary, scheme-toggled)

`CC_CANVAS_OFF` (sticker Canvas fast path) · `CC_ZOOMCANVAS_OFF` (canvas stickers during zoom)
· `CC_BANDGRAIN_OFF` (per-month band layers) · `CC_YEARCACHE_OFF` (rest-year layer cache —
moot until the cache is wired on the phone) · `CC_PROF` (per-layer ms → `layers_ms`; keys
match the Mac: `1_drawBelow`/`3_drawMid`/`5_drawAbove` + EventsOverlay's `2a_*`).

## Instruments

Product ▸ Profile (the Bench scheme's Profile action presets `CC_DEMO`/`CC_PROF`/payload —
adjust the scene there too):
- **Time Profiler + os_signpost**: add the signpost instrument; lanes appear under subsystem
  `com.calendarkit.render`. Window the flamegraph between the `benchBegin`/`benchEnd` point
  events so it covers exactly the scripted gesture.
- **Animation Hitches** template: commit/render-phase attribution for anything the CPU-side
  `layers_ms` calls cheap (glass/GPU costs are invisible to RenderProf by design).
- **SwiftUI** template: view-body counts — the tool that caught the Mac's 120 Hz panel
  re-creation.

## Baseline matrix (record before any feature/optimization work)

Into `bench/results-ios.log`, at least 3 runs per line, tag = branch:
1. All 8 scripted scenes × payloads {display, dense, empty}.
2. `todos` × {year-scroll, quarter-scroll, month-swipe, pinch-zoom}.
3. A/Bs on display payload: `CC_CANVAS_OFF` × {year-scroll, quarter-scroll, month-swipe};
   `CC_ZOOMCANVAS_OFF` × pinch-zoom; `CC_BANDGRAIN_OFF` × {year-scroll, quarter-scroll}.
4. One `CC_PROF=1` pass per scene on display payload (seeds `layers_ms` attribution).

Log line format (identical to `results.log`, plus the device tag):

    2026-08-03 12:00 [main|bench-month-swipe/release/display/390x844@60/device=iPhone14,7/os=26.0] avg 55.2 fps | ...

## Repeatable checks from a Mac

From the MagnifiCalKit package directory, run the following on each revision with
the same Swift toolchain and OS. Use a different empty output directory per run.

```sh
frames=$(mktemp -d /tmp/magnifical-frames.XXXXXX)
SWIFT_DETERMINISTIC_HASHING=1 swift run -c release calendar-bench overlay dense "$frames"
```

This offscreen runner uses 2026 synthetic events anchored in New York and displayed in
Los Angeles. It exercises the shared event overlay body through a 41-step month turn and
a 91-step pinch at 1440×840, 1032×1376 and 390×844 points. It prints milliseconds for
one initial pass and three repeats. Caches can stay warm across sizes. The timings exclude
SwiftUI layout, drawing and GPU work. They isolate CPU costs and cannot establish frame rate.

The optional final argument saves 36 PNGs. Compare the two directories with
`diff -qr "$before" "$after"`. The indices cover the month at rest, 45% of a month
turn, zoom 1.65, week at rest, zoom 2.55 and day at rest in both color schemes.
Review changes in the grid, bands, timed events and deadline lines. Check the full
composition including system glass on hardware separately.

For actual Mac windows, `./scripts/bench-suite.sh` repeats month swipes, year flings
and uninterrupted and interrupted pinches three times. The default dense workload is generated from the same
`BenchStaging` code as iOS. Use `PAYLOAD=display`, `empty`, `bands` or `todos` for
other workloads. The script prints its temporary report directory. A single scene can
retain JSON via `JSON_OUT=/tmp/month.json SCENE=bench-month-swipe ./scripts/bench-year.sh`.
Avoid comparing old dump-derived runs with the synthetic workloads.

## Automated simulator checks

Run from `MagnifiCalKit` with Xcode and an iOS 26 or later runtime installed.
The script uses one temporary simulator per invocation. It creates a new simulator,
installs the Release build, checks the gesture phases and removes the simulator.
Keep the checks sequential. Results stay in the printed temporary directory.

```sh
./scripts/bench-sim.sh
DEVICE_TYPE=iPad-Pro-13-inch-M5-12GB ./scripts/bench-sim.sh
SCENES="day-swipe pinch-interrupt" PAYLOADS="dense display" ./scripts/bench-sim.sh
```

Use `xcrun simctl list devicetypes` for other model identifiers and omit the
`com.apple.CoreSimulator.SimDeviceType.` prefix. `APP` accepts an existing
simulator build by absolute path. To check saved JSON without launching any
simulator, run `./scripts/bench-sim.sh --verify /path/to/reports/*.json`.
A wrong zoom range, missed interruption or absent callbacks fail the check.

## Reading a motion report

The original fields in `bench.json` use dates supplied by SwiftUI. The `motion`
object records actual callback arrivals on a monotonic clock for the Mac, iPhone and
iPad. Neither timing source reports presentation to the display. Confirm final
pacing with Instruments on a physical device. Simulator and `CC_BENCH_BACKGROUND=1`
Mac reports are marked in `environment` and are suitable for functional checks only.

- `phases` lists each gesture in order, including release when the engine runs a snap.
  `start_ms` is measured from the first gesture. `tick_offsets_ms` and `late_offsets_ms`
  are local to the phase with clock sleeps subtracted. Check the first leg separately.
  The recorded `zoom_range` should stay at [3, 3] during each day swipe. The runner
  waits for the engine to land on the day before recording.
- `p50_ms`, `p95_ms`, `p99_ms` and `max_ms` summarize callback intervals. Idle gaps
  between phases are excluded. The clipped wait before the first callback and the
  final wait only count if already late. A phase with zero callbacks can still stall.
- `over_budget` counts intervals exceeding the display budget by more than 0.5 ms.
  `delay_ms` sums their excess over budget. Consecutive late intervals form a burst.
  `estimated_missed_refreshes` rounds late intervals to nominal display periods and
  subtracts one. Adaptive refresh and power limits can change the actual cadence.
- `worst_500ms_fps` is the lowest callback rate in a complete half-second inside one
  gesture. It is omitted for shorter gestures. `interrupted_settles` should reach
  three for `bench-pinch-interrupt`. Check it before trusting an interruption run.
- With `CC_PROF=1`, `gestureBegin` and `gestureEnd` mark each phase. The
  `2a_timedLayers` layer measures event packing and placement including label lookup.
