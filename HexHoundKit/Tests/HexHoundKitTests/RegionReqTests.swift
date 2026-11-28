import Testing
@testable import HexHoundKit

@Suite("RegionReq")
struct RegionReqTests {
    static let pk = String(repeating: "ab", count: 32)

    @Test func paddingIsTrimmedFromTheLastName() {
        let f: Bytes = [0x8c, 0] + Bytes.le32(9) + Bytes.le32(1) + Bytes("be,belml".utf8) + [0, 0, 0]
        #expect(RegionReq.parseRegionsResponse(f)?.regions == ["be", "belml"])
    }

    @Test func truncationCountsBytesNotCharacters() {
        // 70 × "é" is 70 characters but 140 bytes: over the 139-byte floor.
        let f: Bytes = [0x8c, 0] + Bytes.le32(1) + Bytes.le32(1) + Bytes(String(repeating: "é", count: 70).utf8)
        #expect(RegionReq.parseRegionsResponse(f)?.truncated == true)
    }

    @Test func requestLayoutAndValidation() throws {
        let r = try RegionReq.buildRegionsRequest(Self.pk)
        #expect(r.count == 35 && r[0] == 57 && r[33] == 1 && r[34] == 0)
        #expect(try RegionReq.buildOwnerRequest(Self.pk)[33] == 2)
        #expect(throws: RegionReqError.self) { try RegionReq.buildRegionsRequest("abc") }
    }

    @Test func ackAndRefusal() {
        #expect(RegionReq.parseSentAck([6, 1] + Bytes.le32(42)) == SentAck(tag: 42, isFlood: true))
        #expect(RegionReq.parseSentAck([6, 0, 1]) == nil)
        #expect(RegionReq.parseSendRefusal([1, 3]))
        #expect(!RegionReq.parseSendRefusal([1, 2]))
    }
}
