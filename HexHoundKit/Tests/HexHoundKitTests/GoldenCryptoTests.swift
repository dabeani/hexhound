// Group crypto, uplink ping frames + echoes, auto scope, ping scheduling, hex grid and
// advert signatures against the reference vectors.
import Testing
import Foundation
@testable import HexHoundKit

@Suite("golden: crypto")
struct GoldenCryptoTests {
    let g = Golden.section("crypto")

    @Test func channelKeysAndHashes() {
        for c in g["grp"]!["keys"]!.array! {
            let k = GrpTxt.channelKey(c["name"]!.string!)
            #expect(Hex.encode(k) == c["key"]!.string!)
            #expect(Int(GrpTxt.channelHash(k)) == c["hash"]!.int!)
        }
        for c in g["grp"]!["hashes"]!.array! {
            #expect(GrpTxt.packetHash(payloadType: c["t"]!.int!, payload: Hex.decode(c["p"]!.string!)) == c["h"]!.string!)
        }
    }

    @Test func decryptGroupText() {
        for c in g["grp"]!["decrypt"]!.array! {
            let r = GrpTxt.decryptGroupText(Hex.decode(c["p"]!.string!), key: Hex.decode(c["k"]!.string!), hashByte: UInt8(c["h"]!.int!))
            let w = c["r"]!
            if w == .null { #expect(r == nil) } else {
                #expect(r == GroupText(timestamp: UInt32(w["timestamp"]!.double!), text: w["text"]!.string!))
            }
        }
    }

    @Test func echoesAndChannelPackets() {
        let grp = g["grp"]!
        let key = Hex.decode(grp["key"]!.string!)
        let hb = UInt8(grp["hashByte"]!.int!)
        for c in grp["echoes"]!.array! {
            let r = UplinkPing.matchEcho(raw: Hex.decode(c["raw"]!.string!), key: key, hashByte: hb, tag: c["tag"]!.string!)
            let w = c["r"]!
            if w == .null { #expect(r == nil) } else {
                #expect(r == PingEcho(hash: w["hash"]!.string!, firstHop: w["firstHop"]!.string!, lastHop: w["lastHop"]!.string!, hops: w["hops"]!.int!))
            }
        }
        let chans = grp["channels"]!.array!.map { MsgChannel(idx: $0["idx"]!.int!, key: Hex.decode($0["key"]!.string!), hashByte: UInt8($0["hashByte"]!.int!)) }
        for c in grp["chanCases"]!.array! {
            let own = Set(c["own"]!.array!.map { $0.string! })
            let r = UplinkPing.channelPacket(raw: Hex.decode(c["raw"]!.string!), channels: chans, ownTags: own)
            let w = c["r"]!
            if w == .null { #expect(r == nil) } else {
                #expect(r?.hash == w["hash"]!.string!)
                #expect(r?.own == w["own"]!.bool!)
            }
        }
    }

    @Test func pingFrames() {
        let f = g["frames"]!
        for c in f["channelMsg"]!.array! {
            #expect(Hex.encode(UplinkPing.buildChannelMessage(idx: c["i"]!.int!, unixTs: UInt32(c["t"]!.double!), text: c["s"]!.string!)) == c["b"]!.string!)
        }
        for c in f["scope"]!.array! {
            #expect(Hex.encode(UplinkPing.buildScopeFrame(c["k"]!.optString.map(Hex.decode))) == c["b"]!.string!)
        }
        for c in f["scopeNames"]!.array! { #expect(UplinkPing.scopeKeyName(c["s"]!.string!) == c["r"]!.string!) }
        #expect(Hex.encode(UplinkPing.buildGetChannel(5)) == f["getChannel"]!.string!)
        let key = Hex.decode(f["key"]!.string!)
        for c in f["setChannel"]!.array! {
            #expect(Hex.encode(UplinkPing.buildSetChannel(idx: c["i"]!.int!, name: c["n"]!.string!, key: key)) == c["b"]!.string!)
        }
        for c in f["parsed"]!.array! {
            let r = UplinkPing.parseChannelInfo(Hex.decode(c["h"]!.string!))
            let w = c["c"]!
            if w == .null { #expect(r == nil) } else {
                #expect(r == ChannelInfo(idx: w["idx"]!.int!, name: w["name"]!.string!, secret: Hex.decode(w["secret"]!.string!)))
            }
        }
        for c in f["slotCases"]!.array! {
            let list = c["list"]!.array!.compactMap { UplinkPing.parseChannelInfo(Hex.decode($0.string!)) }
            let r = UplinkPing.pickSlot(list, name: "#hexhound", key: key)
            let w = c["r"]!
            if w == .null { #expect(r == nil) } else {
                #expect(r?.idx == w["idx"]!.int!)
                #expect(r?.write == w["write"]!.bool!)
            }
        }
    }

    @Test func autoScope() {
        let s = g["scope"]!
        for c in s["lists"]!.array! { #expect(AutoScope.parseScopeList(c["v"]!.string!) == c["r"]!.array!.map { $0.string! }) }
        for c in s["norm"]!.array! { #expect(AutoScope.normRegion(c["s"]!.string!) == c["r"]!.string!) }
        for c in s["defaults"]!.array! {
            #expect(AutoScope.parseDefaultScope(Hex.decode(c["h"]!.string!)) == c["r"]!.optString, "\(c["h"]!.string!)")
        }
        let answers = s["answers"]!.array!.map {
            RegionAnswer(target: $0["target"]!.string!, regions: $0["regions"]!.array!.map { $0.string! }, truncated: false, at: $0["at"]!.double!)
        }
        let table = AutoScope.mergeRegionTable(serverNodes: s["server"]!.array!, sessionAnswers: answers)
        let want = s["table"]!.array!
        #expect(table.count == want.count)
        for (got, w) in zip(table, want) {
            #expect(got.0 == w["k"]!.string!)
            #expect(got.1.regions.sorted() == w["regions"]!.array!.map { $0.string! })
            #expect(got.1.wildcard == w["wildcard"]!.bool!)
            #expect(got.1.at == w["at"]!.double!)
        }
        for c in s["choose"]!.array! {
            let r = AutoScope.chooseScope(prefs: c["prefs"]!.array!.map { $0.string! }, companionDefault: c["companionDefault"]!.optString,
                                          heardKeys: c["heardKeys"]!.array!.map { $0.string! }, table: table)
            let w = c["r"]!
            #expect(r.mode.rawValue == w["mode"]!.string!)
            #expect(r.scope == w["scope"]!.string!)
            #expect(r.reason == w["reason"]!.string!)
        }
    }

    @Test func pingSchedule() {
        let s = g["sched"]!
        var cfg = Config()
        cfg.uplinkIntervalSec = 60; cfg.uplinkMinMoveM = 250; cfg.uplinkMaxPerHour = 3; cfg.uplinkSkipDays = 7
        let now = s["now"]!.double!
        for c in s["cases"]!.array! {
            let f = c["fix"]!
            let fix = f == .null ? nil : Fix(lat: f["lat"]!.double!, lon: f["lon"]!.double!, accM: f["acc_m"]!.double!)
            let l = c["last"]!
            let last = l == .null ? nil : PingLast(at: l["at"]!.double!, lat: l["lat"]!.double!, lon: l["lon"]!.double!)
            var cells: [String: Millis] = [:]
            for (k, v) in c["recentCells"]!.object!.pairs { cells[k] = v.double! }
            let r = UplinkSched.pingDecision(now: now, fix: fix, last: last, sentTimes: c["sentTimes"]!.array!.map { $0.double! }, recentCells: cells, cfg: cfg)
            let w = c["r"]!
            #expect(r == (w["send"]!.bool! ? .send(cell: w["cell"]!.string!) : .skip(reason: w["reason"]!.string!)))
        }
        let pruned = UplinkSched.pruneCells(["a": now - 1000, "b": now - 8 * 86400000, "c": now - 7 * 86400000 + 1], now: now, skipDays: 7)
        #expect(Set(pruned.keys) == Set(s["prune"]!.object!.keys))
    }

    @Test func hexGrid() {
        let h = g["hexgrid"]!
        for c in h["cells"]!.array! {
            #expect(HexGrid.hexCellAt(lat: c["lat"]!.double!, lon: c["lon"]!.double!, res: c["res"]!.int!) == c["c"]!.string!,
                    "\(c["lat"]!.double!),\(c["lon"]!.double!) res \(c["res"]!.int!)")
        }
        for c in h["bounds"]!.array! {
            let r = HexGrid.hexBoundary(c["id"]!.string!)
            let w = c["b"]!
            if w == .null { #expect(r == nil); continue }
            let ring = w.array!
            #expect(r?.count == ring.count)
            for (p, q) in zip(r ?? [], ring) {
                #expect(abs(p.lat - q[0]!.double!) < 1e-9)
                #expect(abs(p.lon - q[1]!.double!) < 1e-9)
            }
        }
        for c in h["zooms"]!.array! { #expect(HexGrid.hexResForZoom(c["z"]!.double!) == c["r"]!.int!) }
    }

    @Test func advertSignatures() {
        for c in g["adverts"]!.array! {
            let pkt = MeshPacket.parse(Hex.decode(c["hex"]!.string!))
            #expect(AdvertVerify.verify(pkt?.advertSig) == c["ok"]!.bool!, "\(c["hex"]!.string!.prefix(12))")
        }
    }
}
