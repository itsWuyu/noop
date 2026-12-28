#!/bin/bash
# Build NOOPiOS for the simulator and capture its demo screens (synthetic data) into build/screenshots.
# Usage: Tools/ios-screenshots.sh [language]      e.g. Tools/ios-screenshots.sh de
set -euo pipefail
cd "$(dirname "$0")/.."
LANGUAGE="${1:-en}"
OUT=build/screenshots
mkdir -p "$OUT"

xcodegen generate
xcodebuild -scheme NOOPiOS -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/sim ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO -quiet build

APP=$(find build/sim/Build/Products/Debug-iphonesimulator -maxdepth 1 -name '*.app' -type d | head -1)
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")
PHONES=$(xcrun simctl list devices available | grep -E 'iPhone 1[5-9]')
SIM=$(echo "$PHONES" | grep -oE '[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}' | sed -n 1p)
xcrun simctl boot "$SIM" 2>/dev/null || true    # already booted is fine
xcrun simctl bootstatus "$SIM" -b
xcrun simctl ui "$SIM" appearance dark
xcrun simctl install "$SIM" "$APP"

show() {    # <file name> <launch arguments...>
  local name="$1"; shift
  xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE" --demo-seed "$@" \
    -AppleLanguages "($LANGUAGE)" >/dev/null
  sleep 15
  xcrun simctl io "$SIM" screenshot "$OUT/$name.png"
}

show warmup    # the first launch writes the demo data; its picture is thrown away
rm "$OUT/warmup.png"
show 1-today
show 2-sleep --demo-screen sleep
show 3-trends --demo-screen trends
show 4-add-device --demo-screen addwizard
show 5-strap-key --demo-screen heliokey
