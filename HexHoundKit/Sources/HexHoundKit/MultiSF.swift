import Foundation
// Radios with an LR2021 chip receive on several LoRa spreading factors (SFs) at once: the main
// SF, which they also send on, and up to three more. Which receptions go to the mapping server
// is the user's choice (SFChoice): the main SF (default), all, or a single one.
//
// The companion protocol's 0x88 frame has no SF. A firmware that knows it says so when asked:
//   CMD_RUN_CLI_COMMAND "set rx.sf on"  ->  "> 8,9,10"   the SFs in use, main SF first
//   then, right before the 0x88 of each packet: [0xB8][sf][raw length][last 4 raw bytes]
// Any other answer means the firmware does not report it; such a radio is taken to receive on
// its main SF only and everything is uploaded as before. An SF is never guessed, and SFs are
// never mixed: from a radio that does report, a reception without its SF note (a note lost, the
// seconds after a Bluetooth reconnect) is uploaded only when the choice is "all".

/// Which receptions are uploaded, by the SF they came in on.
public enum SFChoice: Hashable, Sendable {
    case main, all, only(Int)

    /// "main", "all" or "7". Anything else (also nothing stored) is the default, main.
    public init(stored: String?) {
        if stored == "all" { self = .all }
        else if let s = stored, let n = Int(s), MultiSF.valid(n) { self = .only(n) }
        else { self = .main }
    }

    public var stored: String {
        switch self {
        case .main: return "main"
        case .all: return "all"
        case .only(let n): return String(n)
        }
    }
}

public enum MultiSF {
    public static let cmdRunCli: UInt8 = 0x42      // firmware v14+
    public static let respCliReply: UInt8 = 0x1d
    public static let minFw = 14
    public static let pushRxSf: UInt8 = 0xb8
    public static let askCommand = "set rx.sf on"

    static func valid(_ sf: Int) -> Bool { (5...12).contains(sf) }

    /// Boards with an LR2021, by the name they report. MeshCore, ZephCore and MC-Term names.
    public static func isCapable(model: String?) -> Bool {
        guard let m = model?.lowercased() else { return false }
        return ["lr2021", "meshtracker x1", "meshnology w12", "t-beam 1w2"].contains { m.contains($0) }
    }

    /// The SF from "freq,bw,sf,cr" (CompanionIdentity.radio).
    public static func mainSF(radio: String?) -> Int? {
        guard let p = radio?.split(separator: ","), p.count == 4, let sf = Int(p[2]), valid(sf) else { return nil }
        return sf
    }

    /// "> 8,9,10" → [8, 9, 10]; nil for any other answer ("Unknown command", an error).
    public static func parseList(_ reply: String) -> [Int]? {
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(">") else { return nil }
        let parts = t.dropFirst().split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let sfs = parts.compactMap { $0 }
        guard !sfs.isEmpty, sfs.count == parts.count, sfs.count <= 4, sfs.allSatisfy(valid), Set(sfs).count == sfs.count else { return nil }
        return sfs
    }

    /// The radio's answer to the request: its SFs, a clear no ("Unknown command"), or nothing
    /// that can be told apart from a lost answer (a timeout, a bare error code).
    public enum Reply: Equatable, Sendable {
        case list([Int]), no, unclear

        /// The SFs to go on with. No clear answer keeps what the radio said before: after a
        /// Bluetooth reconnect one lost answer must not switch the choice off for the drive.
        public func list(known: [Int]?) -> [Int]? {
            switch self {
            case .list(let l): return l
            case .no: return nil
            case .unclear: return known
            }
        }
    }

    /// Asks the companion to report the SF of each packet, again (up to `tries`) while there
    /// is no clear answer.
    @MainActor
    public static func requestReports(_ link: FrameLink?, tries: Int = 1, timeoutMs: Double = 3000, pauseMs: Double = 500) async -> Reply {
        for n in 1...max(1, tries) {
            let b = await Exchange.replyCode(link, [cmdRunCli] + Bytes(askCommand.utf8), codes: [respCliReply, 0x01], timeoutMs: timeoutMs)
            if let b, b.first == respCliReply { return parseList(utf8Decode(b.sliced(1))).map(Reply.list) ?? .no }
            if n < tries { await sleepMs(pauseMs) }
        }
        return .unclear
    }

    /// The SF of the packet that follows.
    public struct Tag: Equatable, Sendable {
        public let sf: Int
        let length: Int
        let tail: Bytes

        /// The note belongs to this packet, not to one whose 0x88 was lost on the way.
        public func matches(_ raw: Bytes) -> Bool { raw.count == length && Bytes(raw.suffix(4)) == tail }
    }

    public static func parseTag(_ b: Bytes) -> Tag? {
        guard b.count == 7, b[0] == pushRxSf, valid(Int(b[1])) else { return nil }
        return Tag(sf: Int(b[1]), length: Int(b[2]), tail: Bytes(b[3..<7]))
    }

    /// What the connected LR2021 radio says about its SFs.
    public struct Radio: Equatable, Sendable {
        public let main: Int?
        /// The SFs it receives on, main first; nil when its firmware does not report them.
        public let heard: [Int]?

        /// `list` = the radio's answer; its first entry is the main SF.
        public init(radio: String?, list: [Int]?) {
            heard = list
            main = list?.first ?? MultiSF.mainSF(radio: radio)
        }

        /// The single SFs offered: those the radio receives on, or, as long as it does not say,
        /// those the chip can (main up to main + 4). A stored choice always stays visible.
        public func options(_ choice: SFChoice) -> [Int] {
            var o = Set(heard ?? main.map { Array($0...min($0 + 4, 12)) } ?? [])
            if case .only(let n) = choice { o.insert(n) }
            return o.sorted()
        }

        /// Whether a reception on `sf` (nil = not known) is uploaded. Not known on a radio that
        /// reports its SFs: only with "all", so that no other SF slips in under a choice.
        public func uploads(_ sf: Int?, _ choice: SFChoice) -> Bool {
            guard let sf else { return heard == nil || choice == .all }
            switch choice {
            case .all: return true
            case .main: return main == nil || sf == main
            case .only(let n): return sf == n
            }
        }

        /// The chosen single SF is one the radio does not receive on: nothing would be uploaded.
        public func missing(_ choice: SFChoice) -> Int? {
            if case .only(let n) = choice, let h = heard, !h.contains(n) { return n }
            return nil
        }
    }
}
