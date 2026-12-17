import XCTest
@testable import Corpus

final class AddressTests: XCTestCase {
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
