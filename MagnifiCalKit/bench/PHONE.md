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
| `bench-week-swipe` | 3-, 5- or 7-day week-window turns + timeline scrolling when available | `CC_BENCH_WEEK_MONTH` (0), `CC_BENCH_WEEKS` (2,3), swipe knobs |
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
  three for `bench-pinch-interrupt`. The release must actually advance between its
  two `release_zoom` readings. At reversal `reversal_shift_points` records the
  horizontal and vertical displacement at identical zoom before any new input.
  The checker flags a jump over half a point on either axis.
- With `CC_PROF=1`, `gestureBegin` and `gestureEnd` mark each phase. The
  `2a_timedLayers` layer measures event packing and placement including label lookup.


## Check progress and compare runs

Use the saved JSON files directly. These commands run offline from `native/MagnifiCalKit`.

```sh
./scripts/bench_report.py --details /tmp/reports/*.json
./scripts/bench_report.py --baseline /tmp/before/day-1.json --baseline /tmp/before/day-2.json \
  --baseline /tmp/before/day-3.json /tmp/after/day-*.json
python3 -B -m unittest discover -s scripts/tests
```

The checker verifies phase order, callbacks, zoom and interruptions. On layouts where all 31 days fit,
the horizontal gestures report `SKIP` and cannot serve as timing baselines. Capture the same iPad with
the dashboard docked or a narrower window to exercise the overflow path. A week that fits all 24 hours
omits its two vertical legs. The horizontal week gestures still run.

Version 2 measures actual engine progress on each callback. A value of 0 represents the starting
position and 1 the requested destination in either direction. `stop_progress` samples the end of input
and `settled_progress` checks again after the dwell. A skipped middle, reversal or missed landing fails.
The pinches stop when they reach the target, including on the shorter return from an interrupted snap.
On Mac, the six settled dashboard toggles also track actual panel progress.
The motion trace counts at most one evaluation per engine animation clock cycle. Legacy
`BenchStats` fields still use SwiftUI dates.

For comparison use at least three runs of the **same scene** per revision, with the same machine,
OS, refresh budget, fixture, build configuration, window, safe areas and benchmark options. The command
checks these settings and rejects legacy captures for comparisons. `LEGACY` summaries still show the
available metrics. Historical reports can lack travel data or zoom ranges.

For each direction, compare the median across runs of the worst leg. A regression exits nonzero if
an increase exceeds both `--tolerance` (20 percent by default) and a noise allowance. That allowance
is one refresh period for first wait, longest gap or time frozen mid-gesture, a quarter period for
p95, three estimated misses per second, two successive late intervals, or five percentage points
of travel in one step. These are screening thresholds. Inspect the corresponding trace and verify
physical presentation before making a performance claim.

## Review adaptive frames offscreen on a Mac

```sh
frames=$(mktemp -d /tmp/magnifical-adaptive.XXXXXX)
SWIFT_DETERMINISTIC_HASHING=1 swift run -j 2 -c release calendar-bench adaptive display "$frames"
# Repeat on the other revision using another empty directory, then compare both directories.
swift run -j 2 -c release calendar-bench compare "$before" "$after"
```

The adaptive sweep uses the real touch viewport and safe-area calculations. It centres July 15
for a 402 × 874 phone and both iPad Pro portrait sizes, with the calendar at full width and
beside a docked dashboard, plus the 1376 × 1032 landscape calendar. The 3-, 5- and 7-day week
windows use the same date. This command also times week and day swipes. Timings cover only the
event overlay body. The original `overlay` command retains its fixed geometry for historical runs.

The 144 snapshots use the shared grid, events, deadline dots and labels, gutter and current-time
layers. They exclude native navigation, the actual dashboard, system effects and the compositor.
Use the same OS, time zone, locale, scale, toolchain, fixture and build mode for both captures.

| PNG index | State |
|---|---|
| 0–5 | Month, 45% month turn, zoom 1.65, week, zoom 2.55, day |
| 6–8 | Year, zoom 0.55, 85% month turn |
| 9–11 | Half-week slide, half-day slide, following day at rest |

Comparison requires matching nonempty capture sets, image geometry and pixels. Some runs
vary by a single 8-bit channel unit along antialiased edges. Inspect the output, then use
`--allow-rounding` only for those runs. It still rejects a change greater than one unit or
a changed area greater than 0.01 percent of any image.
