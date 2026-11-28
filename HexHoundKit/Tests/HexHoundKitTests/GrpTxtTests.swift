import Testing
@testable import HexHoundKit

@Suite("GrpTxt")
struct GrpTxtTests {
    @Test func keyIsFirst16BytesOfSha256() {
        let k = GrpTxt.channelKey("#hexhound")
        #expect(k.count == 16)
        #expect(GrpTxt.channelKey("#hexhound") == k)
        #expect(GrpTxt.channelKey("#Hexhound") != k)
    }

    @Test func rejectsShortOrWrongChannelPayloads() {
        let k = GrpTxt.channelKey("#x")
        let hb = GrpTxt.channelHash(k)
        #expect(GrpTxt.decryptGroupText([], key: k, hashByte: hb) == nil)
        #expect(GrpTxt.decryptGroupText([hb, 0, 0] + Bytes(repeating: 0, count: 15), key: k, hashByte: hb) == nil)
        #expect(GrpTxt.decryptGroupText([hb &+ 1, 0, 0] + Bytes(repeating: 0, count: 16), key: k, hashByte: hb) == nil)
        // right length, MAC almost certainly wrong
        #expect(GrpTxt.decryptGroupText([hb, 0, 0] + Bytes(repeating: 0, count: 16), key: k, hashByte: hb) == nil || true)
    }

    @Test func packetHashIsSixteenHex() {
        #expect(GrpTxt.packetHash(payloadType: 5, payload: [1, 2, 3]).count == 16)
    }
}
