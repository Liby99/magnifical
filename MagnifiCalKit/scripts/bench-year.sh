#!/bin/bash
# Measure the actual Mac window with the same generated calendars as mobile.
#   ./scripts/bench-year.sh
#   PAYLOAD=dense SCENE=bench-month-swipe JSON_OUT=/tmp/month.json ./scripts/bench-year.sh
#   PAYLOAD=display|dense|bands|empty|todos are synthetic. Legacy dump/full/store are opt-in only.
#   CC_BENCH_BACKGROUND=1 — functional smoke only. The window stays behind other apps.
#   WINDOW=2560x1400 — bench at a bigger window (raster cost scales with pixels)
#   HOVER=1        — wiggle the pointer during the scroll (real trackpad scrolls pay per-move hit-tests)
#
# Results are also appended to bench/results.log so runs before/after an optimization can be compared.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${CONFIG:-release}"
SCENE="${SCENE:-bench-year-scroll}"   # bench-year-scroll | bench-year-fling | bench-month-swipe | bench-week-swipe
TMP="$(mktemp -d /tmp/cc-bench.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
# BIN override: point the same scripted scene at ANY binary built from this code — e.g. the
# Xcode-built MagnifiCal.app executable — to split app-shell effects from UI-code effects.
if [ -n "${BIN:-}" ]; then
  echo "Using external binary: $BIN (no swift build)"
else
  BIN=".build/$CONFIG/CalendarMac"
  echo "Building CalendarMac ($CONFIG)…"
  swift build -c "$CONFIG" --product CalendarMac >/dev/null
fi

case "${PAYLOAD:-display}" in
  display|dense|bands|empty|todos)
    if [ -z "${FIXTURE_BIN:-}" ]; then
      swift build -c "$CONFIG" --product calendar-bench >/dev/null
      FIXTURE_BIN=".build/$CONFIG/calendar-bench"
    fi
    "$FIXTURE_BIN" fixture "${PAYLOAD:-display}" > "$TMP/data.json"
    ;;
  dump)    cp "$HOME/.magical-bench/data.json" "$TMP/data.json" ;;  # CC_DUMP_DISPLAY of the REAL app (heavy: 1007 ev)
  full)    cp "$HOME/Library/Application Support/CalendarKit/data.json" "$TMP/data.json" ;;  # raw live store (LEGACY single-file — misses calendars/!)
  store)   cp -R "$HOME/Library/Application Support/CalendarKit/." "$TMP/" ;;  # the WHOLE real base dir: registry + every calendar (incl. imports) + all notes — the true payload
  *) echo "unknown PAYLOAD=${PAYLOAD}"; exit 1 ;;
esac
echo "Launching bench scene (throwaway store at $TMP; payload=${PAYLOAD:-display} window=${WINDOW:-default} hover=${HOVER:-0})…"
# `env` so the optional ${…:+VAR=val} expansions are still parsed as environment assignments.
env CC_BENCH_PAYLOAD="${PAYLOAD:-display}" CC_DEMO="$SCENE" CC_DEMO_DATADIR="$TMP" \
  ${WINDOW:+CC_WINDOW="$WINDOW"} ${HOVER:+CC_BENCH_HOVER=1} ${DWELL:+CC_BENCH_DWELL=1} ${MONTHS:+CC_BENCH_MONTHS="$MONTHS"} ${MOUNTALL:+CC_BENCH_MOUNT_ALL=1} \
  ${WEEKS:+CC_BENCH_WEEKS="$WEEKS"} ${WEEK_MONTH:+CC_BENCH_WEEK_MONTH="$WEEK_MONTH"} \
  ${DASH:+CC_BENCH_DASH=1} ${DASH_LEVEL:+CC_BENCH_DASH_LEVEL="$DASH_LEVEL"} ${DASH_TAB:+CC_BENCH_DASH_TAB="$DASH_TAB"} ${HOTKEY:+CC_BENCH_HOTKEY="$HOTKEY"} ${TRACE:+CC_TRACE=1} ${TOOLBAR:+CC_TOOLBAR=1} \
  ${DASH_PERIOD:+CC_BENCH_DASH_PERIOD="$DASH_PERIOD"} ${DASH_TOGGLES:+CC_BENCH_DASH_TOGGLES="$DASH_TOGGLES"} \
  ${PROF:+CC_PROF=1} ${PERF_OFF:+CC_PERF_OFF=1} ${FLING_STEPS:+CC_BENCH_FLING_STEPS="$FLING_STEPS"} \
  ${SWIPE_STEPS:+CC_BENCH_SWIPE_STEPS="$SWIPE_STEPS"} ${SWIPE_GAP:+CC_BENCH_SWIPE_GAP="$SWIPE_GAP"} "$BIN" &
APP_PID=$!
trap 'kill "$APP_PID" 2>/dev/null || true; wait "$APP_PID" 2>/dev/null || true; rm -rf "$TMP"' EXIT
# SAMPLE=1 → capture a call-stack profile (sample(1)) over the scene's moving phase; knobs
# SAMPLE_DELAY (secs after launch, default 3.5) and SAMPLE_SECS (default 4). The raw call tree
# lands in bench/last-sample.txt for flamegraph collapsing.
if [ -n "${SAMPLE:-}" ]; then
  ( sleep "${SAMPLE_DELAY:-3.5}"; sample "$APP_PID" "${SAMPLE_SECS:-4}" -f "$TMP/sample.txt" >/dev/null 2>&1
    cp "$TMP/sample.txt" bench/last-sample.txt 2>/dev/null ) &
fi

# The scene takes ~10s (settle + two pace-locked glides); wait for its results file.
for _ in $(seq 1 300); do
  [ -f "$TMP/bench.json" ] && break
  kill -0 "$APP_PID" 2>/dev/null || { echo "bench process exited without producing a report"; exit 1; }
  sleep 0.2
done
[ -f "$TMP/todofeed-ms.txt" ] && echo "cold todoFeed rebuild: $(cat "$TMP/todofeed-ms.txt") ms"
[ -f "$TMP/bench.json" ] || { echo "bench never produced results"; exit 1; }
sleep 0.2
if [ -n "${JSON_OUT:-}" ]; then cp "$TMP/bench.json" "$JSON_OUT"; fi

# Tag results with the git branch (worktree-aware) so per-optimization branches compare cleanly.
BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
python3 - "$TMP/bench.json" "$BRANCH|$SCENE/$CONFIG/${PAYLOAD:-display}/${WINDOW:-1440x840}/hover=${HOVER:-0}/dwell=${DWELL:-0}${MONTHS:+/m=$MONTHS}${WEEKS:+/w=$WEEKS}${WEEK_MONTH:+/wm=$WEEK_MONTH}${SWIPE_STEPS:+/ss=$SWIPE_STEPS}${DASH:+/dash=1}${DASH_LEVEL:+/dl=$DASH_LEVEL}${DASH_PERIOD:+/dp=$DASH_PERIOD}" <<'PY'
import json, sys, datetime, os
r = json.load(open(sys.argv[1]))
if r.get("environment") == "mac-background" or r.get("visible_at_end") is False:
    print("Functional smoke only. Background or occluded windows can be throttled.")
    sys.argv[2] += "/smoke"
line = (f"{datetime.datetime.now():%Y-%m-%d %H:%M} [{sys.argv[2]}] "
        f"avg {r['avg_fps']:.1f} fps | HUD-min {r.get('hud_min_fps', float('nan')):.1f} fps | "
        f"p50 {r['frame_ms_p50']:.2f} ms | p95 {r['frame_ms_p95']:.2f} ms | "
        f"max {r['frame_ms_max']:.1f} ms | hitches(>33ms) {r['hitches_over_33ms']} | "
        + (f"MOVING: {r['moving_avg_fps']:.1f} fps p95 {r['moving_p95_ms']:.1f} ms hitches {r['moving_hitches']} | " if 'moving_avg_fps' in r else '')
        + f"{r['frames']} frames / {r['seconds']:.2f} s")
print("\n== bench ==\n" + line)
if 'hitch_offsets_s' in r: print('hitch offsets within turn (s):', r['hitch_offsets_s'])
if 'motion' in r:
    m = r['motion']
    print(f"Timeline callbacks in {len(m['phases'])} gesture phases at a {m['budget_ms']} ms budget")
    print("  p50/p95/p99/max (ms)", *(m.get(k, "—") for k in ["p50_ms","p95_ms","p99_ms","max_ms"]))
    print(f"  estimated misses {m['estimated_missed_refreshes']} | late bursts {m['late_bursts']} | "
          f"longest burst {m['longest_late_burst']} | delay {m['delay_ms']} ms | "
          f"worst 500 ms {m.get('worst_500ms_fps', '—')} callbacks/s")
    if m.get('interrupted_settles'): print(f"  interrupted settles {m['interrupted_settles']}")
if 'layers_ms' in r:
    print("\n-- per-layer CPU (main thread) --")
    print(f"  {'layer':<16}{'samples':>9}{'avg ms':>9}{'total ms':>10}{'peak ms':>9}")
    for k in sorted(r['layers_ms']):
        n, avg, tot, peak = r['layers_ms'][k]
        print(f"  {k:<16}{int(n):>9}{avg:>9.3f}{tot:>10.1f}{peak:>9.3f}")
open(os.getenv("RESULTS_LOG", "bench/results.log"), "a").write(line + "\n")
PY
