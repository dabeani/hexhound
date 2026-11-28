// Uplink ping — Swift port of src/uplinkping.js: the bytes on the wire and the decisions
// about them. WHEN to ping is UplinkSched; the BLE round and the echo window live in the app.
//
// A ping is one channel message on a dedicated hashtag channel (#hexhound by default)
// carrying only a random tag; the position goes to CoreScope over MQTT, never over the
// mesh. Two things can then be learned:
//   echo     the companion hears a repeater re-broadcast it: the first hop says which one
//   arrival  a CoreScope observer received it, found by the packet hash (CoreScope side)
// Frame layouts verified against companion_radio/MyMesh.cpp (firmware v1.17.1).

public struct ChannelInfo: Equatable, Sendable {
    public let idx: Int
    public let name: String
    public let secret: Bytes
    public init(idx: Int, name: String, secret: Bytes) { self.idx = idx; self.name = name; self.secret = secret }
}

/// A channel slot of the companion as the message-waiting filter needs it.
public struct MsgChannel: Equatable, Sendable {
    public let idx: Int
    public let key: Bytes
    public let hashByte: UInt8
    public init(idx: Int, key: Bytes, hashByte: UInt8) { self.idx = idx; self.key = key; self.hashByte = hashByte }
}

public struct PingEcho: Equatable, Sendable {
    public let hash: String
    public let firstHop: String
    public let lastHop: String
    public let hops: Int
}

public enum UplinkPing {
    public static let cmdSendChannelTxtMsg: UInt8 = 3  // [3][txt_type 0][idx][ts u32 LE][text] → OK
    public static let cmdGetChannel: UInt8 = 31        // [31][idx] → RESP_CODE_CHANNEL_INFO | ERR
    public static let cmdSetChannel: UInt8 = 32        // [32][idx][name 32][secret 16] → OK
    public static let cmdSetFloodScope: UInt8 = 54     // [54][0][key 16] sets, [54][0] resets (fw v8+)
    public static let respCodeChannelInfo: UInt8 = 18  // [18][idx][name 32][secret 16]
    public static let scopeMinFw = 8
    static let pingPrefix = "cdrx "
    static let payloadTypeGrpData = 6

    public static func makeTag() -> String { Hex.encode(SecureRandom.bytes(4)) }

    public static func pingText(_ tag: String) -> String { pingPrefix + tag }

    public static func buildChannelMessage(idx: Int, unixTs: UInt32, text: String) -> Bytes {
        // TXT_TYPE_PLAIN (0) is the only type the firmware accepts here.
        [cmdSendChannelTxtMsg, 0, UInt8(truncatingIfNeeded: idx)] + Bytes.le32(unixTs) + Bytes(text.utf8)
    }

    /// Sets the flood-scope override to `key`, or resets it with nil. While set, the next
    /// channel message goes out as TRANSPORT_FLOOD with that region's code, and only
    /// repeaters configured for the region forward it (simple_repeater/MyMesh.cpp:440-442).
    public static func buildScopeFrame(_ key: Bytes?) -> Bytes {
        guard let key, !key.isEmpty else { return [cmdSetFloodScope, 0] }
        var out = Bytes(repeating: 0, count: 18)
        out[0] = cmdSetFloodScope
        for (i, b) in key.prefix(16).enumerated() { out[2 + i] = b }
        return out
    }

    /// RegionMap prepends '#' to a name that lacks one (helpers/RegionMap.cpp:177-185).
    public static func scopeKeyName(_ scope: String) -> String {
        let s = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        return s.hasPrefix("#") ? s : "#" + s
    }

    public static func buildGetChannel(_ idx: Int) -> Bytes { [cmdGetChannel, UInt8(truncatingIfNeeded: idx)] }

    public static func buildSetChannel(idx: Int, name: String, key: Bytes) -> Bytes {
        var out = Bytes(repeating: 0, count: 2 + 32 + 16)
        out[0] = cmdSetChannel
        out[1] = UInt8(truncatingIfNeeded: idx)
        for (i, b) in Bytes(name.utf8).prefix(31).enumerated() { out[2 + i] = b }
        for (i, b) in key.prefix(16).enumerated() { out[34 + i] = b }
        return out
    }

    public static func parseChannelInfo(_ b: Bytes?) -> ChannelInfo? {
        guard let b, b.count >= 2 + 32 + 16, b[0] == respCodeChannelInfo else { return nil }
        let nameBytes = b.sliced(2, 34)
        let nul = nameBytes.firstIndex(of: 0)
        return ChannelInfo(idx: Int(b[1]), name: utf8Decode(nul.map { nameBytes.sliced(0, $0) } ?? nameBytes), secret: b.sliced(34, 50))
    }

    /// Where the ping channel lives: a slot that already holds exactly this name and key,
    /// else the first empty slot (no name, all-zero secret), else none. A slot with the
    /// right name but another key belongs to someone else's channel: never overwritten.
    public static func pickSlot(_ channels: [ChannelInfo], name: String, key: Bytes) -> (idx: Int, write: Bool)? {
        if let mine = channels.first(where: { $0.name == name && $0.secret == key }) { return (mine.idx, false) }
        if let free = channels.first(where: { $0.name.isEmpty && $0.secret.allSatisfy { $0 == 0 } }) { return (free.idx, true) }
        return nil
    }

    /// Checks one received raw packet for a re-broadcast of our ping. firstHop is the
    /// repeater that picked the ping up from us; lastHop the one we heard it from.
    public static func matchEcho(raw: Bytes, key: Bytes, hashByte: UInt8, tag: String) -> PingEcho? {
        guard let pkt = MeshPacket.parse(raw), pkt.payloadType == GrpTxt.payloadTypeGrpTxt, !pkt.hops.isEmpty else { return nil }
        let payload = raw.sliced(pkt.payloadOffset)
        guard let msg = GrpTxt.decryptGroupText(payload, key: key, hashByte: hashByte),
              msg.text.hasSuffix(": " + pingText(tag)) else { return nil }
        return PingEcho(hash: GrpTxt.packetHash(payloadType: GrpTxt.payloadTypeGrpTxt, payload: payload),
                        firstHop: pkt.hops[0], lastHop: pkt.hops[pkt.hops.count - 1], hops: pkt.hops.count)
    }

    /// Checks one received raw packet against the companion's channels the way the
    /// firmware does: a GRP_TXT or GRP_DATA whose channel hash and MAC match one of them
    /// (Mesh.cpp:225-236). own: a GRP_TXT carrying one of `ownTags`, i.e. our own ping.
    /// Used to tell channel traffic from direct messages (MsgWait).
    public static func channelPacket(raw: Bytes, channels: [MsgChannel], ownTags: Set<String>) -> (hash: String, own: Bool)? {
        guard let pkt = MeshPacket.parse(raw),
              pkt.payloadType == GrpTxt.payloadTypeGrpTxt || pkt.payloadType == payloadTypeGrpData else { return nil }
        let payload = raw.sliced(pkt.payloadOffset)
        for c in channels {
            guard payload.first == c.hashByte else { continue }
            guard let msg = GrpTxt.decryptGroupText(payload, key: c.key, hashByte: c.hashByte) else { continue }
            var own = false
            if pkt.payloadType == GrpTxt.payloadTypeGrpTxt {
                own = ownTags.contains { msg.text.hasSuffix(": " + pingText($0)) }
            }
            return (GrpTxt.packetHash(payloadType: pkt.payloadType, payload: payload), own)
        }
        return nil
    }
}

import Foundation
