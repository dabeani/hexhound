import Testing
@testable import HexHoundKit

@Suite("SelfInfo")
@MainActor
struct SelfInfoTests {
    static func selfInfoFrame(name: String) -> Bytes {
        var f: Bytes = [0x05, 0, 0, 0] + Bytes(repeating: 0xab, count: 32) + Bytes(repeating: 0, count: 22)
        f += Bytes(name.utf8) + [0, 0]
        return f
    }

    @Test func appStartFrame() {
        #expect(SelfInfo.buildAppStart(appName: "ab") == [1, 0, 0, 0, 0, 0, 0, 0, 0x61, 0x62])
    }

    @Test func parsesSelfInfo() {
        let id = SelfInfo.parseSelfInfo(Self.selfInfoFrame(name: "Bernhard 📡"))
        #expect(id == CompanionIdentity(pubkey: String(repeating: "ab", count: 32), name: "Bernhard 📡"))
        #expect(SelfInfo.parseSelfInfo(Bytes(repeating: 5, count: 35)) == nil)
        #expect(SelfInfo.parseSelfInfo(Bytes(repeating: 5, count: 40))?.name == "")
    }

    @Test func selfInfoCarriesTheRadio() {
        var f = Self.selfInfoFrame(name: "C1")
        func put(_ v: UInt32, _ at: Int) { for i in 0..<4 { f[at + i] = UInt8((v >> (8 * UInt32(i))) & 0xff) } }
        put(869_525, 48); put(250_000, 52); f[56] = 11; f[57] = 5
        #expect(SelfInfo.parseSelfInfo(f)?.radio == "869.525,250,11,5")
        put(869_618, 48); put(62_500, 52); f[56] = 8; f[57] = 8
        #expect(SelfInfo.parseSelfInfo(f)?.radio == "869.618,62.5,8,8")
        #expect(SelfInfo.parseSelfInfo(Self.selfInfoFrame(name: "C1"))?.radio == nil) // zeros: not known
    }

    @Test func deviceInfoCarriesBoardFirmwareAndRepeat() {
        var f = Bytes(repeating: 0, count: 82)
        f[0] = 0x0d; f[1] = 10; f[80] = 1; f[81] = 1
        f.replaceSubrange(20..<29, with: Bytes("Heltec V3".utf8))
        f.replaceSubrange(60..<67, with: Bytes("v1.11.0".utf8))
        let d = SelfInfo.parseDeviceInfo(f)
        #expect(d?.model == "Heltec V3" && d?.firmware == "v1.11.0" && d?.repeats == true)
        f[1] = 8 // before v9 byte 80 means nothing
        #expect(SelfInfo.parseDeviceInfo(f)?.repeats == nil)
        let short = SelfInfo.parseDeviceInfo([0x0d, 9, 0, 4])
        #expect(short?.model == nil && short?.firmware == nil && short?.repeats == nil)
    }

    @Test func requestSelfInfoIgnoresOtherFramesThenResolves() async throws {
        let link = FakeLink { f in f.first == 0x01 ? [[0x00], Self.selfInfoFrame(name: "C1")] : [] }
        let id = try await SelfInfo.requestSelfInfo(link)
        #expect(id.name == "C1")
        #expect(link.sent.first?.first == 0x01)
        #expect(link.listenerCount == 0)
    }

    @Test func requestSelfInfoMalformedAndTimeout() async {
        let bad = FakeLink { _ in [[0x05, 1, 2]] }
        await #expect { try await SelfInfo.requestSelfInfo(bad) } throws: { "\($0)" == "malformed SELF_INFO" }
        let silent = FakeLink()
        await #expect { try await SelfInfo.requestSelfInfo(silent, timeoutMs: 20) } throws: { "\($0)" == "SELF_INFO timeout" }
        #expect(silent.listenerCount == 0)
        let broken = FakeLink()
        broken.failWrites = true
        await #expect(throws: LinkError.self) { try await SelfInfo.requestSelfInfo(broken) }
    }

    @Test func deviceInfo() async throws {
        var frame = Bytes(repeating: 0, count: 82)
        frame[0] = 0x0d; frame[1] = 13; frame[3] = 8; frame[81] = 1
        let link = FakeLink { f in f == [0x16, 0x03] ? [frame] : [] }
        let d = try await SelfInfo.requestDeviceInfo(link)
        #expect(d == DeviceInfo(fwVer: 13, maxChannels: 8, pathHashMode: 1, repeats: false))
        #expect(SelfInfo.parseDeviceInfo([0x0d, 9]) == DeviceInfo(fwVer: 9, maxChannels: nil, pathHashMode: nil))
        await #expect { try await SelfInfo.requestDeviceInfo(FakeLink(), timeoutMs: 20) } throws: { "\($0)" == "DEVICE_INFO timeout" }
        try await SelfInfo.setPathHashMode(link, mode: 1)
        #expect(link.sent.last == [0x3d, 0x00, 0x01])
    }
}
