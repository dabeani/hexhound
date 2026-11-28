// Contact-path override for region discovery — Swift port of src/contactpath.js.
//
// The companion picks flood vs. direct itself: sendAnonReq floods only when the target
// contact's out_path_len is OUT_PATH_UNKNOWN (0xFF) and otherwise sends DIRECT over
// whatever path is stored — possibly a stale multi-hop path. Repeaters answer a regions
// request only over a direct route from the CURRENT zero-hop neighbour and drop anything
// else silently. Targets are nodes just heard zero-hop, so any out_path_len other than 0
// is wrong for this one ask: force zero-hop first, restore the original afterwards.
//
// writeContactRespFrame / updateContactFromFrame (MyMesh.cpp:166, 189) share the field
// order, so a CMD_GET_CONTACT_BY_KEY reply is echoed back as CMD_ADD_UPDATE_CONTACT by
// rewriting byte 0 (and byte 35 for the override). Every other byte, last_mod included,
// is kept verbatim.

public enum ContactReply: Equatable, Sendable {
    /// raw is the full 148-byte frame, kept verbatim to echo back later.
    case found(outPathLen: UInt8, raw: Bytes)
    /// ERR_CODE_NOT_FOUND: not a contact, no override needed.
    case notFound
}

public struct PendingRestore: Equatable, Sendable {
    public let selfPubkey: String
    public let target: String
    public let raw: Bytes
}

public struct ContactPathError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

public enum ContactPath {
    public static let cmdGetContactByKey: UInt8 = 30
    public static let cmdAddUpdateContact: UInt8 = 9
    public static let respCodeOk: UInt8 = 0
    public static let respCodeErr: UInt8 = 1
    public static let respCodeContact: UInt8 = 3
    public static let errCodeNotFound: UInt8 = 2
    /// code(1) pub_key(32) type(1) flags(1) out_path_len(1) out_path(64) name(32)
    /// last_advert_timestamp(4) gps_lat(4) gps_lon(4) lastmod(4) = 148 bytes.
    public static let contactFrameLen = 148
    static let outPathLenOffset = 35
    public static let restoreStorageKey = "hexhound.contactPathRestore"

    public static func buildGetContactByKey(_ pubkeyHex: String) throws -> Bytes {
        let pk = pubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Hex.isPubkey(pk) else {
            throw ContactPathError(message: "buildGetContactByKey: pubkeyHex must be exactly 64 hex characters, got: \(pubkeyHex)")
        }
        return [cmdGetContactByKey] + Hex.decode(pk)
    }

    /// nil for anything else: wrong code, an unexpected error code, or a frame too short
    /// to be what it claims — rejected outright, never half-parsed.
    public static func parseContactReply(_ b: Bytes) -> ContactReply? {
        guard let code = b.first else { return nil }
        if code == respCodeErr { return b.count >= 2 && b[1] == errCodeNotFound ? .notFound : nil }
        if code == respCodeContact && b.count >= contactFrameLen {
            return .found(outPathLen: b[outPathLenOffset], raw: b.sliced(0, contactFrameLen))
        }
        return nil
    }

    public static func needsPathOverride(_ c: ContactReply?) -> Bool {
        if case .found(let len, _)? = c { return len != 0 }
        return false
    }

    public static func buildOverrideFrame(_ raw: Bytes) -> Bytes {
        var out = raw
        out[0] = cmdAddUpdateContact
        out[outPathLenOffset] = 0
        return out
    }

    /// From the ORIGINAL reply (never the override): puts the contact back exactly as it was.
    public static func buildRestoreFrame(_ raw: Bytes) -> Bytes {
        var out = raw
        out[0] = cmdAddUpdateContact
        return out
    }

    // Crash safety: persisted before every override write and cleared after every
    // successful restore, keyed on the companion so it is never replayed on another one.
    public static func encodePendingRestore(self selfPubkey: String, target: String, raw: Bytes) -> String {
        JSONValue.object(JSONObject([
            ("self", .string(selfPubkey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())),
            ("target", .string(target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())),
            ("raw", .string(Hex.encode(raw))),
        ])).stringify()
    }

    /// nil for anything not well-formed: bad JSON, missing fields, or a raw frame that is
    /// not exactly contactFrameLen bytes.
    public static func decodePendingRestore(_ json: String?) -> PendingRestore? {
        guard let json, let v = try? JSONValue.parse(json),
              let s = v["self"]?.string, let t = v["target"]?.string, let r = v["raw"]?.string else { return nil }
        let raw = Hex.decode(r)
        guard raw.count == contactFrameLen else { return nil }
        return PendingRestore(selfPubkey: s.lowercased(), target: t.lowercased(), raw: raw)
    }
}

import Foundation
