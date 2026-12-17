import AppKit
import WebKit
import XCTest
@testable import Corpus

final class FaviconTests: XCTestCase {
    func testKeysAndCandidateOrder() throws {
        let page = try XCTUnwrap(URL(string: "https://Example.org:8443/a/b?c"))
        XCTAssertEqual(Favicons.key(for: page), "https://example.org:8443")
        XCTAssertEqual(Favicons.key(for: URL(string: "http://localhost/x")), "http://localhost")
        XCTAssertNil(Favicons.key(for: URL(string: "file:///tmp/x")))
        XCTAssertNil(Favicons.key(for: nil))

        let links = [
            ["href": "https://example.org/touch.png", "rel": "apple-touch-icon", "sizes": "180x180"],
            ["href": "https://example.org/16.png", "rel": "icon", "sizes": "16x16"],
            ["href": "https://example.org/32.png", "rel": "icon", "sizes": "32x32"],
            ["href": "javascript:alert(1)", "rel": "icon"],
        ]
        XCTAssertEqual(Favicons.candidates(links, page: page).map(\.absoluteString), [
            "https://example.org/32.png", "https://example.org/16.png",
            "https://example.org/touch.png", "https://Example.org:8443/favicon.ico",
        ])
    }

    func testDarkIconDetection() throws {
        func icon(_ color: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
                NSColor.clear.setFill(); rect.fill()
                color.setFill(); rect.insetBy(dx: 2, dy: 2).fill(); return true
            }
        }
        XCTAssertLessThan(try XCTUnwrap(Favicons.luminance(of: icon(.black))), 0.3)
        XCTAssertGreaterThan(try XCTUnwrap(Favicons.luminance(of: icon(.systemYellow))), 0.3)
        XCTAssertNil(Favicons.luminance(of: icon(.clear)))
    }

    @MainActor
    func testDeclaredIconIsCachedAndPersistedOnlyOutsidePrivateProfiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let icon = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemRed.setFill(); rect.fill(); return true
        }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(icon.tiffRepresentation))?
            .representation(using: .png, properties: [:]))
        let html = "<link rel=icon href=\"data:image/png;base64,\(png.base64EncodedString())\"><p>hi"

        for isPrivate in [false, true] {
            let favicons = Favicons(directory: directory.appendingPathComponent(isPrivate ? "private" : "standard"))
            let page = try XCTUnwrap(URL(string: isPrivate ? "https://private.test/" : "https://standard.test/"))
            let view = WKWebView()
            let loaded = expectation(description: "load")
            let delegate = Loaded { loaded.fulfill() }
            view.navigationDelegate = delegate
            view.loadHTMLString(html, baseURL: page)
            await fulfillment(of: [loaded], timeout: 10)
            favicons.refresh(from: view, isPrivate: isPrivate)
            for _ in 0..<100 where favicons.images.isEmpty { try await Task.sleep(for: .milliseconds(50)) }

            XCTAssertNotNil(favicons.image(for: page.appendingPathComponent("other")))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory
                .appendingPathComponent(isPrivate ? "private" : "standard").path)) ?? []
            XCTAssertEqual(files.count, isPrivate ? 0 : 1)
            if !isPrivate {
                // A fresh store (next launch) reads the persisted icon.
                let restored = Favicons(directory: directory.appendingPathComponent("standard"), fetches: false)
                XCTAssertNotNil(restored.image(for: page))
            }
        }
    }
}

private final class Loaded: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}
