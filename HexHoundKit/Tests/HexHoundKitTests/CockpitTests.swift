import HexHoundKit
import Testing

@Suite("Home cockpit")
struct CockpitTests {
    @Test func bigButtonSaysTheNextStep() {
        #expect(Cockpit.step(configured: false, connected: false, connecting: false) == .setUp)
        #expect(Cockpit.step(configured: true, connected: false, connecting: false) == .connect)
        #expect(Cockpit.step(configured: true, connected: false, connecting: true) == .connecting)
        #expect(Cockpit.step(configured: true, connected: true, connecting: false) == .driving)
        // A session without a broker still runs (receptions are buffered): stop, not set up.
        #expect(Cockpit.step(configured: false, connected: true, connecting: false) == .driving)
    }

    @Test func statusShowsTheWorstProblemFirst() {
        func s(_ c: Bool = true, link: Bool = true, gps: Bool = true, up: Cockpit.Upload = .ok, parked: Bool = false) -> Cockpit.Status {
            Cockpit.status(connected: c, linkUp: link, gpsOk: gps, upload: up, parked: parked, pending: 3)
        }
        #expect(s(false) == .idle)
        #expect(s(link: false, gps: false, up: .down) == .linkDown)
        #expect(s(gps: false, up: .down) == .noGPS)
        #expect(s(up: .down, parked: true) == .uploadDown(pending: 3))
        #expect(s(up: .reconnecting) == .reconnecting(pending: 3))
        #expect(s(parked: true) == .parked)
        #expect(s() == .allGood(pending: 3))
        #expect(s(up: .idle) == .allGood(pending: 3))
        #expect(s(gps: false).isProblem && !s(parked: true).isProblem && !s().isProblem)
    }

    @Test func aNodeKeepsItsPlaceAndStrongIsCloser() {
        let a = Cockpit.blip(key: "A1B2C3", snr: 5), b = Cockpit.blip(key: "a1b2c3", snr: -15)
        #expect(a.angle == b.angle)                 // same node, any case: same bearing
        #expect(a.radius < b.radius)                // stronger sits closer to the centre
        #expect(Cockpit.blip(key: "x", snr: 30).radius == 0.18)
        #expect(abs(Cockpit.blip(key: "x", snr: -40).radius - 0.92) < 1e-9)
        #expect(Cockpit.blip(key: "x", snr: nil).radius == 0.92)
        #expect((0..<1).contains(Cockpit.blip(key: "ffee", snr: 0).angle))
        #expect(Cockpit.blip(key: "aa", snr: 0).angle != Cockpit.blip(key: "bb", snr: 0).angle)
    }

    @Test func blipsFadeButStayVisible() {
        #expect(Cockpit.blipAlpha(ageMs: 0) == 1)
        #expect(Cockpit.blipAlpha(ageMs: 5_000) == 1)
        #expect(Cockpit.blipAlpha(ageMs: 600_000) == 0.25)
        let mid = Cockpit.blipAlpha(ageMs: 150_000)
        #expect(mid > 0.25 && mid < 1)
    }
}

@Suite("cockpit: CoreScope account")
struct CockpitAccountTests {
    @Test func needOnlyWhenTheServerRequiresLinking() {
        #expect(Cockpit.accountNeed(enabled: true, requireLinked: false, loggedIn: false, holding: false) == .none)
        #expect(Cockpit.accountNeed(enabled: true, requireLinked: true, loggedIn: false, holding: true) == .login)
        #expect(Cockpit.accountNeed(enabled: true, requireLinked: true, loggedIn: true, holding: true) == .link)
        #expect(Cockpit.accountNeed(enabled: true, requireLinked: true, loggedIn: true, holding: false) == .none)
        // No login offered: nothing to ask for, but held data still says so.
        #expect(Cockpit.accountNeed(enabled: false, requireLinked: true, loggedIn: false, holding: true) == .link)
    }

    @Test func loginShowsBeforeTheFirstDrive() {
        #expect(Cockpit.status(connected: false, linkUp: false, gpsOk: false, upload: .idle, parked: false, pending: 0, account: .login) == .loginNeeded)
        #expect(Cockpit.status(connected: false, linkUp: false, gpsOk: false, upload: .idle, parked: false, pending: 0, account: .link) == .idle)
    }

    @Test func accountRanksAfterLinkAndGPSBeforeUpload() {
        #expect(Cockpit.status(connected: true, linkUp: false, gpsOk: true, upload: .down, parked: false, pending: 3, account: .login) == .linkDown)
        #expect(Cockpit.status(connected: true, linkUp: true, gpsOk: false, upload: .down, parked: false, pending: 3, account: .link) == .noGPS)
        #expect(Cockpit.status(connected: true, linkUp: true, gpsOk: true, upload: .down, parked: false, pending: 3, account: .link) == .held(pending: 3))
        #expect(Cockpit.status(connected: true, linkUp: true, gpsOk: true, upload: .ok, parked: true, pending: 0, account: .login) == .loginNeeded)
        #expect(Cockpit.Status.loginNeeded.isProblem && Cockpit.Status.held(pending: 1).isProblem)
    }

    @Test func nextSaysTheOneThingToDoNow() {
        func n(_ st: Cockpit.Step, off: Bool = false, known: Bool = false, rx: Int = 0, status: Cockpit.Status = .idle) -> Cockpit.Next {
            Cockpit.next(step: st, mappingOff: off, knowsCompanion: known, receptions: rx, status: status)
        }
        #expect(n(.setUp) == .setUp)
        #expect(n(.setUp, off: true) == .addBroker)
        #expect(n(.connect) == .connect)
        #expect(n(.connect, known: true) == .connectKnown)
        #expect(n(.connecting) == .connecting)
        #expect(n(.driving, status: .allGood(pending: 0)) == .listen)
        #expect(n(.driving, rx: 12, status: .allGood(pending: 0)) == .mapping(receptions: 12))
        #expect(n(.driving, rx: 12, status: .parked) == .parked)
        #expect(n(.driving, rx: 12, status: .noGPS) == .fix)   // the status line names the problem
    }
}
