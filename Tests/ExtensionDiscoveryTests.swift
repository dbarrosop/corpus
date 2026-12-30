import AppKit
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

    func testPopupAndOptionsMustNameReviewedFilesWithinTheExtension() throws {
        try files.createDirectory(at: folder.appendingPathComponent("ui"), withIntermediateDirectories: false)
        try Data().write(to: folder.appendingPathComponent("ui/page.html"))
        for path in ["../manifest.json", "//elsewhere.test/manifest.json", "https://elsewhere.test/manifest.json",
                     "chrome-extension://other/manifest.json", "missing.html?ok#home", "?ui/page.html", "#manifest.json",
                     "ui/%2e%2e/manifest.json", "ui%2Fpage.html", "%5cmanifest.json", "///manifest.json"] {
            let package = try read("""
            {"manifest_version":3,"name":"Example","version":"1","action":{"default_popup":"\(path)"},
             "options_ui":{"page":"\(path)"}}
            """)
            XCTAssertNil(package.popup, path)
            XCTAssertNil(package.options, path)
        }
    }

    func testPopupAndOptionsKeepQueryAndFragmentSeparateFromTheReviewedPath() throws {
        try Data().write(to: folder.appendingPathComponent("my popup.html"))
        try Data().write(to: folder.appendingPathComponent("options.html"))
        let package = try read("""
        {"manifest_version":3,"name":"Example","version":"1",
         "action":{"default_popup":"/my%20popup.html?go=a%2Fb&from=button#panel/1"},
         "options_ui":{"page":"./options.html?mode=a%26b#settings"},"options_page":"manifest.json"}
        """)
        let action = try XCTUnwrap(ExtensionAction(package, directory: folder))
        XCTAssertEqual(action.url, "chrome-extension://\(action.id)/my%20popup.html?go=a%2Fb&from=button#panel/1")
        XCTAssertEqual(package.options, "options.html?mode=a%26b#settings")
        let legacy = try read("""
        {"manifest_version":3,"name":"Example","version":"1","options_page":"/options.html#advanced"}
        """)
        XCTAssertEqual(legacy.options, "options.html#advanced")
        XCTAssertNil(ExtensionAction(legacy, directory: folder))
    }

    func testToolbarIconPrefersActionSizesWithinPackage() throws {
        let assets = folder.appendingPathComponent("assets")
        try files.createDirectory(at: assets, withIntermediateDirectories: false)
        for name in ["small.png", "medium.png", "large.png", "app.png"] {
            try Data().write(to: assets.appendingPathComponent(name))
        }
        let package = try read("""
            {"manifest_version":3,"name":"Example","version":"1",
             "icons":{"32":"/assets/app.png"},
             "action":{"default_icon":{"16":"assets/small.png","32":"/missing.png",
                       "38":"/assets/medium.png","128":"./assets/large.png"}}}
            """)
        XCTAssertEqual(package.iconPaths, ["assets/medium.png", "assets/large.png", "assets/small.png", "assets/app.png"])

        for path in ["../assets/app.png", "//assets/app.png", "/../assets/app.png", "https://example.org/icon.png"] {
            let invalid = try read("""
                {"manifest_version":3,"name":"Example","version":"1","action":{"default_icon":"\(path)"}}
                """)
            XCTAssertTrue(invalid.iconPaths.isEmpty)
        }
    }

    @MainActor
    func testActionLoadsRootRelativePNGAndFallsBackToPackageIcon() throws {
        try Data().write(to: folder.appendingPathComponent("popup.html"))
        try Data().write(to: folder.appendingPathComponent("broken.png"))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("icon.png"))
        for path in ["/icon.png", "/broken.png"] {
            let package = try read("""
                {"manifest_version":3,"name":"Example","version":"1","icons":{"32":"/icon.png"},
                 "action":{"default_popup":"/popup.html","default_icon":"\(path)"}}
                """)
            XCTAssertEqual(package.iconPaths.first, String(path.dropFirst()))
            let action = try XCTUnwrap(ExtensionAction(package, directory: folder))
            let image = try XCTUnwrap(action.image(size: 18))
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
            XCTAssertEqual(image.representations.first?.pixelsWide, 32)
            XCTAssertFalse(image.isTemplate)
        }
    }

    func testActionUsesManifestNameAndIcon() throws {
        let locale = folder.appendingPathComponent("_locales/en")
        try files.createDirectory(at: locale, withIntermediateDirectories: true)
        try Data(#"{"title":{"message":"Example Action"}}"#.utf8).write(to: locale.appendingPathComponent("messages.json"))
        try Data().write(to: folder.appendingPathComponent("icon.png"))
        try Data().write(to: folder.appendingPathComponent("popup.html"))
        let package = try read("""
            {"manifest_version":3,"name":"__MSG_title__","version":"1","default_locale":"en",
             "icons":{"32":"icon.png"},"action":{"default_popup":"popup.html"}}
            """)
        XCTAssertEqual(package.iconPaths, ["icon.png"])
        XCTAssertEqual(ExtensionAction(package, directory: folder)?.name, "Example Action")
    }
}
