import HexHoundKit
import Testing

@Suite("web address as typed")
struct WebOriginTests {
    @Test func bareHostGetsHttps() {
        #expect(ConfigLoader.webOrigin("map.mymesh.org") == "https://map.mymesh.org")
        #expect(ConfigLoader.webOrigin("  map.mymesh.org/live?x=1 ") == "https://map.mymesh.org")
        #expect(ConfigLoader.webOrigin("map.mymesh.org:8443") == "https://map.mymesh.org:8443")
    }

    @Test func fullURLKeepsItsScheme() {
        #expect(ConfigLoader.webOrigin("http://10.0.0.5:3000/") == "http://10.0.0.5:3000")
        #expect(ConfigLoader.webOrigin("https://cs.example.org/x") == "https://cs.example.org")
        #expect(ConfigLoader.webOrigin("http://localhost:8080") == "http://localhost:8080")
    }

    @Test func notAnAddress() {
        #expect(ConfigLoader.webOrigin("") == "")
        #expect(ConfigLoader.webOrigin("corescope") == "")
        #expect(ConfigLoader.webOrigin("my mesh map") == "")
        #expect(ConfigLoader.webOrigin("mqtts://broker.example.org:8883") == "")
    }
}
