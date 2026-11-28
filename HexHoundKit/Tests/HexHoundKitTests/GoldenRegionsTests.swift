// Region discovery, RF stats, contact path, signing frames and the declared-scopes rows
// against the reference vectors.
import Testing
import Foundation
@testable import HexHoundKit

@Suite("golden: regions")
struct GoldenRegionsTests {
    let g = Golden.section("regions")

    @Test func stats() throws {
        let s = g["stats"]!
        #expect(s["request"]!.array!.map { $0.string! } == [0, 1, 2].map { Hex.encode(RfStats.buildStatsRequest(UInt8($0))) })
        var parsed: [RfStat?] = []
        for c in s["parsed"]!.array! {
            let got = RfStats.parseStats(Hex.decode(c["hex"]!.string!))
            parsed.append(got)
            let w = c["s"]!
            guard w != .null else { #expect(got == nil, "\(c["hex"]!.string!)"); continue }
            let p = try #require(got)
            #expect(Int(p.subType) == w["subType"]!.int!)
            switch p {
            case .core(let x):
                #expect(Int(x.batteryMv) == w["battery_mv"]!.int! && Double(x.uptimeSecs) == w["uptime_secs"]!.double!)
                #expect(Int(x.errors) == w["errors"]!.int! && Int(x.queueLen) == w["queue_len"]!.int!)
            case .radio(let x):
                #expect(Int(x.noiseFloor) == w["noise_floor"]!.int! && Int(x.lastRssi) == w["last_rssi"]!.int!)
                #expect(x.lastSnr == w["last_snr"]!.double! && Double(x.txAirSecs) == w["tx_air_secs"]!.double!)
                #expect(Double(x.rxAirSecs) == w["rx_air_secs"]!.double!)
            case .packets(let x):
                #expect(Double(x.recv) == w["recv"]!.double! && Double(x.floodRx) == w["flood_rx"]!.double!)
                #expect(x.recvErrors.map(Double.init) == w["recv_errors"]?.double)
            }
        }
        func unwrap<T>(_ v: RfStat?, _ f: (RfStat) -> T?) -> T? { v.flatMap(f) }
        let core = unwrap(parsed[0]) { if case .core(let c) = $0 { return c }; return nil }
        let radio = unwrap(parsed[2]) { if case .radio(let c) = $0 { return c }; return nil }
        let p26 = unwrap(parsed[4]) { if case .packets(let c) = $0 { return c }; return nil }
        let p30 = unwrap(parsed[5]) { if case .packets(let c) = $0 { return c }; return nil }
        let fix = Fix(lat: 50.8503396, lon: 4.3517103, accM: 7.5)
        let m = s["merged"]!.array!
        let r26 = try #require(RfStats.mergeSample(core: core, radio: radio, packets: p26, fix: fix, atISO: "2026-11-28T10:00:00.000Z", stationary: false))
        let r30 = try #require(RfStats.mergeSample(core: core, radio: radio, packets: p30, fix: fix, atISO: "2026-11-28T10:00:00.000Z", stationary: true))
        #expect(JSONValue.object(r26).stringify() == m[0]["json"]!.string!)
        #expect(JSONValue.object(r30).stringify() == m[1]["json"]!.string!)
        #expect(RfStats.mergeSample(core: core, radio: nil, packets: p26, fix: fix, atISO: "x", stationary: false) == nil)

        for c in s["due"]!.array! {
            let last = c["last"]!.object.map { RfLast(at: $0["at"]!.double!, lat: $0["lat"]!.double!, lon: $0["lon"]!.double!) }
            let f = c["fix"]!.object.map { Fix(lat: $0["lat"]!.double!, lon: $0["lon"]!.double!, accM: 0) }
            #expect(RfStats.rfSampleDue(now: c["now"]!.double!, last: last, fix: f, paused: c["paused"]!.bool!) == c["due"]!.bool!)
        }
        for c in s["resume"]!.array! {
            #expect(RfStats.resumeDelay(dueAt: c["dueAt"]!.optDouble, now: c["now"]!.double!) == c["d"]!.optDouble)
        }
        #expect(RfStats.nextSampleDelay(paused: true) == s["delay"]!["paused"]!.double!)
        #expect(RfStats.nextSampleDelay(paused: false) == s["delay"]!["moving"]!.double!)
    }

    @Test func regionReq() {
        let r = g["regionreq"]!
        for c in r["builders"]!.array! {
            let pk = c["pk"]!.string!
            let reg = (try? RegionReq.buildRegionsRequest(pk)).map { Hex.encode($0) } ?? "throws"
            let own = (try? RegionReq.buildOwnerRequest(pk)).map { Hex.encode($0) } ?? "throws"
            #expect(reg == c["regions"]!.string!, "\(pk)")
            #expect(own == c["owner"]!.string!, "\(pk)")
        }
        for c in r["regions"]!.array! {
            let got = RegionReq.parseRegionsResponse(Hex.decode(c["hex"]!.string!))
            let w = c["r"]!
            if w == .null { #expect(got == nil); continue }
            #expect(got == RegionsReply(tag: UInt32(w["tag"]!.double!), repeaterClock: UInt32(w["repeaterClock"]!.double!),
                                       regions: w["regions"]!.array!.map { $0.string! }, truncated: w["truncated"]!.bool!), "\(c["hex"]!.string!)")
        }
        for c in r["owner"]!.array! {
            let got = RegionReq.parseOwnerResponse(Hex.decode(c["hex"]!.string!))
            let w = c["r"]!
            if w == .null { #expect(got == nil); continue }
            #expect(got?.name == w["name"]!.string!)
            #expect(got.map { Double($0.tag) } == w["tag"]!.double!)
            #expect(got.map { Double($0.repeaterClock) } == w["repeaterClock"]!.double!)
        }
        for c in r["refusals"]!.array! {
            #expect(RegionReq.parseSendRefusal(Hex.decode(c["hex"]!.string!)) == c["refused"]!.bool!)
        }
        for c in r["acks"]!.array! {
            let got = RegionReq.parseSentAck(Hex.decode(c["hex"]!.string!))
            let w = c["ack"]!
            if w == .null { #expect(got == nil); continue }
            #expect(got.map { Double($0.tag) } == w["tag"]!.double! && got?.isFlood == w["isFlood"]!.bool!)
        }
    }

    @Test func schedulerScript() throws {
        let s = g["sched"]!
        let o = s["opts"]!
        let opts = SchedOpts(targetGapMs: o["targetGapMs"]!.double!, maxAsks: o["maxAsks"]!.double!,
                             forgetMs: o["forgetMs"]!.double!, bonusSnrDb: o["bonusSnrDb"]!.double!)
        var queue: [String] = []
        var targets: [String: TargetRec] = [:]
        var answered = Set<String>()
        var outstanding: [UInt32: Outstanding] = [:]
        var range = RegionSched.newSignalRange()
        for step in s["steps"]!.array! {
            let op = step["op"]!.array!
            let name = op[0].string!
            let res = step["result"]!
            let label = op.map { $0.jsString }.joined(separator: " ")
            switch name {
            case "enqueue":
                let snapshot = answered
                let v = RegionSched.enqueue(&queue, op[1].string!, answered: { snapshot.contains($0) }, targets: &targets,
                                            now: op[2].double!, opts: opts, snr: op[3].optDouble)
                #expect(v.rawValue == res.string!, "\(label)")
            case "due":
                #expect(RegionSched.dueToSend(queue, now: op[1].double!, lastSentAt: op[2].optDouble, busy: op[3].bool!, askGapMs: op[4].double!) == res.bool!, "\(label)")
            case "take":
                let snapshot = answered
                #expect(RegionSched.takeNext(&queue, answered: { snapshot.contains($0) }) == res.optString, "\(label)")
            case "asked":
                RegionSched.markAsked(&targets, op[1].string!, op[2].double!, snr: op[3].optDouble)
            case "register":
                RegionSched.registerOutstanding(&outstanding, tag: UInt32(op[1].double!), target: op[2].string!, now: op[3].double!,
                                                snr: op[4].optDouble, rssi: op[5].optInt)
            case "match":
                let parsed = RegionsReply(tag: UInt32(op[1].double!), repeaterClock: 7, regions: op[2].string!.components(separatedBy: ","), truncated: false)
                let m = RegionSched.matchOutstanding(&outstanding, parsed)
                if res == .null { #expect(m == nil, "\(label)") } else {
                    #expect(m?.target == res["target"]!.string! && m?.regions == res["regions"]!.array!.map { $0.string! }, "\(label)")
                    #expect(m?.snr == res["snr"]!.optDouble && m?.rssi == res["rssi"]!.optInt && m?.repeaterClock == 7)
                }
            case "answer":
                RegionSched.markAnswered(&answered, &queue, op[1].string!)
            case "prune":
                let dropped = RegionSched.pruneOutstanding(&outstanding, now: op[1].double!)
                for d in dropped { RegionSched.noteSignal(&range, snr: d.snr, rssi: d.rssi) }
                #expect(dropped.map { $0.target } == res.array!.map { $0["target"]!.string! }, "\(label)")
            default:
                Issue.record("unknown op \(name)")
            }
            #expect(queue == step["queue"]!.array!.map { $0.string! }, "queue after \(label)")
            #expect(answered.sorted() == step["answered"]!.array!.map { $0.string! }, "answered after \(label)")
            #expect(outstanding.keys.sorted().map(Double.init) == step["outstanding"]!.array!.map { $0.double! }, "outstanding after \(label)")
            let wt = step["targets"]!.object!
            #expect(Set(targets.keys) == Set(wt.keys), "targets after \(label)")
            for (k, w) in wt.pairs {
                let t = try #require(targets[k])
                #expect(t.attempts == w["attempts"]!.int!, "\(k) attempts after \(label)")
                #expect(t.lastAskedAt == w["lastAskedAt"]!.optDouble, "\(k) lastAskedAt after \(label)")
                #expect(t.lastHeardAt == w["lastHeardAt"]!.double!, "\(k) lastHeardAt after \(label)")
                #expect(t.bestAskSnr == w["bestAskSnr"]!.optDouble, "\(k) bestAskSnr after \(label)")
                #expect(t.bonusUsed == w["bonusUsed"]!.bool!, "\(k) bonusUsed after \(label)")
            }
        }
        RegionSched.noteSignal(&range, snr: -3.5, rssi: nil)
        RegionSched.noteSignal(&range, snr: nil, rssi: -95)
        let wr = s["range"]!
        #expect(range.n == wr["n"]!.int! && range.rssiMin == wr["rssiMin"]!.optInt && range.rssiMax == wr["rssiMax"]!.optInt)
        #expect(range.snrMin == wr["snrMin"]!.optDouble && range.snrMax == wr["snrMax"]!.optDouble)
    }

    @Test func askNext() {
        let a = g["asknext"]!
        let ctx = AskNext.AskCtx(regionsOn: true, namesOn: true, regionsAnswered: ["R"], nameWanted: ["N", "R", "D"], named: ["D": "x"])
        for c in a["kinds"]!.array! {
            #expect(AskNext.nextAskKind(ctx, c["t"]!.string!)?.rawValue == c["k"]!.optString)
        }
        var off = ctx
        off.namesOn = false
        for c in a["kindsOff"]!.array! {
            #expect(AskNext.nextAskKind(off, c["t"]!.string!)?.rawValue == c["k"]!.optString)
        }
        var q = ["N", "R", "D", "Z"]
        for t in ["N", "R", "D"] { AskNext.settle(&q, ctx, t) }
        #expect(q == a["queueAfterSettle"]!.array!.map { $0.string! })
        #expect(AskNext.settled(off)("R") && !AskNext.settled(ctx)("N"))
    }

    @Test func contactPath() {
        let c = g["contact"]!
        for r in c["replies"]!.array! {
            let got = ContactPath.parseContactReply(Hex.decode(r["hex"]!.string!))
            let w = r["r"]!
            switch got {
            case nil: #expect(w == .null)
            case .notFound?: #expect(w["found"]!.bool! == false)
            case .found(let len, let raw)?:
                #expect(w["found"]!.bool! && Int(len) == w["outPathLen"]!.int! && Hex.encode(raw) == w["raw"]!.string!)
            }
            #expect(ContactPath.needsPathOverride(got) == r["needs"]!.bool!)
        }
        let pk = "a1".repeated(16) + "b2c3d4e5".repeated(4)
        let gets = c["get"]!.array!.map { $0.string! }
        #expect(gets[0] == Hex.encode(try! ContactPath.buildGetContactByKey(pk)))
        #expect(gets[1] == "throws" && (try? ContactPath.buildGetContactByKey("xyz")) == nil)
        let raw = Hex.decode(c["replies"]![0]!["hex"]!.string!)
        #expect(Hex.encode(ContactPath.buildOverrideFrame(raw)) == c["override"]!.string!)
        #expect(Hex.encode(ContactPath.buildRestoreFrame(raw)) == c["restore"]!.string!)
        #expect(ContactPath.encodePendingRestore(self: " " + pk.uppercased(), target: pk, raw: raw) == c["pending"]!.string!)
        for d in c["decodes"]!.array! {
            let got = ContactPath.decodePendingRestore(d["json"]!.string!)
            let w = d["d"]!
            if w == .null { #expect(got == nil, "\(d["json"]!.string!)"); continue }
            #expect(got?.selfPubkey == w["self"]!.string! && got?.target == w["target"]!.string! && got.map { Hex.encode($0.raw) } == w["raw"]!.string!)
        }
        #expect(ContactPath.decodePendingRestore(nil) == nil)
    }

    @Test func signFrames() throws {
        let s = g["sign"]!
        let data = Bytes((0..<300).map { UInt8($0 & 0xff) })
        #expect(try CompanionSign.signDataFrames(data).map { Hex.encode($0) } == s["frames300"]!.array!.map { $0.string! })
        #expect(try CompanionSign.signDataFrames(Array(data[0..<5]), chunk: 2).map { Hex.encode($0) } == s["frames5by2"]!.array!.map { $0.string! })
        for c in s["start"]!.array! {
            #expect(CompanionSign.parseSignStart(Hex.decode(c["hex"]!.string!)).map(Double.init) == c["maxLen"]!.optDouble)
        }
        for c in s["signature"]!.array! {
            #expect(CompanionSign.parseSignature(Hex.decode(c["hex"]!.string!)).map { Hex.encode($0) } == c["sig"]!.optString)
        }
    }

    @Test func regionsRows() {
        let r = g["rows"]!
        let answers = r["answers"]!.array!.map {
            RegionAnswer(target: $0["target"]!.string!, regions: $0["regions"]!.array!.map { $0.string! },
                         truncated: $0["truncated"]!.bool!, at: 0, name: $0["name"]?.string)
        }
        let rows = RegionsView.rows(answers)
        let want = r["rows"]!.array!
        #expect(rows.count == want.count)
        for (got, w) in zip(rows, want) {
            #expect(got.target == w["target"]!.string! && got.name == w["name"]!.string!)
            #expect(got.regions == w["regions"]!.array!.map { $0.string! })
            #expect(got.unscoped == w["unscoped"]!.bool! && got.declaresNothing == w["declaresNothing"]!.bool! && got.truncated == w["truncated"]!.bool!)
        }
        #expect(RegionsView.rows([]).isEmpty && r["empty"]!.array!.isEmpty)
    }
}

private extension String {
    func repeated(_ n: Int) -> String { String(repeating: self, count: n) }
}
