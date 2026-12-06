import HexHoundKit
import Testing

@Suite("drive card route")
struct DriveCardTests {
    @Test func fitsInsideTheMarginKeepingProportions() {
        // An east-west line near the equator: twice as wide as tall.
        let pts = [(lat: 0.0, lon: 0.0), (lat: 0.01, lon: 0.02), (lat: 0.0, lon: 0.02)]
        let f = DriveCard.fit(pts, pad: 0.1)
        for p in f { #expect(p.x >= 0.0999 && p.x <= 0.9001 && p.y >= 0.0999 && p.y <= 0.9001) }
        let w = f.map(\.x).max()! - f.map(\.x).min()!, h = f.map(\.y).max()! - f.map(\.y).min()!
        #expect(abs(w / h - 2) < 0.01)
        #expect(abs(w - 0.8) < 1e-9)                 // the longer side fills the frame
    }

    @Test func northIsUp() {
        let f = DriveCard.fit([(lat: 48.20, lon: 16.37), (lat: 48.21, lon: 16.37)])
        #expect(f[1].y < f[0].y)                     // the northern point is higher
    }

    @Test func degenerateInput() {
        #expect(DriveCard.fit([]).isEmpty)
        #expect(DriveCard.fit([(lat: 1, lon: 1), (lat: 1, lon: 1)]) == [.init(x: 0.5, y: 0.5), .init(x: 0.5, y: 0.5)])
    }

    @Test func receptionsShareTheTracksFrame() {
        var r = SessionRecorder(companion: "", now: 0)
        r.addFix(lat: 48.20, lon: 16.37, accM: 5, t: 0)
        r.addFix(lat: 48.21, lon: 16.38, accM: 5, t: 60_000)
        r.addReception(lat: 48.21, lon: 16.38, snr: 4, node: "a1", t: 60_000)
        let s = r.finish(now: 61_000)
        let l = DriveCard.layout(s)
        #expect(l.track.count == 2 && l.heard.count == 1)
        #expect(l.heard[0].0 == l.track[1])
        #expect(l.heard[0].1 == 4)
    }
}
