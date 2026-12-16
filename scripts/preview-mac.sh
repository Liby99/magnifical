#!/bin/bash
# Build the current checkout and try it with fictional events. No Apple account required.
set -euo pipefail
native=$(cd "$(dirname "$0")/.." && pwd -P)
mode=${1:-}
if [[ $# -gt 1 || ( -n "$mode" && "$mode" != --build-only && "$mode" != --open ) ]]; then
    echo "Usage: $0 [--build-only | --open]" >&2
    exit 2
fi
build="$HOME/Library/Caches/MagnifiCal-Preview/$(printf %s "$native" | shasum | cut -c1-12)"
app="$build/Build/Products/Debug/MagnifiCal Preview.app"
identifier=dev.magnifical.calendar.preview
if [[ "$mode" != --open || ! -d "$app" ]]; then
    if pgrep -f "^$app/Contents/MacOS/MagnifiCal Preview( |$)" >/dev/null; then
        echo "Quit MagnifiCal Preview (⌘Q) before rebuilding it." >&2
        exit 1
    fi
    echo "Building $native/MagnifiCalApp with sample events…"
    xcodebuild -quiet -jobs 2 -project "$native/MagnifiCalApp/MagnifiCalApp.xcodeproj" \
        -scheme MagnifiCalDebug -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" \
        'MAGNIFICAL_MAC_NAME=MagnifiCal Preview' \
        PRODUCT_BUNDLE_IDENTIFIER="$identifier" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- \
        DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS="$native/MagnifiCalApp/CalendarApp-Preview.entitlements" \
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build
fi
test -x "$app/Contents/MacOS/MagnifiCal Preview"
test "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" = "$identifier"
codesign --verify --deep --strict "$app"
echo "Offline preview · $(cat "$app/Contents/Resources/MagnifiCalBuild.txt")"
if [[ "$mode" == --build-only ]]; then
    printf 'Built %s\n' "$app"
    exit 0
fi
open "$app"
