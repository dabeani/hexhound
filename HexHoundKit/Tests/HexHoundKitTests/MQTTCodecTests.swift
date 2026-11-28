import Testing
@testable import HexHoundKit

@Suite("MQTT codec")
struct MQTTCodecTests {
    @Test func remainingLengthVarint() {
        #expect(MQTTCodec.remainingLength(0) == [0])
        #expect(MQTTCodec.remainingLength(127) == [0x7f])
        #expect(MQTTCodec.remainingLength(128) == [0x80, 0x01])
        #expect(MQTTCodec.remainingLength(16383) == [0xff, 0x7f])
        #expect(MQTTCodec.remainingLength(16384) == [0x80, 0x80, 0x01])
        #expect(MQTTCodec.remainingLength(268_435_455) == [0xff, 0xff, 0xff, 0x7f])
    }

    @Test func connectOmitsEmptyCredentials() {
        let b = MQTTCodec.connect(clientId: "c", username: "", password: "", keepalive: 60, clean: true)
        #expect(b[9] == 0x02) // flags: clean only
        let u = MQTTCodec.connect(clientId: "c", username: "u", password: "p", keepalive: 60, clean: true)
        #expect(u[9] == 0xc2)
    }

    @Test func decoderHandlesSplitAndPackedPackets() throws {
        var d = MQTTStreamDecoder()
        // CONNACK split over two messages, then PUBACK + PINGRESP packed in one.
        #expect(try d.feed([0x20]).isEmpty)
        #expect(try d.feed([0x02, 0x00]).isEmpty)
        #expect(try d.feed([0x00]) == [.connack(sessionPresent: false, returnCode: 0)])
        #expect(try d.feed([0x40, 0x02, 0x01, 0x2c, 0xd0, 0x00]) == [.puback(id: 300), .pingresp])
        #expect(try d.feed([0x20, 0x02, 0x01, 0x05]) == [.connack(sessionPresent: true, returnCode: 5)])
    }

    @Test func decoderHandlesLongRemainingLength() throws {
        var d = MQTTStreamDecoder()
        let pub = MQTTCodec.publish(topic: "t", payload: Bytes(repeating: 1, count: 500), qos: 0, packetId: nil)
        #expect(try d.feed(Bytes(pub.prefix(3))).isEmpty)
        #expect(try d.feed(Bytes(pub.dropFirst(3))) == [.other(type: 3)])
    }

    @Test func decoderRejectsMalformedLength() {
        var d = MQTTStreamDecoder()
        #expect(throws: MQTTCodecError.self) { _ = try d.feed([0x30, 0xff, 0xff, 0xff, 0xff, 0x01]) }
    }

    @Test func refusalReasons() {
        #expect(MQTTCodec.connackReason(4) == "Bad username or password")
        #expect(MQTTCodec.connackReason(5) == "Not authorized")
    }
}
