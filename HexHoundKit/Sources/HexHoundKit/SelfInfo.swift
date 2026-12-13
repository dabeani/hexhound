import Foundation
// SELF_INFO / DEVICE_INFO handshake — Swift port of src/selfinfo.js. Send
// CMD_APP_START (0x01) and parse PACKET_SELF_INFO (0x05) to learn the companion's own
// pubkey and name; CMD_DEVICE_QUERY gives firmware version, channel slots and the
// path-hash mode. Source of truth: firmware/docs/companion_protocol.md.

public struct CompanionIdentity: Equatable, Sendable {
    public let pubkey: String
    public let name: String
    /// The LoRa settings, "freq,bw,sf,cr" (MHz, kHz), as observers report them; nil when the frame is short.
    public let radio: String?
    public init(pubkey: String, name: String, radio: String? = nil) { self.pubkey = pubkey; self.name = name; self.radio = radio }
}

public struct DeviceInfo: Equatable, Sendable {
    public let fwVer: Int
    public let maxChannels: Int?
    public let pathHashMode: Int?
    /// The board ("Heltec V3"), the firmware version ("v1.11.0") and whether the companion
    /// repeats (firmware v9+); nil when the frame does not carry them.
    public let model: String?
    public let firmware: String?
    public let repeats: Bool?
    public init(fwVer: Int, maxChannels: Int?, pathHashMode: Int?, model: String? = nil, firmware: String? = nil, repeats: Bool? = nil) {
        self.fwVer = fwVer; self.maxChannels = maxChannels; self.pathHashMode = pathHashMode
        self.model = model; self.firmware = firmware; self.repeats = repeats
    }
}

public enum SelfInfo {
    public static let cmdAppStart: UInt8 = 0x01
    public static let respSelfInfo: UInt8 = 0x05
    public static let cmdDeviceQuery: UInt8 = 0x16   // [0x16, 0x03] -> RESP_CODE_DEVICE_INFO
    public static let respDeviceInfo: UInt8 = 0x0d
    public static let cmdSetPathHashMode: UInt8 = 0x3d // [0x3D, 0x00, mode] (0=1B, 1=2B, 2=3B)

    /// APP_START frame: [0x01][7 reserved bytes][app name UTF-8]
    public static func buildAppStart(appName: String) -> Bytes {
        [cmdAppStart] + Bytes(repeating: 0, count: 7) + Bytes(appName.utf8)
    }

    /// pubkey at bytes 4-35, radio at 48-57 (freq and bw ×1000 as u32 LE, sf, cr),
    /// device name at bytes 58+ (NUL-trimmed).
    public static func parseSelfInfo(_ b: Bytes) -> CompanionIdentity? {
        guard b.count >= 36 else { return nil }
        var radio: String?
        if b.count >= 58 {
            let freq = Double(b.u32LE(48)) / 1000, bw = Double(b.u32LE(52)) / 1000
            if freq > 0, bw > 0 { radio = num(freq) + "," + num(bw) + ",\(b[56]),\(b[57])" }
        }
        let pubkey = Hex.encode(b[4..<36])
        var name = ""
        if b.count > 58 {
            var n = b.sliced(58)
            while n.last == 0 { n.removeLast() }
            name = utf8Decode(n)
        }
        return CompanionIdentity(pubkey: pubkey, name: name, radio: radio)
    }

    /// 869.525 → "869.525", 250.0 → "250".
    private static func num(_ v: Double) -> String { JSONValue.formatNumber(v) }

    /// A fixed-size NUL-padded text field; nil when absent or empty.
    private static func text(_ b: Bytes, _ from: Int, _ len: Int) -> String? {
        guard b.count >= from + len else { return nil }
        var t = Array(b[from..<(from + len)])
        if let z = t.firstIndex(of: 0) { t = Array(t[..<z]) }
        let s = utf8Decode(t).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// DEVICE_INFO: fw code at 1, channels at 3, build date 8-19, board 20-59, version
    /// 60-79, repeat at 80 (firmware v9+), pathHashMode at 81 (v10+); nil if absent.
    public static func parseDeviceInfo(_ b: Bytes) -> DeviceInfo? {
        guard b.count >= 2, b[0] == respDeviceInfo else { return nil }
        let fw = Int(b[1])
        return DeviceInfo(fwVer: fw, maxChannels: b.count > 3 ? Int(b[3]) : nil, pathHashMode: b.count > 81 ? Int(b[81]) : nil,
                          model: text(b, 20, 40), firmware: text(b, 60, 20), repeats: fw >= 9 && b.count > 80 ? b[80] != 0 : nil)
    }

    @MainActor
    public static func requestSelfInfo(_ link: FrameLink, appName: String = "hexhound", timeoutMs: Double = 6000) async throws -> CompanionIdentity {
        try await Exchange.run(link, buildAppStart(appName: appName), timeoutMs: timeoutMs, judge: { b in
            guard b.first == respSelfInfo else { return .ignore }
            if let info = parseSelfInfo(b) { return .value(info) }
            return .failure(LinkError("malformed SELF_INFO"))
        }, onTimeout: { TimeoutError("SELF_INFO timeout") })
    }

    @MainActor
    public static func requestDeviceInfo(_ link: FrameLink, timeoutMs: Double = 6000) async throws -> DeviceInfo {
        try await Exchange.run(link, [cmdDeviceQuery, 0x03], timeoutMs: timeoutMs, judge: { b in
            guard let d = parseDeviceInfo(b) else { return .ignore }
            return .value(d)
        }, onTimeout: { TimeoutError("DEVICE_INFO timeout") })
    }

    /// Sets the companion's advert path-hash size (1 = 2-byte). Fire-and-forget.
    @MainActor
    public static func setPathHashMode(_ link: FrameLink, mode: UInt8) async throws {
        try await link.send([cmdSetPathHashMode, 0x00, mode])
    }
}
