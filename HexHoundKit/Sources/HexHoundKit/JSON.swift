// A small JSON value with ORDERED object keys and a serializer that writes exactly what
// JS JSON.stringify writes: same key order, same number formatting, same escaping, and
// `nil` fields left out the way `undefined` is.
//
// Why not JSONEncoder: the MQTT payloads are a contract with CoreScope's ingestor
// and the golden tests (Tests/…/Fixtures/golden.json) compare the payload
// bytes with the ones the JS publisher builds. JSONEncoder reorders keys and writes
// 1e-05 where JS writes 0.00001, which would make that comparison meaningless.
import Foundation

public struct JSONObject: Equatable, Sendable {
    public private(set) var keys: [String] = []
    private var values: [String: JSONValue] = [:]

    public init() {}
    public init(_ pairs: [(String, JSONValue?)]) {
        for (k, v) in pairs { self[k] = v }
    }

    /// Setting nil removes the key (JS `undefined`: the key is not serialized).
    public subscript(key: String) -> JSONValue? {
        get { values[key] }
        set {
            if let v = newValue {
                if values[key] == nil { keys.append(key) }
                values[key] = v
            } else if values[key] != nil {
                values[key] = nil
                keys.removeAll { $0 == key }
            }
        }
    }

    public func has(_ key: String) -> Bool { values[key] != nil }
    public var count: Int { keys.count }
    public var pairs: [(String, JSONValue)] { keys.map { ($0, values[$0]!) } }

    public static func == (a: JSONObject, b: JSONObject) -> Bool {
        // Order-insensitive equality: two objects are the same data in any key order.
        a.values == b.values
    }
}

public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var double: Double? { if case .number(let d) = self { return d }; return nil }
    public var int: Int? { if case .number(let d) = self, d.isFinite, d == d.rounded() { return Int(d) }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var object: JSONObject? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }

    /// JS truthiness of a JSON value (`!!v`).
    public var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let d): return d != 0 && !d.isNaN
        case .string(let s): return !s.isEmpty
        case .array, .object: return true
        }
    }

    /// JS String(v) for the scalar cases config.js coerces with String(raw.x || '').
    public var jsString: String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return JSONValue.formatNumber(d)
        case .string(let s): return s
        case .array(let a): return a.map { $0 == .null ? "" : $0.jsString }.joined(separator: ",")
        case .object: return "[object Object]"
        }
    }
}

// MARK: - Convenience literals

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(floatLiteral v: Double) { self = .number(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue {
    public static func num(_ v: Int) -> JSONValue { .number(Double(v)) }
    public static func num(_ v: UInt32) -> JSONValue { .number(Double(v)) }
    public static func num(_ v: Double) -> JSONValue { .number(v) }
    /// nil → nil (the key is dropped), like a JS `undefined` field.
    public static func opt(_ v: String?) -> JSONValue? { v.map { .string($0) } }
    public static func opt(_ v: Double?) -> JSONValue? { v.map { .number($0) } }
    public static func opt(_ v: Int?) -> JSONValue? { v.map { .number(Double($0)) } }
    public static func strings(_ a: [String]) -> JSONValue { .array(a.map { .string($0) }) }
}

// MARK: - Serializer (JSON.stringify)

extension JSONValue {
    public func stringify() -> String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let d): out += d.isFinite ? JSONValue.formatNumber(d) : "null"
        case .string(let s): JSONValue.quote(s, into: &out)
        case .array(let a):
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                v.write(into: &out)
            }
            out += "]"
        case .object(let o):
            out += "{"
            var first = true
            for (k, v) in o.pairs {
                if !first { out += "," }
                first = false
                JSONValue.quote(k, into: &out)
                out += ":"
                v.write(into: &out)
            }
            out += "}"
        }
    }

    static func quote(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 {
                    out += String(format: "\\u%04x", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        out += "\""
    }

    /// ECMAScript Number::toString(10): shortest round-trip digits (which Swift's
    /// description also produces), laid out by the ECMA rules — plain notation for
    /// 1e-7 < |x| < 1e21, exponent notation outside it.
    public static func formatNumber(_ x: Double) -> String {
        if x.isNaN { return "NaN" }
        if x == 0 { return "0" } // also -0, which JS prints as "0"
        if x.isInfinite { return x < 0 ? "-Infinity" : "Infinity" }
        let neg = x < 0
        let desc = Swift.abs(x).description // e.g. "123.45", "1e-05", "1.5e+21"
        var mantissa = desc
        var exp = 0
        if let e = desc.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(desc[desc.startIndex..<e])
            exp = Int(desc[desc.index(after: e)...]) ?? 0
        }
        var intPart = mantissa
        var frac = ""
        if let dot = mantissa.firstIndex(of: ".") {
            intPart = String(mantissa[mantissa.startIndex..<dot])
            frac = String(mantissa[mantissa.index(after: dot)...])
        }
        var digits = Array(intPart + frac)
        var n = intPart.count + exp // value = 0.d1d2… × 10^n
        while digits.first == "0" && digits.count > 1 { digits.removeFirst(); n -= 1 }
        while digits.last == "0" && digits.count > 1 { digits.removeLast() }
        let k = digits.count
        let d = String(digits)
        var s: String
        if k <= n && n <= 21 {
            s = d + String(repeating: "0", count: n - k)
        } else if 0 < n && n <= 21 {
            s = String(digits[0..<n]) + "." + String(digits[n...])
        } else if -6 < n && n <= 0 {
            s = "0." + String(repeating: "0", count: -n) + d
        } else {
            let e = n - 1
            let sign = e < 0 ? "-" : "+"
            s = k == 1 ? d + "e" + sign + String(Swift.abs(e))
                : String(digits[0]) + "." + String(digits[1...]) + "e" + sign + String(Swift.abs(e))
        }
        return neg ? "-" + s : s
    }
}

// MARK: - Parser

public struct JSONParseError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

extension JSONValue {
    public static func parse(_ text: String) throws -> JSONValue {
        var p = Parser(Array(text.utf8))
        p.skipWS()
        let v = try p.value()
        p.skipWS()
        if p.i != p.b.count { throw JSONParseError(message: "Unexpected token at position \(p.i)") }
        return v
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        try parse(String(decoding: data, as: UTF8.self))
    }

    private struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        mutating func skipWS() { while i < b.count, [0x20, 0x09, 0x0a, 0x0d].contains(b[i]) { i += 1 } }

        func err(_ m: String) -> JSONParseError { JSONParseError(message: m + " at position \(i)") }

        mutating func value() throws -> JSONValue {
            guard i < b.count else { throw err("Unexpected end of JSON input") }
            switch b[i] {
            case UInt8(ascii: "{"): return try object()
            case UInt8(ascii: "["): return try array()
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try lit("true"); return .bool(true)
            case UInt8(ascii: "f"): try lit("false"); return .bool(false)
            case UInt8(ascii: "n"): try lit("null"); return .null
            default: return try number()
            }
        }

        mutating func lit(_ s: String) throws {
            let u = Array(s.utf8)
            guard i + u.count <= b.count, Array(b[i..<i + u.count]) == u else { throw err("Unexpected token") }
            i += u.count
        }

        mutating func object() throws -> JSONValue {
            i += 1
            var o = JSONObject()
            skipWS()
            if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
            while true {
                skipWS()
                guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw err("Expected property name") }
                let k = try string()
                skipWS()
                guard i < b.count, b[i] == UInt8(ascii: ":") else { throw err("Expected ':'") }
                i += 1
                skipWS()
                o[k] = try value()
                skipWS()
                guard i < b.count else { throw err("Unexpected end of JSON input") }
                if b[i] == UInt8(ascii: ",") { i += 1; continue }
                if b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                throw err("Expected ',' or '}'")
            }
        }

        mutating func array() throws -> JSONValue {
            i += 1
            var a: [JSONValue] = []
            skipWS()
            if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
            while true {
                skipWS()
                a.append(try value())
                skipWS()
                guard i < b.count else { throw err("Unexpected end of JSON input") }
                if b[i] == UInt8(ascii: ",") { i += 1; continue }
                if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                throw err("Expected ',' or ']'")
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= b.count, let v = UInt32(String(decoding: b[i..<i + 4], as: UTF8.self), radix: 16) else {
                throw err("Bad unicode escape")
            }
            i += 4
            return v
        }

        mutating func string() throws -> String {
            i += 1
            var bytes: [UInt8] = []
            while true {
                guard i < b.count else { throw err("Unterminated string") }
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; break }
                if c == UInt8(ascii: "\\") {
                    i += 1
                    guard i < b.count else { throw err("Unterminated string") }
                    let e = b[i]
                    i += 1
                    switch e {
                    case UInt8(ascii: "\""): bytes.append(0x22)
                    case UInt8(ascii: "\\"): bytes.append(0x5c)
                    case UInt8(ascii: "/"): bytes.append(0x2f)
                    case UInt8(ascii: "b"): bytes.append(0x08)
                    case UInt8(ascii: "f"): bytes.append(0x0c)
                    case UInt8(ascii: "n"): bytes.append(0x0a)
                    case UInt8(ascii: "r"): bytes.append(0x0d)
                    case UInt8(ascii: "t"): bytes.append(0x09)
                    case UInt8(ascii: "u"):
                        var cp = try hex4()
                        if (0xD800...0xDBFF).contains(cp), i + 6 <= b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                            i += 2
                            let lo = try hex4()
                            if (0xDC00...0xDFFF).contains(lo) { cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00) }
                        }
                        let scalar = Unicode.Scalar(cp) ?? "\u{FFFD}"
                        bytes.append(contentsOf: Array(String(scalar).utf8))
                    default: throw err("Bad escaped character")
                    }
                    continue
                }
                if c < 0x20 { throw err("Bad control character in string literal") }
                bytes.append(c)
                i += 1
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        mutating func number() throws -> JSONValue {
            let start = i
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            while i < b.count, (48...57).contains(b[i]) || [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"), UInt8(ascii: "+"), UInt8(ascii: "-")].contains(b[i]) { i += 1 }
            guard i > start, let d = Double(String(decoding: b[start..<i], as: UTF8.self)) else { throw err("Unexpected token") }
            return .number(d)
        }
    }
}
