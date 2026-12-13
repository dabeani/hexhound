// Home's cockpit: the one big button that always says the next step, the single status
// line that replaces a stack of warning chips, and where a heard node sits on the radar.
import Foundation

public enum Cockpit {
    /// What the big button on Home offers.
    public enum Step: Equatable, Sendable {
        case setUp          // no broker yet: open the setup
        case connect        // ready, no companion connected
        case connecting     // a connect is running
        case driving        // a session runs: tap to stop
    }

    public static func step(configured: Bool, connected: Bool, connecting: Bool) -> Step {
        if connected { return .driving }
        if connecting { return .connecting }
        return configured ? .connect : .setUp
    }

    /// Home's "what's next" line under the big button: the one thing to do now, in words.
    public enum Next: Equatable, Sendable {
        case setUp                  // nothing set up yet
        case addBroker              // the map works; mapping needs the MQTT broker
        case connect                // ready: switch the radio on and start
        case connectKnown           // ready, the radio used last is remembered
        case connecting
        case listen                 // driving, nothing heard yet
        case mapping(receptions: Int)
        case parked                 // driving, standing still
        case fix                    // driving with a problem: the status line above says which
    }

    public static func next(step: Step, mappingOff: Bool, knowsCompanion: Bool, receptions: Int, status: Status) -> Next {
        switch step {
        case .setUp: return mappingOff ? .addBroker : .setUp
        case .connect: return knowsCompanion ? .connectKnown : .connect
        case .connecting: return .connecting
        case .driving:
            if status.isProblem { return .fix }
            if status == .parked { return .parked }
            return receptions > 0 ? .mapping(receptions: receptions) : .listen
        }
    }

    /// The one status line: the most important problem, or "all good".
    public enum Status: Equatable, Sendable {
        case idle                  // no session
        case linkDown              // companion link lost during a session
        case noGPS                 // session but no usable fix
        case uploadDown(pending: Int)  // broker unreachable (receptions wait)
        case reconnecting(pending: Int)
        case parked                // idle gate: standing still, nothing recorded
        case allGood(pending: Int)
        case loginNeeded           // CoreScope takes only linked companions: log in first
        case held(pending: Int)    // logged in, but this companion is not linked (yet)

        public var isProblem: Bool {
            switch self {
            case .linkDown, .noGPS, .uploadDown, .loginNeeded, .held: return true
            default: return false
            }
        }
    }

    public enum Upload: Sendable { case idle, ok, reconnecting, down }

    /// What the CoreScope account still needs before uploads can go out.
    public enum AccountNeed: Sendable { case none, login, link }

    /// Which AccountNeed applies. Only a CoreScope that accepts nothing but linked
    /// companions needs anything: without a login the receptions would wait forever.
    public static func accountNeed(enabled: Bool, requireLinked: Bool, loggedIn: Bool, holding: Bool) -> AccountNeed {
        guard requireLinked else { return .none }
        if enabled && !loggedIn { return .login }
        return holding ? .link : .none
    }

    /// Ordered by what stops capture first: no link > no GPS > account > no upload > parked.
    /// A missing login shows even before a drive, so it is fixed before the first one.
    public static func status(connected: Bool, linkUp: Bool, gpsOk: Bool, upload: Upload,
                              parked: Bool, pending: Int, account: AccountNeed = .none) -> Status {
        guard connected else { return account == .login ? .loginNeeded : .idle }
        if !linkUp { return .linkDown }
        if !gpsOk { return .noGPS }
        switch account {
        case .login: return .loginNeeded
        case .link: return .held(pending: pending)
        case .none: break
        }
        switch upload {
        case .down: return .uploadDown(pending: pending)
        case .reconnecting: return .reconnecting(pending: pending)
        case .idle, .ok: break
        }
        if parked { return .parked }
        return .allGood(pending: pending)
    }

    /// Where a node sits on the radar: a stable angle from its key (the same node keeps
    /// its place), and a radius from its signal — strong close to the centre, faint at
    /// the rim. Both in 0…1 (angle as a fraction of a turn).
    public static func blip(key: String, snr: Double?) -> (angle: Double, radius: Double) {
        // FNV-1a over the lowercased key: stable across runs, unlike Hasher.
        var h: UInt32 = 2_166_136_261
        for b in key.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        let angle = Double(h % 3600) / 3600
        guard let s = snr else { return (angle, 0.92) }
        // +10 dB or better → 0.18, -20 dB or worse → 0.92, linear between.
        let t = min(1, max(0, (10 - s) / 30))
        return (angle, 0.18 + t * 0.74)
    }

    /// How bright a blip still is, from how long ago it was heard: full for 5 s, then
    /// fading to a floor of 0.25 at 5 minutes.
    public static func blipAlpha(ageMs: Millis) -> Double {
        if ageMs <= 5_000 { return 1 }
        if ageMs >= 300_000 { return 0.25 }
        return 1 - 0.75 * Double(ageMs - 5_000) / 295_000
    }
}
