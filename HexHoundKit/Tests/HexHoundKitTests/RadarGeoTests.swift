import Foundation
@testable import HexHoundKit
import Testing

@Suite("radar geometry")
struct RadarGeoTests {
    let vienna = LatLon(lat: 48.2082, lon: 16.3738)

    @Test func bearingAndDistance() {
        let north = LatLon(lat: 48.2082 + 1000 / 111_195.0, lon: 16.3738)
        #expect(abs(RadarGeo.bearing(vienna, north)) < 0.01)
        #expect(abs(RadarGeo.distanceM(vienna, north) - 1000) < 2)
        let east = LatLon(lat: 48.2082, lon: 16.3738 + 0.01)
        #expect(abs(RadarGeo.bearing(vienna, east) - 90) < 0.1)
        #expect(abs(RadarGeo.bearing(east, vienna) - 270) < 0.1)
    }

    @Test func rangeSnapsToARoundNumber() {
        #expect(RadarGeo.range(farthestM: nil) == 2_000)
        #expect(RadarGeo.range(farthestM: 300) == 500)
        #expect(RadarGeo.range(farthestM: 1_001) == 2_000)
        #expect(RadarGeo.range(farthestM: 14_000) == 20_000)
        #expect(RadarGeo.range(farthestM: 900_000) == 100_000)
    }

    @Test func logScaleAndItsInverse() {
        #expect(RadarGeo.radius(distanceM: 0, rangeM: 5_000) == 0)
        #expect(abs(RadarGeo.radius(distanceM: 5_000, rangeM: 5_000) - 1) < 1e-9)
        #expect(RadarGeo.radius(distanceM: 50_000, rangeM: 5_000) == RadarGeo.radius(distanceM: 5_000, rangeM: 5_000))
        // close nodes get more room than linear
        #expect(RadarGeo.radius(distanceM: 500, rangeM: 5_000) > 0.1 * 2)
        for f in [0.0, 1 / 3.0, 2 / 3.0, 1] {
            let d = RadarGeo.distance(atFraction: f, rangeM: 20_000)
            #expect(abs(RadarGeo.radius(distanceM: d, rangeM: 20_000) - f) < 1e-9)
        }
    }

    @Test func headingUpTurnsTheScreen() {
        #expect(RadarGeo.screenAngle(bearing: 90, heading: nil) == 0.25)
        #expect(RadarGeo.screenAngle(bearing: 90, heading: 90) == 0)
        #expect(RadarGeo.screenAngle(bearing: 0, heading: 90) == 0.75)
    }

    @Test func compassAndFormat() {
        #expect(RadarGeo.compass(0) == "N" && RadarGeo.compass(44) == "NE" && RadarGeo.compass(359) == "N" && RadarGeo.compass(225) == "SW")
        #expect(RadarGeo.formatDistance(847) == "850 m")
        #expect(RadarGeo.formatDistance(2_430) == "2.4 km")
        #expect(RadarGeo.formatDistance(12_400) == "12 km")
    }

    @Test func zeroZeroIsNoPosition() {
        #expect(!RadarGeo.valid(LatLon(lat: 0, lon: 0)))
        #expect(!RadarGeo.valid(LatLon(lat: 91, lon: 0)))
        #expect(RadarGeo.valid(vienna))
    }

    func advert(flags: UInt8, lat: Int32, lon: Int32) -> ParsedPacket? {
        var appdata: Bytes = [flags]
        for v in [lat, lon] { let u = UInt32(bitPattern: v); appdata += [UInt8(u & 0xff), UInt8(u >> 8 & 0xff), UInt8(u >> 16 & 0xff), UInt8(u >> 24)] }
        // header: FLOOD (1) | ADVERT (4 << 2), path len 0, then pubkey 32, ts 4, sig 64, appdata
        let raw: Bytes = [0x11, 0x00] + Bytes(repeating: 0xab, count: 32) + [1, 0, 0, 0] + Bytes(repeating: 0, count: 64) + appdata
        return MeshPacket.parse(raw)
    }

    @Test func advertCarriesItsPosition() {
        let p = RadarGeo.advertLocation(advert(flags: 0x91, lat: 48_208_200, lon: -16_373_800))
        #expect(p != nil)
        #expect(abs(p!.lat - 48.2082) < 1e-9 && abs(p!.lon + 16.3738) < 1e-9)
        #expect(RadarGeo.advertLocation(advert(flags: 0x81, lat: 48_208_200, lon: 16_373_800)) == nil)   // no 0x10
        #expect(RadarGeo.advertLocation(advert(flags: 0x11, lat: 0, lon: 0)) == nil)
    }

    @Test func headingFromTheTrack() {
        var h = HeadingTracker()
        h.feed(vienna)
        #expect(h.heading == nil)
        h.feed(LatLon(lat: vienna.lat + 5 / 111_195.0, lon: vienna.lon))   // 5 m: too little
        #expect(h.heading == nil)
        h.feed(LatLon(lat: vienna.lat, lon: vienna.lon + 0.001))           // ~74 m east
        #expect(abs(h.heading! - 90) < 1)
    }

    @Test func headingTakesTheGPSCourseAtSpeed() {
        var h = HeadingTracker()
        h.feed(vienna, accM: 5, speedMps: 14, course: 215, courseAccDeg: 8)
        #expect(h.heading == 215)
        // A course with poor accuracy, or one given while crawling, is not taken.
        h.feed(vienna, accM: 5, speedMps: 14, course: 30, courseAccDeg: 90)
        #expect(h.heading == 215)
        h.feed(vienna, accM: 5, speedMps: 1, course: 30, courseAccDeg: 8)
        #expect(h.heading == 215)
    }

    @Test func gpsNoiseWhileParkedDoesNotTurnIt() {
        var h = HeadingTracker()
        h.feed(vienna, accM: 5, speedMps: 14, course: 0, courseAccDeg: 5)
        #expect(h.heading == 0)
        // Parked: fixes wander 20 m about with 15 m accuracy and speed ~0.
        let east = LatLon(lat: vienna.lat, lon: vienna.lon + 20 / 75_000.0)
        h.feed(east, accM: 15, speedMps: 0.2)
        h.feed(vienna, accM: 15, speedMps: 0.3)
        #expect(h.heading == 0)
        // Same wandering without a speed reading: under 2 × accuracy, so still kept.
        h.feed(east, accM: 15)
        #expect(h.heading == 0)
        // Really moving off southwards without a course: taken from the track.
        h.feed(LatLon(lat: vienna.lat - 60 / 111_195.0, lon: vienna.lon), accM: 10, speedMps: 1.5)
        #expect(abs(h.heading! - 180) < 25)
    }

    @Test func demoNodesStandAroundTheLoop() {
        let d = DemoDrive(baseLat: 48.2, baseLon: 16.37)
        for i in 0..<DemoDrive.nodes.count {
            let m = RadarGeo.distanceM(LatLon(lat: 48.2, lon: 16.37), d.nodePosition(i))
            #expect(m > DemoDrive.radiusM + 300 && m < DemoDrive.radiusM + 2_700)
        }
    }
}

@Suite("node locator")
@MainActor
struct NodeLocatorTests {
    let pk = String(repeating: "ab", count: 32)

    @Test func asksOnceAndCaches() async {
        let http = FakeHTTP()
        http.on("GET", "https://cs.example.org/api/nodes/" + pk, .json(200, #"{"node":{"lat":48.2,"lon":16.37}}"#))
        let l = NodeLocator(http: http, base: { "https://cs.example.org" })
        #expect(await l.locate(pk) == LatLon(lat: 48.2, lon: 16.37))
        #expect(await l.locate(pk.uppercased()) == LatLon(lat: 48.2, lon: 16.37))
        #expect(http.requests.count == 1)
    }

    @Test func noPositionIsRememberedErrorsAreNot() async {
        let http = FakeHTTP()
        let url = "https://cs.example.org/api/nodes/" + pk
        http.on("GET", url, .network("offline"), .json(200, #"{"node":{"lat":null,"lon":null}}"#))
        let l = NodeLocator(http: http, base: { "https://cs.example.org" })
        #expect(await l.locate(pk) == nil)
        #expect(l.cached(pk) == nil)                 // not cached after an error
        #expect(await l.locate(pk) == nil)
        #expect(l.cached(pk) == .some(nil))          // cached: no position
        _ = await l.locate(pk)
        #expect(http.count("GET", url) == 2)
    }

    @Test func offOrShortKeysAskNothing() async {
        let http = FakeHTTP()
        let off = NodeLocator(http: http, base: { "" })
        #expect(await off.locate(pk) == nil)
        let on = NodeLocator(http: http, base: { "https://cs.example.org" })
        #expect(await on.locate("abcd") == nil)
        #expect(http.requests.isEmpty)
    }
}
