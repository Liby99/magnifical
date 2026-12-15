#!/bin/bash
# Exercise the app with display copies encoded by the Mac engine. No iCloud or provider account.
# Usage: scripts/check-display-transfer.sh [iPhone-17-Pro | iPad-Pro-11-inch-M5-12GB] [iOS-26-5]
set -euo pipefail
cd "$(dirname "$0")/.."
device_type="${1:-iPhone-17-Pro}"
scratch=$(mktemp -d "/tmp/magnifical-transfer.XXXXXXXX")
device=''
finish_transfer_check() {
    local result=$?
    if [[ -n "$device" ]]; then
        xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
        xcrun simctl delete "$device" || echo "Remove simulator $device manually" >&2
    fi
    if [[ $result -eq 0 ]]; then
        rm -rf -- "$scratch"
    else
        echo "Check failed. Test data and build output are in $scratch" >&2
    fi
}
trap finish_transfer_check EXIT
trap 'exit 130' INT TERM
MGC_TRANSFER_FIXTURE_DIR="$scratch" swift test -j 2 --package-path MagnifiCalKit \
    --filter BenchTransferTests/testMacDisplayTransfer
packet="$scratch/provider-transfer.json"
test -s "$packet"
create=("MagnifiCal transfer $$" "com.apple.CoreSimulator.SimDeviceType.$device_type")
if [[ -n "${2:-}" ]]; then
    create+=("com.apple.CoreSimulator.SimRuntime.$2")
fi
device=$(xcrun simctl create "${create[@]}")
xcrun simctl boot "$device"
options=(-quiet -jobs 2 -project MagnifiCalApp/MagnifiCalApp.xcodeproj -scheme MagnifiCalPhoneDebug
         -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$scratch/dd"
         -parallel-testing-enabled NO)
xcodebuild "${options[@]}" build-for-testing
xcrun simctl bootstatus "$device"
xcrun simctl install "$device" "$scratch/dd/Build/Products/Debug-iphonesimulator/MagnifiCal.app"
app_data_path() {
    xcrun simctl get_app_container "$device" dev.magnifical.calendar data
}
folder="$(app_data_path)/Documents/bench-payloads"
mkdir -p "$folder"
cp "$packet" "$folder/"
xcodebuild "${options[@]}" test-without-building -resultBundlePath "$scratch/UI.xcresult" \
    -only-testing:MobileUITests/CalendarFlowTests/testDisplayCopiesWithoutSigningInAfterRelaunch
# Compare the randomized revision as well as the decoded data. A fresh local
# sample has the same comparison code but cannot pass this check.
python3 - "$packet" "$(app_data_path)/Documents/bench-store/calendars/main/display-copies" <<'PY'
import base64
import json
import sys
from pathlib import Path

packets = json.loads(Path(sys.argv[1]).read_bytes())
if len(packets) != 2 or len({p['name'] for p in packets}) != 2:
    raise SystemExit('Expected two distinct calendar records')
for packet in packets:
    received = json.loads((Path(sys.argv[2]) / (packet['name'] + '.json')).read_bytes())
    expected = json.loads(base64.b64decode(packet['payload'], validate=True))
    if (received['pending'] or received['record'] != expected
            or received['record']['revision'] != packet['revision']):
        raise SystemExit('The receiver does not match the original Mac packet')
print('Both Mac records survived relaunch. All revisions match, with no uploads pending.')
PY
