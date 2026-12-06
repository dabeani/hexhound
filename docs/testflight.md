# HexHound on TestFlight

## Once: App Store Connect

1. **Apps › + › New App**: platform iOS, name **HexHound**, primary language English (U.S.),
   bundle ID **at.1tld.hexhound**, SKU `hexhound`, user access Full.
2. **App Privacy**: privacy policy URL
   `https://github.com/dabeani/hexhound/blob/main/privacy-policy.md`
   (fill in the contact address in that file first). Data types, all *not* used for tracking:
   Precise Location (app functionality, not linked to identity), Email Address (app functionality,
   linked — only with the optional CoreScope login), Device ID (the companion radio's key), Other
   User Content (raw mesh packets).
3. **TestFlight › Test Information**: paste the texts below. Feedback email: yours.
4. **TestFlight › External Testing › +**: group "Friends". After the first build has passed Beta
   App Review, switch on **Public Link** and share it.

## Each build

```
npm run testflight
```

Archives Release, signs for App Store Connect and uploads. The build number is the UTC time
(YYMMDDHHmm). After processing (5–30 min) add the build to the "Friends" group; the first one goes
to Beta App Review (usually under a day), later ones mostly pass without review.
`npm run ipa` does the same without uploading.

## Screenshots

```
npm run screenshots
```

Builds a debug version, runs the demo drive on the iPhone 17 Pro Max and iPad Pro 13" simulators
and writes six screenshots per size to `~/Desktop/HexHound-Screenshots` (iPhone 6.9" 1320×2868,
iPad 13" 2064×2752: the two sizes App Store Connect asks for; smaller ones are scaled from them).
TestFlight itself needs no screenshots, only the App Store listing does.

## Beta App Description

HexHound maps where a MeshCore mesh radio network can be heard. Connect a MeshCore companion
radio over Bluetooth, drive or walk around, and HexHound records which nodes your radio hears
directly, with signal strength and GPS position, and uploads them to your own MQTT broker and
CoreScope server, where they become a coverage map. Capture continues with the screen off; a Live
Activity shows the session on the lock screen and in the Dynamic Island.

## What to Test

Connect your companion, check that receptions count up on Home and appear as hexes on the Map,
lock the phone during a drive and confirm the lock screen keeps counting, and that uploads reach
your broker. Please report anything odd with Settings › Share / mail debug log.

## Beta App Review notes

HexHound needs external hardware: a MeshCore "companion" LoRa radio (open-source firmware,
meshcore.io) that it reaches over Bluetooth LE, and the user's own MQTT broker and CoreScope
server. Without that radio the app cannot receive anything real, but the reviewer can see it
work: on the first screen of the setup (or on Home) tap **No radio yet? Try a demo drive**. A scripted drive then
shows made-up nodes on the radar, the counters and the map; nothing is recorded or uploaded.
Every other screen opens without the radio too: Settings shows the broker/CoreScope form and
the optional CoreScope account login, the Nerd tab shows statistics.

- Background modes: `bluetooth-central` keeps the radio link while capturing; `location` keeps
  GPS fixes coming with the screen off, because each reception is tagged with its position. Both
  run only while the radio is connected, and iOS shows the location indicator meanwhile. When the
  Bluetooth link to the radio drops, the session ends at once (default; a grace time can be chosen
  in Settings) and GPS stops, so the app does not run in the background without a connected radio. Location is requested "While Using
  the App" only; Bluetooth permission is asked on the first Connect, not at launch.
- App Transport Security: the broker and CoreScope are self-hosted servers the user types in,
  often on a LAN address or with a self-signed certificate, so they cannot be listed as exception
  domains in advance.
- No account is needed to use the app; the optional CoreScope login belongs to the user's own
  server.
