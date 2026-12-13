// Publishes buffered records to MQTT in the meshcoretomqtt-compatible format CoreScope's
// ingestor consumes — Swift port of src/publisher.js. Topics:
//   meshcore/client/{PUBLIC_KEY}/packets   receptions (the contract, AGENTS.md)
//   …/rf       RF environment samples      …/regions  region-discovery answers
//   …/names    names repeaters gave        …/uplink   uplink pings
//   meshcore/{REGION}/{PUBLIC_KEY}/packets|status   adverts as an observer (opt-in, Observer.swift)
// The payload builders must stay byte-identical to the JS ones; GoldenUploadTests
// compares them against JSON.stringify of the JS publisher's own output.
import Foundation

public enum PublisherState: String, Sendable {
    case connect, reconnect, offline, close, error
}

@MainActor
public final class Publisher: PublisherLike {
    /// Stated explicitly so the log can quote it (publisher.js KEEPALIVE_SECS).
    public static let keepaliveSecs = 60

    // Every Publisher gets a monotonic id: a single status handler in the app hears every
    // instance ever created, and without an id a retired client's failures (its own
    // reconnect loop) were indistinguishable from the live one's and overwrote the
    // broker state — ~18 'Keepalive timeout' lines against one successful connect.
    private static var seq = 0

    public let id: Int
    public var onStatus: ((PublisherState, String?, Int) -> Void)?
    private let client: MQTTClient
    private var ended = false

    public init(url: String, username: String, password: String, clientId: String, verifyTLS: Bool = true,
                transport: (@MainActor () -> WebSocketTransport)? = nil, options tweak: ((inout MQTTOptions) -> Void)? = nil) {
        Publisher.seq += 1
        id = Publisher.seq
        // clientId = companion pubkey; the EMQX ACL binds topics to ${clientid}.
        var o = MQTTOptions(url: url, username: username, password: password, clientId: clientId)
        o.keepaliveSecs = Publisher.keepaliveSecs
        o.reconnectPeriodMs = 4000
        o.clean = true
        o.verifyTLS = verifyTLS
        tweak?(&o)
        client = MQTTClient(o, transport: transport)
    }

    private var firstConnect: CheckedContinuation<Void, Error>?

    /// Resolves on the first CONNACK, rejects on the first error. The status handler
    /// stays attached for the client's whole life: an error with no listener must never
    /// wedge the reconnect loop (the mqtt.js failure that left every reception pending).
    public func connect() async throws {
        client.onEvent = { [weak self] ev in self?.handle(ev) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            firstConnect = c
            client.connect()
        }
    }

    private func handle(_ ev: MQTTEvent) {
        switch ev {
        case .connect(let rc):
            emit(.connect, String(rc))
            firstConnect?.resume(); firstConnect = nil
        case .reconnect: emit(.reconnect, nil)
        case .offline: emit(.offline, nil)
        case .close: emit(.close, nil)
        case .error(let m):
            emit(.error, m)
            firstConnect?.resume(throwing: MQTTError(m)); firstConnect = nil
        }
    }

    private func emit(_ s: PublisherState, _ arg: String?) { onStatus?(s, arg, id) }

    public func connected() -> Bool { !ended && client.connected }

    /// Forces a fresh attempt ("Push pending now"). Declines (false) while a CONNECT is
    /// still unanswered: forcing one then orphaned the previous socket, and when that
    /// orphan closed it tore down the live session (field log 2026-09-19).
    @discardableResult
    public func reconnect() -> Bool { ended ? false : client.reconnect() }

    public func end() {
        ended = true
        firstConnect?.resume(throwing: MQTTError("publisher ended")); firstConnect = nil
        client.end()
    }

    /// QoS 1. A dead socket never acks, so the timeout rejects instead: the record stays
    /// queued and the drain loop retries after the reconnect.
    public func publish(_ rxPubkey: String, _ rec: JSONObject, name: String, timeoutMs: Double = 8000) async throws {
        let topic = Publisher.topicFor(rxPubkey, rec)
        let payload = JSONValue.object(Publisher.payloadFor(rxPubkey, rec, name: name)).stringify()
        let client = self.client
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let race = PublishRace(c)
            race.timer = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutMs * 1_000_000))
                if !Task.isCancelled { race.finish(.failure(MQTTError("publish timeout"))) }
            }
            Task { @MainActor in
                do { try await client.publish(topic: topic, payload: payload); race.finish(.success(())) }
                catch { race.finish(.failure(error)) }
            }
        }
    }

    /// Ack or timeout, whichever comes first; settles once.
    @MainActor
    private final class PublishRace {
        private var cont: CheckedContinuation<Void, Error>?
        var timer: Task<Void, Never>?
        init(_ c: CheckedContinuation<Void, Error>) { cont = c }
        func finish(_ r: Result<Void, Error>) {
            guard let c = cont else { return }
            cont = nil
            timer?.cancel()
            c.resume(with: r)
        }
    }

    // MARK: - Payloads (the contract)

    /// rec[key] with JS semantics: absent → nil (dropped when serialized). JSON null
    /// stays null, as JSON.stringify keeps a null field.
    private static func f(_ rec: JSONObject, _ key: String) -> JSONValue? { rec[key] }

    private static func truthy(_ v: JSONValue?) -> Bool { v?.truthy ?? false }

    /// `x || undefined`
    private static func orUndefined(_ v: JSONValue?) -> JSONValue? { truthy(v) ? v : nil }

    private static func origin(_ name: String) -> JSONValue? { name.isEmpty ? nil : .string(name) }

    private static func gps(_ rec: JSONObject) -> JSONValue {
        .object(JSONObject([("lat", f(rec, "lat")), ("lon", f(rec, "lon")), ("acc_m", f(rec, "acc_m"))]))
    }

    /// `rec.lat != null && rec.lon != null` (loose: undefined and null both fail).
    private static func hasPosition(_ rec: JSONObject) -> Bool {
        if let a = rec["lat"], a != .null, let b = rec["lon"], b != .null { return true }
        return false
    }

    /// One reception. `name` is the companion's self-reported name (SELF_INFO), sent as
    /// "origin" so the server can label this observer even if it never advertised.
    public static func buildPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "rx_at")),
            ("type", "PACKET"),
            ("direction", "rx"),
            ("raw", f(rec, "raw")),
            ("SNR", f(rec, "snr")),
            ("RSSI", f(rec, "rssi")),
            ("gps", gps(rec)),
        ])
    }

    /// One RF environment sample. Additive: a new type on a new topic.
    public static func buildRfPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        var p = JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "at")),
            ("type", "RF_SAMPLE"),
            ("gps", gps(rec)),
            ("stationary", .bool(truthy(rec["stationary"]))),
        ])
        for k in ["uptime_secs", "battery_mv", "queue_len", "errors", "noise_floor", "last_rssi", "last_snr",
                  "tx_air_secs", "rx_air_secs", "recv", "sent", "flood_rx", "direct_rx", "flood_tx", "direct_tx"] {
            p[k] = f(rec, k)
        }
        // recv_errors exists only in the 30-byte stats frame; absent must stay absent.
        if rec.has("recv_errors") { p["recv_errors"] = rec["recv_errors"] }
        return p
    }

    /// One region-discovery answer. `regions` may legitimately be [] and is kept.
    public static func buildRegionsPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "at")),
            ("type", "REGIONS"),
            ("target", f(rec, "target")),
            ("regions", f(rec, "regions")),
            ("truncated", f(rec, "truncated")),
            ("repeater_clock", f(rec, "repeater_clock")),
            ("gps", gps(rec)),
        ])
    }

    /// One name a repeater gave for itself. gps is where the companion was, omitted
    /// without a fix.
    public static func buildNamesPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        var p = JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "at")),
            ("type", "NODE_NAME"),
            ("target", f(rec, "target")),
            ("name", f(rec, "name")),
            ("repeater_clock", f(rec, "repeater_clock")),
        ])
        if hasPosition(rec) { p["gps"] = gps(rec) }
        return p
    }

    /// One uplink ping: the tag sent on the channel, the packet hash from our first echo
    /// (absent with no echo), and every re-broadcast heard.
    public static func buildUplinkPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        var p = JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "at")),
            ("type", "UPLINK_PING"),
            ("tag", f(rec, "tag")),
            ("channel", f(rec, "channel")),
            ("scope", orUndefined(rec["scope"])),
            ("pkt_hash", orUndefined(rec["pkt_hash"])),
            ("echoes", f(rec, "echoes")),
        ])
        if hasPosition(rec) { p["gps"] = gps(rec) }
        return p
    }

    /// One advert as an observer reports it (Observer.swift); gps only with a fix.
    public static func buildObserverPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        var p = JSONObject([
            ("origin_id", .string(rxPubkey)),
            ("origin", origin(name)),
            ("timestamp", f(rec, "rx_at")),
            ("type", "PACKET"),
            ("direction", "rx"),
            ("raw", f(rec, "raw")),
            ("SNR", f(rec, "snr")),
            ("RSSI", f(rec, "rssi")),
        ])
        if hasPosition(rec) { p["gps"] = gps(rec) }
        return p
    }

    /// The companion as an observer: online, its name and key, and the app that sends.
    /// Same shape as a MeshCore observer's own /status: device facts at the top level,
    /// counters nested under "stats" (left out when none are known).
    public static func buildObserverStatusPayload(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        let stats = JSONObject(Observer.statsKeys.map { ($0, f(rec, $0)) })
        return JSONObject([
            ("status", "online"),
            ("timestamp", f(rec, "at")),
            ("origin", origin(name)),
            ("origin_id", .string(rxPubkey)),
            ("client_version", f(rec, "client_version")),
            ("model", f(rec, "model")),
            ("firmware_version", f(rec, "firmware_version")),
            ("radio", f(rec, "radio")),
            ("repeat", f(rec, "repeat")),
            ("stats", stats.count == 0 ? nil : .object(stats)),
        ])
    }

    private static func kind(_ rec: JSONObject) -> String? { rec["kind"]?.string }

    /// A record with NO kind is a reception queued before kinds existed; it must keep working.
    public static func topicFor(_ rxPubkey: String, _ rec: JSONObject) -> String {
        if kind(rec) == "observer" || kind(rec) == "observer_status" {
            return Observer.topic(region: rec["region"]?.string ?? "", pubkey: rxPubkey, status: kind(rec) == "observer_status")
        }
        let suffix: String
        switch kind(rec) {
        case "rf": suffix = "/rf"
        case "regions": suffix = "/regions"
        case "names": suffix = "/names"
        case "uplink": suffix = "/uplink"
        default: suffix = "/packets"
        }
        return "meshcore/client/" + rxPubkey + suffix
    }

    public static func payloadFor(_ rxPubkey: String, _ rec: JSONObject, name: String) -> JSONObject {
        switch kind(rec) {
        case "rf": return buildRfPayload(rxPubkey, rec, name: name)
        case "regions": return buildRegionsPayload(rxPubkey, rec, name: name)
        case "names": return buildNamesPayload(rxPubkey, rec, name: name)
        case "uplink": return buildUplinkPayload(rxPubkey, rec, name: name)
        case "observer": return buildObserverPayload(rxPubkey, rec, name: name)
        case "observer_status": return buildObserverStatusPayload(rxPubkey, rec, name: name)
        default: return buildPayload(rxPubkey, rec, name: name)
        }
    }
}

extension Publisher {
    /// PublisherLike conformance with the default timeout.
    public func publish(_ rxPubkey: String, _ rec: JSONObject, name: String) async throws {
        try await publish(rxPubkey, rec, name: name, timeoutMs: 8000)
    }
}
