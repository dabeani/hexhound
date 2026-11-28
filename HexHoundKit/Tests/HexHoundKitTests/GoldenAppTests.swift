// Deployment, uplink health + log header, monitor, recent list, catch-up, background,
// account card, name picking, versions and the link message against the JS modules'
// own answers.
import Testing
import Foundation
@testable import HexHoundKit

@MainActor
@Suite("golden: app")
struct GoldenAppTests {
    let g = Golden.section("app")

    func cfg(_ v: JSONValue?) throws -> Config? {
        switch v?.string {
        case "on": return try ConfigLoader.normalize(.object(JSONObject([("mqttUrl", "wss://b/ws")])))
        case "off":
            return try ConfigLoader.normalize(.object(JSONObject([("mqttUrl", "wss://b/ws"), ("regionDiscovery", false),
                                                                    ("nodeNames", false), ("uplinkPing", true)])))
        default: return nil
        }
    }

    @Test func uplink() throws {
        let u = g["uplink"]!
        for c in u["states"]!.array! {
            #expect(Uplink.uplinkState(hasConfig: c["hasConfig"]!.bool!, hasPublisher: c["hasPublisher"]!.bool!,
                                       brokerState: c["brokerState"]!.string!).rawValue == c["out"]!.string!)
        }
        for c in u["warnings"]!.array! {
            let s = UplinkStateName(rawValue: c["s"]!.string!)!
            #expect(Uplink.uplinkWarning(s, connected: c["connected"]!.bool!) == c["out"]!.optString)
        }
        for c in u["pushes"]!.array! {
            let o = Uplink.pushOutcome(uplink: UplinkStateName(rawValue: c["uplink"]!.string!)!, pending: c["pending"]!.int!,
                                       published: c["published"]!.int!, held: c["held"]!.bool!)
            let w = c["out"]!
            #expect(o.message == w["message"]!.string!)
            #expect(o.level.rawValue == w["level"]!.string!)
            #expect(o.reconnect == w["reconnect"]!.bool!)
            #expect(o.reloadConfig == w["reloadConfig"]!.bool!)
        }
        for c in u["inert"]!.array! {
            #expect(Uplink.regionInertReason(config: try cfg(c["config"]), supported: c["supported"]!.bool!,
                                             fwVer: c["fwVer"]!.optInt) == c["out"]!.optString)
        }
        for c in u["headers"]!.array! {
            let i = c["info"]!
            func range(_ r: JSONValue?) -> LogSignalRange? {
                guard let r else { return nil }
                return LogSignalRange(n: r["n"]!.int!, rssiMin: r["rssiMin"]!.optInt, rssiMax: r["rssiMax"]!.optInt,
                                      snrMin: r["snrMin"]!.optDouble, snrMax: r["snrMax"]!.optDouble)
            }
            var info = LogHeaderInfo(version: i["version"]!.string!, nowISO: i["nowISO"]!.string!, config: try cfg(i["config"]),
                                     fwVer: i["fwVer"]!.optInt, regionsSupported: i["regionsSupported"]!.bool!,
                                     companionName: i["companionName"]!.string!, companionPubkey: i["companionPubkey"]!.string!,
                                     uplink: i["uplink"]!.string!, pending: i["pending"]!.int!, lineCount: i["lineCount"]!.int!,
                                     lineCap: i["lineCap"]?.optInt)
            if let p = i["pathResolve"] { info.pathResolve = .init(attempted: p["attempted"]!.int!, resolved: p["resolved"]!.int!) }
            if let a = i["asks"] {
                var x = Uplink.LogAsks()
                x.heard = a["heard"]!.int!; x.seen = a["seen"]!.int!; x.asks = a["asks"]!.int!; x.replies = a["replies"]!.int!
                x.answered = a["answered"]!.int!; x.queue = a["queue"]!.int!; x.outstanding = a["outstanding"]!.int!
                x.flooded = a["flooded"]!.int!; x.refused = a["refused"]!.int!; x.unmatched = a["unmatched"]!.int!
                x.dropped = a["dropped"]!.int!; x.capped = a["capped"]!.int!; x.bonus = a["bonus"]!.int!
                x.sigAnswered = range(a["sigAnswered"]); x.sigSilent = range(a["sigSilent"])
                info.asks = x
            }
            if let p = i["ping"] {
                info.ping = .init(status: p["status"]!.string!, sent: p["sent"]!.int!, echoed: p["echoed"]!.int!, failed: p["failed"]!.int!)
            }
            if let n = i["names"] {
                var x = Uplink.LogNames()
                x.wanted = n["wanted"]!.int!; x.named = n["named"]!.int!; x.asks = n["asks"]!.int!
                x.replies = n["replies"]!.int!; x.dropped = n["dropped"]!.int!; x.flooded = n["flooded"]!.int!
                info.names = x
            }
            #expect(Uplink.buildLogHeader(info, title: "HexHound debug log") == c["out"]!.string!)
        }
    }

    @Test func monitor() {
        let m = g["monitor"]!
        for c in m["cases"]!.array! {
            let d = Monitor.discoverDecision(now: c["now"]!.double!, lastHeardAt: c["lastHeardAt"]!.optDouble,
                                             lastFireAt: c["lastFireAt"]!.double!, paused: c["paused"]!.bool!, linkUp: c["linkUp"]!.bool!)
            #expect(d.fire == c["out"]!["fire"]!.bool!)
            #expect(d.state.rawValue == c["out"]!["state"]!.string!)
            #expect(d.secs == c["out"]!["secs"]!.int!)
        }
        for c in m["pct"]!.array! { #expect(Monitor.snrToPct(c["snr"]!.optDouble) == c["out"]!.double!) }
        for c in m["peak"]!.array! {
            #expect(Monitor.decayPeak(c["p"]!.double!, c["t"]!.double!, dtMs: c["dt"]!.double!) == c["out"]!.double!)
        }
        let p = m["prune"]!
        #expect(Monitor.pruneTimestamps(p["times"]!.array!.map { $0.double! }, now: p["now"]!.double!) == p["out"]!.array!.map { $0.double! })
        for c in m["edges"]!.array! {
            #expect(Monitor.linkTransition(prevQuiet: c["q"]!.bool!, linkUp: c["u"]!.bool!)?.rawValue == c["out"]!.optString)
        }
        for c in m["down"]!.array! {
            #expect(Monitor.linkDownWarning(downAt: c["d"]!.optDouble, now: c["n"]!.double!) == c["out"]!.string!)
        }
    }

    @Test func recent() {
        let r = g["recent"]!
        var list: [HeardEntry] = []
        var keys: [String] = []
        for (i, s) in r["seq"]!.array!.enumerated() {
            let rec = Reception(key: s["key"]!.string!, keylen: s["keylen"]!.int!, snr: s["snr"]!.optDouble, rssi: s["rssi"]!.optInt,
                                src: HeardSource(rawValue: s["src"]!.string!)!, now: s["now"]!.double!)
            list = Recent.upsertHeard(list, rec, max: 3)
            let want = r["lists"]![i]!.array!
            #expect(list.count == want.count)
            for (e, w) in zip(list, want) {
                #expect(e.key == w["key"]!.string!)
                #expect(e.keylen == w["keylen"]!.int!)
                #expect(e.count == w["count"]!.int!)
                #expect(e.snr == w["snr"]!.optDouble)
                #expect(e.rssi == w["rssi"]!.optInt)
                #expect(e.src.rawValue == w["src"]!.string!)
                #expect(e.last == w["last"]!.double!)
            }
            Recent.addNodeKey(&keys, rec.key)
            #expect(keys == r["keySteps"]![i]!.array!.map { $0.string! })
        }
        for c in r["same"]!.array! { #expect(Recent.sameNode(c["a"]!.string!, c["b"]!.string!) == c["out"]!.bool!) }
    }

    @Test func catchup() {
        for c in g["catchup"]!.array! {
            let s = c["s"]!
            let p = CatchUp.plan(now: s["now"]!.double!, lastTickAt: s["lastTickAt"]!.optDouble, lastDrainAt: s["lastDrainAt"]!.optDouble,
                                 rfDueAt: s["rfDueAt"]!.optDouble, publisherDown: s["publisherDown"]!.bool!, lastKickAt: s["lastKickAt"]!.optDouble)
            let w = c["out"]!
            #expect(p == CatchUpPlan(tick: w["tick"]!.bool!, drain: w["drain"]!.bool!, rf: w["rf"]!.bool!, reconnect: w["reconnect"]!.bool!))
        }
    }

    @Test func background() {
        let b = g["background"]!
        for c in b["fixes"]!.array! {
            let f = c["fix"]!
            let fix = f == .null ? nil : Fix(lat: f["lat"]!.double!, lon: f["lon"]!.double!, accM: f["acc_m"]!.double!, at: f["at"]?.optDouble)
            #expect((Background.usableFix(fix, now: c["now"]!.double!, hidden: c["hidden"]!.bool!) != nil) == c["out"]!.bool!)
        }
        for c in b["spells"]!.array! {
            let s = c["spell"]!
            let spell = s == .null ? nil : Background.Spell(since: s["since"]!.double!, saved: s["saved"]!.int!, skipped: s["skipped"]!.int!)
            let got = Background.endSpell(spell, now: c["now"]!.double!)
            let w = c["out"]!
            if w == .null { #expect(got == nil) } else {
                #expect(got == Background.SpellReport(ms: w["ms"]!.double!, saved: w["saved"]!.int!, skipped: w["skipped"]!.int!))
            }
        }
    }

    @Test func accountCard() {
        for c in g["account"]!.array! {
            let l = c["link"]!
            let comps = c["companions"]!.array!.map { LinkedCompanion(pubkey: $0["pubkey"]!.string!, name: $0["name"]!.string!) }
            let v = AccountView.view(enabled: c["enabled"]!.bool!, loggedIn: c["loggedIn"]!.bool!, displayName: c["displayName"]!.string!,
                                     companions: comps, connectedPubkey: c["connectedPubkey"]!.string!,
                                     link: LinkState(pubkey: l["pubkey"]!.string!, name: l["name"]!.string!,
                                                     status: LinkStatus(rawValue: l["status"]!.string!)!, reason: l["reason"]!.string!),
                                     holding: c["holding"]!.bool!, pending: c["pending"]!.int!)
            let w = c["out"]!
            #expect(v.visible == w["visible"]!.bool!)
            #expect(v.mode.rawValue == w["mode"]!.string!)
            #expect(v.who == w["who"]!.string!)
            #expect(v.linkText == w["linkText"]!.string!)
            #expect(v.showRetry == w["showRetry"]!.bool!)
            #expect(v.holdText == w["holdText"]!.string!)
            let rows = w["rows"]!.array!
            #expect(v.rows.count == rows.count)
            for (r, x) in zip(v.rows, rows) {
                #expect(r == AccountRow(label: x["label"]!.string!, short: x["short"]!.string!, connected: x["connected"]!.bool!))
            }
        }
    }

    @Test func names() {
        let n = g["names"]!
        for c in n["pick"]!.array! {
            let got = NamesSupport.pickForwarder(c["nodes"], prefix: c["prefix"]!.string!)
            #expect(got.pubkey == c["out"]!["pubkey"]!.string!)
            #expect(got.name == c["out"]!["name"]!.string!)
        }
        for c in n["pathHash"]!.array! { #expect(NamesSupport.isPathHash(c["k"]!.string!) == c["out"]!.bool!) }
    }

    @Test func linkMessage() {
        for c in g["links"]!.array! {
            #expect(Hex.encode(AccountSupport.linkMessage(host: c["host"]!.string!, challenge: c["challenge"]!.string!)) == c["hex"]!.string!)
        }
    }
}
