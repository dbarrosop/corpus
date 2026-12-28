import AppKit
import XCTest
@testable import Corpus

/// Opt-in, signed-out popup smoke only. The test host must use a disposable
/// CEF root. This does not inspect the popup DOM, sign in, or test a vault.
final class ProtonPassSmokeTests: XCTestCase {
    #if PROTON_PASS_SMOKE
    @MainActor
    func testPopupCanOpenAccountTab() async throws {
        let requested = expectation(description: "chrome.tabs.create reached the local account page")
        let (server, port) = try await startServer { request in
            if request.hasPrefix("GET /test-account ") { requested.fulfill() }
        }
        defer { server.cancel() }
        let controller = WorkspaceWindowController(model: WorkspaceController(session: Session()))
        let parent = try XCTUnwrap(controller.window)
        parent.makeKeyAndOrderFront(nil)
        controller.model.showSelection()
        defer { parent.orderOut(nil); controller.model.shutdown() }
        let store = try XCTUnwrap(controller.model.browser?.context.store)
        let url = ExtensionHost.markerPopup + "?\(port)"
        let existing = NSApp.windows
        let frame = NSRect(x: 200, y: 200, width: 400, height: 400)
        let window = try XCTUnwrap(store.showExtension(url, in: parent, frame: frame))
        defer { store.closeExtension(url) }
        let result = await XCTWaiter.fulfillment(of: [requested], timeout: 5)
        XCTAssertEqual(result, .completed)
        XCTAssertTrue(window.parent === parent)
        let account = try XCTUnwrap(NSApp.windows.first { candidate in
            candidate !== window && !existing.contains(candidate) && candidate.isVisible && candidate.canBecomeKey
        })
        defer { account.performClose(nil) }
        XCTAssertFalse(account.parent === window)
    }

    @MainActor
    func testContentScriptsRunInRegularProfilesButNotPrivate() async throws {
        let (server, port) = try await startServer()
        defer { server.cancel() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/marker"))
        for profile in [BrowserProfile.standard, .ephemeral, BrowserProfile(id: UUID(), name: "Other")] {
            let session = BrowserSession(url: url, context: BrowserContext(profile))
            defer { session.close() }
            for _ in 0..<200 where !session.finishedGET { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(session.finishedGET)
            let marker = try await session.webView.evaluateJavaScript("document.documentElement.dataset.labMarker === 'present'")
            XCTAssertEqual(marker as? Bool, !profile.isPrivate, profile.name)
        }
    }
    #endif

    @MainActor
    func testBundledPopupFromDefaultProfileToolbarAndMenu() async throws {
        #if !PROTON_PASS_SMOKE
        throw XCTSkip("Use the opt-in Proton Pass smoke run")
        #else
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WorkspaceController(session: Session(), settings: AppSettings(defaults: defaults), extensionDefaults: defaults)
        defer { model.shutdown() }
        let controller = WorkspaceWindowController(model: model)
        let parent = try XCTUnwrap(controller.window)
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil) }
        model.showSelection()
        parent.layoutIfNeeded()
        let context = try XCTUnwrap(model.browser?.context)
        let host = try XCTUnwrap(context.extensions)
        let action = try XCTUnwrap(host.actions.first)
        XCTAssertEqual(host.actions.count, 1)
        XCTAssertTrue(action.isProtonPass)
        XCTAssertEqual(action.url, "chrome-extension://ghmbeldphafepmbegfdlkpapadhbakde/popup.html")
        let toolbar = try XCTUnwrap(controller.window?.toolbar)
        let item = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier.rawValue == "Extension.\(action.id)" })
        let button = try XCTUnwrap(item.view as? NSButton)
        XCTAssertNotNil(button.image)
        let menu = try XCTUnwrap(controller.makeMenu().item(withTitle: "Extensions")?.submenu)
        let shortcut = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                                      timestamp: 0, windowNumber: 0, context: nil, characters: "X",
                                                      charactersIgnoringModifiers: "X", isARepeat: false, keyCode: 7))
        var target: AnyObject?
        var selector: Selector?
        XCTAssertTrue(controller.menuHasKeyEquivalent(menu, for: shortcut, target: &target, action: &selector))
        XCTAssertTrue(target === controller)
        XCTAssertNotNil(selector)
        controller.menuNeedsUpdate(menu)
        let command = try XCTUnwrap(menu.item(withTitle: "Proton Pass"))
        XCTAssertEqual(command.keyEquivalent.lowercased(), "x")
        XCTAssertEqual(command.keyEquivalentModifierMask, [.shift, .command])
        button.performClick(nil)
        let popup = try XCTUnwrap(host.popup)
        XCTAssertTrue(popup.window.parent === parent)
        XCTAssertTrue(popup.window.isVisible)
        let anchor = parent.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = try XCTUnwrap(parent.screen?.visibleFrame)
        let frame = popup.window.frame
        XCTAssertTrue(screen.contains(frame))
        XCTAssertEqual(frame.size, NSSize(width: 600, height: 430))
        XCTAssertEqual(frame.maxY, anchor.minY - 6, accuracy: 1)
        XCTAssertTrue((frame.minX...frame.maxX).contains(anchor.midX))
        XCTAssertEqual(popup.window.contentView?.bounds.size, frame.size)
        XCTAssertEqual(popup.window.titleVisibility, .hidden)
        XCTAssertNotEqual(popup.window.standardWindowButton(.closeButton)?.isHidden, false)
        XCTAssertFalse(popup.window.isMovable)
        XCTAssertNil(popup.window.toolbar)
        for _ in 0..<100 where !context.store.extensionOpen(action.url) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(context.store.extensionOpen(action.url), "Expected Proton Pass in a toolbar popup")

        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: 0, windowNumber: popup.window.windowNumber, context: nil,
                                                    characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                    isARepeat: false, keyCode: 53))
        NSApp.sendEvent(escape)
        XCTAssertNil(host.popup)
        XCTAssertFalse(popup.window.isVisible)
        XCTAssertNil(popup.window.parent)
        XCTAssertFalse(context.store.extensionOpen(action.url))

        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(selector), to: target, from: menu))
        let reopened = try XCTUnwrap(host.popup)
        XCTAssertTrue(reopened.window.parent === parent)
        XCTAssertEqual(reopened.window.frame, frame)
        let outside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 18, y: 80),
                                                      modifierFlags: [], timestamp: 0, windowNumber: parent.windowNumber,
                                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApp.sendEvent(outside)
        XCTAssertNil(host.popup)
        XCTAssertFalse(reopened.window.isVisible)
        button.performClick(nil)
        XCTAssertNotNil(host.popup)
        button.performClick(nil)
        XCTAssertNil(host.popup)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(command.action), to: command.target, from: command))
        let fromMenu = try XCTUnwrap(host.popup)
        NSApp.sendEvent(shortcut)
        XCTAssertNil(host.popup)
        XCTAssertFalse(fromMenu.window.isVisible)
        button.performClick(nil)
        XCTAssertNotNil(host.popup)

        model.createProfile("Work")
        XCTAssertNil(host.popup)
        let work = try XCTUnwrap(model.browser?.context)
        let page = try XCTUnwrap(model.browser?.webView)
        for _ in 0..<100 where !page.hasBrowser { try await Task.sleep(for: .milliseconds(20)) }
        let workHost = try XCTUnwrap(work.extensions)
        XCTAssertFalse(work.store.extensionOpen(action.url), "Must not reuse the Default popup")
        workHost.performAction(action.id)
        for _ in 0..<100 where !work.store.extensionOpen(action.url) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(work.store.extensionOpen(action.url))
        XCTAssertTrue(host.actions.isEmpty)

        model.activateProfile(.ephemeral)
        XCTAssertNil(workHost.popup)
        XCTAssertFalse(work.store.extensionOpen(action.url))
        XCTAssertTrue(workHost.actions.isEmpty)
        XCTAssertFalse(toolbar.items.contains { $0.itemIdentifier == item.itemIdentifier })
        XCTAssertFalse(controller.menuHasKeyEquivalent(menu, for: shortcut, target: &target, action: &selector))
        controller.menuNeedsUpdate(menu)
        XCTAssertNil(menu.item(withTitle: "Proton Pass"))
        #endif
    }
}
