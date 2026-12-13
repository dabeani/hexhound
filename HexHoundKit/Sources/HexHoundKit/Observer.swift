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

    /// "This companion is an observer": sent when the upload connection comes up.
    public static func statusRecord(region: String, clientVersion: String, nowISO: String) -> JSONObject {
        JSONObject([
            ("kind", .string("observer_status")),
            ("region", .string(normalizeRegion(region))),
            ("at", .string(nowISO)),
            ("client_version", .string(clientVersion)),
        ])
    }

    public static func topic(region: String, pubkey: String, status: Bool) -> String {
        "meshcore/" + normalizeRegion(region) + "/" + pubkey + (status ? "/status" : "/packets")
    }
}
