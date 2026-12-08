# HexHound

<p align="center">
  <a href="https://buymeacoffee.com/bmks"><img src="https://img.shields.io/badge/Buy%20me%20a%20coffee-Support%20HexHound-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black" alt="Buy me a coffee"></a>
</p>

MeshCore radio coverage mapping for iPhone and iPad. HexHound connects over Bluetooth to a
MeshCore companion radio, records which nodes that radio hears **directly**, with SNR, RSSI and
the device's GPS position, and publishes the receptions over MQTT to a CoreScope ingestor, where
they become a hex coverage map.

- Native SwiftUI, iOS 16+, iPhone and iPad. No third-party dependencies.
- Needs only an **MQTT broker** (`mqtts://`, `mqtt://`, `wss://`, `ws://`; certificate checks can be
  switched off for self-signed brokers) and optionally a **CoreScope** instance, both entered in
  Settings.
- Capture continues with the screen off (Bluetooth + location background modes) while a companion
  is connected; when the companion disconnects the session ends at once (or after a chosen time),
  so the app never runs in the background without one. A Live Activity shows the session on the lock screen
  and in the Dynamic Island.
- Offline-first: receptions are buffered in SQLite and published when the broker is reachable
  (kept at most 12 hours).
- First-launch setup with a connection test for the broker and CoreScope.
- Map: this session's hexes and route over the coverage CoreScope already knows, and optionally
  CoreScope's nodes (dots in their role's colour, tap for details), its live packets moving
  between them (arcs above the terrain in 3D), a tapped node's direct neighbours and the
  network's most important links, ranked the way CoreScope ranks them. Tap a line to name its two
  nodes (in 3D with the line of sight over the terrain), tap it again to see both; find a node by
  name or hash, star favourites; a node in a coverage cell opens with a tap. Zoomed out, nodes
  are grouped into numbered circles (switchable). A node's card has CoreScope's node-page tabs:
  details with recent adverts and packets, analytics charts, and its reach drawn on the map.
- On a Mac with Apple silicon (the iPad app, "Designed for iPad"): a CoreScope map viewer with the
  whole Map tab, flat and 3D, set up with just the CoreScope address. Capture, GPS and MQTT are
  off there ([HexHound/Platform/Viewer.swift](HexHound/Platform/Viewer.swift)).
- On Apple TV (tvOS 17): a CoreScope map viewer for the big screen, on Apple's map: coverage
  cells, nodes, live packets, a node's neighbours and reach lines, search, favourites, and the
  node card with its details, analytics and reach tabs. No 3D (tvOS has no WebKit) and nothing
  captured ([HexHoundTV/](HexHoundTV/), same App Store record as the phone app).
- Drive history on the phone, each drive exportable as GPX or GeoJSON.
- Shortcuts actions *Start capture* / *Stop capture* (e.g. an automation on the car's Bluetooth),
  optional auto-connect at launch, a Home Screen widget, a Control Center control (iOS 18) and a
  CarPlay screen (needs Apple's CarPlay entitlement).
- English, German, Dutch, Slovak, Hungarian and Czech.
- A Nerd tab with link and radio statistics, charts, the packet mix and decoded raw packets.

## What is recorded

Only what the companion heard itself and directly: a 0-hop advert's full public key, or the last
forwarder of a FLOOD route (2-byte or longer path hash). Upstream hops are discarded. The MQTT
payloads (`meshcore/client/<companion key>/packets|rf|regions|names|uplink`) follow the format
CoreScope's ingestor reads; changing them is a breaking change.

## Layout

| Path | What |
|---|---|
| `HexHound/` | the app: SwiftUI views, the app model (wiring, timers), CoreBluetooth, CoreLocation, MapLibre Native (flat map: OpenFreeMap, dark or light), MapLibre GL JS in a web view (3D view: terrain, buildings, hex columns), MapKit (drive history) |
| `HexHoundWidgets/` | the Live Activity (lock screen + Dynamic Island), the Home Screen widget, the Control Center control |
| `HexHoundTests/` | app-layer tests (map layers, URLs, widget state), run on a simulator |
| `Shared/` | types compiled into both targets |
| `HexHoundKit/` | Swift package with everything that needs no device: packet parsing, capture rules, scheduling, crypto, MQTT client, queue, CoreScope account; tested with `swift test` |
| `l10n/` | translations: `strings.py` is the source, `build.py` writes the String Catalogs |
| `icon/` | `make-icon.swift` renders the app icon |
| `scripts/testflight-upload.mjs` | archive, sign and upload to App Store Connect |

## Build

Requirements: Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), Python 3, Node 20+.

```
xcodegen generate          # writes HexHound.xcodeproj from project.yml
open HexHound.xcodeproj    # run on a device: Bluetooth does not work in the simulator
npm test                   # node tests + swift test (HexHoundKit)
npm run test:app           # app-layer tests on an iPhone simulator
```

Signing uses the team in `project.yml` (`DEVELOPMENT_TEAM`); change it to your own to build.

After editing a translation in `l10n/strings.py`, run `npm run l10n`. The script fails when a key
used in Swift is missing or a translation drops a format specifier.

## Release (TestFlight)

```
npm run testflight
```

Archives Release, signs for App Store Connect and uploads; the build number is the UTC time
(`YYMMDDHHmm`). Uses the Apple account signed in to Xcode, or an App Store Connect API key
(`ASC_KEY_PATH`, `ASC_KEY_ID`, `ASC_ISSUER_ID`).

## License

GPL-3.0-or-later, see [LICENSE](LICENSE) and [NOTICE](NOTICE).
