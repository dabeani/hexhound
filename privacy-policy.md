# HexHound privacy policy

Last updated: 2026-12-07

HexHound is an iPhone and iPad app for mapping MeshCore radio coverage. It connects over
Bluetooth to a MeshCore companion radio, records which MeshCore nodes that radio hears directly
and where, and uploads those records to servers **you** enter in the app.

## Who receives your data

HexHound has no server of its own. It sends data only to:

- **the MQTT broker you enter** under Settings › MQTT broker, and
- **the CoreScope instance you enter** under Settings › CoreScope (optional).

Whoever runs that broker and CoreScope decides how long the data is kept and who can see it.
Ask them about their own policy.

## What the app sends

- **Receptions:** for each radio packet your companion hears, the raw packet bytes as received,
  signal strength (SNR, RSSI), the time, and your device's position with its accuracy. Packets on
  a MeshCore mesh can carry other people's messages; private messages are encrypted and the app
  does not decrypt them.
- **Radio measurements:** noise floor, airtime and packet counters of your companion, with time
  and position.
- **Node information:** names and regions that repeaters report about themselves, and the
  results of uplink pings (whether the mesh heard your companion), with time and position.
- **Your companion's public key and name.** These identify the radio that made the recording.
- **Account login (optional):** if you log in to a CoreScope account, your email address and
  password go to that CoreScope server once; the app then keeps only the access token it gets
  back.
- **Lookups (optional):** to show names for the nodes you hear, the app asks your CoreScope for
  the name of a node by its key.
- **Node map (optional, off by default):** with "CoreScope nodes" switched on in the Map tab,
  the app downloads your CoreScope's public node list (names, roles and positions of nodes heard
  in the last 30 days). The request carries nothing about you or your position.
- **Live packets (optional, off by default):** with "Live packets" switched on, the app opens
  your CoreScope's public live feed while the Map tab is on screen and the app is in front, to
  draw the packets moving between nodes. It only receives; it sends nothing about you. The feed
  carries the traffic of the whole network, so it uses mobile data while it is open.
- **Neighbours and important links (optional, off by default):** with "Direct neighbours" on,
  tapping a node asks your CoreScope for that node's neighbours; with "Important links" on, the
  app downloads your CoreScope's public link graph (a few megabytes, at most every 30 minutes).
  Both requests carry nothing about you or your position.
- **A node's card:** its Details, Analytics and Reach tabs read that node's public page data
  from your CoreScope when you open them; nothing about you is sent. Favourite nodes are kept
  on your phone only. "Open in CoreScope" opens the page in your browser.

With `mqtts://`, `wss://` and `https://` addresses this travels encrypted. With `mqtt://` or
`ws://` it does not, and the broker password is sent in clear text; the app says so in Settings.
If you switch off "Verify TLS certificate", the connection is still encrypted but the server's
identity is not checked.

## What stays on your device

Records waiting for upload, your settings and the debug log are stored in the app's own storage.
The broker password and the CoreScope access token are stored in the iOS Keychain. Deleting the
app removes all of it.

## Location

The app uses your precise location to place each reception on a map. While you capture it keeps
receiving location updates in the background, so recording continues with the screen off; iOS
shows the blue location indicator meanwhile. The app asks for "While Using the App". You can
optionally allow "Always" in Settings › Capture: then GPS can turn back on by itself when your
companion reconnects while the app is in the background. Either way, location is used only while
a companion is connected and a capture session runs. Without location nothing is recorded.

Outside capture, the Map tab's follow and heading-up buttons show where you are and turn the map
with the compass. That runs only while the Map is on screen and the app is in front; the position
is only drawn on the map, never stored or sent.

On a Mac and on Apple TV, HexHound is a CoreScope map viewer only: it uses no location, no
Bluetooth and no MQTT broker, records nothing and sends nothing but the map requests to your
CoreScope. On Apple TV the CoreScope address, the layer switches, favourites and the last map view
are kept on the Apple TV itself.

## Lock screen and Dynamic Island

While you capture, a Live Activity shows counters and the last node heard on your lock screen and
in the Dynamic Island. It is produced on the device and is not sent anywhere.

## Other services the app contacts

- **OpenFreeMap** (tiles.openfreemap.org) for the map on the Map tab, flat and 3D: OpenStreetMap
  map tiles, fonts and symbols. It sees your IP address and which map area is loaded, no account
  and no identifier of yours.
- **Mapterhorn** (tiles.mapterhorn.com) for the terrain in the Map tab's 3D view, only while the
  3D view is open. It sees the same: your IP address and the area loaded.
- **Apple Maps** for the map of a past drive in the drive history. Apple sees which map area is
  loaded, under Apple's own privacy policy.

The map shows your own position, but the app does not send it to these services: they only see
which map tiles are requested, as any map would.

## What the app does not do

No advertising, no analytics, no tracking, no sale of data. The debug log only leaves the device
when you share it yourself.

## Deleting your data

To have uploaded records removed, contact whoever runs the broker and CoreScope you entered,
with your companion's name and the start of its public key (shown on the Nerd tab while it is
connected).

## Contact

Questions about the app: bernhard@cybercomm.at
