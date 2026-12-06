#!/bin/bash
# App Store screenshots from the demo drive, on the two sizes App Store Connect asks for:
# iPhone 6.9" (1320×2868, iPhone 17 Pro Max) and iPad 13" (2064×2752, iPad Pro 13-inch).
#
#   scripts/appstore-screenshots.sh [outdir]      default: ~/Desktop/HexHound-Screenshots
#
# Debug build, simulator only: uses the -demoDrive/-demoDevice launch switches, made-up nodes,
# the status bar at 9:41 and a public landmark (Vienna, Stephansplatz) as the GPS position.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-$HOME/Desktop/HexHound-Screenshots}
DD=build/screenshots-dd
BID=at.1tld.hexhound
sim() { xcrun simctl list devices available | grep -m1 "$1 (" | grep -oE '[0-9A-F-]{36}'; }
PHONE=$(sim "iPhone 17 Pro Max"); PAD=$(sim "iPad Pro 13-inch (M5)")
xcodegen generate --quiet
xcodebuild build -project HexHound.xcodeproj -scheme HexHound -destination "id=$PHONE" -derivedDataPath "$DD" -quiet
APP=$DD/Build/Products/Debug-iphonesimulator/HexHound.app

capture() { # sim outdir
  local SIM=$1 DIR=$2
  mkdir -p "$DIR"
  xcrun simctl boot "$SIM" 2>/dev/null || true
  xcrun simctl bootstatus "$SIM" -b >/dev/null
  xcrun simctl install "$SIM" "$APP"
  xcrun simctl location "$SIM" set 48.2082,16.3738
  xcrun simctl status_bar "$SIM" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
  xcrun simctl privacy "$SIM" grant location $BID 2>/dev/null || true
  xcrun simctl spawn "$SIM" defaults write $BID hexhound.setupDone -bool YES
  shot() { # name seconds args...
    local n=$1 w=$2; shift 2
    xcrun simctl terminate "$SIM" $BID 2>/dev/null || true; sleep 1
    xcrun simctl launch "$SIM" $BID "$@" >/dev/null
    sleep "$w"
    xcrun simctl io "$SIM" screenshot "$DIR/$n.png" >/dev/null 2>&1 && echo "  $DIR/$n.png"
  }
  shot 1-radar   45 -demoDrive YES -startTab home -radarSelect YES
  shot 2-map     60 -demoDrive YES -startTab map
  shot 3-drive   40 -demoDrive YES -driveMode YES
  shot 4-summary 6  -demoDevice YES -demoSummary YES
  shot 5-setup   5  -showSetup YES -setupPage 0
  shot 6-server  6  -showSetup YES -setupPage 2
  xcrun simctl terminate "$SIM" $BID 2>/dev/null || true
  xcrun simctl status_bar "$SIM" clear
}
capture "$PHONE" "$OUT/iPhone-6.9"
capture "$PAD" "$OUT/iPad-13"
echo "done: $OUT"
