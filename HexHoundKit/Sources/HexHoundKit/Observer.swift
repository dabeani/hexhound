// Adverts as a MeshCore observer (opt-in, Settings › Advanced): every advert the connected
// companion hears goes to the standard observer topic, so CoreScope lists the companion as
// an observer and the adverts in its node list and packet feed, like any observer.
//   meshcore/{REGION}/{companion pubkey}/packets   one advert (type PACKET, raw, SNR, RSSI)
//   meshcore/{REGION}/{companion pubkey}/status    the companion as observer (name, key)
// Additive: the coverage topics (meshcore/client/…) and their payloads do not change.
// Unlike coverage, an advert needs no position: it goes out parked or without a fix too,
// with gps added when there is one.

public enum Observer {
    /// The region code as typed: trimmed, upper case ("vie " → "VIE").
    public static func normalizeRegion(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    /// 2–10 letters or digits (IATA style, e.g. VIE). Anything else could break the topic
    /// ("/", "+" and "#" mean something in MQTT).
    public static func regionValid(_ s: String) -> Bool {
        let r = normalizeRegion(s)
        return (2...10).contains(r.count) && r.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// The packet is an advert (payload type 4).
    public static func isAdvert(_ p: ParsedPacket?) -> Bool { p?.isAdvert == true }

    /// One heard advert for the queue. `fix` only when there is a current one.
    public static func advertRecord(rawHex: String, snr: Double, rssi: Int, fix: Fix?, region: String, nowISO: String) -> JSONObject {
        var r = JSONObject([
            ("kind", .string("observer")),
            ("region", .string(normalizeRegion(region))),
            ("rx_at", .string(nowISO)),
            ("raw", .string(rawHex)),
            ("snr", .number(snr)),
            ("rssi", .number(Double(rssi))),
        ])
        if let fix {
            r["lat"] = .number(fix.lat); r["lon"] = .number(fix.lon); r["acc_m"] = .number(fix.accM)
        }
        return r
    }

    /// What the companion says about itself, for the observer page. Every field is
    /// optional: an unknown one is left out, never sent as 0 or "".
    public struct Device: Equatable, Sendable {
        public var model: String?
        public var firmware: String?
        public var radio: String?
        public var repeats: Bool?
        public var batteryMv: Int?
        public var uptimeSecs: Int?
        public var noiseFloor: Int?
        public var txAirSecs: Int?
        public var rxAirSecs: Int?
        public var recvErrors: Int?
        public var packetsSent: Int?
        public var packetsRecv: Int?
        public init() {}
    }

    /// "This companion is an observer, and this is how it is": sent when the upload
    /// connection comes up and then every few minutes.
    public static func statusRecord(region: String, clientVersion: String, device: Device = Device(), nowISO: String) -> JSONObject {
        let d = device
        return JSONObject([
            ("kind", .string("observer_status")),
            ("region", .string(normalizeRegion(region))),
            ("at", .string(nowISO)),
            ("client_version", .string(clientVersion)),
            ("model", .opt(d.model)),
            ("firmware_version", .opt(d.firmware)),
            ("radio", .opt(d.radio)),
            ("repeat", d.repeats.map { .string($0 ? "on" : "off") }),
            ("battery_mv", .opt(d.batteryMv)),
            ("uptime_secs", .opt(d.uptimeSecs)),
            ("noise_floor", d.noiseFloor == 0 ? nil : .opt(d.noiseFloor)), // 0 = not calibrated yet
            ("tx_air_secs", .opt(d.txAirSecs)),
            ("rx_air_secs", .opt(d.rxAirSecs)),
            ("recv_errors", .opt(d.recvErrors)),
            ("packets_sent", .opt(d.packetsSent)),
            ("packets_recv", .opt(d.packetsRecv)),
        ])
    }

    /// The stats keys, in the order the status payload nests them under "stats".
    public static let statsKeys = ["battery_mv", "uptime_secs", "noise_floor", "tx_air_secs", "rx_air_secs",
                                   "recv_errors", "packets_sent", "packets_recv"]

    public static func topic(region: String, pubkey: String, status: Bool) -> String {
        "meshcore/" + normalizeRegion(region) + "/" + pubkey + (status ? "/status" : "/packets")
    }
}
