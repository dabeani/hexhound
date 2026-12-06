import Foundation
import HexHoundKit
import Testing

@Suite("demo drive")
struct DemoDriveTests {
    let d = DemoDrive(baseLat: 48.2082, baseLon: 16.3738)   // Vienna centre, a public landmark

    @Test func sameEveryTime() {
        for s in 0..<200 { #expect(d.event(s) == d.event(s)) }
    }

    @Test func staysOnTheLoop() {
        for s in 0..<DemoDrive.lap {
            let p = d.position(s)
            let dy = (p.lat - d.baseLat) * 111_195
            let dx = (p.lon - d.baseLon) * 111_195 * cos(d.baseLat * .pi / 180)
            #expect(abs((dx * dx + dy * dy).squareRoot() - DemoDrive.radiusM) < 1)
        }
        #expect(d.position(0) == d.position(DemoDrive.lap))
    }

    @Test func onlyDemoNodesWithSaneSignal() {
        var heard = Set<String>(), silent = 0
        for s in 0..<400 {
            guard let e = d.event(s) else { silent += 1; continue }
            #expect(DemoDrive.nodes.contains(e.key))
            #expect(e.key.hasPrefix("de") && e.key.count == 16)
            #expect(e.snr >= -19 && e.snr <= 12)
            heard.insert(e.key)
        }
        #expect(heard.count >= 10)          // a lap meets most of them
        #expect(silent > 20 && silent < 200) // some quiet steps, not mostly quiet
    }
}
