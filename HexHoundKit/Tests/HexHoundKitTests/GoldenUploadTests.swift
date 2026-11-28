// The MQTT payload contract and MQTT packet bytes against the JS publisher and
// mqtt-packet.
import Testing
@testable import HexHoundKit

@Suite("golden: upload")
@MainActor
struct GoldenUploadTests {
    let g = Golden.section("upload")

    @Test func payloadsAreByteIdentical() {
        let cases = g["payloads"]!.array!
        #expect(cases.count >= 20)
        for c in cases {
            let rec = c["rec"]!.object!
            let name = c["name"]!.string!
            let pk = String(repeating: "a1", count: 32)
            #expect(Publisher.topicFor(pk, rec) == c["topic"]!.string!)
            #expect(JSONValue.object(Publisher.payloadFor(pk, rec, name: name)).stringify() == c["json"]!.string!,
                    "\(JSONValue.object(rec).stringify()) name=\(name)")
        }
    }

    @Test func stampRecord() {
        let rec = JSONObject([("rx_at", "t"), ("raw", "00")])
        for c in g["stamps"]!.array! {
            let out = Drain.stampRecord(rec, pubkey: c["pk"]!.string!, name: c["name"]!.string!)
            #expect(JSONValue.object(out).stringify() == c["out"]!.string!)
        }
    }

    @Test func rfLogRecord() {
        for c in g["rflog"]!.array! {
            let a = c["args"]!
            let hk: HeardKey? = a["hk"]! == .null ? nil
                : HeardKey(heardKey: a["hk"]!["heardKey"]!.string!, heardKeyLen: a["hk"]!["heardKeyLen"]!.int!, src: .rxlog)
            let fix: Fix? = a["fix"]! == .null ? nil
                : Fix(lat: a["fix"]!["lat"]!.double!, lon: a["fix"]!["lon"]!.double!, accM: a["fix"]!["acc_m"]!.double!)
            let out = Capture.buildRfLogRecord(hk: hk, fullRfLog: a["fullRfLog"]!.bool!, rawHex: a["rawHex"]!.string!,
                                               snr: a["snr"]!.double!, rssi: a["rssi"]!.int!, fix: fix,
                                               captureAllowed: a["captureAllowed"]!.bool!, nowISO: a["nowISO"]!.string!)
            #expect((out.map { JSONValue.object($0).stringify() } ?? "null") == c["out"]!.string!)
        }
    }

    @Test func mqttPacketsMatchMqttJs() {
        let m = g["mqtt"]!
        for c in m["connect"]!.array! {
            let b = MQTTCodec.connect(clientId: c["clientId"]!.string!, username: c["username"]!.string!,
                                      password: c["password"]!.string!, keepalive: Publisher.keepaliveSecs, clean: true)
            #expect(Hex.encode(b) == c["hex"]!.string!)
        }
        for c in m["publish"]!.array! {
            let b = MQTTCodec.publish(topic: c["topic"]!.string!, payload: Array(c["payload"]!.string!.utf8), qos: 1,
                                      packetId: UInt16(c["id"]!.int!))
            #expect(Hex.encode(b) == c["hex"]!.string!)
        }
        #expect(Hex.encode(MQTTCodec.pingreq()) == m["pingreq"]!.string!)
        #expect(Hex.encode(MQTTCodec.disconnect()) == m["disconnect"]!.string!)
    }
}
