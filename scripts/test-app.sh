#!/bin/sh
# App-layer tests (HexHoundTests) on an iPhone simulator: the booted one if any, else the
# newest available iPhone. Usage: npm run test:app
set -e
cd "$(dirname "$0")/.."
xcodegen generate --quiet
ID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
phones = [(rt, x) for rt, xs in d.items() if "iOS" in rt for x in xs if x["name"].startswith("iPhone")]
booted = [x for rt, x in phones if x["state"] == "Booted"]
pick = booted[0] if booted else sorted(phones, key=lambda p: p[0])[-1][1]
print(pick["udid"])')
xcodebuild test -project HexHound.xcodeproj -scheme HexHound -destination "id=$ID" -quiet "$@"
