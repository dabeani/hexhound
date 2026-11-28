// Region discovery request/response framing (ANON_REQ_TYPE_REGIONS / OWNER) — Swift
// port of src/regionreq.js: the bytes on the wire and nothing else. WHICH repeater to ask
// and when is RegionSched.swift.
//
// NOTE: the app sends NO timestamp. sendAnonReq (BaseChatMesh.cpp) prepends a 4-byte
// tag itself from getCurrentTimeUnique(), which the repeater echoes back.

public struct OwnerReply: Equatable, Sendable {
    public let tag: UInt32, repeaterClock: UInt32, name: String
}
public struct RegionsReply: Equatable, Sendable {
    public let tag: UInt32, repeaterClock: UInt32
    public let regions: [String]
    public let truncated: Bool
    public init(tag: UInt32, repeaterClock: UInt32, regions: [String], truncated: Bool) {
        self.tag = tag; self.repeaterClock = repeaterClock; self.regions = regions; self.truncated = truncated
    }
}
public struct SentAck: Equatable, Sendable {
    public let tag: UInt32, isFlood: Bool
}

public struct RegionReqError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

public enum RegionReq {
    public static let cmdSendAnonReq: UInt8 = 57
    public static let pushCodeBinaryResponse: UInt8 = 0x8c
    public static let anonReqTypeRegions: UInt8 = 0x01
    public static let anonReqTypeOwner: UInt8 = 0x02 // simple_repeater/MyMesh.cpp:56
    public static let respCodeSent: UInt8 = 6        // shared by every CMD_SEND_* path
    public static let errCodeTableFull: UInt8 = 3

    /// The repeater's CSV budget is 172 bytes; exportNamesTo SKIPS a name that does not
    /// fit (holes, no marker). The longest name is 30 bytes, so a drop can already happen
    /// at 140 written bytes, 139 after the trailing comma is trimmed. Flag at or above.
    public static let truncationWarnBytes = 139

    static func buildAnonRequest(_ pubkeyHex: String, _ type: UInt8, _ fn: String) throws -> Bytes {
        let pk = pubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Hex.isPubkey(pk) else {
            throw RegionReqError(message: "\(fn): pubkeyHex must be exactly 64 hex characters, got: \(pubkeyHex)")
        }
        // reply_path_len 0 — zero-hop reply
        return [cmdSendAnonReq] + Hex.decode(pk) + [type, 0x00]
    }

    public static func buildRegionsRequest(_ pubkeyHex: String) throws -> Bytes {
        try buildAnonRequest(pubkeyHex, anonReqTypeRegions, "buildRegionsRequest")
    }

    /// Same layout as regions; answered only over a DIRECT route (MyMesh.cpp:598).
    public static func buildOwnerRequest(_ pubkeyHex: String) throws -> Bytes {
        try buildAnonRequest(pubkeyHex, anonReqTypeOwner, "buildOwnerRequest")
    }

    /// The reply payload is AES-block encrypted, so the plaintext is NUL-padded to 16
    /// bytes; the padding must be trimmed or it lands inside the last name (48 of 65
    /// stored rows carried it in production).
    static func trimmedPayload(_ b: Bytes) -> Bytes {
        var end = b.count
        while end > 10 && b[end - 1] == 0 { end -= 1 }
        return b.sliced(10, end)
    }

    /// "<node_name>\n<owner_info>" after the 4-byte clock; only the name is returned.
    /// Bytes alone cannot tell an owner reply from a regions reply: the caller decides by tag.
    public static func parseOwnerResponse(_ b: Bytes) -> OwnerReply? {
        guard b.count >= 10, b[0] == pushCodeBinaryResponse else { return nil }
        let text = utf8Decode(trimmedPayload(b))
        let name = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
        return OwnerReply(tag: b.u32LE(2), repeaterClock: b.u32LE(6), name: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func parseRegionsResponse(_ b: Bytes) -> RegionsReply? {
        guard b.count >= 10, b[0] == pushCodeBinaryResponse else { return nil }
        let payload = trimmedPayload(b)
        let csv = utf8Decode(payload)
        return RegionsReply(
            tag: b.u32LE(2), repeaterClock: b.u32LE(6),
            regions: csv.isEmpty ? [] : csv.components(separatedBy: ","),
            // Wire bytes, not characters: the firmware budget is bytes and accented
            // names cost more of it.
            truncated: payload.count >= truncationWarnBytes)
    }

    /// The companion's refusal of CMD_SEND_ANON_REQ: [0x01][ERR_CODE_TABLE_FULL]. Only
    /// that code is claimed (a full contact list up to companion v1.16).
    public static func parseSendRefusal(_ b: Bytes) -> Bool {
        b.count >= 2 && b[0] == ContactPath.respCodeErr && b[1] == errCodeTableFull
    }

    /// [0x06][is_flood][tag u32][est_timeout u32]. isFlood is decisive: a repeater answers
    /// only DIRECT and ignores a flooded ask without any error.
    public static func parseSentAck(_ b: Bytes) -> SentAck? {
        guard b.count >= 6, b[0] == respCodeSent else { return nil }
        return SentAck(tag: b.u32LE(2), isFlood: b[1] == 1)
    }
}

import Foundation
