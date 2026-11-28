// What the iOS app needs from the outside world, entered once in Settings: an MQTT broker
// (mqtt:// mqtts:// over TCP or ws:// wss:// over WebSocket, TLS with an optional "do not verify the certificate" switch for self-signed
// brokers) and a CoreScope instance. No HexHound web deployment, no config.json host:
// the values here become a Config through ConfigLoader.fromSettings, with the same rules
// config.json goes through on the web and Android.
//
// The broker password is kept in the Keychain (AppStore routes the key there), the rest in
// UserDefaults.
import HexHoundKit
import Foundation

struct ConnectionSettings: Equatable {
    var mqttUrl = ""
    var mqttUsername = ""
    var mqttPassword = ""
    var mqttVerifyTLS = true
    var corescopeUrl = ""
    // Logging features: on, as FEATURE_DEFAULTS has them for a deployment.
    var fullRfLog = true
    var rfSampler = true
    // The transmitting features start OFF: they spend other people's airtime and
    // repeater budget (config.js NO_CONFIG_DEFAULTS), so the user turns them on knowingly.
    var regionDiscovery = false
    var nodeNames = false
    var uplinkPing = false
    var uplinkChannel = "#hexhound"
    var uplinkScope = ""
    // Records LESS than heard when an advert's signature fails, so it is opt-in.
    var verifyAdverts = false

    static let storeKey = "hexhound.settings"
    static let passwordKey = "hexhound.mqttPassword"

    var isConfigured: Bool { !mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The settings as a config.json-shaped object (never logged: it holds the password).
    func asConfigObject() -> JSONObject {
        JSONObject([
            ("mqttUrl", .string(mqttUrl)), ("mqttUsername", .string(mqttUsername)), ("mqttPassword", .string(mqttPassword)),
            ("mqttVerifyTLS", .bool(mqttVerifyTLS)), ("corescopeUrl", .string(corescopeUrl)),
            ("fullRfLog", .bool(fullRfLog)), ("rfSampler", .bool(rfSampler)), ("regionDiscovery", .bool(regionDiscovery)),
            ("nodeNames", .bool(nodeNames)), ("verifyAdverts", .bool(verifyAdverts)), ("uplinkPing", .bool(uplinkPing)),
            ("uplinkChannel", .string(uplinkChannel)), ("uplinkScope", .string(uplinkScope)),
        ])
    }

    /// Checks what can be checked offline; nil when usable.
    func problem() -> String? {
        let u = mqttUrl.trimmingCharacters(in: .whitespaces).lowercased()
        if u.isEmpty { return tr("set.err.noUrl") }
        if MQTTTransportKind.forURL(u) == nil || URL(string: u)?.host == nil {
            return tr("set.err.badUrl")
        }
        let cs = corescopeUrl.trimmingCharacters(in: .whitespaces)
        if !cs.isEmpty && ConfigLoader.originOf(cs).isEmpty { return tr("set.err.badCorescope") }
        return nil
    }

    @MainActor
    static func load(_ store: AppStore) -> ConnectionSettings {
        var s = ConnectionSettings()
        guard let text = store.getItem(storeKey), let o = (try? JSONValue.parse(text))?.object else { return s }
        func str(_ k: String, _ d: String) -> String { o[k]?.string ?? d }
        func bool(_ k: String, _ d: Bool) -> Bool { o[k]?.bool ?? d }
        s.mqttUrl = str("mqttUrl", s.mqttUrl)
        s.mqttUsername = str("mqttUsername", s.mqttUsername)
        s.mqttVerifyTLS = bool("mqttVerifyTLS", s.mqttVerifyTLS)
        s.corescopeUrl = str("corescopeUrl", s.corescopeUrl)
        s.fullRfLog = bool("fullRfLog", s.fullRfLog)
        s.rfSampler = bool("rfSampler", s.rfSampler)
        s.regionDiscovery = bool("regionDiscovery", s.regionDiscovery)
        s.nodeNames = bool("nodeNames", s.nodeNames)
        s.uplinkPing = bool("uplinkPing", s.uplinkPing)
        s.uplinkChannel = str("uplinkChannel", s.uplinkChannel)
        s.uplinkScope = str("uplinkScope", s.uplinkScope)
        s.verifyAdverts = bool("verifyAdverts", s.verifyAdverts)
        s.mqttPassword = store.getItem(passwordKey) ?? ""
        return s
    }

    @MainActor
    func save(_ store: AppStore) {
        var o = asConfigObject()
        o["mqttPassword"] = nil // Keychain only
        store.setItem(Self.storeKey, JSONValue.object(o).stringify())
        if mqttPassword.isEmpty { store.removeItem(Self.passwordKey) } else { store.setItem(Self.passwordKey, mqttPassword) }
    }
}
