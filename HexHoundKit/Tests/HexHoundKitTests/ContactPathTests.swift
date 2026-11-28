import Testing
@testable import HexHoundKit

@Suite("ContactPath")
struct ContactPathTests {
    static func contact(outPathLen: UInt8) -> Bytes {
        var b = Bytes(repeating: 0x11, count: ContactPath.contactFrameLen)
        b[0] = ContactPath.respCodeContact
        b[35] = outPathLen
        return b
    }

    @Test func overrideOnlyWhenNotZeroHop() {
        #expect(ContactPath.needsPathOverride(ContactPath.parseContactReply(Self.contact(outPathLen: 0xff))))
        #expect(!ContactPath.needsPathOverride(ContactPath.parseContactReply(Self.contact(outPathLen: 0))))
        #expect(!ContactPath.needsPathOverride(.notFound))
        #expect(!ContactPath.needsPathOverride(nil))
    }

    @Test func overrideAndRestoreKeepEveryOtherByte() {
        let raw = Self.contact(outPathLen: 3)
        let o = ContactPath.buildOverrideFrame(raw)
        let r = ContactPath.buildRestoreFrame(raw)
        #expect(o[0] == 9 && o[35] == 0 && Array(o[36...]) == Array(raw[36...]))
        #expect(r[0] == 9 && Array(r[1...]) == Array(raw[1...]))
    }

    @Test func pendingRestoreRoundTrip() {
        let raw = Self.contact(outPathLen: 3)
        let s = ContactPath.encodePendingRestore(self: "AA", target: "BB", raw: raw)
        #expect(ContactPath.decodePendingRestore(s) == PendingRestore(selfPubkey: "aa", target: "bb", raw: raw))
        #expect(ContactPath.decodePendingRestore("{}") == nil)
    }

    @Test func rejectsUnexpectedErrorsAndShortFrames() {
        #expect(ContactPath.parseContactReply([1, 2]) == .notFound)
        #expect(ContactPath.parseContactReply([1, 5]) == nil)
        #expect(ContactPath.parseContactReply(Array(Self.contact(outPathLen: 0).prefix(147))) == nil)
        #expect(ContactPath.parseContactReply([]) == nil)
    }
}
