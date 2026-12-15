#!/bin/bash
# Build the current checkout and try it with fictional events. No Apple account required.
set -euo pipefail
native=$(cd "$(dirname "$0")/.." && pwd -P)
case "$#" in
    0) ;;
    1) [[ $1 == --build-only ]] || { echo "Usage: $0 [--build-only]" >&2; exit 2; } ;;
    *) echo "Usage: $0 [--build-only]" >&2; exit 2 ;;
esac
build="$HOME/Library/Caches/MagnifiCal-Preview/$(printf %s "$native" | shasum | cut -c1-12)"
app="$build/Build/Products/Debug/MagnifiCal.app"
echo "Building $native/MagnifiCalApp with sample events…"
xcodebuild -quiet -jobs 2 -project "$native/MagnifiCalApp/MagnifiCalApp.xcodeproj" \
    -scheme MagnifiCalDebug -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" \
    CODE_SIGNING_ALLOWED=NO build
test -x "$app/Contents/MacOS/MagnifiCal"
echo "Offline preview · $(cat "$app/Contents/Resources/MagnifiCalBuild.txt")"
if [[ $# == 1 ]]; then
    printf 'Built %s\n' "$app"
    exit 0
fi
if pgrep -x MagnifiCal >/dev/null; then
    echo "Quit the other copy of MagnifiCal first (⌘Q), then run this command again." >&2
    exit 1
fi
store=$(mktemp -d -t MagnifiCalPreview)
echo "Temporary calendar folder: $store"
CC_DEMO=idle CC_DEMO_DATADIR="$store" CC_BENCH_PAYLOAD=display \
    "$app/Contents/MacOS/MagnifiCal"
