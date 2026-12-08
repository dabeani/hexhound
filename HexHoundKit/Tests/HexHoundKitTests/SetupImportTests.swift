// First-time setup import: the address a user types becomes the deployment's config.json
// URL, and only the server fields are taken from it.
import Foundation
import Testing
@testable import HexHoundKit

@Suite("setup import")
struct SetupImportTests {
    @Test func addressBecomesConfigURL() {
        #expect(SetupImport.configURL("rx.example.org") == "https://rx.example.org/config.json")
        #expect(SetupImport.configURL(" https://rx.example.org ") == "https://rx.example.org/config.json")
        #expect(SetupImport.configURL("https://rx.example.org/") == "https://rx.example.org/config.json")
        #expect(SetupImport.configURL("rx.example.org/beta") == "https://rx.example.org/beta/config.json")
        #expect(SetupImport.configURL("https://rx.example.org/beta/index.html") == "https://rx.example.org/beta/config.json")
        #expect(SetupImport.configURL("https://rx.example.org/?x=1#a") == "https://rx.example.org/config.json")
        #expect(SetupImport.configURL("http://10.0.0.5.nip.io:8080") == "http://10.0.0.5.nip.io:8080/config.json")
        #expect(SetupImport.configURL("https://rx.example.org/my.json") == "https://rx.example.org/my.json")
        #expect(SetupImport.configURL("") == nil)
        #expect(SetupImport.configURL("not an address") == nil)
        #expect(SetupImport.configURL("nohost") == nil)
    }

    @Test func takesOnlyTheServerFields() throws {
        let s = try SetupImport.parse(#"{"mqttUrl":" wss://mq.example.org:443/mqtt ","mqttUsername":"rx","mqttPassword":"p w","corescopeUrl":"https://cs.example.org/x","regionDiscovery":true}"#)
        #expect(s == ImportedServers(mqttUrl: "wss://mq.example.org:443/mqtt", mqttUsername: "rx", mqttPassword: "p w",
                                     corescopeUrl: "https://cs.example.org"))
    }

    @Test func refusesWhatIsNotAConfig() {
        #expect(throws: ConfigError.self) { try SetupImport.parse("<!doctype html><html></html>") }
        #expect(throws: ConfigError.self) { try SetupImport.parse(#"{"corescopeUrl":"https://cs.example.org"}"#) }   // no broker
        #expect(throws: ConfigError.self) { try SetupImport.parse("not json") }
    }

    struct FakeHTTP: HTTPClient {
        let status: Int, body: String
        func send(method: String, url: String, headers: [String: String], body b: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
            HTTPResponse(status: status, body: Data(body.utf8))
        }
    }

    @Test func fetchReportsWhatWentWrong() async {
        let ok = await SetupImport.fetch(http: FakeHTTP(status: 200, body: #"{"mqttUrl":"mqtts://m.example:8883"}"#), input: "rx.example.org")
        #expect((try? ok.get())?.mqttUrl == "mqtts://m.example:8883")
        let nf = await SetupImport.fetch(http: FakeHTTP(status: 404, body: ""), input: "rx.example.org")
        #expect(nf == .failure(.http(404)))
        let bad = await SetupImport.fetch(http: FakeHTTP(status: 200, body: ""), input: "x y")
        #expect(bad == .failure(.badAddress))
    }

    @Test func qrCodeGivesTheSetupAddress() {
        #expect(SetupImport.addressFromLink("hexhound://setup?address=setup.example.org") == "setup.example.org")
        #expect(SetupImport.addressFromLink("hexhound://setup?u=https%3A%2F%2Fsetup.example.org%2Fbeta%2F") == "https://setup.example.org/beta/")
        #expect(SetupImport.addressFromLink(" https://setup.example.org ") == "https://setup.example.org")
        #expect(SetupImport.addressFromLink("setup.example.org") == "setup.example.org")
        #expect(SetupImport.addressFromLink("hexhound://start") == nil)
        #expect(SetupImport.addressFromLink("hexhound://setup?address=nope") == nil)
        #expect(SetupImport.addressFromLink("WIFI:S:home;T:WPA;P:x;;") == nil)
        #expect(SetupImport.addressFromLink("mqtts://broker.example.org:8883") == nil)
        #expect(SetupImport.addressFromLink("BEGIN:VCARD") == nil)
    }
}
