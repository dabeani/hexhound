// Byte helpers shared by every frame parser. JS works on Uint8Array + DataView; the
// Swift port works on [UInt8] with the little-endian readers below.
import Foundation

public typealias Bytes = [UInt8]

public enum Hex {
    /// Lowercase hex, two characters per byte (meshpacket.js bytesToHex).
    public static func encode<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let digits: [Character] = Array("0123456789abcdef")
        var s = ""
        for b in bytes {
            s.append(digits[Int(b >> 4)])
            s.append(digits[Int(b & 0x0f)])
        }
        return s
    }

    /// Decodes hex (meshpacket.js hexToBytes). Trimmed and case-insensitive; an odd
    /// trailing nibble is dropped, an invalid pair decodes as 0 (as parseInt → NaN → 0
    /// does when stored into a Uint8Array).
    public static func decode(_ hex: String) -> Bytes {
        let clean = Array(hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8)
        var out = Bytes(repeating: 0, count: clean.count / 2)
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 97...102: return c - 87
            default: return nil
            }
        }
        for i in 0..<out.count {
            if let h = nib(clean[2 * i]), let l = nib(clean[2 * i + 1]) { out[i] = h << 4 | l }
        }
        return out
    }

    /// true for exactly 64 lowercase-or-uppercase hex characters.
    public static func isPubkey(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return u.count == 64 && u.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
}

extension Array where Element == UInt8 {
    /// Bounds-safe slice copy, like Uint8Array.slice (clamped, never traps).
    public func sliced(_ start: Int, _ end: Int? = nil) -> Bytes {
        let s = Swift.max(0, Swift.min(start, count))
        let e = Swift.max(s, Swift.min(end ?? count, count))
        return Bytes(self[s..<e])
    }

    public func u16LE(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    public func i16LE(_ at: Int) -> Int16 { Int16(bitPattern: u16LE(at)) }
    public func u32LE(_ at: Int) -> UInt32 {
        UInt32(self[at]) | UInt32(self[at + 1]) << 8 | UInt32(self[at + 2]) << 16 | UInt32(self[at + 3]) << 24
    }
    public func i8(_ at: Int) -> Int8 { Int8(bitPattern: self[at]) }

    public static func le32(_ v: UInt32) -> Bytes {
        [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)]
    }
}

public enum SecureRandom {
    /// Cryptographically random bytes (crypto.getRandomValues in the JS).
    public static func bytes(_ n: Int) -> Bytes {
        var out = Bytes(repeating: 0, count: n)
        var g = SystemRandomNumberGenerator()
        for i in 0..<n { out[i] = UInt8.random(in: 0...255, using: &g) }
        return out
    }
}

/// UTF-8 decode that never fails (TextDecoder replaces invalid sequences with U+FFFD).
public func utf8Decode(_ b: Bytes) -> String { String(decoding: b, as: UTF8.self) }

/// Milliseconds since the epoch, the unit every scheduler here works in (Date.now()).
public typealias Millis = Double

public func nowMs() -> Millis { Date().timeIntervalSince1970 * 1000 }

/// ISO-8601 with milliseconds and Z, exactly what JS Date.prototype.toISOString gives.
/// One formatter for every call (one per record and log line was measurable work while driving).
/// ISO8601DateFormatter is thread-safe once configured.
private nonisolated(unsafe) let isoMsFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    return f
}()

public func isoString(_ ms: Millis) -> String {
    isoMsFormatter.string(from: Date(timeIntervalSince1970: ms / 1000))
}
