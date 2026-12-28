import AppKit

/// Embedded Chromium page, including its in-process DevTools transport. No
/// debugging port is opened. Every callback is scoped to this one browser.
@MainActor
final class BrowserView: ChromiumView {
    enum World { case page, defaultClient }
    typealias Reply = @MainActor (Result<[String: Any], Error>) -> Void
    // Keep heterogeneous JavaScript values on the UI actor on both sides
    // of the async continuation, rather than promising Any is Sendable.
    @MainActor private final class ScriptValue {
        let result: Result<Any?, Error>
        init(_ result: Result<Any?, Error>) { self.result = result }
    }
    typealias ScriptReply = @MainActor (Result<Any?, Error>) -> Void
    private var pending: [Int32: Reply] = [:]
    private var sequence: Int32 = 0
    private var isolatedWorld: Int?
    private var document = 0
    private var registrations = 0
    private var awaitingBrowser: [(BrowserView) -> Void] = []
    private enum Navigation { case load(String), reload, reloadFromOrigin }
    private var deferredNavigation: Navigation?
    var url: URL?
    var title: String?
    var estimatedProgress = 0.0
    var pageZoom = 1.0 { didSet { zoom(pageZoom) } }
    var canGoBack: Bool { hasBackEntry || !earlier.isEmpty }
    var canGoForward: Bool { hasForwardEntry || !later.isEmpty }
    private var earlier: [URL] = []
    private var later: [URL] = []
    private var replacing = false
    private var restoredScroll: CGPoint?
    private var findResult: (@MainActor (Bool) -> Void)?
    private var previousQuery = ""
    var isInspectable: Bool {
        get { hasDevTools }
        set { if newValue { showDevTools() } else { closeDevTools() } }
    }

    override var acceptsFirstResponder: Bool { true }
    override func swipe(with event: NSEvent) {
        if event.deltaX > 0 { goBack() }
        else if event.deltaX < 0 { goForward() }
        else { super.swipe(with: event) }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        wantsLayer = true
        ready = { [weak self] in
            guard let self else { return }
            zoom(pageZoom)
            let waiting = awaitingBrowser
            awaitingBrowser.removeAll()
            for register in waiting { register(self) }
            resumeNavigation()
            if window?.firstResponder === self { focus() }
        }
        resultReceived = { [weak self] id, success, data in
            guard let reply = self?.pending.removeValue(forKey: id) else { return }
            let dict = Self.object(data)
            if success { reply(.success(dict)) }
            else { reply(.failure(WorkspaceError(dict["message"] as? String ?? "Chromium command failed."))) }
        }
        disconnected = { [weak self] in self?.cancelCommands() }
        found = { [weak self] result in self?.endFind(result) }
    }
    required init?(coder: NSCoder) { nil }

    private static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func command(_ method: String, _ params: [String: Any] = [:], completion: Reply? = nil) {
        sequence &+= 1
        let id = sequence
        let request: [String: Any] = ["id": id, "method": method, "params": params]
        guard hasBrowser, JSONSerialization.isValidJSONObject(request),
              let data = try? JSONSerialization.data(withJSONObject: request) else {
            completion?(.failure(WorkspaceError("Chromium page unavailable.")))
            return
        }
        pending[id] = completion
        if !sendProtocolMessage(data) {
            pending.removeValue(forKey: id)?(.failure(WorkspaceError("Could not send Chromium command.")))
        } else if completion != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.pending.removeValue(forKey: id)?(.failure(WorkspaceError("Chromium command timed out.")))
            }
        }
    }

    // A brand new renderer may not yet have acknowledged its document-start
    // probes when the user loads a URL or reloads. Don't let navigation race
    // that acknowledgement and miss the page's first inline fetch or log.
    func registerDocumentScript(_ source: String, completion: @escaping Reply) {
        let register: (BrowserView) -> Void = { view in
            view.registrations += 1
            view.command("Page.enable")
            view.command("Page.addScriptToEvaluateOnNewDocument", ["source": source]) { [weak view] result in
                completion(result)
                guard let view else { return }
                view.registrations -= 1
                // Loading inside the CDP observer would re-enter Chromium.
                DispatchQueue.main.async { [weak view] in view?.resumeNavigation() }
            }
        }
        if hasBrowser { register(self) }
        else { awaitingBrowser.append(register) }
    }

    private func resumeNavigation() {
        guard hasBrowser, registrations == 0, let navigation = deferredNavigation else { return }
        deferredNavigation = nil
        switch navigation {
        case .load(let address): super.navigate(address)
        case .reload: super.reload()
        case .reloadFromOrigin: super.reloadFromOrigin()
        }
    }

    override func navigate(_ address: String) {
        deferredNavigation = .load(address)
        resumeNavigation()
    }

    override func reload() {
        deferredNavigation = .reload
        resumeNavigation()
    }

    override func reloadFromOrigin() {
        deferredNavigation = .reloadFromOrigin
        resumeNavigation()
    }

    override func stopLoading() {
        deferredNavigation = nil
        super.stopLoading()
    }

    private func cancelCommands() {
        document += 1
        isolatedWorld = nil
        let callbacks = pending.values
        pending.removeAll()
        for callback in callbacks { callback(.failure(CancellationError())) }
        endFind(false)
    }

    override func close() {
        deferredNavigation = nil
        awaitingBrowser.removeAll()
        super.close()
        cancelCommands()
    }

    func didCommit() {
        document += 1
        isolatedWorld = nil
        zoom(pageZoom)
        if hasBackEntry && !replacing { later = [] }
        replacing = false
    }

    // Isolate application scripts (DOM inspection, hibernation checks, etc.)
    // from page-defined globals. Never fall back to the page world on failure.
    private func clientWorld(_ completion: @escaping @MainActor (Result<Int, Error>) -> Void) {
        if let isolatedWorld { completion(.success(isolatedWorld)); return }
        command("Page.getFrameTree") { [weak self, document] result in
            guard let self, self.document == document, let tree = (try? result.get())?["frameTree"] as? [String: Any],
                  let frame = tree["frame"] as? [String: Any], let id = frame["id"] as? String else {
                completion(.failure(WorkspaceError("No current main frame.")))
                return
            }
            command("Page.createIsolatedWorld", ["frameId": id, "worldName": "CorpusLab"]) { [weak self] result in
                guard self?.document == document, let id = (try? result.get())?["executionContextId"] as? Int else {
                    completion(.failure(WorkspaceError("Could not isolate the document.")))
                    return
                }
                self?.isolatedWorld = id
                completion(.success(id))
            }
        }
    }

    func evaluateJavaScript(_ source: String, in frame: Never?, in world: World, completionHandler: @escaping ScriptReply) {
        func evaluate(context: Int?) {
            var params: [String: Any] = ["expression": source, "returnByValue": true, "awaitPromise": true]
            if let context { params["contextId"] = context }
            #if DEBUG
            // Tests exercise native window.open() via a simulated activation.
            if testing && world == .page { params["userGesture"] = true }
            #endif
            command("Runtime.evaluate", params) { result in
                do {
                    let response = try result.get()
                    if let exception = response["exceptionDetails"] as? [String: Any] {
                        let error = exception["exception"] as? [String: Any]
                        throw WorkspaceError(error?["description"] as? String ?? exception["text"] as? String ?? "Script failed.")
                    }
                    let value = response["result"] as? [String: Any]
                    completionHandler(.success(value?["value"]))
                } catch { completionHandler(.failure(error)) }
            }
        }
        if world == .page { evaluate(context: nil) }
        else {
            clientWorld { result in
                do { evaluate(context: try result.get()) }
                catch { completionHandler(.failure(error)) }
            }
        }
    }

    @discardableResult
    func evaluateJavaScript(_ source: String) async throws -> Any? {
        let output: ScriptValue = await withCheckedContinuation { continuation in
            evaluateJavaScript(source, in: nil, in: .page) { continuation.resume(returning: ScriptValue($0)) }
        }
        return try output.result.get()
    }

    func callAsyncJavaScript(_ body: String, arguments: [String: Any], in frame: Never?,
                             in world: World, completionHandler: ScriptReply?) {
        guard arguments.keys.allSatisfy({ $0.wholeMatch(of: /[a-zA-Z_$][a-zA-Z_$0-9]*/) != nil }),
              JSONSerialization.isValidJSONObject(arguments),
              let values = try? JSONSerialization.data(withJSONObject: arguments) else {
            completionHandler?(.failure(WorkspaceError("Invalid script arguments.")))
            return
        }
        let source = "(async ({\(arguments.keys.joined(separator: ","))}) => {\n\(body)\n})(\(String(decoding: values, as: UTF8.self)))"
        evaluateJavaScript(source, in: nil, in: world) { completionHandler?($0) }
    }

    @discardableResult
    func callAsyncJavaScript(_ body: String, arguments: [String: Any], in frame: Never?, contentWorld: World) async throws -> Any? {
        let output: ScriptValue = await withCheckedContinuation { continuation in
            callAsyncJavaScript(body, arguments: arguments, in: nil, in: contentWorld) { continuation.resume(returning: ScriptValue($0)) }
        }
        return try output.result.get()
    }

    func find(_ text: String, backwards: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        endFind(false)
        findResult = completion
        search(text, forward: !backwards, next: previousQuery == text)
        previousQuery = text
        if text.isEmpty || !hasBrowser { endFind(false) }
    }

    private func endFind(_ result: Bool) {
        let callback = findResult
        findResult = nil
        callback?(result)
    }

    // Chromium has no public serialized interaction state. Retain safe GET
    // history in memory, but do not replay requests just to rebuild a stack.
    struct Restorable {
        let url: URL
        let earlier: [URL]
        let later: [URL]
        let scroll: CGPoint
    }

    func saveHistory(scroll: CGPoint) -> Restorable? {
        var before = earlier, after: [URL] = []
        var current: URL?
        var complete = false, safe = true
        visitHistory { address, selected, unsafeToRestore, last in
            complete = last
            if address == "about:blank" && !selected { return }
            guard !unsafeToRestore, let entry = URL(string: address), entry.sanitizedAddress == entry else {
                safe = false
                return
            }
            if selected { current = entry }
            else if current == nil { before.append(entry) }
            else { after.append(entry) }
        }
        guard safe, complete, let current, current == url else { return nil }
        return Restorable(url: current, earlier: before, later: after + later, scroll: scroll)
    }

    func restore(_ state: Restorable) {
        earlier = state.earlier
        later = state.later
        restoredScroll = state.scroll
    }

    func restorePosition() {
        if let point = restoredScroll {
            restoredScroll = nil
            callAsyncJavaScript("scrollTo(x, y)", arguments: ["x": point.x, "y": point.y],
                                in: nil, in: .defaultClient, completionHandler: nil)
        }
    }

    func goBack() {
        if hasBackEntry { back(); return }
        guard let url, let previous = earlier.popLast() else { return }
        later.insert(url, at: 0)
        replace(with: previous)
    }

    func goForward() {
        if hasForwardEntry { forward(); return }
        guard let url, !later.isEmpty else { return }
        earlier.append(url)
        replace(with: later.removeFirst())
    }

    private func replace(with destination: URL) {
        replacing = true
        callAsyncJavaScript("location.replace(address)", arguments: ["address": destination.absoluteString],
                            in: nil, in: .defaultClient, completionHandler: nil)
    }

    #if DEBUG
    func loadHTMLString(_ html: String, baseURL: URL?) {
        loadFixture(html, address: baseURL?.absoluteString ?? "https://fixture.invalid/\(UUID())")
    }
    #endif
}
