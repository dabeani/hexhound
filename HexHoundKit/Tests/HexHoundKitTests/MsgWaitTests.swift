import Testing
@testable import HexHoundKit

@Suite("MsgWait")
struct MsgWaitTests {
    @Test func channelMessageSwallowsItsPush() {
        var s = MsgWait()
        s.noteChannelPacket(hash: "h1", own: false, now: 1000)
        #expect(s.onMessageWaiting(now: 1100) == .channel)
        #expect(s.onMessageWaiting(now: 1200) == .message)
        #expect(s.count == 1)
    }

    @Test func rebroadcastAndOwnPingExpectNothing() {
        var s = MsgWait()
        s.noteChannelPacket(hash: "h1", own: false, now: 0)
        s.noteChannelPacket(hash: "h1", own: false, now: 10) // re-broadcast
        s.noteChannelPacket(hash: "mine", own: true, now: 20)
        #expect(s.onMessageWaiting(now: 30) == .channel)
        #expect(s.onMessageWaiting(now: 40) == .message)
    }

    @Test func staleExpectationDoesNotSwallow() {
        var s = MsgWait()
        s.noteChannelPacket(hash: "h", own: false, now: 0)
        #expect(s.onMessageWaiting(now: 2001) == .message)
        s.clearCount()
        #expect(s.count == 0)
    }

    @Test func seenHashExpiresAfterTtl() {
        var s = MsgWait()
        s.noteChannelPacket(hash: "h", own: false, now: 0)
        _ = s.onMessageWaiting(now: 1)
        s.noteChannelPacket(hash: "h", own: false, now: MsgWait.seenTtlMs + 1)
        #expect(s.onMessageWaiting(now: MsgWait.seenTtlMs + 2) == .channel)
    }
}
