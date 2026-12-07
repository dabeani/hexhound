#!/bin/sh
# Apple TV app tests (HexHoundTVTests) on a tvOS simulator: the booted Apple TV if any, else the
# newest available one. Usage: npm run test:tv
set -e
cd "$(dirname "$0")/.."
xcodegen generate --quiet
ID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
d = json.load(sys.stdin)["devices"]
tvs = [(rt, x) for rt, xs in d.items() if "tvOS" in rt for x in xs]
booted = [x for rt, x in tvs if x["state"] == "Booted"]
pick = booted[0] if booted else sorted(tvs, key=lambda p: p[0])[-1][1]
print(pick["udid"])')
xcodebuild test -project HexHound.xcodeproj -scheme HexHoundTV -destination "id=$ID" -quiet "$@"
