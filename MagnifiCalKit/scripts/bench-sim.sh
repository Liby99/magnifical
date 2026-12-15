#!/bin/bash
# Validate the Release bench runner on a fresh, disposable simulator. No hardware timing claims.
#   ./scripts/bench-sim.sh
#   DEVICE_TYPE=iPad-Pro-13-inch-M5-12GB PAYLOADS="display dense" ./scripts/bench-sim.sh
#   ./scripts/bench-sim.sh --verify /tmp/magnifical-motion.XXXXXX/*.json
#   SCENES="day-swipe pinch-interrupt" APP=/path/to/Release-iphonesimulator/MagnifiCal.app ./scripts/bench-sim.sh
set -euo pipefail
verify_motion_report() {
  python3 - "$1" "${2:-}" <<'PY'
import json, sys
path, scene = sys.argv[1:]
with open(path) as file:
    report = json.load(file)
scene = scene or report.get("scene", "").removeprefix("bench-")
motion = report["motion"]
phases = motion["phases"]
def require(ok, reason):
    if not ok:
        sys.exit(f"{path} failed. {reason}")
require(report.get("environment") == "simulator" and report["scene"] == "bench-" + scene, "Unexpected launch")
require(phases and motion["intervals"] > 0, "No active callbacks")
require(all(p["tick_offsets_ms"] for p in phases), "A gesture phase received no callbacks")
levels = {"year-scroll": 0, "quarter-scroll": 0, "month-swipe": 1, "month-hscroll": 1, "week-swipe": 2, "day-swipe": 3}
if scene in levels:
    counts = {"year-scroll": 2, "quarter-scroll": 4, "month-hscroll": 2, "day-swipe": 8}
    if scene in counts:
        require(len(phases) == counts[scene], "Incomplete scene")
    z = levels[scene]
    require(all(p.get("zoom_range") == [z, z] for p in phases), "Wrong zoom or missing callbacks")
else:
    require(scene in ["pinch-zoom", "pinch-interrupt"], "Unexpected scene")
    legs = [p for p in phases if p["phase"] in ("pinch-in", "pinch-out")]
    require(len(legs) == 6, "Incomplete pinch cycles")
    for index, phase in enumerate(legs):
        inward = index % 2 == 0
        expected = "pinch-in" if inward else "pinch-out"
        require(phase["phase"] == expected and "zoom_range" in phase, "Missing pinch callbacks")
        lo, hi = phase["zoom_range"]
        # An interrupted reversal can cross the week threshold before the first
        # sampled outward tick. Require the inbound leg to reach that threshold.
        threshold = 2.5 if scene == "pinch-zoom" else 1.5 if inward else 1
        require(lo < 0.5 and hi >= threshold, "Incomplete zoom")
    if scene == "pinch-interrupt":
        require(motion["interrupted_settles"] == 3, "Reversal missed a settle")
print(f"{path} passed at {report['size_points']} points, {len(phases)} phases")
PY
}

# Existing reports can be checked again without booting a device.
if [ "$#" -gt 0 ]; then
  if [ "$1" != "--verify" ] || [ "$#" -lt 2 ]; then
    echo "Usage: $0 [--verify report.json ...]" >&2
    exit 2
  fi
  shift
  for report in "$@"; do verify_motion_report "$report"; done
  exit 0
fi

cd "$(dirname "$0")/.."
DEVICE_TYPE="${DEVICE_TYPE:-iPhone-17-Pro}"
SCENES="${SCENES:-year-scroll quarter-scroll month-swipe month-hscroll week-swipe day-swipe pinch-zoom pinch-interrupt}"
PAYLOADS="${PAYLOADS:-dense}"
for payload in $PAYLOADS; do
  case "$payload" in
    display|dense|empty|bands|todos) ;;
    *) echo "Use a synthetic payload. Unsupported value: $payload" >&2; exit 2 ;;
  esac
done
for scene in $SCENES; do
  case "$scene" in
    year-scroll|quarter-scroll|month-swipe|month-hscroll|week-swipe|day-swipe|pinch-zoom|pinch-interrupt) ;;
    *) echo "Unsupported scene: $scene" >&2; exit 2 ;;
  esac
done

if [ -z "${RUNTIME:-}" ]; then
  RUNTIME=$(xcrun simctl list runtimes -j | python3 -c '
import sys,json
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if ".iOS-" in r["identifier"] and r["isAvailable"] and int(r["version"].split(".")[0]) >= 26]
if not runtimes: sys.exit("Install an iOS 26 or later simulator runtime in Xcode.")
print(max(runtimes, key=lambda r: tuple(map(int,r["version"].split("."))))["identifier"])')
fi
work=$(mktemp -d /tmp/magnifical-simulator.XXXXXX)
reports=$(mktemp -d /tmp/magnifical-motion.XXXXXX)
id=""
cleanup() {
  if [ -n "$id" ]; then
    xcrun simctl shutdown "$id" >/dev/null 2>&1 || true
    xcrun simctl delete "$id" || echo "Could not remove temporary simulator $id" >&2
  fi
  rm -rf "$work"
}
trap cleanup EXIT
id=$(xcrun simctl create "MagnifiCal Motion QA" "com.apple.CoreSimulator.SimDeviceType.$DEVICE_TYPE" "$RUNTIME")
echo "Running $DEVICE_TYPE on $RUNTIME. Reports in $reports"
if [ -z "${APP:-}" ]; then
  xcodebuild -project ../MagnifiCalApp/MagnifiCalApp.xcodeproj -scheme MagnifiCalPhoneRelease \
    -destination "platform=iOS Simulator,id=$id" -derivedDataPath "$work/build" \
    -jobs 4 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build > "$reports/build.log" 2>&1 || {
    tail -30 "$reports/build.log"; exit 1;
  }
  APP="$work/build/Build/Products/Release-iphonesimulator/MagnifiCal.app"
fi
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")
xcrun simctl bootstatus "$id" -b > "$reports/boot.log"
xcrun simctl install "$id" "$APP"
container=$(xcrun simctl get_app_container "$id" "$bundle" data)
file="$container/Documents/bench/bench.json"
for payload in $PAYLOADS; do
  for scene in $SCENES; do
    rm -f "$file"
    SIMCTL_CHILD_CC_DEMO="bench-$scene" SIMCTL_CHILD_CC_BENCH_PAYLOAD="$payload" SIMCTL_CHILD_CC_PROF=1 \
      xcrun simctl launch --terminate-running-process "$id" "$bundle" >/dev/null
    for _ in $(seq 1 360); do [ -s "$file" ] && break; sleep 0.25; done
    [ -s "$file" ] || { echo "No report for $payload $scene" >&2; exit 1; }
    report="$reports/$payload-$scene.json"
    cp "$file" "$report"
    xcrun simctl terminate "$id" "$bundle" >/dev/null
    verify_motion_report "$report" "$scene"
  done
done
