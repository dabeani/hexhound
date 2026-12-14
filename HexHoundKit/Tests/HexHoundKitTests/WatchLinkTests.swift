import Foundation
import Testing
@testable import HexHoundKit

@Suite("Apple Watch link")
struct WatchLinkTests {
    private func state(_ f: (inout WatchState) -> Void) -> WatchState { var s = WatchState(); f(&s); return s }

    @Test func stateRoundTripsThroughTheContext() {
        let s = state {
            $0.capturing = true; $0.companion = "C1"; $0.receptions = 12; $0.fresh = 2; $0.battery = 80
            $0.blips = [WatchBlip(id: "a1b2", name: "Hill", snr: 6.5, count: 3, fresh: true, radius: 0.4, bearing: 90, distanceM: 900, secondsAgo: 1)]
        }
        #expect(WatchState.decode(s.encoded()) == s)
        #expect(WatchState.decode([:]) == nil)
        #expect(WatchState.decode(["s": Data("nope".utf8)]) == nil)
    }

    @Test func sameAsIgnoresTheClock() {
        let a = state { $0.receptions = 3; $0.blips = [WatchBlip(id: "x", name: "x", snr: nil, count: 1, fresh: false, radius: nil, bearing: nil, distanceM: nil, secondsAgo: 4)] }
        var b = a
        b.sentAt = Date(); b.blips[0].secondsAgo = 9
        #expect(a.sameAs(b))
        b.receptions = 4
        #expect(!a.sameAs(b))
    }

    @Test func blipsArePlacedLikeThePhoneRadar() {
        let me = LatLon(lat: 48.2082, lon: 16.3738)              // Vienna, Stephansplatz
        let north = LatLon(lat: 48.2172, lon: 16.3738)           // ~1 km north
        let recent = [
            HeardEntry(key: "aa11", keylen: 2, count: 5, snr: 7, rssi: -80, src: .advert, last: 10_000, name: "North"),
            HeardEntry(key: "bb22", keylen: 2, count: 1, snr: -12, rssi: -110, src: .rxlog, last: 2_000),
        ]
        let r = WatchState.blips(recent: recent, positions: ["aa11": north], me: me, now: 11_000,
                                 label: { $0.name ?? $0.key })
        #expect(r.rangeM == 2_000)
        #expect(r.blips.count == 2)
        let a = r.blips[0]
        #expect(a.name == "North" && a.fresh && a.secondsAgo == 1)
        #expect(abs((a.distanceM ?? 0) - 1000) < 10)
        #expect(abs((a.angle(heading: nil) ?? 0.5) - 0) < 0.001 || abs((a.angle(heading: nil) ?? 0) - 1) < 0.001) // straight up
        #expect(abs((a.radius ?? 0) - RadarGeo.radius(distanceM: a.distanceM!, rangeM: 2_000)) < 1e-9)
        let b = r.blips[1]
        #expect(b.name == "bb22" && !b.fresh && b.secondsAgo == 9 && b.radius == nil && b.bearing == nil && b.angle(heading: nil) == nil)
        // heading east: north is now on the left (three quarters of a turn)
        let h = WatchState.blips(recent: recent, positions: ["aa11": north], me: me, now: 11_000, label: { $0.key })
        #expect(abs((h.blips[0].angle(heading: 90) ?? 0) - 0.75) < 0.001)
        // no fix: nothing placed, no range
        let n = WatchState.blips(recent: recent, positions: ["aa11": north], me: nil, now: 11_000, label: { $0.key })
        #expect(n.rangeM == nil && n.blips.allSatisfy { $0.radius == nil })
    }

    @Test func blipsCarryPositionsForTheMap() {
        let p = LatLon(lat: 48.21, lon: 16.37)
        let e = HeardEntry(key: "aa11", keylen: 2, count: 1, snr: 1, rssi: nil, src: .advert, last: 0)
        let withFix = WatchState.blips(recent: [e], positions: ["aa11": p], me: LatLon(lat: 48.2, lon: 16.37), now: 0, label: { $0.key })
        #expect(withFix.blips[0].position == WatchPoint(lat: 48.21, lon: 16.37))
        // the map shows a known node even before the phone has a fix
        let noFix = WatchState.blips(recent: [e], positions: ["aa11": p], me: nil, now: 0, label: { $0.key })
        #expect(noFix.blips[0].position == WatchPoint(p) && noFix.blips[0].radius == nil)
    }

    @Test func cellOrderKeepsTheNewest() {
        var set = Set<String>(), order: [String] = []
        for i in 0..<5 {
            let old = set; set.insert("c\(i)")
            order = WatchState.cellOrder(order, old: old, new: set, max: 3)
        }
        #expect(order == ["c2", "c3", "c4"])
        // the same cell again changes nothing
        order = WatchState.cellOrder(order, old: set, new: set, max: 3)
        #expect(order == ["c2", "c3", "c4"])
        // a reset empties it; a restored set comes back sorted
        #expect(WatchState.cellOrder(order, old: set, new: [], max: 3).isEmpty)
        #expect(WatchState.cellOrder([], old: [], new: ["b", "a"], max: 3) == ["a", "b"])
        let s = state { $0.cells = ["10:1:2"]; $0.freshCells = ["13:5:6"]; $0.me = WatchPoint(lat: 1, lon: 2) }
        #expect(WatchState.decode(s.encoded()) == s)
    }

    @Test func blipsAreCapped() {
        let many = (0..<40).map { HeardEntry(key: String(format: "%04x", $0), keylen: 2, count: 1, snr: nil, rssi: nil, src: .advert, last: 0) }
        #expect(WatchState.blips(recent: many, positions: [:], me: nil, now: 0, label: { $0.key }).blips.count == WatchState.maxBlips)
    }

    @Test func commandsAndReplies() {
        for c in WatchCommand.allCases { #expect(WatchCommand.from(c.message) == c) }
        #expect(WatchCommand.from(["cmd": "format-disk"]) == nil)
        #expect(WatchCommand.from([:]) == nil)
        let r = WatchReply(ok: true, text: "Started")
        #expect(WatchReply.from(r.message) == r)
        #expect(WatchReply.from([:]) == WatchReply(ok: false, text: ""))
    }

    @Test func buzzes() {
        let prefs = WatchBuzz.Prefs()
        let t0 = Date(timeIntervalSince1970: 100)
        let on = state { $0.capturing = true; $0.sessionStart = t0; $0.linkUp = true; $0.fresh = 0 }
        #expect(WatchBuzz.pick(old: nil, new: on, prefs: prefs) == nil)
        #expect(WatchBuzz.pick(old: WatchState(), new: on, prefs: prefs) == .started)
        #expect(WatchBuzz.pick(old: on, new: WatchState(), prefs: prefs) == .stopped)
        var x = on; x.linkUp = false
        #expect(WatchBuzz.pick(old: on, new: x, prefs: prefs) == .linkLost)
        #expect(WatchBuzz.pick(old: x, new: on, prefs: prefs) == .linkBack)
        x = on; x.nodes = 1; x.hexCells = 1; x.fresh = 1
        #expect(WatchBuzz.pick(old: on, new: x, prefs: prefs) == .firstEver) // the most important wins
        var p = prefs; p.firstEver = false
        #expect(WatchBuzz.pick(old: on, new: x, prefs: p) == .node)
        p.nodes = false
        #expect(WatchBuzz.pick(old: on, new: x, prefs: p) == nil)  // cells off by default
        p.cells = true
        #expect(WatchBuzz.pick(old: on, new: x, prefs: p) == .cell)
        // a new session starts the counts again: no tap for the reset
        var next = x; next.sessionStart = Date(timeIntervalSince1970: 200); next.nodes = 5
        #expect(WatchBuzz.pick(old: on, new: next, prefs: prefs) == nil)
    }

    @Test func syncTiming() {
        #expect(WatchSync.due(changed: false, urgent: true, live: false, sinceLastMs: 0))
        #expect(!WatchSync.due(changed: false, urgent: false, live: true, sinceLastMs: 99_999))
        #expect(!WatchSync.due(changed: true, urgent: false, live: true, sinceLastMs: 1_000))
        #expect(WatchSync.due(changed: true, urgent: false, live: true, sinceLastMs: 2_000))
        #expect(!WatchSync.due(changed: true, urgent: false, live: false, sinceLastMs: 20_000))
        #expect(WatchSync.due(changed: true, urgent: false, live: false, sinceLastMs: 30_000))
    }

    @Test func heartbeatOnlyWhileCapturingAndOpen() {
        // nothing new, watch app open, capture runs: a heartbeat every 10 s
        #expect(!WatchSync.due(changed: false, urgent: false, live: true, sinceLastMs: 9_000, capturing: true))
        #expect(WatchSync.due(changed: false, urgent: false, live: true, sinceLastMs: 10_000, capturing: true))
        // not capturing, or the watch app closed: no heartbeat
        #expect(!WatchSync.due(changed: false, urgent: false, live: true, sinceLastMs: 60_000, capturing: false))
        #expect(!WatchSync.due(changed: false, urgent: false, live: false, sinceLastMs: 60_000, capturing: true))
    }

    @Test func staleness() {
        var s = WatchState()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        s.sentAt = t0
        #expect(WatchSync.staleSeconds(s, now: t0.addingTimeInterval(600)) == nil) // idle: never stale
        s.capturing = true
        #expect(WatchSync.staleSeconds(s, now: t0.addingTimeInterval(20)) == nil)
        #expect(WatchSync.staleSeconds(s, now: t0.addingTimeInterval(50)) == 50)
        // never sent (a fresh install): nothing to warn about
        var never = WatchState(); never.capturing = true
        #expect(WatchSync.staleSeconds(never, now: t0) == nil)
        // the watch face drops "capturing" only after 15 min
        #expect(WatchSync.forFace(s, now: t0.addingTimeInterval(600)).capturing)
        #expect(!WatchSync.forFace(s, now: t0.addingTimeInterval(16 * 60)).capturing)
        #expect(WatchSync.forFace(s, now: t0.addingTimeInterval(16 * 60)).hexCells == s.hexCells)
    }
}
