import Foundation
import Testing
@testable import HexHoundKit

@Suite("CoreScope picker (meshcore.observer)")
struct ObserverDirectoryTests {
    /// As the page writes it: bare keys, tabs, a quoted key, a trailing slash, a repeat.
    static let page = """
    <html><body><div id="menu"></div><script>
        const tree = {
          Austria: {
            logger: "https://logger.example.org",
    \tmeshlog: "https://meshlog.example.org/",
            map: "https://map.example.org"
          },
          CzechRepublic: {
            "Mesh Analyzer": "https://analyzer.example.org"
          },
          USA: {
    \tagain: "https://logger.example.org"
          }
        };
        function render() { if (x) { y(); } }
    </script></body></html>
    """

    @Test func readsTheListGroupedByCountry() {
        let e = ObserverDirectory.parse(html: Self.page)
        #expect(e.map(\.url) == ["https://logger.example.org", "https://meshlog.example.org", "https://map.example.org",
                                 "https://analyzer.example.org"])
        #expect(e.map(\.country) == ["Austria", "Austria", "Austria", "Czech Republic"])
        #expect(e[3].name == "Mesh Analyzer")
        #expect(ObserverDirectory.parse(html: "<html>no list</html>").isEmpty)
    }

    @Test func aCoreScopeIsKnownByItsClientConfig() throws {
        let cs = try JSONValue.parse(Data(#"{"roles":null,"healthThresholds":{"infraSilentMs":1},"clientRxCoverage":true}"#.utf8))
        let noCov = try JSONValue.parse(Data(#"{"healthThresholds":{},"clientRxCoverage":false}"#.utf8))
        let other = try JSONValue.parse(Data(#"{"detail":"Not Found"}"#.utf8))
        #expect(ObserverDirectory.kind(status: 200, json: cs) == .coreScope(coverage: true))
        #expect(ObserverDirectory.kind(status: 200, json: noCov) == .coreScope(coverage: false))
        #expect(ObserverDirectory.kind(status: 200, json: other) == .other)
        #expect(ObserverDirectory.kind(status: 404, json: cs) == .other)
        #expect(ObserverDirectory.kind(status: 200, json: nil) == .other)    // a bot check's HTML page
    }

    private struct Fake: HTTPClient {
        func send(method: String, url: String, headers: [String: String], body: Data?, timeout: TimeInterval) async throws -> HTTPResponse {
            if url == ObserverDirectory.pageURL { return HTTPResponse(status: 200, body: Data(ObserverDirectoryTests.page.utf8)) }
            if url.hasPrefix("https://logger.") { return HTTPResponse(status: 200, body: Data(#"{"healthThresholds":{},"clientRxCoverage":true}"#.utf8)) }
            if url.hasPrefix("https://analyzer.") { return HTTPResponse(status: 200, body: Data(#"{"healthThresholds":{}}"#.utf8)) }
            if url.hasPrefix("https://map.") { throw URLError(.timedOut) }
            return HTTPResponse(status: 200, body: Data("<!DOCTYPE html><html></html>".utf8))
        }
    }

    @Test func everyEntryIsAskedAndKeepsItsPlace() async throws {
        let found = try await ObserverDirectory.load(http: Fake()).get()
        #expect(found.map(\.entry.url) == ObserverDirectory.parse(html: Self.page).map(\.url))
        #expect(found.map(\.kind) == [.coreScope(coverage: true), .other, .other, .coreScope(coverage: false)])
    }
}
