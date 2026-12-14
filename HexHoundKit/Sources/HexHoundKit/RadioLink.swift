// What a LoRa link between a repeater and a receiver should manage, from the radio settings
// and the ground between them. Used by the terrain profile and the coverage prediction
// (TerrainCoverage). These are estimates for planning: they are shown, never recorded or
// uploaded (only what the companion heard itself goes to CoreScope).
//
// The model, in plain words:
//   - the link budget: transmit power + both antenna gains − cable loss, against the
//     receiver's sensitivity for the spreading factor and bandwidth (LoRa can decode
//     below the noise: about −7.5 dB SNR at SF7 down to −20 dB at SF12);
//   - the loss over open ground: free space near the antenna, further out the two-ray
//     "plane earth" loss (signal and its ground reflection cancel more and more), with the
//     antenna heights measured above the average ground of the path, so a hilltop counts;
//   - the terrain: ITU-R P.526 Bullington, one equivalent knife edge for everything that
//     sticks into the path, with the earth's curve (k = 4/3) raising the ground in the middle.
import Foundation

/// The radio and the antennas of a prediction. Defaults: 22 dBm, 2 dBi at both ends, 1 dB
/// cable, a repeater antenna 10 m above ground and a receiver 1.5 m (a car, a hand).
public struct RadioSetup: Codable, Equatable, Sendable {
    public var freqMHz = 869.525
    public var bwKHz = 250.0
    public var sf = 11
    /// Coding rate 4/5 … 4/8, given as 5…8. It adds redundancy against interference and
    /// fading but does not change the sensitivity (Semtech's tables are per SF and BW).
    public var cr = 5
    public var txDbm = 22.0
    public var txGainDbi = 2.0
    public var rxGainDbi = 2.0
    public var cableLossDb = 1.0
    public var txHeightM = 10.0
    public var rxHeightM = 1.5
    /// The farthest the prediction looks, whatever the budget says (km).
    public var maxRangeKm = 40.0

    public init() {}

    public static let defaults = RadioSetup()

    /// "SF8 · CR4/8 · 62.5 kHz · 869.618 MHz"
    public var radioText: String {
        String(format: "SF%d · CR4/%d · %g kHz · %.3f MHz", sf, cr, bwKHz, freqMHz)
    }

    private enum CodingKeys: String, CodingKey {
        case freqMHz, bwKHz, sf, cr, txDbm, txGainDbi, rxGainDbi, cableLossDb, txHeightM, rxHeightM, maxRangeKm
    }

    /// Settings saved by an older version miss newer keys: those take the defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RadioSetup()
        freqMHz = try c.decodeIfPresent(Double.self, forKey: .freqMHz) ?? d.freqMHz
        bwKHz = try c.decodeIfPresent(Double.self, forKey: .bwKHz) ?? d.bwKHz
        sf = try c.decodeIfPresent(Int.self, forKey: .sf) ?? d.sf
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? d.cr
        txDbm = try c.decodeIfPresent(Double.self, forKey: .txDbm) ?? d.txDbm
        txGainDbi = try c.decodeIfPresent(Double.self, forKey: .txGainDbi) ?? d.txGainDbi
        rxGainDbi = try c.decodeIfPresent(Double.self, forKey: .rxGainDbi) ?? d.rxGainDbi
        cableLossDb = try c.decodeIfPresent(Double.self, forKey: .cableLossDb) ?? d.cableLossDb
        txHeightM = try c.decodeIfPresent(Double.self, forKey: .txHeightM) ?? d.txHeightM
        rxHeightM = try c.decodeIfPresent(Double.self, forKey: .rxHeightM) ?? d.rxHeightM
        maxRangeKm = try c.decodeIfPresent(Double.self, forKey: .maxRangeKm) ?? d.maxRangeKm
    }

    /// The same radio (what the companion sends): a prediction made with another is stale.
    public func sameRadio(_ o: RadioSetup) -> Bool { freqMHz == o.freqMHz && bwKHz == o.bwKHz && sf == o.sf && cr == o.cr }

    /// Takes frequency, bandwidth and spreading factor from the companion's radio line
    /// ("869.525,250,11,5", see CompanionIdentity.radio); the rest stays.
    public func withRadio(_ line: String?) -> RadioSetup {
        guard let line else { return self }
        let p = line.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        var out = self
        if p.count > 0, let f = p[0], f > 100, f < 3000 { out.freqMHz = f }
        if p.count > 1, let b = p[1], b > 1, b <= 1000 { out.bwKHz = b }
        if p.count > 2, let s = p[2], s >= 5, s <= 12 { out.sf = Int(s) }
        if p.count > 3, let c = p[3], c >= 5, c <= 8 { out.cr = Int(c) }
        return out
    }

    /// Keeps every value inside what the settings allow (an edited or decoded value).
    public func clamped() -> RadioSetup {
        var o = self
        o.txDbm = min(36, max(0, o.txDbm))
        o.txGainDbi = min(20, max(-10, o.txGainDbi))
        o.rxGainDbi = min(20, max(-10, o.rxGainDbi))
        o.cableLossDb = min(20, max(0, o.cableLossDb))
        o.txHeightM = min(500, max(0.5, o.txHeightM))
        o.rxHeightM = min(100, max(0.5, o.rxHeightM))
        o.maxRangeKm = min(150, max(1, o.maxRangeKm))
        return o
    }

    public var wavelengthM: Double { 299_792_458 / (freqMHz * 1e6) }
}

public enum LinkBudget {
    public static let noiseFigureDb = 6.0
    /// The k-factor of a standard atmosphere: radio waves bend a little with the earth.
    public static let kFactor = 4.0 / 3.0
    public static let earthRadiusM = 6_371_000.0

    /// The lowest SNR a LoRa receiver still decodes at this spreading factor (Semtech).
    public static func snrLimitDb(sf: Int) -> Double {
        switch sf {
        case ...6: return -5
        case 7: return -7.5
        case 8: return -10
        case 9: return -12.5
        case 10: return -15
        case 11: return -17.5
        default: return -20
        }
    }

    /// Thermal noise in the channel, with the receiver's own noise.
    public static func noiseFloorDbm(bwKHz: Double) -> Double { -174 + 10 * log10(bwKHz * 1000) + noiseFigureDb }

    public static func sensitivityDbm(_ r: RadioSetup) -> Double { noiseFloorDbm(bwKHz: r.bwKHz) + snrLimitDb(sf: r.sf) }

    /// The most path loss the link survives.
    public static func budgetDb(_ r: RadioSetup) -> Double {
        r.txDbm + r.txGainDbi + r.rxGainDbi - r.cableLossDb - sensitivityDbm(r)
    }

    public static func fsplDb(distanceM d: Double, freqMHz f: Double) -> Double {
        20 * log10(max(d, 1) / 1000) + 20 * log10(f) + 32.44
    }

    /// Two-ray ground reflection, far from the antennas.
    public static func planeEarthDb(distanceM d: Double, h1: Double, h2: Double) -> Double {
        40 * log10(max(d, 1)) - 20 * log10(max(h1, 0.5) * max(h2, 0.5))
    }

    /// Open ground: the larger of the two.
    public static func openLossDb(distanceM d: Double, freqMHz f: Double, h1: Double, h2: Double) -> Double {
        max(fsplDb(distanceM: d, freqMHz: f), planeEarthDb(distanceM: d, h1: h1, h2: h2))
    }

    /// How far the link reaches over flat open ground with these antenna heights: the
    /// prediction's outer circle (capped by maxRangeKm).
    public static func flatRangeM(_ r: RadioSetup) -> Double {
        let b = budgetDb(r)
        let dFree = 1000 * pow(10, (b - 20 * log10(r.freqMHz) - 32.44) / 20)
        let dPlane = pow(10, (b + 20 * log10(max(r.txHeightM, 0.5) * max(r.rxHeightM, 0.5))) / 40)
        return min(dFree, dPlane)
    }

    /// Knife-edge diffraction loss J(v) (ITU-R P.526 eq. 31), 0 when the edge is clear.
    public static func knifeEdgeDb(_ v: Double) -> Double {
        guard v > -0.78 else { return 0 }
        return 6.9 + 20 * log10(sqrt((v - 0.1) * (v - 0.1) + 1) + v - 0.1)
    }

    /// The radius of the first Fresnel zone at d1 from one end and d2 from the other.
    public static func fresnelRadiusM(d1: Double, d2: Double, wavelengthM: Double) -> Double {
        guard d1 > 0, d2 > 0 else { return 0 }
        return sqrt(wavelengthM * d1 * d2 / (d1 + d2))
    }

    /// How much the earth's curve lifts the ground at d1 from one end and d2 from the other.
    public static func bulgeM(d1: Double, d2: Double) -> Double { d1 * d2 / (2 * kFactor * earthRadiusM) }
}

/// One path over the ground: the result of LinkBudget for a profile.
public struct LinkResult: Equatable, Sendable {
    public var distanceM: Double
    /// Nothing reaches into the straight line between the antennas.
    public var lineOfSight: Bool
    /// The worst obstacle: where it is (from the repeater) and the loss it adds.
    public var obstacleAtM: Double?
    public var diffractionDb: Double
    public var pathLossDb: Double
    public var rssiDbm: Double
    public var snrDb: Double
    /// Budget left over: ≥ 10 strong, 0…10 marginal, below 0 not expected to work.
    public var marginDb: Double
    /// The smallest clearance of the first Fresnel zone, as a fraction (1 = fully clear,
    /// 0.6 is the usual planning rule, below 0 the line itself is blocked).
    public var fresnelClearance: Double

    public enum Grade: String, Sendable { case strong, marginal, none }
    public var grade: Grade { marginDb >= 10 ? .strong : marginDb >= 0 ? .marginal : .none }
}

public enum PathProfile {
    /// Analyses a ground profile from the repeater (index 0) to the receiver (last index).
    /// `step` is the distance between samples (m), `ground` the terrain height of each
    /// sample (m above sea level). Needs at least 2 samples.
    public static func analyse(ground: [Double], step: Double, radio r: RadioSetup) -> LinkResult {
        ground.withUnsafeBufferPointer { analyse($0, count: ground.count, step: step, radio: r) }
    }

    /// The same on the first `count` samples of a buffer (the coverage sweep reuses one
    /// radial for every receiver position along it).
    static func analyse(_ g: UnsafeBufferPointer<Double>, count n: Int, step: Double, radio r: RadioSetup) -> LinkResult {
        let D = Double(n - 1) * step
        let lambda = r.wavelengthM
        let htx = g[0] + r.txHeightM
        let hrx = g[n - 1] + r.rxHeightM
        let twoKR = 2 * LinkBudget.kFactor * LinkBudget.earthRadiusM
        // Bullington: the steepest slope from each antenna to the ground between them.
        var sTx = -Double.infinity, sRx = -Double.infinity
        var vMax = -Double.infinity, vAt: Double?
        var minClear = Double.infinity
        var groundSum = 0.0
        if n > 2 {
            for i in 1..<(n - 1) {
                let d1 = Double(i) * step, d2 = D - d1
                let h = g[i] + d1 * d2 / twoKR
                groundSum += g[i]
                let st = (h - htx) / d1
                if st > sTx { sTx = st }
                let sr = (h - hrx) / d2
                if sr > sRx { sRx = sr }
                let line = (htx * d2 + hrx * d1) / D
                let v = (h - line) * sqrt(2 * D / (lambda * d1 * d2))
                if v > vMax { vMax = v; vAt = d1 }
                let f1 = LinkBudget.fresnelRadiusM(d1: d1, d2: d2, wavelengthM: lambda)
                let clear = (line - h) / f1
                if clear < minClear { minClear = clear }
            }
        }
        let sLine = (hrx - htx) / max(D, 1)
        let los = n <= 2 || sTx < sLine
        var diff = 0.0
        var obstacle: Double? = nil
        if los {
            diff = LinkBudget.knifeEdgeDb(vMax)
            if diff > 0 { obstacle = vAt }
        } else {
            // the two slopes meet at the equivalent edge
            let db = (hrx - htx + sRx * D) / (sTx + sRx)
            let d1 = min(max(db, step * 0.5), D - step * 0.5), d2 = D - d1
            let v = (htx + sTx * d1 - (htx * d2 + hrx * d1) / D) * sqrt(2 * D / (lambda * d1 * d2))
            diff = LinkBudget.knifeEdgeDb(v)
            obstacle = d1
        }
        // Open ground's loss is the floor for every path: free space plus the edge, or the
        // plane-earth loss with the antenna heights above the path's average ground (a
        // hilltop counts), whichever is larger.
        let mean = n > 2 ? groundSum / Double(n - 2) : (g[0] + g[n - 1]) / 2
        let h1 = max(r.txHeightM, htx - mean), h2 = max(r.rxHeightM, hrx - mean)
        let loss = max(LinkBudget.fsplDb(distanceM: D, freqMHz: r.freqMHz) + diff,
                       LinkBudget.planeEarthDb(distanceM: D, h1: h1, h2: h2))
        let rssi = r.txDbm + r.txGainDbi + r.rxGainDbi - r.cableLossDb - loss
        return LinkResult(distanceM: D, lineOfSight: los, obstacleAtM: obstacle, diffractionDb: diff, pathLossDb: loss,
                          rssiDbm: rssi, snrDb: rssi - LinkBudget.noiseFloorDbm(bwKHz: r.bwKHz),
                          marginDb: LinkBudget.budgetDb(r) - loss,
                          fresnelClearance: minClear.isFinite ? minClear : 1)
    }
}
