// "Test connection": one CONNECT against the broker, one tiny coverage request to CoreScope.
import Foundation
import Testing
@testable import HexHoundKit

@MainActor
@Suite("connection test")
struct ConnectionTestTests {
    let opts = MQTTOptions(url: "wss://broker.example/mqtt", username: "u", password: "p", clientId: "hexhound-test")

    @Test func acceptedLoginIsOkAndDisconnects() async {
        let b = FakeBroker()
        #expect(await ConnectionTest.broker(opts, timeoutMs: 2000, transport: b.factory()) == .ok)
        #expect(b.attempts == 1)
    }

    @Test func refusedLoginSaysSo() async {
        let b = FakeBroker()
        b.connackCode = 5 // not authorized
        guard case .refused(let m) = await ConnectionTest.broker(opts, timeoutMs: 2000, transport: b.factory()) else {
            Issue.record("expected refused"); return
        }
        #expect(m.contains("refused"))
        #expect(b.attempts == 1) // never retries
    }

    @Test func noSocketIsUnreachable() async {
        let b = FakeBroker()
        b.openSockets = false
        guard case .unreachable = await ConnectionTest.broker(opts, timeoutMs: 2000, transport: b.factory()) else {
            Issue.record("expected unreachable"); return
        }
    }

    @Test func silentBrokerTimesOut() async {
        let b = FakeBroker()
        b.answerConnect = false
        #expect(await ConnectionTest.broker(opts, timeoutMs: 150, transport: b.factory()) == .timeout)
    }

    func coverageURL(_ base: String) -> String {
        RxCoverage.url(base: base, bbox: CoverageBBox(minLat: 0, minLon: 0, maxLat: 0.001, maxLon: 0.001), zoom: 12, days: 1, rx: nil, gaps: false)
    }

    @Test func corescopeAnswers() async {
        let http = FakeHTTP()
        http.on("GET", coverageURL("https://a.example"), .json(200, #"{"type":"FeatureCollection","features":[]}"#))
        http.on("GET", coverageURL("https://b.example"), .json(404, "404 page not found"))
        http.on("GET", coverageURL("https://c.example"), .json(502, "bad gateway"))
        http.on("GET", coverageURL("https://d.example"), .network("offline"))
        #expect(await ConnectionTest.corescope(http: http, base: "https://a.example") == .ok)
        #expect(await ConnectionTest.corescope(http: http, base: "https://b.example") == .coverageOff)
        #expect(await ConnectionTest.corescope(http: http, base: "https://c.example") == .http(502))
        guard case .unreachable = await ConnectionTest.corescope(http: http, base: "https://d.example") else {
            Issue.record("expected unreachable"); return
        }
    }
}
