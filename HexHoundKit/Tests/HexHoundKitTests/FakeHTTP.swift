// A scripted HTTPClient for tests: answers per "METHOD url" (or a handler), records requests.
import Foundation
@testable import HexHoundKit

final class FakeHTTP: HTTPClient, @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let body: String?
        var json: JSONValue? { body.flatMap { try? JSONValue.parse($0) } }
    }

    enum Answer: Sendable {
        case json(Int, String, [String: String] = [:])
        case network(String)
    }

    private let lock = NSLock()
    private var queues: [String: [Answer]] = [:]
    private var fallback: [String: Answer] = [:]
    private(set) var requestsStorage: [Request] = []

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return requestsStorage }

    /// Answers queued for "METHOD url" are used once each, in order; the last one repeats.
    func on(_ method: String, _ url: String, _ answers: Answer...) {
        lock.lock(); defer { lock.unlock() }
        let k = method + " " + url
        queues[k, default: []].append(contentsOf: answers)
    }

    func count(_ method: String, _ url: String) -> Int {
        requests.filter { $0.method == method && $0.url == url }.count
    }

    func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
        let answer: Answer? = {
            lock.lock(); defer { lock.unlock() }
            requestsStorage.append(Request(method: method, url: url, headers: headers, body: body.map { String(decoding: $0, as: UTF8.self) }))
            let k = method + " " + url
            if var q = queues[k], !q.isEmpty {
                let a = q.removeFirst()
                queues[k] = q
                if q.isEmpty { fallback[k] = a }
                return a
            }
            return fallback[k]
        }()
        switch answer {
        case .json(let status, let body, let headers)?:
            return HTTPResponse(status: status, body: Data(body.utf8), headers: headers)
        case .network(let m)?:
            throw NetworkError(m)
        case nil:
            throw NetworkError("no fake answer for \(method) \(url)")
        }
    }
}
