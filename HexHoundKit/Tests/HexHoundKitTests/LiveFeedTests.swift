import Foundation
@testable import HexHoundKit
import Testing

@Suite("CoreScope live feed")
struct LiveFeedTests {
    func key(_ c: Character) -> String { String(repeating: c, count: 64) }

    func message(type: String, hops: [String?], observer: String, payload: String = "{}") -> String {
        let h = hops.map { $0.map { "\"\($0.uppercased())\"" } ?? "null" }.joined(separator: ",")
        return #"{"type":"packet","data":{"hash":"abc123","observer_id":"\#(observer.uppercased())","resolved_path":[\#(h)],"decoded":{"header":{"payloadTypeName":"\#(type)"},"payload":\#(payload)}}}"#
    }

    @Test func urlFollowsTheScheme() {
        #expect(LiveFeed.url(base: "https://cs.example.org")?.absoluteString == "wss://cs.example.org/ws")
        #expect(LiveFeed.url(base: "http://10.0.0.5:8080")?.absoluteString == "ws://10.0.0.5:8080/ws")
        #expect(LiveFeed.url(base: "") == nil)
    }

    @Test func parsesAPacketAndIgnoresTheRest() {
        let p = LiveFeed.parse(message(type: "PATH", hops: [key("a"), nil, key("b")], observer: "CCCCCCCCCCCCCCCC"))
        #expect(p?.type == "PATH" && p?.hops == [key("a"), nil, key("b")] && p?.observer == "cccccccccccccccc")
        #expect(LiveFeed.parse(#"{"type":"heartbeat"}"#) == nil)
        #expect(LiveFeed.parse("not json") == nil)
    }

    @Test func advertStartsAtTheSendersOwnPosition() {
        let adv = message(type: "ADVERT", hops: [key("b")], observer: "",
                          payload: #"{"pubKey":"\#(key("d"))","lat":50.85,"lon":4.35}"#)
        let p = try! #require(LiveFeed.parse(adv))
        #expect(p.sender == key("d") && p.senderPos == LatLon(lat: 50.85, lon: 4.35))
        let r = LiveFeed.route(p, position: { $0 == key("b") ? LatLon(lat: 50.9, lon: 4.4) : nil }, observer: { _ in nil })
        #expect(r?.points == [LatLon(lat: 50.85, lon: 4.35), LatLon(lat: 50.9, lon: 4.4)])
    }

    @Test func routeSkipsUnknownHopsAndEndsAtTheObserver() {
        let pos = [key("a"): LatLon(lat: 50.0, lon: 4.0), key("b"): LatLon(lat: 50.1, lon: 4.1), key("c"): LatLon(lat: 50.2, lon: 4.2)]
        let p = LiveFeed.parse(message(type: "GRP_TXT", hops: [key("a"), nil, key("e"), key("b"), key("b")], observer: String(key("c").prefix(16))))!
        let r = LiveFeed.route(p, position: { pos[$0] }, observer: { o in
            key("c").hasPrefix(o) ? (key("c"), pos[key("c")]!) : nil
        })
        #expect(r?.points == [pos[key("a")]!, pos[key("b")]!, pos[key("c")]!])   // e unknown, b twice: once
        // one known point only: nothing to draw
        let lone = LiveFeed.parse(message(type: "ACK", hops: [key("a")], observer: ""))!
        #expect(LiveFeed.route(lone, position: { pos[$0] }, observer: { _ in nil }) == nil)
    }

    @Test func eachRouteOnce() {
        var d = LiveDeduper(size: 2)
        let a = d.isNew("x"), b = d.isNew("x"), c = d.isNew("y"), e = d.isNew("z")
        #expect(a && !b && c && e)
        let again = d.isNew("x")
        #expect(again)                 // forgotten after two newer ones
    }

    @Test func typeColoursAreCoreScopes() {
        #expect(LiveFeed.color("ADVERT") == "#22c55e" && LiveFeed.color("NEW_THING") == "#6b7280")
    }
}
