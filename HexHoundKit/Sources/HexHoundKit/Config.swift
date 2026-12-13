// Runtime config — Swift port of src/config.js. The iOS app needs no web
// deployment: the user enters the MQTT broker and the CoreScope instance in Settings
// (ConfigLoader.fromSettings), and the same normalization rules as for config.json apply.
// Nothing is baked into the build, and the broker password never reaches a log.

public struct Config: Equatable, Sendable {
    public var mqttUrl = ""
    public var mqttUsername = ""
    public var mqttPassword = ""
    /// iOS only: false accepts a self-signed / private-CA broker certificate.
    public var mqttVerifyTLS = true
    public var resolveUrl = ""
    public var searchUrl = ""
    public var corescopeUrl = ""
    public var fullRfLog = true
    public var rfSampler = true
    public var regionDiscovery = true
    public var nodeNames = true
    public var verifyAdverts = false
    public var regionAskGapSec: Double = RegionSchedDefaults.askGapMs / 1000
    public var regionTargetGapSec: Double = RegionSchedDefaults.targetGapMs / 1000
    public var regionMaxAsks: Double = RegionSchedDefaults.maxAsks
    public var regionForgetMin: Double = RegionSchedDefaults.forgetMs / 60000
    public var regionBonusSnrDb: Double = RegionSchedDefaults.bonusSnrDb
    public var uplinkPing = false
    public var uplinkChannel = "#hexhound"
    public var uplinkScope = ""
    public var uplinkIntervalSec: Double = 60
    public var uplinkMinMoveM: Double = 250
    public var uplinkMaxPerHour: Double = 50
    public var uplinkSkipDays: Double = 7
    public var uplinkRegionsUrl = ""
    /// Adverts to the standard observer topic under this region code (Observer.swift); off by default.
    public var observerAdverts = false
    public var observerRegion = ""
    /// On, with a usable region code.
    public var observerActive: Bool { observerAdverts && Observer.regionValid(observerRegion) }

    public init() {}
}

/// Defaults of src/regionsched.js, the single source the config falls back to (they were
/// once repeated in config.js and drifted: three asks shipped where four were meant).
public enum RegionSchedDefaults {
    public static let askGapMs: Double = 2000
    public static let targetGapMs: Double = 30000
    public static let maxAsks: Double = 4
    public static let forgetMs: Double = 5 * 60000
    public static let bonusSnrDb: Double = 6
}

public enum Feature: String, CaseIterable, Sendable {
    case fullRfLog, rfSampler, regionDiscovery, nodeNames, verifyAdverts, uplinkPing
}

public struct ConfigError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public enum ConfigLoader {
    /// Absent key in a config.json that EXISTS → on for the logging features (a config
    /// cached before a key existed must not silently switch it off).
    public static let featureDefaults: [Feature: Bool] = [
        .fullRfLog: true, .rfSampler: true, .regionDiscovery: true, .nodeNames: true, .verifyAdverts: false, .uplinkPing: false,
    ]
    /// NO config at all → the transmitting features stay off: without a config the app
    /// knows nothing about whose mesh it is on, and asking spends a stranger's airtime.
    public static let noConfigDefaults: [Feature: Bool] = [
        .fullRfLog: true, .rfSampler: true, .regionDiscovery: false, .nodeNames: false, .verifyAdverts: false, .uplinkPing: false,
    ]

    /// featureEnabled(config, name), including the `config === null` case every gate
    /// used to get wrong.
    public static func featureEnabled(_ config: Config?, _ f: Feature) -> Bool {
        guard let c = config else { return noConfigDefaults[f] == true }
        switch f {
        case .fullRfLog: return c.fullRfLog
        case .rfSampler: return c.rfSampler
        case .regionDiscovery: return c.regionDiscovery
        case .nodeNames: return c.nodeNames
        case .verifyAdverts: return c.verifyAdverts
        case .uplinkPing: return c.uplinkPing
        }
    }

    /// The raw-JSON variant used while normalizing: absent → FEATURE_DEFAULTS.
    static func rawFeature(_ raw: JSONObject, _ f: Feature) -> Bool {
        guard let v = raw[f.rawValue] else { return featureDefaults[f] == true }
        return v.truthy
    }

    /// What a person types as a web address, as an origin: "map.mymesh.org" or
    /// "map.mymesh.org/x" become "https://map.mymesh.org", a full http(s) URL keeps its
    /// scheme. Needs a host with a dot (or localhost); anything else gives "".
    public static func webOrigin(_ value: String) -> String {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return "" }
        let full = s.contains("://") ? s : "https://" + s
        guard let u = URLParts(full), u.scheme == "https" || u.scheme == "http",
              u.host.contains(".") || u.host == "localhost" else { return "" }
        return originOf(full)
    }

    /// scheme://host[:port] of an http(s) URL, or "" for anything else.
    public static func originOf(_ value: String) -> String {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let u = URLParts(s), u.scheme == "https" || u.scheme == "http" else { return "" }
        return u.origin
    }

    /// A tuning value in seconds: a real number ≥ 0, anything else takes the default
    /// (a typo must never turn into "no limit" on a transmitting path).
    static func positiveSeconds(_ v: JSONValue?, _ fallback: Double) -> Double {
        guard let v else { return fallback }
        let n: Double?
        switch v {
        case .number(let d): n = d
        case .string(let s): n = s.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Double(s.trimmingCharacters(in: .whitespaces))
        case .bool(let b): n = b ? 1 : 0
        case .null: n = 0
        case .array(let a): n = a.isEmpty ? 0 : (a.count == 1 ? Double(a[0].jsString) : nil)
        case .object: n = nil
        }
        guard let x = n, x.isFinite, x >= 0 else { return fallback }
        return x
    }

    /// String(raw.x || '').trim()
    static func str(_ v: JSONValue?) -> String {
        guard let v, v.truthy else { return "" }
        return v.jsString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalize(_ rawValue: JSONValue) throws -> Config {
        guard case .object(let raw) = rawValue else { throw ConfigError("config.json: expected a JSON object") }
        var c = Config()
        c.mqttUrl = str(raw["mqttUrl"])
        c.mqttUsername = str(raw["mqttUsername"])
        if let p = raw["mqttPassword"], p != .null { c.mqttPassword = p.jsString } else { c.mqttPassword = "" }
        c.mqttVerifyTLS = raw["mqttVerifyTLS"].map { $0.truthy } ?? true
        c.resolveUrl = str(raw["resolveUrl"])
        c.searchUrl = str(raw["searchUrl"])
        let cs = originOf(raw["corescopeUrl"]?.jsString ?? "")
        c.corescopeUrl = cs.isEmpty ? originOf(raw["resolveUrl"].map { $0 == .null ? "" : $0.jsString } ?? "") : cs
        c.fullRfLog = rawFeature(raw, .fullRfLog)
        c.rfSampler = rawFeature(raw, .rfSampler)
        c.regionDiscovery = rawFeature(raw, .regionDiscovery)
        c.nodeNames = rawFeature(raw, .nodeNames)
        c.verifyAdverts = rawFeature(raw, .verifyAdverts)
        c.regionAskGapSec = positiveSeconds(raw["regionAskGapSec"], RegionSchedDefaults.askGapMs / 1000)
        c.regionTargetGapSec = positiveSeconds(raw["regionTargetGapSec"], RegionSchedDefaults.targetGapMs / 1000)
        c.regionMaxAsks = positiveSeconds(raw["regionMaxAsks"], RegionSchedDefaults.maxAsks)
        c.regionForgetMin = positiveSeconds(raw["regionForgetMin"], RegionSchedDefaults.forgetMs / 60000)
        c.regionBonusSnrDb = positiveSeconds(raw["regionBonusSnrDb"], RegionSchedDefaults.bonusSnrDb)
        c.uplinkPing = rawFeature(raw, .uplinkPing)
        let ch = str(raw["uplinkChannel"])
        c.uplinkChannel = ch.isEmpty ? "#hexhound" : ch
        c.uplinkScope = str(raw["uplinkScope"])
        c.uplinkIntervalSec = positiveSeconds(raw["uplinkIntervalSec"], 60)
        c.uplinkMinMoveM = positiveSeconds(raw["uplinkMinMoveM"], 250)
        c.uplinkMaxPerHour = positiveSeconds(raw["uplinkMaxPerHour"], 50)
        c.uplinkSkipDays = positiveSeconds(raw["uplinkSkipDays"], 7)
        let ru = str(raw["uplinkRegionsUrl"])
        c.uplinkRegionsUrl = !ru.isEmpty ? ru : (c.corescopeUrl.isEmpty ? "" : c.corescopeUrl + "/api/nodes/declared-regions")
        c.observerAdverts = raw["observerAdverts"]?.truthy ?? false
        c.observerRegion = Observer.normalizeRegion(str(raw["observerRegion"]))
        if c.mqttUrl.isEmpty { throw ConfigError("config.json: \"mqttUrl\" is required") }
        return c
    }

    /// The app's Settings → Config. resolve/search/declared-regions all hang off the
    /// CoreScope origin (CoreScope's own API paths), so the user enters one URL.
    public static func fromSettings(_ s: JSONObject) throws -> Config {
        var raw = s
        let cs = webOrigin(s["corescopeUrl"]?.jsString ?? "")
        raw["corescopeUrl"] = .string(cs)
        if !cs.isEmpty {
            raw["resolveUrl"] = .string(cs + "/api/nodes/resolve")
            raw["searchUrl"] = .string(cs + "/api/nodes/search")
        } else {
            raw["resolveUrl"] = nil
            raw["searchUrl"] = nil
        }
        return try normalize(.object(raw))
    }

    /// parseConfigText: an HTML body is named as such (a server or proxy answered with
    /// an app shell), anything else must be a JSON object with mqttUrl.
    public static func parseText(_ text: String) throws -> Config {
        if text.drop(while: { $0.isWhitespace }).hasPrefix("<") {
            throw ConfigError("config.json: got an HTML page instead of JSON — the web server or service worker served the app shell instead of the config (usually means the device is offline)")
        }
        let raw: JSONValue
        do { raw = try JSONValue.parse(text) } catch { throw ConfigError("config.json: invalid JSON — \(error)") }
        return try normalize(raw)
    }
}

/// Minimal WHATWG-ish URL split for origin/host/path handling, enough for the
/// deployment and origin rules (no Foundation URL quirks around trailing dots etc.).
public struct URLParts: Equatable, Sendable {
    public let scheme: String
    public let host: String
    public let port: Int?
    public let path: String

    public init?(_ s: String) {
        guard let u = URLComponents(string: s), let scheme = u.scheme?.lowercased(), let host = u.host, !host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = host.lowercased()
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        self.port = (u.port == defaultPort) ? nil : u.port
        self.path = u.percentEncodedPath.isEmpty ? "/" : u.percentEncodedPath
    }

    /// host[:port] — URL.host in JS.
    public var hostWithPort: String { port.map { host + ":" + String($0) } ?? host }
    public var origin: String { scheme + "://" + hostWithPort }
}

import Foundation
