import XCTest
@testable import Corpus

final class AddressTests: XCTestCase {
    func testLinkMatchingNormalizesOriginsButKeepsRoutesDistinct() throws {
        func key(_ value: String) throws -> URL { Address.linkKey(try XCTUnwrap(URL(string: value))) }
        XCTAssertEqual(try key("HTTPS://EXAMPLE.org:443"), try key("https://example.org/"))
        XCTAssertEqual(try key("http://localhost:80?q=a%2Bb"), try key("http://localhost/?q=a%2Bb"))
        let target = try key("https://example.org/A?q=1#top")
        for other in ["http://example.org/A?q=1#top", "https://example.org:8443/A?q=1#top",
                      "https://example.org/a?q=1#top", "https://example.org/A/?q=1#top",
                      "https://example.org/A?q=2#top", "https://example.org/A?q=1#end"] {
            XCTAssertNotEqual(target, try key(other))
        }
    }

    func testAddresses() {
        XCTAssertEqual(Address.resolve(" localhost:3000/api ")?.absoluteString, "http://localhost:3000/api")
        XCTAssertEqual(Address.resolve("[::1]:8080")?.scheme, "http")
        XCTAssertEqual(Address.resolve("github.com/swiftlang")?.scheme, "https")
        XCTAssertEqual(Address.resolve("https://example.org/a b")?.path, "/a b")
        XCTAssertEqual(Address.resolve("C++ swift")?.query, "q=C%2B%2B%20swift")
        XCTAssertNil(Address.resolve("file:///etc/hosts"))
        XCTAssertNil(Address.resolve("javascript:alert(1)"))
        XCTAssertNil(Address.resolve("ssh://host"))
        XCTAssertNil(Address.resolve("https://u:pass@example.org"))
    }
}
