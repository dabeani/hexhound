// Types several modules share: key/value storage (localStorage in the JS), the HTTP
// client (fetch / CapacitorHttp), and a region-discovery answer.
import Foundation

// MARK: - Storage

/// localStorage's API. The app backs it with UserDefaults, and with the Keychain for the
/// CoreScope token (HexHound/Platform/Storage.swift); tests use MemoryStore.
@MainActor
public protocol KeyValueStore: AnyObject {
    func getItem(_ key: String) -> String?
    func setItem(_ key: String, _ value: String)
    func removeItem(_ key: String)
}

@MainActor
public final class MemoryStore: KeyValueStore {
    public private(set) var items: [String: String] = [:]
    public init(_ items: [String: String] = [:]) { self.items = items }
    public func getItem(_ key: String) -> String? { items[key] }
    public func setItem(_ key: String, _ value: String) { items[key] = value }
    public func removeItem(_ key: String) { items[key] = nil }
}

// MARK: - HTTP

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    public let headers: [String: String]
    public init(status: Int, body: Data, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }
    public var text: String { String(decoding: body, as: UTF8.self) }
    /// The body as JSON, nil when it is not JSON (r.json() rejecting).
    public var json: JSONValue? { try? JSONValue.parse(body) }
    public func header(_ name: String) -> String? {
        let n = name.lowercased()
        return headers.first { $0.key.lowercased() == n }?.value
    }
}

/// No HTTP answer at all: offline, DNS, TLS, timeout. Every HTTP answer, error codes
/// included, is a response, never this (account.js NetworkError).
public struct NetworkError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public protocol HTTPClient: Sendable {
    /// One request. Throws NetworkError when no answer arrived within `timeout` seconds.
    func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse
}

extension HTTPClient {
    public func get(_ url: String, headers: [String: String] = [:], timeout: TimeInterval = 10) async throws -> HTTPResponse {
        try await send(method: "GET", url: url, headers: headers, body: nil, timeout: timeout)
    }
}

/// URLSession-backed client. Ephemeral: no cookies, no cache, no credential store —
/// CoreScope judges a request carrying its session cookie on that cookie alone
/// (account.js "credentials: omit"), and config.json must never come from a cache.
public final class URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.urlCache = nil
        c.waitsForConnectivity = false
        session = URLSession(configuration: c)
    }

    public func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
        guard let u = URL(string: url) else { throw NetworkError("invalid URL \(url)") }
        var req = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let h = resp as? HTTPURLResponse else { throw NetworkError("not an HTTP response") }
            var hs: [String: String] = [:]
            for (k, v) in h.allHeaderFields { hs[String(describing: k)] = String(describing: v) }
            return HTTPResponse(status: h.statusCode, body: data, headers: hs)
        } catch let e as NetworkError {
            throw e
        } catch let e as URLError where e.code == .timedOut {
            throw NetworkError("timed out after \(Int(timeout)) s")
        } catch {
            throw NetworkError(error.localizedDescription)
        }
    }
}

// MARK: - Region discovery

/// One accepted region-discovery reply (app.js state.regions.answers entry). Read by the
/// Home "declared scopes" panel (RegionsView) and the uplink-ping scope choice (AutoScope).
public struct RegionAnswer: Equatable, Sendable {
    public var target: String
    public var regions: [String]
    public var truncated: Bool
    public var at: Millis
    /// nil until resolved; "" when resolution found no name.
    public var name: String?
    public init(target: String, regions: [String], truncated: Bool, at: Millis, name: String? = nil) {
        self.target = target
        self.regions = regions
        self.truncated = truncated
        self.at = at
        self.name = name
    }
}

/// Log levels of the debug log (app.js dbg): ok green, tx orange, no red, st grey.
public enum LogLevel: String, Sendable {
    case ok, tx, no, st
}

public typealias LogFn = @MainActor (String, LogLevel) -> Void
