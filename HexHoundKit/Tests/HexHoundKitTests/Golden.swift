// Loads Fixtures/golden.json: reference vectors from the JavaScript implementation this
// package was ported from (NOTICE). They pin the MQTT payloads, the capture rule, the hex
// grid and the crypto to that implementation's exact answers.
// Each section is checked by its own GoldenTests*.swift file.
import Foundation
@testable import HexHoundKit

enum Golden {
    static let all: JSONValue = {
        guard let url = Bundle.module.url(forResource: "golden", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let v = try? JSONValue.parse(data) else {
            fatalError("Fixtures/golden.json missing or unreadable — the fixture is incomplete")
        }
        return v
    }()

    static func section(_ name: String) -> JSONValue {
        guard let s = all[name] else { fatalError("golden.json has no section \(name) — the fixture is incomplete") }
        return s
    }
}

extension JSONValue {
    /// Optional string, treating JSON null as nil.
    var optString: String? { self == .null ? nil : string }
    var optDouble: Double? { self == .null ? nil : double }
    var optInt: Int? { self == .null ? nil : int }
}
