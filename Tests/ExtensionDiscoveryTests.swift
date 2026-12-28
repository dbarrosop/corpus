import XCTest
@testable import Corpus

final class ExtensionDiscoveryTests: XCTestCase {
    private let files = FileManager.default
    private let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try files.removeItem(at: folder)
    }

    private func read(_ manifest: String) throws -> ExtensionPackage {
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        return try ExtensionDiscovery.read(.folder(folder))
    }

    func testReviewIncludesScriptSitesAndOptionalAccess() throws {
        let manifest = """
        {"manifest_version":3,"name":"Example","version":"1.0",
         "permissions":["storage"],"host_permissions":["https://example.org/*"],
         "optional_permissions":["clipboardRead"],"optional_host_permissions":["<all_urls>"],
         "content_scripts":[{"matches":["https://elsewhere.test/*"],"js":["example.js"]}],
         "externally_connectable":{"matches":["https://account.example.org/*"]},
         "background":{"service_worker":"example.js"},"action":{"default_popup":"popup.html"}}
        """
        try Data().write(to: folder.appendingPathComponent("popup.html"))
        let script = folder.appendingPathComponent("example.js")
        try Data("// version one".utf8).write(to: script)
        let package = try read(manifest)
        XCTAssertEqual(package.manifest.permissions, ["storage"])
        XCTAssertEqual(package.manifest.hostPermissions, ["https://example.org/*"])
        XCTAssertEqual(package.manifest.optionalPermissions, ["clipboardRead"])
        XCTAssertEqual(package.manifest.optionalHostPermissions, ["<all_urls>"])
        XCTAssertEqual(package.manifest.contentScripts?.first?.matches, ["https://elsewhere.test/*"])
        XCTAssertEqual(package.manifest.externallyConnectable?.matches, ["https://account.example.org/*"])
        XCTAssertEqual(package.manifest.background?.serviceWorker, "example.js")
        XCTAssertEqual(package.popup, "popup.html")
        XCTAssertEqual(try read(manifest).approval, package.approval)
        try Data("// version two".utf8).write(to: script)
        XCTAssertNotEqual(try read(manifest).approval, package.approval)
    }

    func testRejectsOldManifestClaimedIdentityAndLinks() throws {
        let manifest = #"{"manifest_version":3,"name":"Example","version":"1"}"#
        XCTAssertThrowsError(try read(manifest.replacingOccurrences(of: "3", with: "2")))
        XCTAssertThrowsError(try read(#"{"manifest_version":3,"name":"Example","version":"1","key":"YQ=="}"#))
        try files.createSymbolicLink(at: folder.appendingPathComponent("alias"), withDestinationURL: folder)
        XCTAssertThrowsError(try read(manifest))
    }

    func testPopupMustBeAFileInTheReviewedTree() throws {
        for path in ["../manifest.json", "//elsewhere.test", "https://elsewhere.test", "missing.html"] {
            let package = try read("""
            {"manifest_version":3,"name":"Example","version":"1","action":{"default_popup":"\(path)"}}
            """)
            XCTAssertNil(package.popup)
        }
    }

    func testBundledProtonPinWhenPresent() throws {
        guard let url = ExtensionSource.protonPass.url, files.fileExists(atPath: url.path) else {
            throw XCTSkip("Proton Pass not included in this build")
        }
        let package = try ExtensionDiscovery.read(.protonPass)
        XCTAssertEqual(package.manifest.version, "1.46.0")
        XCTAssertEqual(package.popup, "popup.html")
        XCTAssertEqual(package.approval.digest, ExtensionDiscovery.protonDigest)
        XCTAssertThrowsError(try ExtensionDiscovery.read(.folder(url)), "A selected folder cannot claim the bundled ID")
    }
}
