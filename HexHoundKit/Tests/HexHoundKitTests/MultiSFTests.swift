import Testing
@testable import HexHoundKit

@Suite("several SFs (LR2021)")
@MainActor
struct MultiSFTests {
    @Test func boards() {
        for m in ["Seeed SenseCAP MeshTracker X1", "MeshTracker X1", "Meshnology W12", "LilyGo T-Beam 1W2", "Wio-LR2021 Dev Kit", "ProMicro LR2021"] {
            #expect(MultiSF.isCapable(model: m), "\(m)")
        }
        for m in ["Heltec V3", "LilyGo T-Beam 1W", "Seeed SenseCAP Indicator", ""] { #expect(!MultiSF.isCapable(model: m), "\(m)") }
        #expect(!MultiSF.isCapable(model: nil))
    }

    @Test func choiceDefaultsToMain() {
        for s in [nil, "", "main", "x", "4", "13"] as [String?] { #expect(SFChoice(stored: s) == .main) }
        for c in [SFChoice.main, .all, .only(9)] { #expect(SFChoice(stored: c.stored) == c) }
    }

    @Test func answers() {
        #expect(MultiSF.parseList("> 8,9,10") == [8, 9, 10])
        #expect(MultiSF.parseList("> 9, 7") == [9, 7])          // the main SF need not be the lowest
        for bad in ["Unknown command", "OK", ">", "> 8,x", "> 8,8", "> 8,13", "> 5,6,7,8,9", "8,9"] { #expect(MultiSF.parseList(bad) == nil, "\(bad)") }
        #expect(MultiSF.mainSF(radio: "869.618,62.5,8,8") == 8)
        #expect(MultiSF.mainSF(radio: nil) == nil)
    }

    @Test func asksTheCompanion() async {
        let yes = FakeLink { f in
            #expect(f == [0x42] + Bytes("set rx.sf on".utf8))
            return [[0x1d] + Bytes("> 8,10".utf8)]
        }
        #expect(await MultiSF.requestReports(yes) == .list([8, 10]))
        #expect(yes.listenerCount == 0)
        #expect(await MultiSF.requestReports(FakeLink { _ in [[0x1d] + Bytes("Unknown command".utf8)] }) == .no)
        #expect(await MultiSF.requestReports(FakeLink { _ in [[0x01, 0x01]] }) == .unclear)   // an error code, maybe another request's
        #expect(await MultiSF.requestReports(FakeLink(), timeoutMs: 20) == .unclear)
    }

    /// After a reconnect: a lost answer is asked again, and without any answer the SFs known
    /// before stay; only a clear no ends them.
    @Test func asksAgainAndKeepsWhatItKnew() async {
        var asked = 0
        let second = FakeLink { _ in
            asked += 1
            return asked < 2 ? [] : [[0x1d] + Bytes("> 8,9".utf8)]
        }
        #expect(await MultiSF.requestReports(second, tries: 3, timeoutMs: 20, pauseMs: 1) == .list([8, 9]))
        #expect(asked == 2 && second.listenerCount == 0)
        var silent = 0
        #expect(await MultiSF.requestReports(FakeLink { _ in silent += 1; return [] }, tries: 3, timeoutMs: 20, pauseMs: 1) == .unclear)
        #expect(silent == 3)
        var once = 0
        #expect(await MultiSF.requestReports(FakeLink { _ in once += 1; return [[0x1d] + Bytes("Unknown command".utf8)] }, tries: 3, timeoutMs: 20, pauseMs: 1) == .no)
        #expect(once == 1)
        #expect(MultiSF.Reply.unclear.list(known: [8, 9]) == [8, 9] && MultiSF.Reply.unclear.list(known: nil) == nil)
        #expect(MultiSF.Reply.no.list(known: [8, 9]) == nil && MultiSF.Reply.list([7]).list(known: [8, 9]) == [7])
    }

    @Test func tagBelongsToItsPacket() throws {
        let raw = Bytes([1, 2, 3, 4, 5, 6])
        let t = try #require(MultiSF.parseTag([0xb8, 9, 6, 3, 4, 5, 6]))
        #expect(t.sf == 9 && t.matches(raw))
        #expect(!t.matches(raw + [7]) && !t.matches([1, 2, 3, 4, 5, 7]))
        #expect(MultiSF.parseTag([0xb8, 4, 6, 3, 4, 5, 6]) == nil)
        #expect(MultiSF.parseTag([0x88, 9, 6, 3, 4, 5, 6]) == nil)
        #expect(MultiSF.parseTag([0xb8, 9]) == nil)
    }

    @Test func whatIsUploaded() {
        let r = MultiSF.Radio(radio: "869.618,62.5,8,8", list: [8, 9, 10])
        #expect(r.uploads(8, .main) && !r.uploads(9, .main))
        #expect(r.uploads(8, .all) && r.uploads(10, .all))
        #expect(r.uploads(9, .only(9)) && !r.uploads(8, .only(9)))
        // the SF is not known on a radio that reports it: never mixed in, only "all" takes it
        #expect(!r.uploads(nil, .main) && !r.uploads(nil, .only(9)) && r.uploads(nil, .all))
        #expect(r.options(.main) == [8, 9, 10] && r.missing(.only(9)) == nil)
        #expect(r.options(.only(12)) == [8, 9, 10, 12] && r.missing(.only(12)) == 12)
        // firmware that does not report: what the chip could receive, and no warning made up
        let q = MultiSF.Radio(radio: "869.618,62.5,10,8", list: nil)
        #expect(q.main == 10 && q.heard == nil && q.options(.main) == [10, 11, 12] && q.missing(.only(9)) == nil)
        #expect(MultiSF.Radio(radio: nil, list: nil).options(.main).isEmpty)
        // ... and nothing held back: it has no way to say, so it counts as main only
        for c in [SFChoice.main, .all, .only(9)] { #expect(q.uploads(nil, c)) }
    }
}
