// MQTT 3.1.1 (protocol level 4, what mqtt.js speaks by default) — just the packets a
// publish-only client needs. Pure: no sockets, no timers. GoldenUploadTests checks the
// encoder byte for byte against mqtt-packet, the encoder mqtt.js itself uses.

public enum MQTTPacket: Equatable, Sendable {
    case connack(sessionPresent: Bool, returnCode: UInt8)
    case puback(id: UInt16)
    case pingresp
    case suback
    case unsuback
    case other(type: UInt8)
}

public struct MQTTCodecError: Error, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public enum MQTTCodec {
    /// Remaining-length varint (7 bits per byte, continuation bit 0x80, at most 4 bytes).
    public static func remainingLength(_ n: Int) -> Bytes {
        var x = n
        var out: Bytes = []
        repeat {
            var b = UInt8(x % 128)
            x /= 128
            if x > 0 { b |= 0x80 }
            out.append(b)
        } while x > 0
        return out
    }

    static func str(_ s: String) -> Bytes { lenPrefixed(Array(s.utf8)) }
    static func lenPrefixed(_ b: Bytes) -> Bytes { [UInt8(b.count >> 8 & 0xff), UInt8(b.count & 0xff)] + b }

    /// CONNECT. Username and password flags are left out when empty, as mqtt.js does
    /// (it only sets them for a defined, non-empty option).
    public static func connect(clientId: String, username: String, password: String, keepalive: Int, clean: Bool) -> Bytes {
        var flags: UInt8 = clean ? 0x02 : 0
        var payload = str(clientId)
        if !username.isEmpty { flags |= 0x80; payload += str(username) }
        if !password.isEmpty { flags |= 0x40; payload += str(password) }
        let variable: Bytes = str("MQTT") + [4, flags, UInt8(keepalive >> 8 & 0xff), UInt8(keepalive & 0xff)]
        let body = variable + payload
        return [0x10] + remainingLength(body.count) + body
    }

    public static func publish(topic: String, payload: Bytes, qos: UInt8, packetId: UInt16?) -> Bytes {
        var body = str(topic)
        if qos > 0, let id = packetId { body += [UInt8(id >> 8), UInt8(id & 0xff)] }
        body += payload
        return [0x30 | (qos << 1)] + remainingLength(body.count) + body
    }

    public static func pingreq() -> Bytes { [0xc0, 0x00] }
    public static func disconnect() -> Bytes { [0xe0, 0x00] }

    /// mqtt.js's text for a refused CONNACK return code.
    public static func connackReason(_ rc: UInt8) -> String {
        switch rc {
        case 1: return "Unacceptable protocol version"
        case 2: return "Identifier rejected"
        case 3: return "Server unavailable"
        case 4: return "Bad username or password"
        case 5: return "Not authorized"
        default: return "Unknown error"
        }
    }
}

/// Reassembles MQTT packets from a byte stream: a WebSocket message may carry part of a
/// packet, one packet, or several.
public struct MQTTStreamDecoder: Sendable {
    private var buf: Bytes = []
    public init() {}

    public mutating func feed(_ bytes: Bytes) throws -> [MQTTPacket] {
        buf += bytes
        var out: [MQTTPacket] = []
        while true {
            guard buf.count >= 2 else { break }
            var len = 0
            var mult = 1
            var i = 1
            var complete = false
            while i < buf.count {
                let b = buf[i]
                len += Int(b & 0x7f) * mult
                i += 1
                if b & 0x80 == 0 { complete = true; break }
                mult *= 128
                if i > 4 { throw MQTTCodecError("malformed remaining length") }
            }
            guard complete, buf.count >= i + len else { break }
            let type = buf[0] >> 4
            let body = Bytes(buf[i..<i + len])
            buf.removeFirst(i + len)
            switch type {
            case 2:
                guard body.count >= 2 else { throw MQTTCodecError("short CONNACK") }
                out.append(.connack(sessionPresent: body[0] & 1 == 1, returnCode: body[1]))
            case 4:
                guard body.count >= 2 else { throw MQTTCodecError("short PUBACK") }
                out.append(.puback(id: UInt16(body[0]) << 8 | UInt16(body[1])))
            case 13: out.append(.pingresp)
            case 9: out.append(.suback)
            case 11: out.append(.unsuback)
            default: out.append(.other(type: type))
            }
        }
        return out
    }
}
