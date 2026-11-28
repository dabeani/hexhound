// Automatic flood scope for uplink pings — Swift port of src/autoscope.js: which region
// to send the next ping in, chosen from what the repeaters around the companion forward.
//
// A repeater forwards a TRANSPORT_FLOOD only for a region it has flood-allowed, and an
// unscoped FLOOD only when '*' is flood-allowed; the regions it declares
// (ANON_REQ_TYPE_REGIONS) are exactly those. So a fixed scope fails wherever the
// repeaters in range do not declare it: a 'be' ping just over the border in NL reaches
// only the few repeaters that also list 'be'.
//
// Sources of declared regions, newest wins per repeater: CoreScope
// GET /api/nodes/declared-regions, and this session's own region-discovery answers.

public struct RegionEntry: Equatable, Sendable {
    public var regions: Set<String>
    public var wildcard: Bool
    public var at: Millis
    public init(regions: Set<String>, wildcard: Bool, at: Millis) { self.regions = regions; self.wildcard = wildcard; self.at = at }
}

/// pubkey → entry in insertion order (a JS Map): a later set of a key replaces in place.
public typealias RegionTable = [(String, RegionEntry)]

public struct ScopeChoice: Equatable, Sendable {
    public enum Mode: String, Equatable, Sendable { case scope, unscoped, `default` }
    public var mode: Mode
    public var scope: String
    public var reason: String
    /// The region key, filled in by the caller for mode .scope.
    public var key: Bytes?
    public init(mode: Mode, scope: String, reason: String, key: Bytes? = nil) {
        self.mode = mode; self.scope = scope; self.reason = reason; self.key = key
    }
}

public enum AutoScope {
    /// "around the companion" = heard directly in the last 5 minutes
    public static let heardWindowMs: Millis = 5 * 60000
    /// CMD_GET_DEFAULT_FLOOD_SCOPE landed with FIRMWARE_VER_CODE 10, the explicit
    /// un-scoped CMD_SET_FLOOD_SCOPE variant with 12.
    public static let defaultScopeMinFw = 10
    public static let unscopedMinFw = 12
    static let cmdSetFloodScope: UInt8 = 54
    static let cmdGetDefaultFloodScope: UInt8 = 64
    public static let respCodeDefaultFloodScope: UInt8 = 28

    public static func normRegion(_ r: String) -> String {
        var s = r.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("#") { s.removeFirst() }
        return s
    }

    /// config.uplinkScope: one region or a comma-separated preference list ("de,nl,be").
    /// Order breaks ties.
    public static func parseScopeList(_ v: String) -> [String] {
        var out: [String] = []
        for s in v.split(separator: ",", omittingEmptySubsequences: false) {
            let n = normRegion(String(s))
            if !n.isEmpty && n != "*" && !out.contains(n) { out.append(n) }
        }
        return out
    }

    /// Makes the next flood go out un-scoped, whatever the companion's default (v12+).
    public static func buildUnscopedFrame() -> Bytes { [cmdSetFloodScope, 1] }

    public static func buildGetDefaultScope() -> Bytes { [cmdGetDefaultFloodScope] }

    /// [28][name 31][key 16], or [28] alone for "no default". The region name without
    /// '#', "" for none, nil when the frame is not that reply.
    public static func parseDefaultScope(_ frame: Bytes?) -> String? {
        guard let frame, frame.first == respCodeDefaultFloodScope else { return nil }
        if frame.count < 2 { return "" }
        let raw = frame.sliced(1, 32)
        let end = raw.firstIndex(of: 0)
        return normRegion(utf8Decode(end.map { raw.sliced(0, $0) } ?? raw))
    }

    static func tableSet(_ t: inout RegionTable, _ k: String, _ e: RegionEntry) {
        if let i = t.firstIndex(where: { $0.0 == k }) { t[i].1 = e } else { t.append((k, e)) }
    }

    /// pubkey → entry from the server list and this session's answers. A session answer
    /// is newer than anything the server had before the session, so it replaces it.
    public static func mergeRegionTable(serverNodes: [JSONValue], sessionAnswers: [RegionAnswer]) -> RegionTable {
        var t: RegionTable = []
        for n in serverNodes {
            guard let pk = n["pubkey"]?.string else { continue }
            let regs = (n["regions"]?.array ?? []).map { normRegion($0.jsString) }
            tableSet(&t, pk.lowercased(), RegionEntry(regions: Set(regs), wildcard: n["wildcard"]?.truthy ?? false, at: 0))
        }
        for a in sessionAnswers {
            let regs = a.regions.map(normRegion)
            tableSet(&t, a.target.lowercased(), RegionEntry(
                regions: Set(regs.filter { !$0.isEmpty && $0 != "*" }), wildcard: regs.contains("*"), at: a.at))
        }
        return t
    }

    /// Maps heard keys (2+ byte prefixes or full pubkeys) to table entries. A prefix that
    /// fits more than one repeater is skipped: guessing would count the wrong regions.
    public static func matchHeard(_ heardKeys: [String], _ table: RegionTable) -> RegionTable {
        var out: RegionTable = []
        for k in heardKeys {
            let key = k.lowercased()
            if key.count < 4 { continue }
            var hit: (String, RegionEntry)?
            var n = 0
            for (pk, e) in table where pk.hasPrefix(key) {
                hit = (pk, e)
                n += 1
                if n > 1 { break }
            }
            if n == 1, let h = hit { tableSet(&out, h.0, h.1) }
        }
        return out
    }

    /// Picks the scope of the next ping. Candidates are the companion's default first,
    /// then prefs in order; the candidate the most heard repeaters forward wins, order
    /// breaking ties. Counting, not "first that fits": one Belgian repeater over the
    /// border that also lists 'nl' must not outvote the Dutch ones around it. No
    /// candidate forwarded but '*' is: un-scoped. Nothing known: the companion default.
    public static func chooseScope(prefs: [String], companionDefault: String?, heardKeys: [String], table: RegionTable) -> ScopeChoice {
        let matched = matchHeard(heardKeys, table)
        let def = companionDefault ?? ""
        func fallback(_ reason: String) -> ScopeChoice { ScopeChoice(mode: .default, scope: def, reason: reason) }
        if matched.isEmpty { return fallback("no declared regions for the repeaters heard") }
        var cands: [String] = []
        if !def.isEmpty { cands.append(def) }
        for p in prefs where !cands.contains(p) { cands.append(p) }
        var best: String?
        var bestN = 0
        var counts: [String] = []
        for c in cands {
            let n = matched.filter { $0.1.regions.contains(c) }.count
            counts.append(c + " " + String(n))
            if n > bestN { best = c; bestN = n }
        }
        let of = " of " + String(matched.count) + " repeaters (" + counts.joined(separator: ", ") + ")"
        if let best { return ScopeChoice(mode: .scope, scope: best, reason: String(bestN) + of) }
        let wild = matched.filter { $0.1.wildcard }.count
        if wild > 0 {
            let reason = "none of " + cands.joined(separator: ",") + "; " + String(wild)
                + jsReplaceFirst(of, " (", " flood unscoped (")
            return ScopeChoice(mode: .unscoped, scope: "", reason: reason)
        }
        return fallback("none of " + cands.joined(separator: ",") + " nor unscoped" + of)
    }

    /// String.prototype.replace with a string pattern: first occurrence only.
    static func jsReplaceFirst(_ s: String, _ find: String, _ with: String) -> String {
        guard let r = s.range(of: find) else { return s }
        return s.replacingCharacters(in: r, with: with)
    }

    /// Keeps the heard map inside the window.
    public static func pruneHeard(_ heard: inout [String: Millis], now: Millis, windowMs: Millis = heardWindowMs) {
        heard = heard.filter { now - $0.value <= windowMs }
    }
}

import Foundation
