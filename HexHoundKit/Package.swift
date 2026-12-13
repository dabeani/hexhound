// swift-tools-version: 6.0
// HexHoundKit: everything the iOS app does that does not need a device — packet
// parsing, the capture rules, scheduling, crypto, the MQTT client, the offline queue
// and the CoreScope account. Tested with `swift test` on the Mac. Comments that name a
// `*.js` file refer to the JavaScript implementation this was ported from (NOTICE).
//
// Tests/HexHoundKitTests/Fixtures/golden.json holds reference vectors from that
// implementation, so the MQTT payloads CoreScope's ingestor reads stay byte-identical.
import PackageDescription

let package = Package(
    name: "HexHoundKit",
    platforms: [.iOS(.v16), .macOS(.v13), .tvOS(.v17), .watchOS(.v10)],
    products: [
        .library(name: "HexHoundKit", targets: ["HexHoundKit"]),
    ],
    targets: [
        .target(
            name: "HexHoundKit",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "HexHoundKitTests",
            dependencies: ["HexHoundKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
