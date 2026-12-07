import Foundation
@testable import HexHoundKit
import Testing

@Suite("CoreScope node page")
@MainActor
struct NodeDetailTests {
    let base = "https://cs.example.org"
    let pk = String(repeating: "a", count: 64)

    @Test func detailsMergeTheNodeAndItsHealth() throws {
        let node = try JSONValue.parse(##"{"node":{"last_heard":"2026-12-07T21:57:44.000Z","last_relayed":"2026-12-07T21:57:44Z","first_seen":"2026-08-23T10:05:06Z","relay_active":true,"relay_count_1h":60,"relay_count_24h":1298,"traffic_share_score":0.0586,"bridge_score":0.2168,"usefulness_grade":"C","transported_scopes":["#be","#eu"],"hash_size":2}}"##)
        let health = try JSONValue.parse(#"{"observers":[{"observer_name":"Low","avgSnr":-9.9,"packetCount":5},{"observer_name":"High","avgSnr":3,"packetCount":541}],"stats":{"totalPackets":17253,"totalObservations":847159,"packetsToday":1358,"pathHops":{"median":9,"p90":13}}}"#)
        let d = NodeDetails.parseDetail(node: node, health: health)
        #expect(d.relayActive && d.relays24h == 1298 && d.scopes == ["#be", "#eu"] && d.hashSize == 2 && d.usefulnessGrade == "C")
        #expect(d.totalPackets == 17253 && d.totalSeen == 847159 && d.hopsMedian == 9 && d.hopsP90 == 13)
        #expect(d.observers.map(\.name) == ["High", "Low"])
        let heard = try #require(d.lastHeard)
        #expect(d.active(now: heard.addingTimeInterval(3600)) && !d.active(now: heard.addingTimeInterval(90_000)))
        #expect(NodeDetails.parseDetail(node: node, health: nil).totalPackets == nil)
    }

    @Test func recentAdvertsAndPacketsNewestFirst() throws {
        let node = try JSONValue.parse(#"{"node":{},"recentAdverts":[{"hash":"aa","timestamp":"2026-12-07T20:00:00Z","payload_type":4,"advert_kind":"flood","observer_name":"O1","snr":11.8,"rssi":-90,"path_json":"[\"BF49\",\"CB80\"]","observation_count":30},{"hash":"bb","timestamp":"2026-12-07T21:00:00Z","payload_type":4,"advert_kind":"direct","path_json":"[]"}]}"#)
        let health = try JSONValue.parse(#"{"recentPackets":[{"hash":"cc","timestamp":"2026-12-07T21:57:44Z","payload_type":1,"route_type":0,"observer_name":"O2","snr":5,"_parsedPath":["a","b","c"],"observation_count":67}]}"#)
        let d = NodeDetails.parseDetail(node: node, health: health)
        #expect(d.recentAdverts.map(\.hash) == ["bb", "aa"])
        #expect(d.recentAdverts[1].hops == 2 && d.recentAdverts[1].seen == 30 && d.recentAdverts[1].kind == "flood" && d.recentAdverts[1].type == "ADVERT")
        #expect(d.recentPackets.count == 1 && d.recentPackets[0].hops == 3 && d.recentPackets[0].type == "RESPONSE" && d.recentPackets[0].kind == "flood")
        #expect(NodeDetails.webURL(base: base, pubkey: pk)?.absoluteString == base + "/#/nodes/" + pk)
        #expect(NodeDetails.webURL(base: base, packet: "cc")?.absoluteString == base + "/#/packets/cc")
    }

    @Test func analyticsReadTilesTimelineObserversAndHeatmap() throws {
        let j = try JSONValue.parse(#"""
        {"computedStats":{"availabilityPct":100,"signalGrade":"D","avgPacketsPerDay":1160.6,"uniqueObservers":2,"relayPct":100,"longestSilenceMs":3600000,"totalPackets":8124},
         "activityTimeline":[{"bucket":"2026-11-30T22:00:00Z","count":31,"certain":4},{"bucket":"bad","count":1}],
         "heardBy":[{"observer_name":"Obs","count":117,"medianSnr":-11,"p10Snr":-12,"p90Snr":-10,"recentMedianSnr":-9,"earlierMedianSnr":-11}],
         "snrTrend":[{"snr":-12},{"snr":-10.5}],
         "uptimeHeatmap":[{"dayOfWeek":2,"hour":7,"count":35},{"dayOfWeek":9,"hour":7,"count":1}],
         "packetTypeBreakdown":[{"payload_type":3,"count":12},{"payload_type":4,"count":50},{"payload_type":5,"count":0}]}
        """#)
        let a = NodeDetails.parseAnalytics(j, days: 7)
        #expect(a.availabilityPct == 100 && a.signalGrade == "D" && a.longestSilenceS == 3600 && a.observers == 2)
        #expect(a.timeline.count == 1 && a.timeline[0].certain == 4 && a.timeline[0].uncertain == 27)
        #expect(a.heardBy[0].change == 2 && a.heardBy[0].p10 == -12)
        #expect(a.snr == [-12, -10.5] && a.heatmap[2][7] == 35)
        #expect(a.packetTypes.map(\.type) == ["ADVERT", "ACK"])
    }

    @Test func reachSortsStrongestFirstAndTiersLikeCoreScope() throws {
        let j = try JSONValue.parse(#"""
        {"importance":{"neighbor_degree":32,"degree_rank":12,"nodes_with_edges":1402,"relay_observations":32614,"bidirectional_links":33,"direct_observers":2},
         "links":[{"pubkey":"BB","name":"Weak","lat":50.9,"lon":5.0,"we_hear":50,"they_hear":80,"bottleneck":50,"bidir":true,"distance_km":12.5},
                  {"pubkey":"CC","name":"Strong","lat":50.8,"lon":5.1,"we_hear":2341,"they_hear":2290,"bottleneck":2290,"bidir":true},
                  {"pubkey":"DD","name":"Oneway","lat":null,"lon":null,"we_hear":40,"they_hear":0,"bottleneck":0,"bidir":false},
                  {"pubkey":"EE","name":"Mid","lat":50.7,"lon":5.2,"we_hear":150,"they_hear":120,"bottleneck":120,"bidir":true}]}
        """#)
        let r = NodeDetails.parseReach(j, days: 7)
        #expect(r.neighbours == 32 && r.rank == 12 && r.rankOf == 1402 && r.twoWay == 33 && r.directObservers == 2)
        #expect(r.links.map(\.name) == ["Strong", "Mid", "Weak", "Oneway"])
        #expect(r.links.map(\.tier) == [.strong, .medium, .weak, .oneWay])
        #expect(r.links[0].pubkey == "cc" && r.links[3].position == nil && r.links[2].distanceKm == 12.5)
    }

    @Test func fetchesTheRightAddressesAndSurvivesAMissingHealth() async throws {
        let http = FakeHTTP()
        http.on("GET", NodeDetails.nodeURL(base: base, pubkey: pk), .json(200, #"{"node":{"relay_active":true}}"#))
        http.on("GET", NodeDetails.healthURL(base: base, pubkey: pk), .json(500, "{}"))
        let d = try await NodeDetails.fetchDetail(http: http, base: base, pubkey: pk)
        #expect(d.relayActive && d.totalPackets == nil)
        #expect(NodeDetails.analyticsURL(base: base, pubkey: pk, days: 30).hasSuffix("/analytics?days=30"))
        http.on("GET", NodeDetails.reachURL(base: base, pubkey: pk, days: 7), .json(404, "{}"))
        await #expect(throws: CoverageError.self) { try await NodeDetails.fetchReach(http: http, base: base, pubkey: pk, days: 7) }
    }
}
