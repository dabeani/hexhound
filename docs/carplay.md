# CarPlay

HexHound has a CarPlay screen (driving-task category): capture running or not, this
session's receptions, hex cells, nodes, waiting uploads, Bluetooth and upload state, and a
Start / Stop button. Code: `HexHound/App/CarPlaySceneDelegate.swift`.

CarPlay apps need an entitlement Apple grants per app. Until it is granted:

- **Simulator builds** carry it (`HexHound/HexHound-Simulator.entitlements`), so the screen
  can be tried in the iOS Simulator: *I/O › External Displays › CarPlay*.
- **Device / TestFlight builds** don't. On a phone the CarPlay scene is simply never created;
  nothing else changes.

## Getting the entitlement

1. Request it at <https://developer.apple.com/contact/carplay/> — category **Driving Task**,
   app ID `eu.on8ar.hexhound`. Describe it as: a coverage-mapping companion for drivers; on
   the car screen it only shows a few status numbers and Start/Stop.
2. When Apple confirms, the entitlement appears for the App ID in Certificates, Identifiers &
   Profiles (add it there under *Capabilities* if it is not enabled automatically).
3. Move the key into the device entitlements:

   ```xml
   <key>com.apple.developer.carplay-driving-task</key>
   <true/>
   ```

   from `HexHound/HexHound-Simulator.entitlements` into `HexHound/HexHound.entitlements`.
4. `npm run testflight` — automatic signing picks up the new capability.
