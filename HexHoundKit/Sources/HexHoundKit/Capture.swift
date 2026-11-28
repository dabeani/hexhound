// Queue records built from a reception — Swift port of src/capture.js plus the coverage
// record app.js processFrame builds. Both shapes are the MQTT payload contract with
// CoreScope's ingestor; the server re-derives everything from `raw`.

public enum Capture {
    /// The record for an unattributable reception, or nil when it must not be queued.
    /// `hk` exactly as deriveHeardKey returned it: non-nil means the packet IS
    /// attributable and belongs on the coverage path, never here.
    public static func buildRfLogRecord(hk: HeardKey?, fullRfLog: Bool, rawHex: String, snr: Double, rssi: Int,
                                        fix: Fix?, captureAllowed: Bool, nowISO: String) -> JSONObject? {
        if hk != nil { return nil }        // attributable → coverage path owns it
        if !fullRfLog { return nil }       // feature off
        guard let fix else { return nil }  // no position → not a map point
        if !captureAllowed { return nil }  // stationary → the idle gate applies here too
        return buildReceptionRecord(rawHex: rawHex, snr: snr, rssi: rssi, fix: fix, nowISO: nowISO)
    }

    /// The coverage record: rx_at, raw, snr, rssi, lat, lon, acc_m (that order).
    public static func buildReceptionRecord(rawHex: String, snr: Double, rssi: Int, fix: Fix, nowISO: String) -> JSONObject {
        JSONObject([
            ("rx_at", .string(nowISO)),
            ("raw", .string(rawHex)),
            ("snr", .number(snr)),
            ("rssi", .number(Double(rssi))),
            ("lat", .number(fix.lat)),
            ("lon", .number(fix.lon)),
            ("acc_m", .number(fix.accM)),
        ])
    }
}
