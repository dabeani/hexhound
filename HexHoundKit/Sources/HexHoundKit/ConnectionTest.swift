// "Test connection" for the setup screen and Settings: does the broker accept this login,
// and is the CoreScope reachable with RX coverage on? Answers in seconds, before the
// first drive, instead of a silent "buffering" on the road.
import Foundation

public enum BrokerCheck: Equatable, Sendable {
    case ok
    case refused(String)      // the broker answered and said no (login, client id…)
    case unreachable(String)  // no connection (DNS, port, TLS, network)
    case timeout
}

public enum CoreScopeCheck: Equatable, Sendable {
    case ok                    // reachable, RX coverage on
    case coverageOff           // reachable, but the operator has RX coverage off (404)
    case http(Int)
    case unreachable(String)
}

@MainActor
public enum ConnectionTest {
    /// One CONNECT with these options, then DISCONNECT. Never retries.
    public static func broker(_ options: MQTTOptions, timeoutMs: Double = 10_000,
                              transport: (@MainActor () -> WebSocketTransport)? = nil) async -> BrokerCheck {
        var o = options
        o.connectTimeoutMs = timeoutMs
        o.reconnectPeriodMs = 3_600_000 // one attempt only
        let client = MQTTClient(o, transport: transport)
        let once = Once()
        let result: BrokerCheck = await withCheckedContinuation { (cont: CheckedContinuation<BrokerCheck, Never>) in
            once.cont = cont
            client.onEvent = { e in
                switch e {
                case .connect: once.finish(.ok)
                case .error(let m):
                    if m.hasPrefix("Connection refused") { once.finish(.refused(m)) }
                    else if m.contains("connack timeout") { once.finish(.timeout) }
                    else { once.finish(.unreachable(m)) }
                case .offline, .close: once.finish(.unreachable("connection closed"))
                case .reconnect: break
                }
            }
            client.connect()
            Task { @MainActor in
                await sleepMs(timeoutMs + 500)
                once.finish(.timeout)
            }
        }
        client.onEvent = nil
        client.end()
        return result
    }

    /// Resumes the waiting check exactly once (the first event, or the timeout).
    @MainActor private final class Once {
        var cont: CheckedContinuation<BrokerCheck, Never>?
        func finish(_ r: BrokerCheck) {
            cont?.resume(returning: r)
            cont = nil
        }
    }

    /// Asks CoreScope for the coverage of a tiny area: 200 = on, 404 = RX coverage off.
    public static func corescope(http: HTTPClient, base: String) async -> CoreScopeCheck {
        let tiny = CoverageBBox(minLat: 0, minLon: 0, maxLat: 0.001, maxLon: 0.001)
        do {
            _ = try await RxCoverage.fetch(http: http, base: base, bbox: tiny, zoom: 12, days: 1, rx: nil, gaps: false)
            return .ok
        } catch let e as CoverageError {
            switch e.kind {
            case .notEnabled: return .coverageOff
            case .http(let s): return .http(s)
            case .badAnswer: return .http(200)
            case .network(let m): return .unreachable(m)
            }
        } catch {
            return .unreachable("\(error)")
        }
    }
}
