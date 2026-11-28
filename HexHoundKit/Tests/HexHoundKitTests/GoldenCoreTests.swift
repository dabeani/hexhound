// Packet parsing, the capture rule, frames, JSON formatting, config and motion against
// the reference vectors.
import Testing
import Foundation
@testable import HexHoundKit

@Suite("golden: core")
struct GoldenCoreTests {
    let g = Golden.section("core")

    @Test func packetsAndHeardKey() throws {
        for c in g["packets"]!.array! {
            let hex = c["hex"]!.string!
            let pkt = MeshPacket.parse(Hex.decode(hex))
            let want = c["pkt"]!
            if want == .null {
                #expect(pkt == nil, "\(hex) should not parse")
                continue
            }
            let p = try #require(pkt, "\(hex) should parse")
            #expect(p.routeType == want["routeType"]!.int!, "\(hex)")
            #expect(p.payloadType == want["payloadType"]!.int!, "\(hex)")
            #expect(p.isAdvert == want["isAdvert"]!.bool!, "\(hex)")
            #expect(p.hops == want["hops"]!.array!.map { $0.string! }, "\(hex)")
            #expect(p.advertPubkey == want["advertPubkey"]!.optString, "\(hex)")
            #expect(p.advertTs.map { Double($0) } == want["advertTs"]!.optDouble, "\(hex)")
            #expect(p.advertType == want["advertType"]!.optInt, "\(hex)")
            if let s = want["advertSig"], s != .null {
                #expect(Hex.encode(p.advertSig!.pubkey) == s["pubkey"]!.string!)
                #expect(Hex.encode(p.advertSig!.signature) == s["signature"]!.string!)
                #expect(Hex.encode(p.advertSig!.message) == s["message"]!.string!)
            } else {
                #expect(p.advertSig == nil, "\(hex)")
            }
            #expect(p.isDiscoverResp == want["isDiscoverResp"]!.bool!, "\(hex)")
            #expect(p.discoverPubkey == want["discoverPubkey"]!.optString, "\(hex)")
            #expect(p.discoverType == want["discoverType"]!.optInt, "\(hex)")

            let hk = MeshPacket.deriveHeardKey("rx", p)
            let wantHk = c["hk"]!
            if wantHk == .null {
                #expect(hk == nil, "\(hex) must not be attributed")
            } else {
                #expect(hk == HeardKey(heardKey: wantHk["heardKey"]!.string!, heardKeyLen: wantHk["heardKeyLen"]!.int!,
                                      src: HeardSource(rawValue: wantHk["src"]!.string!)!), "\(hex)")
            }
            #expect(MeshPacket.deriveHeardKey("tx", p) == nil)
        }
    }

    @Test func frames() {
        for c in g["frames"]!.array! {
            let f = Frames.parse(Hex.decode(c["hex"]!.string!))
            let want = c["f"]!
            switch f {
            case nil: #expect(want == .null)
            case .rxLog(let snr, let rssi, let raw)?:
                #expect(want["code"]!.int! == 0x88)
                #expect(snr == want["snr"]!.double!)
                #expect(rssi == want["rssi"]!.int!)
                #expect(Hex.encode(raw) == want["raw"]!.string!)
            case .other(let code, let data)?:
                #expect(Int(code) == want["code"]!.int!)
                #expect(Hex.encode(data) == want["data"]!.string!)
            }
        }
    }

    @Test func numberFormattingMatchesJSONStringify() {
        for c in g["numbers"]!.array! {
            #expect(JSONValue.number(c["x"]!.double!).stringify() == c["s"]!.string!, "\(c["x"]!.double!)")
        }
    }

    @Test func stringEscapingMatchesJSONStringify() {
        for c in g["strings"]!.array! {
            #expect(JSONValue.string(c["x"]!.string!).stringify() == c["s"]!.string!)
        }
    }

    @Test func configNormalization() throws {
        let cfg = g["configs"]!
        for c in cfg["out"]!.array! {
            let got = try ConfigLoader.normalize(c["raw"]!)
            let w = c["cfg"]!
            #expect(got.mqttUrl == w["mqttUrl"]!.string!)
            #expect(got.mqttUsername == w["mqttUsername"]!.string!)
            #expect(got.mqttPassword == w["mqttPassword"]!.string!)
            #expect(got.resolveUrl == w["resolveUrl"]!.string!)
            #expect(got.searchUrl == w["searchUrl"]!.string!)
            #expect(got.corescopeUrl == w["corescopeUrl"]!.string!)
            #expect(got.fullRfLog == w["fullRfLog"]!.bool!)
            #expect(got.rfSampler == w["rfSampler"]!.bool!)
            #expect(got.regionDiscovery == w["regionDiscovery"]!.bool!)
            #expect(got.nodeNames == w["nodeNames"]!.bool!)
            #expect(got.verifyAdverts == w["verifyAdverts"]!.bool!)
            #expect(got.regionAskGapSec == w["regionAskGapSec"]!.double!)
            #expect(got.regionTargetGapSec == w["regionTargetGapSec"]!.double!)
            #expect(got.regionMaxAsks == w["regionMaxAsks"]!.double!)
            #expect(got.regionForgetMin == w["regionForgetMin"]!.double!)
            #expect(got.regionBonusSnrDb == w["regionBonusSnrDb"]!.double!)
            #expect(got.uplinkPing == w["uplinkPing"]!.bool!)
            #expect(got.uplinkChannel == w["uplinkChannel"]!.string!)
            #expect(got.uplinkScope == w["uplinkScope"]!.string!)
            #expect(got.uplinkIntervalSec == w["uplinkIntervalSec"]!.double!)
            #expect(got.uplinkMinMoveM == w["uplinkMinMoveM"]!.double!)
            #expect(got.uplinkMaxPerHour == w["uplinkMaxPerHour"]!.double!)
            #expect(got.uplinkSkipDays == w["uplinkSkipDays"]!.double!)
            #expect(got.uplinkRegionsUrl == w["uplinkRegionsUrl"]!.string!)
        }
        for c in cfg["errors"]!.array! {
            let text = c["text"]!.string!
            do {
                _ = try ConfigLoader.parseText(text)
                #expect(c["error"]! == .null, "\(text) should fail")
            } catch let e as ConfigError {
                #expect(e.message.components(separatedBy: " — ")[0] == c["error"]!.string!, "\(text)")
            }
        }
        for c in cfg["flags"]!.array! {
            #expect(ConfigLoader.featureEnabled(nil, Feature(rawValue: c["f"]!.string!)!) == c["none"]!.bool!)
        }
    }

    @Test func motion() {
        let m = g["motion"]!
        for c in m["dist"]!.array! {
            let a = c["a"]!.array!, b = c["b"]!.array!
            let d = Motion.distanceM(LatLon(lat: a[0].double!, lon: a[1].double!), LatLon(lat: b[0].double!, lon: b[1].double!))
            #expect(abs(d - c["d"]!.double!) < 1e-6)
        }
        var s: Motion.State?
        for c in m["steps"]!.array! {
            s = Motion.update(s, Fix(lat: c["lat"]!.double!, lon: c["lon"]!.double!, accM: 5), c["t"]!.double!)
            let w = c["s"]!
            #expect(s!.paused == w["paused"]!.bool!)
            #expect(s!.anchorTime == w["anchorTime"]!.double!)
            #expect(s!.anchor.lat == w["anchor"]!["lat"]!.double!)
        }
    }

    @Test func jsonRoundTripKeepsOrder() throws {
        let v = try JSONValue.parse(#"{"b":1,"a":[true,null,"xé\n"],"c":{"z":-0.5}}"#)
        #expect(v.stringify() == #"{"b":1,"a":[true,null,"xé\n"],"c":{"z":-0.5}}"#)
    }
}
