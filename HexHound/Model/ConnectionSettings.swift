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
    // Discover on the road (DiscoverTrigger): a zero-hop discover after moving discoverEveryM
    // metres, at most once per discoverGapS seconds. On by default (user 2026-12-06): its
    // answers are the direct neighbours HexHound exists to map. Stored next to the config
    // keys but not part of the config object.
    var autoDiscover = true
    var discoverEveryM = DiscoverPlan.defaultEveryM
    var discoverGapS = DiscoverPlan.defaultGapS
    // Adverts as an observer (Observer.swift): off by default, and only with a region code.
    var observerAdverts = false
    var observerRegion = ""
    // Which receptions of a radio with several SFs (LR2021) are uploaded: the main SF, all, or
    // one. Stored next to the config keys, not part of the config object.
    var mqttSF = SFChoice.main

    static let storeKey = "hexhound.settings"
    static let passwordKey = "hexhound.mqttPassword"

    var isConfigured: Bool { !mqttUrl.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The connection: broker and CoreScope. Saved with "Check & save" in Settings, as it
    /// restarts the session; everything else saves as it changes (`takeFeatures`).
    func sameConnection(_ o: ConnectionSettings) -> Bool {
        mqttUrl == o.mqttUrl && mqttUsername == o.mqttUsername && mqttPassword == o.mqttPassword
            && mqttVerifyTLS == o.mqttVerifyTLS && corescopeUrl == o.corescopeUrl
    }

    mutating func takeConnection(from d: ConnectionSettings) {
        mqttUrl = d.mqttUrl; mqttUsername = d.mqttUsername; mqttPassword = d.mqttPassword
        mqttVerifyTLS = d.mqttVerifyTLS; corescopeUrl = d.corescopeUrl
    }

    /// The features from the Settings form, as far as they are valid. `typing`: a text or
    /// number field is still being edited, so only the switches are taken (a half-typed
    /// ping channel must never be written to the companion).
    mutating func takeFeatures(from d: ConnectionSettings, typing: Bool) {
        fullRfLog = d.fullRfLog; rfSampler = d.rfSampler; regionDiscovery = d.regionDiscovery
        nodeNames = d.nodeNames; verifyAdverts = d.verifyAdverts; autoDiscover = d.autoDiscover
        observerAdverts = d.observerAdverts; mqttSF = d.mqttSF
        if !typing {
            let region = Observer.normalizeRegion(d.observerRegion)
            if region.isEmpty || Observer.regionValid(region) { observerRegion = region }
            if DiscoverPlan.everyMValid(d.discoverEveryM) { discoverEveryM = d.discoverEveryM }
            if DiscoverPlan.gapSValid(d.discoverGapS) { discoverGapS = d.discoverGapS }
            let ch = d.uplinkChannel.trimmingCharacters(in: .whitespaces)
            if Self.pingChannelValid(ch) { uplinkChannel = ch }
            uplinkScope = d.uplinkScope.trimmingCharacters(in: .whitespaces)
        }
        // never on with a channel the companion could not take
        uplinkPing = d.uplinkPing && Self.pingChannelValid(uplinkChannel)
    }

    /// The settings as a config.json-shaped object (never logged: it holds the password).
    func asConfigObject() -> JSONObject {
        JSONObject([
            ("mqttUrl", .string(mqttUrl)), ("mqttUsername", .string(mqttUsername)), ("mqttPassword", .string(mqttPassword)),
            ("mqttVerifyTLS", .bool(mqttVerifyTLS)), ("corescopeUrl", .string(corescopeUrl)),
            ("fullRfLog", .bool(fullRfLog)), ("rfSampler", .bool(rfSampler)), ("regionDiscovery", .bool(regionDiscovery)),
            ("nodeNames", .bool(nodeNames)), ("verifyAdverts", .bool(verifyAdverts)), ("uplinkPing", .bool(uplinkPing)),
            ("uplinkChannel", .string(uplinkChannel)), ("uplinkScope", .string(uplinkScope)),
            ("observerAdverts", .bool(observerAdverts)), ("observerRegion", .string(observerRegion)),
        ])
    }

    /// Checks what can be checked offline; nil when usable.
    /// The viewer (Mac) has only the CoreScope address: it must be one, or empty.
    func corescopeProblem() -> String? {
        let cs = corescopeUrl.trimmingCharacters(in: .whitespaces)
        if !cs.isEmpty && ConfigLoader.webOrigin(cs).isEmpty { return tr("set.err.badCorescope") }
        return nil
    }

    func problem() -> String? {
        // The broker is step two: without one, coverage mapping is off and the map still works.
        let u = mqttUrl.trimmingCharacters(in: .whitespaces).lowercased()
        if !u.isEmpty && (MQTTTransportKind.forURL(u) == nil || URL(string: u)?.host == nil) {
            return tr("set.err.badUrl")
        }
        let cs = corescopeUrl.trimmingCharacters(in: .whitespaces)
        if !cs.isEmpty && ConfigLoader.webOrigin(cs).isEmpty { return tr("set.err.badCorescope") }
        if !DiscoverPlan.everyMValid(discoverEveryM) {
            return tr("set.err.discoverM.fmt", DiscoverPlan.minEveryM, DiscoverPlan.maxEveryM)
        }
        if !DiscoverPlan.gapSValid(discoverGapS) {
            return tr("set.err.discoverS.fmt", DiscoverPlan.minGapS, DiscoverPlan.maxGapS)
        }
        if uplinkPing && !Self.pingChannelValid(uplinkChannel) { return tr("set.err.pingChannel") }
        if observerAdverts && !Observer.regionValid(observerRegion) { return tr("set.err.observerRegion") }
        return nil
    }

    /// A hashtag channel as MeshCore names them: "#" and a name, no spaces, and short enough
    /// for the companion's 32-byte channel name. Its key is made from the whole name, "#"
    /// included, so without it the companion would join a different channel than other apps.
    static func pingChannelValid(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("#") && t.count >= 2 && t.utf8.count <= 31 && !t.contains(" ")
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
        s.autoDiscover = bool("autoDiscover", s.autoDiscover)
        s.observerAdverts = bool("observerAdverts", s.observerAdverts)
        s.observerRegion = str("observerRegion", s.observerRegion)
        s.mqttSF = SFChoice(stored: o["mqttSF"]?.string)
        // A stored value out of range (hand-edited, older build) falls back to the default.
        if let m = o["discoverEveryM"]?.int, DiscoverPlan.everyMValid(m) { s.discoverEveryM = m }
        if let g = o["discoverGapS"]?.int, DiscoverPlan.gapSValid(g) { s.discoverGapS = g }
        s.mqttPassword = store.getItem(passwordKey) ?? ""
        return s
    }

    @MainActor
    func save(_ store: AppStore) {
        var o = asConfigObject()
        o["mqttPassword"] = nil // Keychain only
        o["autoDiscover"] = .bool(autoDiscover)
        o["discoverEveryM"] = .number(Double(discoverEveryM))
        o["discoverGapS"] = .number(Double(discoverGapS))
        o["mqttSF"] = .string(mqttSF.stored)
        store.setItem(Self.storeKey, JSONValue.object(o).stringify())
        if mqttPassword.isEmpty { store.removeItem(Self.passwordKey) } else { store.setItem(Self.passwordKey, mqttPassword) }
    }
}
