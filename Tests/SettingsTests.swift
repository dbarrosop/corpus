import WebKit
import XCTest
@testable import Corpus

final class SettingsTests: XCTestCase {
    func testDefaultBrowserPickerClaims() throws {
        // A scheme-only registration can pass the Launch Services browser
        // category check but still be absent from Desktop & Dock.
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let urls = try XCTUnwrap(info["CFBundleURLTypes"] as? [[String: Any]])
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        func claims(_ entries: [[String: Any]], key: String) -> Set<String> {
            Set(entries.filter {
                $0["CFBundleTypeRole"] as? String == "Viewer" && $0["LSHandlerRank"] as? String != "None"
            }.flatMap { $0[key] as? [String] ?? [] })
        }
        XCTAssertTrue(claims(urls, key: "CFBundleURLSchemes").isSuperset(of: ["http", "https"]))
        XCTAssertTrue(claims(documents, key: "LSItemContentTypes").isSuperset(of: ["public.html", "public.xhtml"]))
    }

    @MainActor
    func testPersistentPreferencesAndAccessibleLayout() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let model = WorkspaceController(session: Session(), settings: settings)
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { controller.settingsPanel?.close(); window.orderOut(nil); model.shutdown() }
        let menu = controller.makeMenu()
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: ",", charactersIgnoringModifiers: ",",
                                                 isARepeat: false, keyCode: 43))
        XCTAssertTrue(menu.performKeyEquivalent(with: key))
        XCTAssertTrue(controller.settingsPanel?.isVisible == true)
        controller.settingsPanel?.contentView?.layoutSubtreeIfNeeded()
        let browser = try XCTUnwrap(model.browser)
        settings.searchEngine = .google
        settings.suggestHistory = false
        settings.blankOnLaunch = true
        settings.pageZoom = 125
        XCTAssertFalse(settings.hibernateCollapsedWorkspaces)
        settings.hibernateCollapsedWorkspaces = true
        XCTAssertTrue(settings.hibernationEnabled)
        XCTAssertEqual(settings.backgroundLimit, 0)
        settings.backgroundLimit = 8
        settings.notifyCompletion = false
        XCTAssertFalse(settings.restoreTmux)
        settings.restoreTmux = true
        XCTAssertEqual(settings.sshRestore, .off)
        defaults.set(true, forKey: "restoreSSH")
        XCTAssertEqual(AppSettings(defaults: defaults).sshRestore, .ask)
        settings.sshRestore = .automatic
        let saved = AppSettings(defaults: defaults)
        XCTAssertEqual(Address.resolve("C++ swift", engine: saved.searchEngine)?.absoluteString,
                       "https://www.google.com/search?q=C%2B%2B%20swift")
        XCTAssertFalse(saved.suggestHistory)
        XCTAssertTrue(saved.blankOnLaunch)
        XCTAssertEqual(saved.backgroundLimit, 8)
        XCTAssertTrue(saved.hibernateCollapsedWorkspaces)
        XCTAssertFalse(saved.notifyCompletion)
        XCTAssertTrue(saved.restoreTmux)
        XCTAssertEqual(saved.sshRestore, .automatic)
        saved.sshRestore = .tmux
        XCTAssertEqual(AppSettings(defaults: defaults).sshRestore, .tmux)
        saved.sshRestore = .off
        XCTAssertEqual(AppSettings(defaults: defaults).sshRestore, .off)
        XCTAssertEqual(browser.webView.pageZoom, 1.25)
        model.split(.right)
        XCTAssertEqual(model.browser?.webView.pageZoom, 1.25)
        let handle = try XCTUnwrap(controller.workspace.canvas.subviews.compactMap { $0 as? ResizeHandle }.first)
        XCTAssertNotNil(handle.accessibilityLabel())
        XCTAssertTrue(handle.accessibilityPerformIncrement())
        guard case let .split(_, _, fraction, _, _) = model.session.tab?.root else { return XCTFail() }
        XCTAssertGreaterThan(fraction, 0.5)
        var session = model.session
        session.startBlank()
        session.startBlank()
        XCTAssertEqual(session.workspace.tabs.count, 2)
        model.newBrowser()
        let current = model.session.tab?.id
        model.reorderTab(-1)
        XCTAssertEqual(model.session.workspace.tabs.first?.id, current)
        XCTAssertEqual(model.session.tab?.id, current)
    }
}
