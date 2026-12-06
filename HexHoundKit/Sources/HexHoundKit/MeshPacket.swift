// MeshCore packet parsing for RX coverage — Swift port of src/meshpacket.js (itself a
// port of CoreScope's internal/packetpath + the ingestor deriveHeardKey rule).
// Source of truth: firmware/docs/packet_format.md + internal/packetpath/path.go.
//
// DATA-INTEGRITY INVARIANT (AGENTS.md, do not weaken): record only what the companion
// heard itself and directly — a 0-hop advert's full pubkey, or path[last] for FLOOD
// routes. Upstream hops are discarded; a 1-byte path hash is refused.

public enum MeshPacket {
    public static let routeTransportFlood = 0
    public static let routeFlood = 1
    public static let routeDirect = 2
    public static let routeTransportDirect = 3
    public static let payloadTypeAdvert = 4
    public static let payloadTypeGrpTxt = 5
    public static let payloadTypeGrpData = 6
    public static let payloadTypeTrace = 9   // path bytes are per-hop SNR, NOT hop hashes
    public static let payloadTypeControl = 11
    public static let ctrlDiscoverResp = 0x9
    public static let advTypeRepeater = 2
    /// The firmware signs and verifies over at most this many appdata bytes
    /// (MAX_ADVERT_DATA_SIZE, meshcore-firmware src/MeshCore.h:12).
    public static let maxAdvertDataSize = 32

    static func isTransportRoute(_ rt: Int) -> Bool { rt == routeTransportFlood || rt == routeTransportDirect }

    /// Only FLOOD routes accumulate forwarders at the END of the path, so only there is
    /// path[last] the immediate RF transmitter.
    public static func isFloodRoute(_ rt: Int) -> Bool { rt == routeTransportFlood || rt == routeFlood }

    public static func parse(_ bytes: Bytes) -> ParsedPacket? {
        guard bytes.count >= 2 else { return nil }
        let b0 = Int(bytes[0])
        let routeType = b0 & 0x03
        let payloadType = (b0 >> 2) & 0x0f
        var off = 1
        if isTransportRoute(routeType) {
            if bytes.count < off + 4 { return nil }
            off += 4 // transport codes (region scoping)
        }
        if off >= bytes.count { return nil }
        let pathByte = Int(bytes[off]); off += 1
        let hashSize = (pathByte >> 6) + 1
        let hashCount = pathByte & 0x3f
        var hops: [String] = []
        for i in 0..<hashCount {
            let s = off + i * hashSize
            let e = s + hashSize
            if e > bytes.count { break }
            hops.append(Hex.encode(bytes[s..<e]))
        }
        off += hashCount * hashSize

        let isAdvert = payloadType == payloadTypeAdvert
        var advertPubkey: String?
        if isAdvert && off + 32 <= bytes.count { advertPubkey = Hex.encode(bytes[off..<off + 32]) }
        var advertTs: UInt32?
        var advertType: Int?
        if isAdvert && off + 36 <= bytes.count { advertTs = bytes.u32LE(off + 32) }
        if isAdvert && off + 101 <= bytes.count { advertType = Int(bytes[off + 100] & 0x0f) }

        // The material an Ed25519 check needs: exactly what the firmware signs,
        // pubkey(32) || timestamp(4, LE, raw wire bytes) || app_data[..32].
        var advertSig: AdvertSig?
        if isAdvert && off + 100 <= bytes.count {
            let appdata = bytes.sliced(off + 100, Swift.min(bytes.count, off + 100 + maxAdvertDataSize))
            advertSig = AdvertSig(
                pubkey: bytes.sliced(off, off + 32),
                signature: bytes.sliced(off + 36, off + 100),
                message: bytes.sliced(off, off + 36) + appdata)
        }

        // node-discover reply (CONTROL/DISCOVER_RESP): [flags][snr][tag×4][pubkey 8|32].
        var isDiscoverResp = false
        var discoverPubkey: String?
        var discoverType: Int?
        var discoverSnr: Double?
        var discoverTag: UInt32?
        if payloadType == payloadTypeControl && off < bytes.count && Int(bytes[off] >> 4) == ctrlDiscoverResp {
            isDiscoverResp = true
            discoverType = Int(bytes[off] & 0x0f)
            // [1] is the SNR ×4 at which the RESPONDER heard the request (signed): the
            // uplink, how well it hears the requester. [2..5] echo the request's tag.
            if off + 1 < bytes.count { discoverSnr = Double(Int8(bitPattern: bytes[off + 1])) / 4 }
            if off + 6 <= bytes.count { discoverTag = bytes.u32LE(off + 2) }
            let pkOff = off + 6
            let pkLen = bytes.count - pkOff
            if pkLen == 8 || pkLen == 32 { discoverPubkey = Hex.encode(bytes[pkOff..<pkOff + pkLen]) }
        }

        return ParsedPacket(
            routeType: routeType, payloadType: payloadType, isAdvert: isAdvert, hops: hops,
            advertPubkey: advertPubkey, advertTs: advertTs, advertType: advertType, advertSig: advertSig,
            isDiscoverResp: isDiscoverResp, discoverPubkey: discoverPubkey, discoverType: discoverType,
            discoverSnr: discoverSnr, discoverTag: discoverTag,
            payloadOffset: off)
    }

    /// The capture HARD RULE. direction must be "rx". Returns nil when the packet cannot
    /// be attributed to a node heard directly.
    public static func deriveHeardKey(_ direction: String, _ pkt: ParsedPacket?) -> HeardKey? {
        guard direction == "rx", let pkt else { return nil }
        // TRACE reuses the path bytes as per-hop SNR: path[last] is not a node id.
        if pkt.payloadType == payloadTypeTrace { return nil }
        if !pkt.hops.isEmpty {
            // DIRECT routes consume hops from the front: path[last] is the far end, not
            // who we heard. The transmitter cannot be recovered, so skip it.
            if !isFloodRoute(pkt.routeType) { return nil }
            let last = pkt.hops[pkt.hops.count - 1].lowercased()
            let keylen = last.count / 2
            if keylen < 2 { return nil } // 1-byte hashes collide
            return HeardKey(heardKey: last, heardKeyLen: keylen, src: .rxlog)
        }
        if pkt.isAdvert, let pk = pkt.advertPubkey?.lowercased() {
            return HeardKey(heardKey: pk, heardKeyLen: pk.count / 2, src: .advert)
        }
        if pkt.isDiscoverResp, let pk = pkt.discoverPubkey?.lowercased() {
            return HeardKey(heardKey: pk, heardKeyLen: pk.count / 2, src: .discover)
        }
        return nil
    }
}

public struct AdvertSig: Equatable, Sendable {
    public let pubkey: Bytes
    public let signature: Bytes
    public let message: Bytes
}

public struct ParsedPacket: Equatable, Sendable {
    public let routeType: Int
    public let payloadType: Int
    public let isAdvert: Bool
    public let hops: [String]
    public let advertPubkey: String?
    public let advertTs: UInt32?
    public let advertType: Int?
    public let advertSig: AdvertSig?
    public let isDiscoverResp: Bool
    public let discoverPubkey: String?
    public let discoverType: Int?
    /// DISCOVER_RESP only: how well the responder heard the request (dB). Only meaningful
    /// for a reply to OUR request (matching tag): for anyone else's it is their uplink.
    public let discoverSnr: Double?
    public let discoverTag: UInt32?
    /// Where the payload starts (header, transport codes, path byte, path bytes) —
    /// uplinkping.js payloadOffset computes the same.
    public let payloadOffset: Int
}

public enum HeardSource: String, Sendable {
    case rxlog, advert, discover
}

public struct HeardKey: Equatable, Sendable {
    public let heardKey: String
    public let heardKeyLen: Int
    public let src: HeardSource
    public init(heardKey: String, heardKeyLen: Int, src: HeardSource) {
        self.heardKey = heardKey
        self.heardKeyLen = heardKeyLen
        self.src = src
    }
}

// MARK: - Companion BLE frames (src/frames.js)

public enum Frames {
    /// [0x88][snr×4 int8][rssi int8][raw packet...]
    public static let pushCodeLogRxData: UInt8 = 0x88
    public static let pushCodeMsgWaiting: UInt8 = 0x83

    public enum Frame: Equatable, Sendable {
        case rxLog(snr: Double, rssi: Int, raw: Bytes)
        case other(code: UInt8, data: Bytes)
    }

    public static func parse(_ bytes: Bytes) -> Frame? {
        guard let code = bytes.first else { return nil }
        if code == pushCodeLogRxData {
            if bytes.count < 3 { return nil }
            return .rxLog(snr: Double(bytes.i8(1)) / 4.0, rssi: Int(bytes.i8(2)), raw: bytes.sliced(3))
        }
        return .other(code: code, data: bytes.sliced(1))
    }
}
