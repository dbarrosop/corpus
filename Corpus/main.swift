import AppKit

// Boot the native application exactly once. CEF, not NSApplication.run(),
// owns the run loop and must drain every renderer before unloading.
_ = GhosttyBootstrap.ready
let files = FileManager.default
#if DEBUG
let testing = NSClassFromString("XCTestCase") != nil
    || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    || ProcessInfo.processInfo.environment["CORPUS_TESTING"] == "1"
#else
let testing = false
#endif
let root: URL = {
    #if DEBUG
    if testing {
        let path = ProcessInfo.processInfo.environment["CORPUS_TEST_PARENT"] ?? ""
        let parent = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : files.temporaryDirectory
        return parent.appendingPathComponent("CorpusLab-tests-\(UUID())", isDirectory: true)
    }
    #endif
    return URL.applicationSupportDirectory.appendingPathComponent("CorpusLab/Chromium", isDirectory: true)
}()
do {
    try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Protect extension staging as well as CEF itself against a second launch.
    let lock = open(root.appendingPathComponent(".instance").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw WorkspaceError("Another CorpusLab instance is using this Chromium profile.")
    }
    let paths = try ExtensionHost.startupPaths(root: root, defaults: .standard, testing: testing)
    let status = ChromiumStart(root.resolvingSymlinksInPath().path, paths, testing)
    guard status == 0 else { throw WorkspaceError("Could not start Chromium (\(status)).") }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    if !testing { DispatchQueue.main.async { delegate.launch() } }
    #if DEBUG
    // XCTest exits its host directly. Exercise the real termination and CEF
    // shutdown path separately, without opening the user's database or CLI.
    if testing, ProcessInfo.processInfo.environment["CORPUS_TEST_LIFECYCLE"] == "1" {
        DispatchQueue.main.async {
            let model = WorkspaceController(session: Session())
            let controller = WorkspaceWindowController(model: model)
            controller.showWindow(nil)
            delegate.attach(controller)
            model.split(.right, browser: true)
            model.activateProfile(.ephemeral)
            guard let page = model.browser?.webView else { fatalError("Missing test browser") }
            // Exercise CEF shutdown with an attached DevTools frontend too.
            controller.showDeveloperTools()
            guard page.hasDevTools else { fatalError("DevTools did not attach") }
            page.evaluateJavaScript("6 * 7", in: nil, in: .page) { result in
                guard (try? result.get()) as? Int == 42 else { fatalError("Renderer not ready") }
                NSApp.terminate(nil)
            }
        }
    }
    #endif
    withExtendedLifetime(delegate) { ChromiumRun() }
    close(lock)
    if testing { try? files.removeItem(at: root) }
} catch {
    if testing {
        try? files.removeItem(at: root)
        NSLog("CorpusLab test host: %@", error.localizedDescription)
    } else {
        let alert = NSAlert(error: error)
        alert.messageText = "Could not open CorpusLab"
        alert.runModal()
    }
    exit(1)
}
