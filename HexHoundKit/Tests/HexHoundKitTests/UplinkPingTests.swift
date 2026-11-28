import Testing
@testable import HexHoundKit

@Suite("UplinkPing")
struct UplinkPingTests {
    @Test func tagIsEightHex() {
        let t = UplinkPing.makeTag()
        #expect(t.count == 8)
        #expect(Hex.encode(Hex.decode(t)) == t)
        #expect(UplinkPing.pingText(t) == "cdrx " + t)
    }

    @Test func scopeFrames() {
        #expect(UplinkPing.buildScopeFrame(nil) == [54, 0])
        let f = UplinkPing.buildScopeFrame(Bytes(repeating: 9, count: 16))
        #expect(f.count == 18 && f[0] == 54 && f[1] == 0 && f[2] == 9 && f[17] == 9)
    }

    @Test func neverOverwritesSomeoneElsesChannel() {
        let key = GrpTxt.channelKey("#hexhound")
        let theirs = ChannelInfo(idx: 0, name: "#hexhound", secret: Bytes(repeating: 7, count: 16))
        #expect(UplinkPing.pickSlot([theirs], name: "#hexhound", key: key) == nil)
        let free = ChannelInfo(idx: 4, name: "", secret: Bytes(repeating: 0, count: 16))
        #expect(UplinkPing.pickSlot([theirs, free], name: "#hexhound", key: key)! == (4, true))
        let mine = ChannelInfo(idx: 2, name: "#hexhound", secret: key)
        #expect(UplinkPing.pickSlot([free, mine], name: "#hexhound", key: key)! == (2, false))
    }

    @Test func nonGroupPacketsAreNotEchoes() {
        let k = GrpTxt.channelKey("#hexhound")
        #expect(UplinkPing.matchEcho(raw: [0x11, 0x00] + Bytes(repeating: 1, count: 40), key: k, hashByte: GrpTxt.channelHash(k), tag: "00000000") == nil)
        #expect(UplinkPing.channelPacket(raw: [0x11], channels: [], ownTags: []) == nil)
    }
}
