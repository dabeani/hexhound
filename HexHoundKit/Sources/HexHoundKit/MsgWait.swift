// "A direct message is waiting on the companion" — Swift port of src/msgwait.js. The
// PUSH_CODE_MSG_WAITING (0x83) push is one byte with no type or sender, so a channel
// message cannot be told from a direct message by the push itself — only by what came
// just before it. Firmware facts this relies on:
//   - every received packet is logged as 0x88 BEFORE it is processed (Dispatcher.cpp:199)
//   - a GRP_TXT is queued only the first time its hash is seen (Mesh.cpp:233)
//   - our own flood is marked seen when sent (Mesh.cpp:651): no 0x83 for our echoes
//   - every queued channel message sends one 0x83 (companion_radio/MyMesh.cpp:570-575)
// So each FIRST copy of a channel message not sent by us expects exactly one 0x83, which
// is swallowed; what is left is direct messages (and room posts). Nothing is fetched:
// CMD_SYNC_NEXT_MESSAGE would take messages away from the MeshCore app.

public enum MsgKind: Equatable, Sendable { case channel, message }

public struct MsgWait: Equatable, Sendable {
    /// The 0x83 is written in the same firmware call as the 0x88 before it; the window
    /// only covers BLE and scheduling, short so a missed expectation swallows little.
    public static let matchWindowMs: Millis = 2000
    /// Re-broadcasts of one flood arrive within seconds; this only has to outlast them.
    public static let seenTtlMs: Millis = 10 * 60000

    public private(set) var seen: [String: Millis] = [:]
    public private(set) var expect: [Millis] = []
    public private(set) var count = 0

    public init() {}

    /// Records one channel packet (on a channel the companion has) from the RX log.
    public mutating func noteChannelPacket(hash: String, own: Bool, now: Millis) {
        seen = seen.filter { now - $0.value <= MsgWait.seenTtlMs }
        if seen[hash] != nil { return }
        seen[hash] = now
        if !own { expect.append(now) }
    }

    /// Classifies one 0x83: channel when it belongs to a channel message noted just
    /// before it, message otherwise (counted).
    public mutating func onMessageWaiting(now: Millis) -> MsgKind {
        while let f = expect.first, now - f > MsgWait.matchWindowMs { expect.removeFirst() }
        if !expect.isEmpty { expect.removeFirst(); return .channel }
        count += 1
        return .message
    }

    public mutating func clearCount() { count = 0 }
}
