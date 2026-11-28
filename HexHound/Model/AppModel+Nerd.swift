// Statistics for the Nerd tab: what the radio, the mesh, the uplink and the GPS are doing,
// in more detail than Home needs. Observation only — nothing here decides anything about
// capture, and nothing here goes over MQTT.
import HexHoundKit
import Foundation

struct RawPacketRow: Identifiable, Equatable {
    let id: Int
    let at: Date
    let hex: String
    let snr: Double
    let rssi: Int
    let route: Int?
    let payloadType: Int?
    let hops: [String]
    let heard: String?      // the attributed key, nil when not attributable
    let source: String?     // rxlog / advert / discover
}

struct TimedValue: Identifiable, Equatable {
    let id: Int
    let at: Date
    let value: Double
}

struct NerdStats {
    static let rawCap = 40
    static let seriesCap = 240

    var payloadTypes: [Int: Int] = [:]
    var routeTypes: [Int: Int] = [:]
    var hopCounts: [Int: Int] = [:]        // hops in the path → packets
    var hashSizes: [Int: Int] = [:]        // path-hash bytes → packets with hops
    var sources: [String: Int] = [:]       // rxlog / advert / discover / unattributed
    var snrSeries: [TimedValue] = []
    var rssiSeries: [TimedValue] = []
    var noiseSeries: [TimedValue] = []
    var txDutySeries: [TimedValue] = []    // % of time transmitting between RF samples
    var rxDutySeries: [TimedValue] = []
    var raw: [RawPacketRow] = []
    var framesTotal = 0
    var attributed = 0
    var bestSnr: Double?
    var worstSnr: Double?
    var bestRssi: Int?
    var worstRssi: Int?
    var publishedTotal = 0
    var brokerConnects = 0
    var brokerDrops = 0
    var brokerUpSince: Date?
    var lastRf: JSONObject?
    var prevRf: (at: Date, tx: Double, rx: Double)?
    var sessionStart: Date?
    private var seq = 0

    mutating func next() -> Int { seq += 1; return seq }

    static func payloadName(_ t: Int) -> String {
        switch t {
        case 0: return "REQ"
        case 1: return "RESPONSE"
        case 2: return "TXT_MSG"
        case 3: return "ACK"
        case 4: return "ADVERT"
        case 5: return "GRP_TXT"
        case 6: return "GRP_DATA"
        case 7: return "ANON_REQ"
        case 8: return "PATH"
        case 9: return "TRACE"
        case 10: return "MULTIPART"
        case 11: return "CONTROL"
        case 15: return "RAW_CUSTOM"
        default: return "TYPE_\(t)"
        }
    }

    static func routeName(_ r: Int) -> String {
        ["TRANSPORT_FLOOD", "FLOOD", "DIRECT", "TRANSPORT_DIRECT"][max(0, min(3, r))]
    }
}

extension AppModel {
    func nerdNoteFrame(raw: Bytes, rawHex: String, pkt: ParsedPacket?, snr: Double, rssi: Int, hk: HeardKey?) {
        var n = nerd
        n.framesTotal += 1
        let now = Date()
        if let p = pkt {
            n.payloadTypes[p.payloadType, default: 0] += 1
            n.routeTypes[p.routeType, default: 0] += 1
            n.hopCounts[p.hops.count, default: 0] += 1
            if let h = p.hops.first { n.hashSizes[h.count / 2, default: 0] += 1 }
        }
        n.sources[hk?.src.rawValue ?? "unattributed", default: 0] += 1
        if hk != nil { n.attributed += 1 }
        n.bestSnr = max(n.bestSnr ?? snr, snr)
        n.worstSnr = min(n.worstSnr ?? snr, snr)
        n.bestRssi = max(n.bestRssi ?? rssi, rssi)
        n.worstRssi = min(n.worstRssi ?? rssi, rssi)
        n.snrSeries.append(TimedValue(id: n.next(), at: now, value: snr))
        n.rssiSeries.append(TimedValue(id: n.next(), at: now, value: Double(rssi)))
        if n.snrSeries.count > NerdStats.seriesCap { n.snrSeries.removeFirst(n.snrSeries.count - NerdStats.seriesCap) }
        if n.rssiSeries.count > NerdStats.seriesCap { n.rssiSeries.removeFirst(n.rssiSeries.count - NerdStats.seriesCap) }
        n.raw.insert(RawPacketRow(id: n.next(), at: now, hex: rawHex, snr: snr, rssi: rssi, route: pkt?.routeType,
                                  payloadType: pkt?.payloadType, hops: pkt?.hops ?? [], heard: hk?.heardKey, source: hk?.src.rawValue), at: 0)
        if n.raw.count > NerdStats.rawCap { n.raw.removeLast() }
        nerd = n
    }

    /// An RF sample: the noise floor, and the duty cycle since the previous sample
    /// (airtime counters are cumulative seconds since the companion booted).
    func nerdNoteRf(_ s: JSONObject) {
        var n = nerd
        let now = Date()
        n.lastRf = s
        if let nf = s["noise_floor"]?.double { n.noiseSeries.append(TimedValue(id: n.next(), at: now, value: nf)) }
        if let tx = s["tx_air_secs"]?.double, let rx = s["rx_air_secs"]?.double {
            if let p = n.prevRf {
                let dt = now.timeIntervalSince(p.at)
                if dt > 0, tx >= p.tx, rx >= p.rx {
                    n.txDutySeries.append(TimedValue(id: n.next(), at: now, value: min(100, (tx - p.tx) / dt * 100)))
                    n.rxDutySeries.append(TimedValue(id: n.next(), at: now, value: min(100, (rx - p.rx) / dt * 100)))
                }
            }
            n.prevRf = (now, tx, rx)
        }
        for k in [\NerdStats.noiseSeries, \NerdStats.txDutySeries, \NerdStats.rxDutySeries] where n[keyPath: k].count > NerdStats.seriesCap {
            n[keyPath: k].removeFirst(n[keyPath: k].count - NerdStats.seriesCap)
        }
        nerd = n
    }

    func nerdNoteBroker(_ s: PublisherState) {
        switch s {
        case .connect:
            nerd.brokerConnects += 1
            nerd.brokerUpSince = Date()
        case .offline, .close:
            if nerd.brokerUpSince != nil { nerd.brokerDrops += 1 }
            nerd.brokerUpSince = nil
        default: break
        }
    }

    func resetNerd() {
        nerd = NerdStats()
        nerd.sessionStart = Date()
    }
}
