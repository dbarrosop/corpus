import AVFoundation
import CoreLocation
import Darwin
import ExecutionPolicy
import Network
import SwiftUI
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
    func testSystemPermissionControls() throws {
        let tools = SystemPermission.developerTools
        XCTAssertTrue(tools.canRegister(PermissionStatus(developerTools: .notDetermined)))
        XCTAssertEqual(PermissionStatus(developerTools: .denied), .inactive)
        XCTAssertFalse(tools.canRegister(PermissionStatus(developerTools: .denied)))
        XCTAssertFalse(tools.canRegister(PermissionStatus(developerTools: .authorized)))
        XCTAssertFalse(tools.canRegister(PermissionStatus(developerTools: .restricted)))
        XCTAssertFalse(tools.canRegister(nil))
        XCTAssertEqual(PermissionStatus(media: .authorized), .allowed)
        XCTAssertEqual(PermissionStatus(media: .notDetermined), .notRequested)
        XCTAssertEqual(PermissionStatus(location: .restricted), .restricted)
        XCTAssertEqual(PermissionStatus(location: .denied), .denied)
        for permission in SystemPermission.allCases {
            let url = try XCTUnwrap(permission.settingsURL)
            XCTAssertEqual(url.scheme, "x-apple.systempreferences")
            XCTAssertNotNil(NSWorkspace.shared.urlForApplication(toOpen: url))
            if permission != tools { XCTAssertFalse(permission.canRegister(.notRequested)) }
            switch permission {
            case .localNetwork: XCTAssertEqual(permission.status, .unverified)
            case .appManagement, .fullDisk: XCTAssertNil(permission.status, "Optional controls must not imply a failed check")
            case .folders: XCTAssertEqual(permission.status, .perFolder)
            case .developerTools, .camera, .microphone, .location: XCTAssertNotNil(permission.status)
            }
        }
    }

    @MainActor
    func testExistingOrRestrictedDeveloperToolsAccessSkipsRegistration() async {
        for status in [PermissionStatus.allowed, .restricted, .unknown] {
            let setup = DeveloperToolsSetup(status: { status }, request: { XCTFail("Unexpected request"); return false })
            let needsApproval = await setup.needsApproval()
            XCTAssertFalse(needsApproval)
        }
        let granted = DeveloperToolsSetup(status: { .notRequested }, request: { true })
        let needsApproval = await granted.needsApproval()
        XCTAssertFalse(needsApproval)
    }

    @MainActor
    func testStaleDeveloperToolsEntryNeverReRegisters() async {
        var current = PermissionStatus(developerTools: .notDetermined)
        let setup = DeveloperToolsSetup(status: { current }, request: {
            XCTFail("Re-registering can turn off the macOS switch")
            return false
        })
        XCTAssertTrue(SystemPermission.developerTools.canRegister(setup.status()))
        // The system can change between displaying the button and clicking it.
        current = PermissionStatus(developerTools: .denied)
        for _ in 0..<2 {
            let needsApproval = await setup.needsApproval()
            XCTAssertTrue(needsApproval)
        }
        current = PermissionStatus(developerTools: .authorized)
        let needsApproval = await setup.needsApproval()
        XCTAssertFalse(needsApproval)
    }

    func testLocalNetworkRouteDoesNotInventPermissionGrantsOrDenials() {
        func label(_ ready: Bool, _ status: NWPath.Status?, _ reason: NWPath.UnsatisfiedReason?) -> PermissionStatus {
            PermissionStatus(localNetwork: .init(ready: ready, status: status, reason: reason))
        }
        XCTAssertEqual(label(true, .satisfied, nil).rawValue, "Check passed")
        XCTAssertNotEqual(label(true, .satisfied, nil), .allowed)
        XCTAssertEqual(label(false, .unsatisfied, .localNetworkDenied).rawValue, "Blocked by macOS")
        XCTAssertEqual(label(false, .unsatisfied, .notAvailable).rawValue, "Couldn’t verify")
        XCTAssertEqual(label(false, .requiresConnection, nil), .unverified)
        XCTAssertEqual(label(false, .satisfied, nil), .unverified)
        XCTAssertEqual(label(false, nil, nil), .unverified)
    }

    func testLocalNetworkRequestUsesOnlyScopedLinkLocalDestinations() throws {
        let description = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String)
        XCTAssertFalse(description.isEmpty)
        let flags = UInt32(IFF_UP | IFF_BROADCAST)
        var source = sockaddr_in6()
        source.sin6_scope_id = 7
        XCTAssertEqual(inet_pton(AF_INET6, "fe80::1234", &source.sin6_addr), 1)
        XCTAssertNil(LocalNetworkPermission.destination(for: source, flags: UInt32(IFF_UP)))
        XCTAssertNil(LocalNetworkPermission.destination(for: source, flags: UInt32(IFF_BROADCAST)))
        let target = try XCTUnwrap(LocalNetworkPermission.destination(for: source, flags: flags))
        XCTAssertEqual(target.sin6_scope_id, source.sin6_scope_id)
        XCTAssertEqual(UInt16(bigEndian: target.sin6_port), 9)
        XCTAssertEqual(withUnsafeBytes(of: target.sin6_addr) { Array($0.prefix(8)) },
                       withUnsafeBytes(of: source.sin6_addr) { Array($0.prefix(8)) })
        for address in ["::1", "2001:db8::1", "fec0::1", "ff02::1"] {
            XCTAssertEqual(inet_pton(AF_INET6, address, &source.sin6_addr), 1)
            XCTAssertNil(LocalNetworkPermission.destination(for: source, flags: flags))
        }
    }

    @MainActor
    func testStartupChecksPermissionsOnceBeforeOpeningATerminal() async throws {
        let model = WorkspaceController(session: Session())
        var checks = 0, requests = 0, network = 0
        var opened = false
        let setup = DeveloperToolsSetup(status: { checks += 1; return .notRequested },
                                        request: { requests += 1; return false },
                                        openSettings: { opened = true; return true })
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        defer { controller.settingsPanel?.close(); window.orderOut(nil); model.shutdown() }
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        XCTAssertNotNil(model.browser)
        await controller.requestStartupPermissions(developerTools: setup, localNetwork: { network += 1 })
        XCTAssertFalse(opened)
        XCTAssertNil(controller.settingsPanel)
        let tip = try XCTUnwrap(controller.workspace.developerToolsTip as? NSHostingView<DeveloperToolsTip>)
        controller.workspace.layoutSubtreeIfNeeded()
        XCTAssertFalse(tip.frame.intersects(controller.workspace.canvas.frame))
        tip.rootView.finish(true)
        XCTAssertNil(controller.workspace.developerToolsTip)
        XCTAssertTrue(opened)
        XCTAssertNil(controller.settingsPanel)
        model.newTerminal()
        await controller.requestStartupPermissions(developerTools: setup, localNetwork: { network += 1 })
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(network, 1)
        XCTAssertNil(controller.workspace.developerToolsTip)
    }

    @MainActor
    func testDismissingDeveloperToolsTipOnlyLastsForThisLaunch() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "developerToolsSetupStarted") // Previous versions asked on first terminal.
        var network = 0
        for status in [PermissionStatus.inactive, .inactive, .allowed] {
            let model = WorkspaceController(session: Session(), settings: AppSettings(defaults: defaults))
            let setup = DeveloperToolsSetup(status: { status },
                                            request: { XCTFail("Retried an existing permission"); return false },
                                            openSettings: { XCTFail("Opened System Settings on dismissal"); return false })
            let controller = WorkspaceWindowController(model: model)
            defer { controller.window?.orderOut(nil); model.shutdown() }
            controller.window?.makeKeyAndOrderFront(nil)
            model.newTerminal()
            await controller.requestStartupPermissions(developerTools: setup, localNetwork: { network += 1 })
            if status == .inactive {
                let tip = try XCTUnwrap(controller.workspace.developerToolsTip as? NSHostingView<DeveloperToolsTip>)
                tip.rootView.finish(false)
            }
            XCTAssertNil(controller.workspace.developerToolsTip)
            XCTAssertNil(controller.settingsPanel)
            XCTAssertTrue(controller.window?.firstResponder === model.terminal)
        }
        XCTAssertEqual(network, 3)
    }

    @MainActor
    func testSettingsTabsFitAtDefaultAndMinimumWidth() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        defer { controller.settingsPanel?.close(); model.shutdown() }
        controller.showSettings()
        let panel = try XCTUnwrap(controller.settingsPanel)
        for width in [panel.frame.width, panel.contentMinSize.width] {
            XCTAssertGreaterThanOrEqual(width, 680)
            panel.setContentSize(NSSize(width: width, height: 600))
            await Task.yield()
            panel.contentView?.superview?.layoutSubtreeIfNeeded()
            // On macOS versions using a toolbar, the entire tab group can overflow at once.
            if let toolbar = panel.toolbar {
                XCTAssertFalse(toolbar.items.isEmpty)
                XCTAssertEqual(toolbar.visibleItems?.count, toolbar.items.count)
            }
        }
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
        XCTAssertFalse(settings.adaptiveDarkMode)
        settings.adaptiveDarkMode = true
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
        XCTAssertTrue(saved.adaptiveDarkMode)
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

extension SettingsTests {
    @MainActor
    func testAdaptiveDarkModeControlsAndSiteScope() async throws {
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let menu = controller.makeMenu()
        let item = menu.item(withTitle: "View")?.submenu?.item(withTitle: "Adaptive Dark Mode for This Site")
        let button = window.toolbar?.items.first { $0.itemIdentifier.rawValue == "AdaptiveDarkMode" }
        let toggle = try XCTUnwrap(item)
        let moon = try XCTUnwrap(button)
        XCTAssertFalse(controller.validateMenuItem(toggle))
        XCTAssertFalse(moon.isEnabled)

        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        let (listener, port) = try await startServer()
        defer { listener.cancel() }
        let page = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/first"))
        browser.load(page)
        try await waitForPage(view, url: page)
        XCTAssertTrue(moon.isEnabled)
        XCTAssertTrue(controller.validateMenuItem(toggle))
        XCTAssertEqual(toggle.state, .off)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(moon.action), to: moon.target, from: moon))
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)
        XCTAssertFalse(model.settings.adaptiveDarkMode)
        XCTAssertTrue(controller.validateMenuItem(toggle))
        XCTAssertEqual(toggle.state, .on)
        XCTAssertTrue(moon.toolTip?.contains("Disable") == true)
        XCTAssertTrue(moon.toolTip?.contains("127.0.0.1") == true)

        let next = page.deletingLastPathComponent().appendingPathComponent("next")
        browser.load(next)
        try await waitForPage(view, url: next)
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)
        browser.reload()
        try await waitForPage(view, url: next)
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)

        // Let AppKit derive the shifted characters. A synthetic lowercase
        // "l" for both fields dispatches ⌘L (Open Location) instead of ⇧⌘L.
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true))
        event.flags = [.maskCommand, .maskShift]
        let key = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertTrue(menu.performKeyEquivalent(with: key))
        XCTAssertFalse(browser.adaptiveDarkMode.isEnabled)
        XCTAssertTrue(menu.performKeyEquivalent(with: key))
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)

        // Related views must not share the opener's live preference.
        _ = try await view.evaluateJavaScript("window.open('/popup'); void 0")
        for _ in 0..<100 where model.browser === browser { try await Task.sleep(for: .milliseconds(20)) }
        let popup = try XCTUnwrap(model.browser)
        XCTAssertTrue(popup.isPopup)
        try await waitForPage(popup.webView, url: page.deletingLastPathComponent().appendingPathComponent("popup"))
        XCTAssertFalse(popup.adaptiveDarkMode.isEnabled)
        XCTAssertFalse(popup.adaptiveDarkMode === browser.adaptiveDarkMode)
        model.cycle(-1)
        XCTAssertTrue(model.browser === browser)
        XCTAssertTrue(moon.isEnabled)
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)
        let other = try XCTUnwrap(URL(string: "http://localhost:\(port)/other"))
        browser.load(other)
        try await waitForPage(view, url: other)
        XCTAssertFalse(browser.adaptiveDarkMode.isEnabled)
        view.goBack()
        try await waitForPage(view, url: next)
        XCTAssertFalse(browser.adaptiveDarkMode.isEnabled)
    }

    @MainActor
    private func waitForPage(_ view: BrowserView, url: URL) async throws {
        for _ in 0..<150 {
            if view.url == url, !view.isLoading, view.title == "Local page" { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Did not finish loading \(url)")
    }

    @MainActor
    func testAdaptiveDarkModeRenderingAndAppearance() async throws {
        let appearance = NSApp.appearance
        defer { NSApp.appearance = appearance }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.makeKeyAndOrderFront(nil)
        model.showSelection()
        defer { window.orderOut(nil); model.shutdown() }
        let browser = try XCTUnwrap(model.browser)
        let view = browser.webView
        let page = try XCTUnwrap(URL(string: "https://fixture.invalid/page"))
        view.loadHTMLString("""
            <!doctype html><title>Local page</title>
            <style>html,body{background:white;color:black}body{min-height:100vh}article{width:45%}</style>
            <article><h1>Test page</h1><p>Dark text on a white page.</p><a href="#">Link</a></article>
            """, baseURL: page)
        try await waitForPage(view, url: page)
        _ = try await view.evaluateJavaScript("window.alive = true")
        try await expectBackground(view, dark: false)
        model.settings.adaptiveDarkMode = true
        try await expectBackground(view, dark: true)
        browser.toggleAdaptiveDarkMode()
        try await expectBackground(view, dark: false)
        XCTAssertTrue(model.settings.adaptiveDarkMode)
        browser.toggleAdaptiveDarkMode()
        try await expectBackground(view, dark: true)

        NSApp.appearance = NSAppearance(named: .aqua)
        try await expectBackground(view, dark: false)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try await expectBackground(view, dark: true)
        let alive = try await view.evaluateJavaScript("window.alive")
        XCTAssertEqual(alive as? Bool, true)

        model.split(.right)
        let sibling = try XCTUnwrap(model.browser)
        XCTAssertTrue(sibling.adaptiveDarkMode.isEnabled)
        model.settings.adaptiveDarkMode = false
        XCTAssertFalse(sibling.adaptiveDarkMode.isEnabled)
        XCTAssertFalse(browser.adaptiveDarkMode.isEnabled)
        browser.toggleAdaptiveDarkMode()
        XCTAssertFalse(sibling.adaptiveDarkMode.isEnabled)
        try await expectBackground(view, dark: true)
    }

    @MainActor
    func testAdaptiveDarkModePreservesDarkDiffWithoutColorSchemeDeclaration() async throws {
        let browser = BrowserSession(url: nil, adaptiveDarkModeEnabled: true)
        let view = browser.webView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 410),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); browser.close() }

        // Draw a solid currentColor marker in the addition gutter so we can
        // sample the rendered color without depending on font antialiasing.
        let page = try XCTUnwrap(URL(string: "https://fixture.invalid/diff"))
        view.loadHTMLString("""
            <!doctype html><title>Local page</title>
            <style>
            html,body { background:#0d1117; color:#e6edf3; margin:0; min-height:100vh }
            .added { background:#20462e; width:50vw; height:20vh; font:30px/10vh monospace }
            .marker { background:currentColor; height:10vh; width:50% }
            </style>
            <div class="added">27<div class="marker"></div></div>
            <article><h1>Files changed</h1><p>Added one line.</p></article>
            """, baseURL: page)
        try await waitForPage(view, url: page)
        XCTAssertTrue(browser.adaptiveDarkMode.isEnabled)
        try await expectRendering(view, "Expected a light marker on the dark green addition gutter") { bitmap in
            let row = bitmap.pixelsHigh * 3 / 20
            let marker = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 8, y: row)?.usingColorSpace(.sRGB))
            let gutter = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 3, y: row)?.usingColorSpace(.sRGB))
            return gutter.greenComponent > gutter.redComponent && marker.redComponent > 0.8
        }
    }

    @MainActor
    private func expectBackground(_ view: BrowserView, dark: Bool, line: UInt = #line) async throws {
        try await expectRendering(view, "Expected a \(dark ? "dark" : "light") page background", line: line) { bitmap in
            let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return color.alphaComponent > 0.9 && (dark ? color.redComponent < 0.4 : color.redComponent > 0.9)
        }
    }

    // Chromium reports the author's CSS colors to JavaScript. Check the actual
    // rendered pixels instead, allowing for asynchronous paint.
    @MainActor
    private func expectRendering(_ view: BrowserView, _ message: String, line: UInt = #line,
                                 matches: (NSBitmapImageRep) throws -> Bool) async throws {
        for _ in 0..<40 {
            let encoded: String? = await withCheckedContinuation { continuation in
                view.command("Page.captureScreenshot", ["format": "png"]) { reply in
                    continuation.resume(returning: (try? reply.get())?["data"] as? String)
                }
            }
            let data = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(encoded)))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            if try matches(bitmap) { return }
            try await Task.sleep(for: .milliseconds(35))
        }
        XCTFail(message, line: line)
    }
}
