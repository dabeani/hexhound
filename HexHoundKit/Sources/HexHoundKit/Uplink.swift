// Pure decisions about the uplink chain (config → publisher → broker → queue) plus the
// diagnostic header of an exported debug log — Swift port of src/uplink.js.
//
// Two field failures drove this: a session that published nothing for an hour while the
// screen said "All connected" (config.json failed once at startup), and one that never
// ran region discovery because a stale cached config read the new flags as off. The
// lesson: a degraded uplink must be a NAMED state, shown continuously and recorded in the
// exported log, never an absence of log lines.

public enum Uplink {
    /// Region discovery needs FIRMWARE_VER_CODE >= 13 to address a repeater that is not
    /// already a saved contact (CMD_SEND_ANON_REQ, companion_radio/MyMesh.cpp).
    public static let regionDiscoveryMinFw = 13

    public enum UplinkStateName: String, Sendable {
        case noConfig = "no-config", noPublisher = "no-publisher", down, ok
    }

    /// A missing config is reported first: it is the upstream cause and the one link the
    /// app can repair by itself (by re-fetching).
    public static func uplinkState(hasConfig: Bool, hasPublisher: Bool, brokerState: String) -> UplinkStateName {
        if !hasConfig { return .noConfig }
        if !hasPublisher { return .noPublisher }
        return brokerState == "connect" ? .ok : .down
    }

    /// The persistent banner for an unhealthy uplink, nil when healthy. Every variant says
    /// that uploading stopped AND that nothing is thrown away — a driver who thinks the
    /// data is lost stops driving. Before a companion is connected only a missing config
    /// warns (it is actionable and blocks the session that follows).
    public static func uplinkWarning(_ state: UplinkStateName, connected: Bool = true) -> String? {
        if state == .ok { return nil }
        if !connected && state != .noConfig { return nil }
        let why: String
        switch state {
        case .noConfig: why = "config.json could not be loaded; the app needs internet once to fetch its settings (retrying automatically)"
        case .noPublisher: why = "no broker connection was set up (retrying)"
        default: why = "the CoreScope link is down (reconnecting)"
        }
        return "⚠️ Receptions are kept, but NOT being uploaded — " + why
    }

    public struct PushOutcome: Equatable, Sendable {
        public let message: String
        public let level: LogLevel
        public let reconnect: Bool
        public let reloadConfig: Bool
    }

    /// What "Push pending now" reports and does. Queue depth is reported independently of
    /// link health: the old single message could not tell a healthy empty queue from a
    /// dead uplink on hundreds of records.
    public static func pushOutcome(uplink: UplinkStateName, pending: Int, published: Int, held: Bool = false) -> PushOutcome {
        func recs(_ n: Int) -> String { String(n) + " record(s)" }
        switch uplink {
        case .noConfig:
            return PushOutcome(message: "config.json was never loaded — " + recs(pending) + " buffered; needs internet to fetch settings, retrying…", level: .no, reconnect: false, reloadConfig: true)
        case .noPublisher:
            return PushOutcome(message: "no broker connection was set up — " + recs(pending) + " buffered; connecting…", level: .no, reconnect: true, reloadConfig: false)
        case .down:
            return PushOutcome(message: "CoreScope not connected — " + recs(pending) + " buffered; forcing reconnect…", level: .no, reconnect: true, reloadConfig: false)
        case .ok: break
        }
        if held && pending > 0 {
            return PushOutcome(message: recs(pending) + " held — this CoreScope only accepts data from companions linked to an account; log in under Settings → CoreScope account", level: .no, reconnect: false, reloadConfig: false)
        }
        if published > 0 { return PushOutcome(message: "pushed " + recs(published), level: .ok, reconnect: false, reloadConfig: false) }
        if pending > 0 {
            return PushOutcome(message: recs(pending) + " buffered but none published — the broker accepted nothing", level: .no, reconnect: false, reloadConfig: false)
        }
        return PushOutcome(message: "nothing to push — the queue is empty", level: .st, reconnect: false, reloadConfig: false)
    }

    /// Why region discovery — the only transmitting feature — cannot fire, nil when it can.
    public static func regionInertReason(config: Config?, supported: Bool, fwVer: Int?) -> String? {
        guard let config else { return "config.json is not loaded (needs internet once to fetch it)" }
        if !config.regionDiscovery { return "regionDiscovery is off in config.json" }
        if supported { return nil }
        guard let fw = fwVer else { return "the companion's firmware version could not be read, so region discovery stays off" }
        return "companion firmware v" + String(fw) + " is older than the v" + String(regionDiscoveryMinFw) + " region discovery needs"
    }

    // MARK: - Exported log header

    /// One accumulated signal range (RegionSched's range, converted by the app).
    public struct LogSignalRange: Equatable, Sendable {
        public var n: Int
        public var rssiMin: Int?
        public var rssiMax: Int?
        public var snrMin: Double?
        public var snrMax: Double?
        public init(n: Int = 0, rssiMin: Int? = nil, rssiMax: Int? = nil, snrMin: Double? = nil, snrMax: Double? = nil) {
            self.n = n; self.rssiMin = rssiMin; self.rssiMax = rssiMax; self.snrMin = snrMin; self.snrMax = snrMax
        }
    }

    public struct LogPathResolve: Sendable {
        public var attempted: Int
        public var resolved: Int
        public init(attempted: Int, resolved: Int) { self.attempted = attempted; self.resolved = resolved }
    }

    public struct LogAsks: Sendable {
        public var heard = 0, seen = 0, asks = 0, replies = 0, answered = 0, queue = 0, outstanding = 0
        public var flooded = 0, refused = 0, unmatched = 0, dropped = 0, capped = 0, bonus = 0
        public var sigAnswered: LogSignalRange? = nil
        public var sigSilent: LogSignalRange? = nil
        public init() {}
    }

    public struct LogPing: Sendable {
        public var status: String
        public var sent: Int
        public var echoed: Int
        public var failed: Int
        public init(status: String, sent: Int, echoed: Int, failed: Int) {
            self.status = status; self.sent = sent; self.echoed = echoed; self.failed = failed
        }
    }

    public struct LogNames: Sendable {
        public var wanted = 0, named = 0, asks = 0, replies = 0, dropped = 0, flooded = 0
        public init() {}
    }

    public struct LogHeaderInfo: Sendable {
        public var version: String
        public var nowISO: String
        public var config: Config?
        public var fwVer: Int?
        public var regionsSupported: Bool
        public var companionName: String
        public var companionPubkey: String
        public var uplink: String
        public var pending: Int
        public var lineCount: Int
        public var lineCap: Int?
        public var pathResolve: LogPathResolve?
        public var asks: LogAsks?
        public var names: LogNames?
        public var ping: LogPing?
        public init(version: String, nowISO: String, config: Config?, fwVer: Int?, regionsSupported: Bool,
                    companionName: String, companionPubkey: String, uplink: String, pending: Int,
                    lineCount: Int, lineCap: Int? = nil, pathResolve: LogPathResolve? = nil,
                    asks: LogAsks? = nil, names: LogNames? = nil, ping: LogPing? = nil) {
            self.version = version; self.nowISO = nowISO; self.config = config; self.fwVer = fwVer
            self.regionsSupported = regionsSupported; self.companionName = companionName
            self.companionPubkey = companionPubkey; self.uplink = uplink; self.pending = pending
            self.lineCount = lineCount; self.lineCap = lineCap; self.pathResolve = pathResolve
            self.asks = asks; self.names = names; self.ping = ping
        }
    }

    /// "none yet" rather than an empty bracket: a run with no answers must not print
    /// something that reads like a measurement.
    static func signalRange(_ r: LogSignalRange?) -> String {
        guard let r, r.n > 0 else { return "none yet" }
        func s(_ v: Int?) -> String { v.map { String($0) } ?? "null" }
        func d(_ v: Double?) -> String { v.map { JSONValue.formatNumber($0) } ?? "null" }
        let rssi = r.rssiMin == r.rssiMax ? s(r.rssiMin) + "dBm" : s(r.rssiMin) + " … " + s(r.rssiMax) + "dBm"
        let snr = r.snrMin == r.snrMax ? d(r.snrMin) + "dB" : d(r.snrMin) + " … " + d(r.snrMax) + "dB"
        return String(r.n) + ": rssi " + rssi + ", snr " + snr
    }

    static func padEnd(_ s: String, _ n: Int) -> String {
        // padEnd counts UTF-16 code units; every key here is ASCII.
        s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
    }

    /// Built at share time, never logged, so it can never roll out of the ring buffer the
    /// way a startup line does (two field logs could not be attributed to a version).
    /// Reads the feature flags by name and never iterates the config, so the broker
    /// password cannot reach an exported file.
    /// `title` names the app on the first line of the header.
    public static func buildLogHeader(_ info: LogHeaderInfo, title: String) -> String {
        func row(_ k: String, _ v: String) -> String { padEnd(k, 10) + " " + v }
        func onOff(_ b: Bool) -> String { b ? "on" : "off" }
        var lines = ["=== " + title + " ===", row("app", "v" + info.version), row("generated", info.nowISO)]

        if let c = info.config {
            lines.append(row("config", "loaded — fullRfLog=" + onOff(c.fullRfLog) + " rfSampler=" + onOff(c.rfSampler)
                + " regionDiscovery=" + onOff(c.regionDiscovery)
                + " nodeNames=" + onOff(ConfigLoader.featureEnabled(c, .nodeNames))
                + " verifyAdverts=" + onOff(ConfigLoader.featureEnabled(c, .verifyAdverts))
                + " uplinkPing=" + onOff(ConfigLoader.featureEnabled(c, .uplinkPing))))
        } else {
            lines.append(row("config", "NOT LOADED — nothing can be published; collecting on defaults "
                + "fullRfLog=" + onOff(ConfigLoader.featureEnabled(nil, .fullRfLog))
                + " rfSampler=" + onOff(ConfigLoader.featureEnabled(nil, .rfSampler))
                + " regionDiscovery=" + onOff(ConfigLoader.featureEnabled(nil, .regionDiscovery))
                + " nodeNames=" + onOff(ConfigLoader.featureEnabled(nil, .nodeNames))
                + " verifyAdverts=" + onOff(ConfigLoader.featureEnabled(nil, .verifyAdverts))))
        }

        lines.append(row("firmware", info.fwVer.map { "v" + String($0) } ?? "unknown (device info not read)"))
        let inert = regionInertReason(config: info.config, supported: info.regionsSupported, fwVer: info.fwVer)
        lines.append(row("regions", inert.map { "inert — " + $0 } ?? "active"))

        // Whether path-hash prefixes usually resolve decides if that candidate source pays
        // for itself. Omitted when nothing was tried: "0 of 0" reads as a failure.
        if let p = info.pathResolve, p.attempted > 0 {
            let unresolved = p.attempted - p.resolved
            lines.append(row("path keys", String(p.resolved) + " of " + String(p.attempted)
                + " path-hash prefixes resolved to a pubkey"
                + (unresolved > 0 ? " (" + String(unresolved) + " ambiguous or unknown)" : "")))
        }

        // Region discovery's own ratios: distinct repeaters SEEN, asks SENT, receptions.
        if let a = info.asks {
            lines.append(row("asks", String(a.answered) + " of " + String(a.seen) + " repeaters answered — "
                + String(a.asks) + " asks sent, " + String(a.replies) + " answered, over " + String(a.heard) + " receptions"))
            lines.append(row("asks q", String(a.queue) + " queued, " + String(a.outstanding) + " awaiting a reply, "
                + String(a.dropped) + " timed out, " + String(a.unmatched) + " unmatched replies, " + String(a.flooded) + " sent as FLOOD"
                + (a.refused > 0 ? ", " + String(a.refused) + " refused by the companion (contact list full)" : "")))
            lines.append(row("asks cap", String(a.capped) + " receptions ignored (this encounter had spent its asks), "
                + String(a.bonus) + " extra asks earned by a much stronger reception"))
            lines.append(row("asks sig", "answered " + signalRange(a.sigAnswered) + " | silent " + signalRange(a.sigSilent)))
        }

        if let p = info.ping, p.sent > 0 || !p.status.isEmpty {
            lines.append(row("ping", (p.status.isEmpty ? "" : p.status + " — ") + String(p.sent) + " sent, " + String(p.echoed)
                + " echoed by a repeater, " + String(p.failed) + " failed to send"))
        }
        if let n = info.names, n.wanted > 0 {
            lines.append(row("names", String(n.named) + " of " + String(n.wanted) + " repeaters without a CoreScope name answered — "
                + String(n.asks) + " asks sent, " + String(n.replies) + " answered, " + String(n.dropped) + " timed out, "
                + String(n.flooded) + " sent as FLOOD"))
        }

        if !info.companionPubkey.isEmpty {
            lines.append(row("companion", (info.companionName.isEmpty ? "" : info.companionName + " · ")
                + String(info.companionPubkey.prefix(20)) + "…"))
        }
        lines.append(row("uplink", info.uplink + " — " + String(info.pending) + " pending"))

        // A full buffer means the session started earlier than the oldest line shown.
        let cap = info.lineCap ?? 2000
        lines.append(row("log lines", String(info.lineCount) + (info.lineCount >= cap ? " (buffer full — older lines have rolled out)" : "")))
        lines.append("==============================")
        lines.append("")
        return lines.joined(separator: "\n")
    }
}

public typealias UplinkStateName = Uplink.UplinkStateName
public typealias PushOutcome = Uplink.PushOutcome
public typealias LogHeaderInfo = Uplink.LogHeaderInfo
public typealias LogSignalRange = Uplink.LogSignalRange
