// SELF_INFO / DEVICE_INFO handshake — Swift port of src/selfinfo.js. Send
// CMD_APP_START (0x01) and parse PACKET_SELF_INFO (0x05) to learn the companion's own
// pubkey and name; CMD_DEVICE_QUERY gives firmware version, channel slots and the
// path-hash mode. Source of truth: firmware/docs/companion_protocol.md.

public struct CompanionIdentity: Equatable, Sendable {
    public let pubkey: String
    public let name: String
    public init(pubkey: String, name: String) { self.pubkey = pubkey; self.name = name }
}

public struct DeviceInfo: Equatable, Sendable {
    public let fwVer: Int
    public let maxChannels: Int?
    public let pathHashMode: Int?
    public init(fwVer: Int, maxChannels: Int?, pathHashMode: Int?) {
        self.fwVer = fwVer; self.maxChannels = maxChannels; self.pathHashMode = pathHashMode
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

    /// pubkey at bytes 4-35, device name at bytes 58+ (NUL-trimmed).
    public static func parseSelfInfo(_ b: Bytes) -> CompanionIdentity? {
        guard b.count >= 36 else { return nil }
        let pubkey = Hex.encode(b[4..<36])
        var name = ""
        if b.count > 58 {
            var n = b.sliced(58)
            while n.last == 0 { n.removeLast() }
            name = utf8Decode(n)
        }
        return CompanionIdentity(pubkey: pubkey, name: name)
    }

    /// pathHashMode is at DEVICE_INFO byte 81 (firmware v10+); nil if absent.
    public static func parseDeviceInfo(_ b: Bytes) -> DeviceInfo? {
        guard b.count >= 2, b[0] == respDeviceInfo else { return nil }
        return DeviceInfo(fwVer: Int(b[1]), maxChannels: b.count > 3 ? Int(b[3]) : nil, pathHashMode: b.count > 81 ? Int(b[81]) : nil)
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
