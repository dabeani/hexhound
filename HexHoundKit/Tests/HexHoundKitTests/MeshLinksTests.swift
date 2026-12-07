import Foundation
@testable import HexHoundKit
import Testing

@Suite("CoreScope neighbours and important links")
struct MeshLinksTests {
    func pk(_ c: Character) -> String { String(repeating: c, count: 64) }
    func node(_ c: Character, _ s: NodeScores = NodeScores()) -> MeshNode {
        MeshNode(pubkey: pk(c), name: "N\(c)", role: "repeater", lat: 50, lon: 4, scores: s)
    }

    @Test func urls() {
        #expect(MeshLinks.neighborsURL(base: "https://cs.example.org", pubkey: "ab") == "https://cs.example.org/api/nodes/ab/neighbors?min_count=3")
        #expect(MeshLinks.graphURL(base: "https://cs.example.org") == "https://cs.example.org/api/analytics/neighbor-graph?min_count=1&min_score=0")
    }

    @Test func neighboursStrongestFirstWithEveryCandidate() throws {
        let j = try JSONValue.parse(#"{"node":"x","neighbors":[{"pubkey":"\#(pk("A"))","name":"Weak","role":"Repeater","count":4,"score":0.2,"distance_km":3.5,"ambiguous":false},{"pubkey":null,"prefix":"bc","count":9,"score":0.6,"ambiguous":true,"candidates":[{"pubkey":"\#(pk("b"))","name":"B","role":"repeater"},{"pubkey":"\#(pk("c"))","name":"C","role":"room"}]},{"pubkey":"\#(pk("d"))","name":"Strong","role":"companion","count":160,"score":0.95}]}"#)
        let n = MeshLinks.parseNeighbors(j)
        #expect(n.map(\.name) == ["Strong", "B", "C", "Weak"])
        #expect(n[0].distanceKm == nil && n[3].distanceKm == 3.5 && n[3].role == "repeater" && n[3].pubkey == pk("a"))
        #expect(n[1].ambiguous && n[2].ambiguous && !n[0].ambiguous)
    }

    @Test func graphEdges() throws {
        let j = try JSONValue.parse(#"{"nodes":[],"edges":[{"source":"\#(pk("A"))","target":"\#(pk("b"))","weight":161,"score":0.9},{"source":"x"}]}"#)
        #expect(MeshLinks.parseGraph(j) == [MeshEdge(a: pk("a"), b: pk("b"), score: 0.9)])
    }

    @Test func ranksLikeCoreScope() {
        let a = node("a", NodeScores(usefulness: 0.8, bridge: 0.1)), b = node("b", NodeScores(usefulness: 0.4, bridge: 0.9))
        let c = node("c", NodeScores(usefulness: 0.2, bridge: 0)), d = node("d")
        let nodes = Dictionary(uniqueKeysWithValues: [a, b, c, d].map { ($0.pubkey, $0) })
        let edges = [MeshEdge(a: a.pubkey, b: b.pubkey, score: 0.5),     // usefulness 0.5*0.6=0.30, bridge 0.5*0.5=0.25
                     MeshEdge(a: a.pubkey, b: c.pubkey, score: 1.0),     // usefulness 0.50, bridge 0.05
                     MeshEdge(a: c.pubkey, b: d.pubkey, score: 0.9),     // usefulness 0.09, bridge 0 → dropped
                     MeshEdge(a: a.pubkey, b: pk("z"), score: 1.0)]      // z not on the map → dropped
        let u = MeshLinks.top(edges, nodes: nodes, rank: .usefulness, top: 50)
        #expect(u.map { $0.b.name } == ["Nc", "Nb", "Nd"])
        #expect(abs(u[0].importance - 0.5) < 1e-9 && u[0].weight == 1 && abs(u[1].weight - 0.6) < 1e-9)
        let br = MeshLinks.top(edges, nodes: nodes, rank: .bridge, top: 50)
        #expect(br.map { $0.b.name } == ["Nb", "Nc"])
        let af = MeshLinks.top(edges, nodes: nodes, rank: .affinity, top: 2)
        #expect(af.map { $0.importance } == [1.0, 0.9])
    }

    @Test func nodeScoresComeFromTheNodeList() throws {
        let j = try JSONValue.parse(#"{"nodes":[{"public_key":"\#(pk("a"))","name":"A","role":"repeater","lat":50,"lon":4,"usefulness_score":0.4,"bridge_score":0.1,"redundancy_score":0.2,"traffic_share_score":0.3}]}"#)
        #expect(MeshNodes.parse(j).nodes.first?.scores == NodeScores(usefulness: 0.4, bridge: 0.1, redundancy: 0.2, traffic: 0.3))
    }
}
