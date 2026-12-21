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

    @MainActor
    func testAppLinksDoNotBypassWebOrLocalURLRestrictions() throws {
        let callback = try XCTUnwrap(URL(string: "claude://oauth/callback?code=example#state"))
        XCTAssertEqual(AppLinks.appScheme(for: callback), "claude")
        XCTAssertNil(callback.restorationAddress)
        XCTAssertNil(Address.webURL(callback.absoluteString))
        XCTAssertNil(Address.resolve(callback.absoluteString))
        for value in ["https://example.org", "http://user:pass@example.org", "https:invalid",
                      "FiLe:///tmp/test", "javascript:alert(1)", "data:text/html,test", "about:blank",
                      "blob:https://example.org/id", "webkit-extension://id/page", "applewebdata://id",
                      "smb://host/share", "ssh://example.org", "x-apple.systempreferences:privacy",
                      "claude://user:pass@host", "/relative"] {
            XCTAssertNil(AppLinks.appScheme(for: try XCTUnwrap(URL(string: value))), value)
        }
    }

    func testChatGPTExplanationEncodesOnePromptWithTheFullURL() throws {
        let page = try XCTUnwrap(URL(string: "https://example.test/a%20b/C++?q=a%2Bb&mode=one+two#part"))
        let link = try XCTUnwrap(Address.chatGPTExplanation(for: page))
        let parts = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "chatgpt.com")
        XCTAssertEqual(parts.path, "/")
        XCTAssertNil(parts.fragment)
        XCTAssertFalse(link.absoluteString.contains("+"))
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "q", value: "explain " + page.absoluteString)])
        XCTAssertEqual(link.restorationAddress?.absoluteString, "https://chatgpt.com/")
        for value in ["file:///tmp/test", "about:blank", "https://user:pass@example.test/"] {
            XCTAssertNil(Address.chatGPTExplanation(for: try XCTUnwrap(URL(string: value))))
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
