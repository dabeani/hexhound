import HexHoundKit
import Testing

@Suite("drive mode opens by itself")
struct DriveModeGateTests {
    /// Points northwards at `kmh`, one per second.
    func feed(_ g: inout DriveModeGate, kmh: Double, seconds: Int, from t0: Millis = 0, lat0: Double = 48.2) -> [Bool] {
        let dLat = kmh / 3.6 / 111_195
        return (0...seconds).map { s in g.fix(lat: lat0 + dLat * Double(s), lon: 16.37, at: t0 + Millis(s) * 1000) }
    }

    @Test func opensAfterTenSecondsOfDriving() {
        var g = DriveModeGate()
        let r = feed(&g, kmh: 40, seconds: 15)
        #expect(r.firstIndex(of: true) == 10)
        #expect(r.filter { $0 }.count == 1)   // once
    }

    @Test func walkingNeverOpensIt() {
        var g = DriveModeGate()
        #expect(!feed(&g, kmh: 5, seconds: 60).contains(true))
    }

    @Test func aStopResetsTheCount() {
        var g = DriveModeGate()
        #expect(!feed(&g, kmh: 40, seconds: 6).contains(true))
        #expect(!feed(&g, kmh: 0, seconds: 3, from: 7_000, lat0: 48.2 + 40 / 3.6 / 111_195 * 6).contains(true))
        let r = feed(&g, kmh: 40, seconds: 12, from: 11_000, lat0: 48.2 + 40 / 3.6 / 111_195 * 6)
        #expect(r.firstIndex(of: true) == 10)
    }

    @Test func closedByHandStaysClosedUntilTheNextSession() {
        var g = DriveModeGate()
        g.markUsed()
        #expect(!feed(&g, kmh: 50, seconds: 30).contains(true))
        g.reset()
        #expect(feed(&g, kmh: 50, seconds: 30).contains(true))
    }

    @Test func drivingOffAfterAStopOpensItAgain() {
        var g = DriveModeGate()
        #expect(feed(&g, kmh: 50, seconds: 15).contains(true))        // first leg: opened
        #expect(!feed(&g, kmh: 50, seconds: 30, from: 20_000).contains(true))   // same leg: not again
        g.reset()                                                      // parked, then moving again
        let r = feed(&g, kmh: 50, seconds: 15, from: 400_000, lat0: 48.3)
        #expect(r.firstIndex(of: true) == 10)
    }

    @Test func speed() {
        let v = DriveModeGate.kmh((48.2, 16.37, 0), (48.2 + 10 / 111_195.0, 16.37, 1000))!
        #expect(abs(v - 36) < 0.01)
        #expect(DriveModeGate.kmh((48.2, 16.37, 0), (48.3, 16.37, 500)) == nil)
    }
}
