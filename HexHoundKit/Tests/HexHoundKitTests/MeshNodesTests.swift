import Foundation
@testable import HexHoundKit
import Testing

@Suite("CoreScope nodes for the map")
@MainActor
struct MeshNodesTests {
    let base = "https://cs.example.org"
    func pk(_ c: Character) -> String { String(repeating: c, count: 64) }

    func node(_ c: Character, role: String?, lat: Double?, lon: Double?) -> String {
        func v(_ d: Double?) -> String { d.map { "\($0)" } ?? "null" }
        return #"{"public_key":"\#(pk(c).uppercased())","name":"N\#(c)","role":\#(role.map { "\"\($0)\"" } ?? "null"),"lat":\#(v(lat)),"lon":\#(v(lon))}"#
    }

    @Test func keepsOnlyNodesWithAPosition() throws {
        let j = try JSONValue.parse(#"{"nodes":["# + [
            node("a", role: "Repeater", lat: 48.2, lon: 16.37),
            node("b", role: "companion", lat: nil, lon: nil),
            node("c", role: "room", lat: 0, lon: 0),
            node("d", role: "weird", lat: 47.26, lon: 11.39),
        ].joined(separator: ",") + #"],"has_more":false}"#)
        let p = MeshNodes.parse(j)
        #expect(p.rows == 4 && p.more == false)
        #expect(p.nodes == [MeshNode(pubkey: pk("a"), name: "Na", role: "repeater", lat: 48.2, lon: 16.37),
                            MeshNode(pubkey: pk("d"), name: "Nd", role: "", lat: 47.26, lon: 11.39)])
    }

    @Test func followsHasMoreNotThePageLength() async throws {
        let http = FakeHTTP()
        // Page 1 is short (the server filtered rows out) but says more follow.
        http.on("GET", MeshNodes.url(base: base, offset: 0),
                .json(200, #"{"nodes":["# + node("a", role: "repeater", lat: 48.2, lon: 16.37) + #"],"has_more":true}"#))
        http.on("GET", MeshNodes.url(base: base, offset: 500),
                .json(200, #"{"nodes":["# + node("b", role: "sensor", lat: 48.3, lon: 16.4) + "," + node("a", role: "repeater", lat: 48.2, lon: 16.37) + #"],"has_more":false}"#))
        let all = try await MeshNodes.fetchAll(http: http, base: base)
        #expect(all.map(\.name) == ["Na", "Nb"])     // a seen twice: kept once
        #expect(http.requests.count == 2)
        #expect(http.requests[0].url.contains("lastHeard=30d"))
    }

    @Test func anOldServerEndsOnAShortPage() async throws {
        let http = FakeHTTP()
        http.on("GET", MeshNodes.url(base: base, offset: 0), .json(200, #"{"nodes":["# + node("a", role: nil, lat: 48.2, lon: 16.37) + "]}"))
        let all = try await MeshNodes.fetchAll(http: http, base: base)
        #expect(all.count == 1 && all[0].role == "")
        #expect(http.requests.count == 1)
    }

    @Test func errorsAreThrown() async {
        let http = FakeHTTP()
        http.on("GET", MeshNodes.url(base: base, offset: 0), .json(403, "{}"))
        await #expect(throws: CoverageError.self) { try await MeshNodes.fetchAll(http: http, base: base) }
    }
}
