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
    private(set) var document = 0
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
    private struct Traversal {
        let id = UUID()
        let source: URL
        let rememberSource: Bool
        let destination: URL
        let forward: Bool
    }
    private var traversal: Traversal?
    private var committedAddress: URL?
    private var sameDocumentEntries: Set<URL> = []
    private var restoredScroll: (url: URL, point: CGPoint)?
    private(set) var historyBlock: HibernationBlock = .historyUnavailable
    private var findResult: (@MainActor (Bool) -> Void)?
    private var previousQuery = ""

    // CloseDevTools clears CEF’s HasDevTools immediately, but Chrome may
    // still focus the dying frontend if asked to reopen before OnBeforeClose.
    private var inspector: BrowserView?
    private var pendingInspector: ((BrowserView) -> Void)?

    func whenInspectorAvailable(_ action: @escaping (BrowserView) -> Void) {
        pendingInspector = action
        resumeInspector()
    }

    private func resumeInspector() {
        guard hasBrowser, inspector == nil, let pendingInspector else { return }
        self.pendingInspector = nil
        pendingInspector(self)
    }

    func attachInspector(_ frontend: BrowserView, onClose: @escaping () -> Void) -> NSWindow? {
        guard let window = openDevTools(frontend: frontend) else { return nil }
        inspector = frontend
        frontend.didClose = { [weak self, weak frontend] in
            frontend?.close()
            // Don't re-enter ShowDevTools from the lifetime callback.
            DispatchQueue.main.async { [weak self] in
                self?.inspector = nil
                onClose()
                self?.resumeInspector()
            }
        }
        return window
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
            resumeNavigation()
            if pendingInspector != nil { DispatchQueue.main.async { [weak self] in self?.resumeInspector() } }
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

    private func resumeNavigation() {
        guard hasBrowser, let navigation = deferredNavigation else { return }
        deferredNavigation = nil
        switch navigation {
        case .load(let address): super.navigate(address)
        case .reload: super.reload()
        case .reloadFromOrigin: super.reloadFromOrigin()
        }
    }

    override func navigate(_ address: String) {
        traversal = nil
        if restoredScroll?.url.absoluteString != address { restoredScroll = nil }
        deferredNavigation = .load(address)
        resumeNavigation()
    }

    override func reload() {
        navigationFailed()
        deferredNavigation = .reload
        resumeNavigation()
    }

    override func reloadFromOrigin() {
        navigationFailed()
        deferredNavigation = .reloadFromOrigin
        resumeNavigation()
    }

    override func stopLoading() {
        navigationFailed()
        deferredNavigation = nil
        super.stopLoading()
    }

    private func cancelCommands() {
        navigationFailed()
        document += 1
        isolatedWorld = nil
        let callbacks = pending.values
        pending.removeAll()
        for callback in callbacks { callback(.failure(CancellationError())) }
        endFind(false)
    }

    override func close() {
        deferredNavigation = nil
        pendingInspector = nil
        super.close()
        cancelCommands()
    }

    func didCommit() {
        document += 1
        isolatedWorld = nil
        zoom(pageZoom)
        committedAddress = url
        if let url { sameDocumentEntries.remove(url) }
        if restoredScroll?.url != url { restoredScroll = nil }
        defer { traversal = nil }
        if hasBackEntry {
            later.removeAll()
        } else if let traversal, traversal.destination == url {
            // location.replace must commit before we move the synthetic cursor.
            if traversal.forward, later.first == url {
                if traversal.rememberSource { earlier.append(traversal.source) }
                later.removeFirst()
            } else if !traversal.forward, earlier.last == url {
                earlier.removeLast()
                if traversal.rememberSource { later.insert(traversal.source, at: 0) }
            }
        }
    }

    func navigationFailed() {
        traversal = nil
        restoredScroll = nil
    }

    func didChangeAddress(_ url: URL) {
        // pushState gets no load callback. Inspect the entries themselves:
        // Chromium can skip script-created entries in its CanGoBack flag.
        if !later.isEmpty || !sameDocumentEntries.isEmpty {
            var retained: Set<URL> = []
            var hasPrevious = false, reachedCurrent = false
            visitHistory { address, selected, _, _ in
                if selected { reachedCurrent = true }
                else if !reachedCurrent && address != "about:blank" { hasPrevious = true }
                if let entry = URL(string: address), self.sameDocumentEntries.contains(entry) { retained.insert(entry) }
            }
            if reachedCurrent && hasPrevious { later.removeAll() }
            sameDocumentEntries = retained
        }
        guard self.url != nil, self.url != url else { return }
        if restoredScroll?.url != url { restoredScroll = nil }
        // A full commit confirms the new document. Otherwise this address
        // represents script state, not a GET.
        if url != committedAddress, url.sanitizedAddress == url { sameDocumentEntries.insert(url) }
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

    func evaluateJavaScript(_ source: String, in world: World, completionHandler: @escaping ScriptReply) {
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
            evaluateJavaScript(source, in: .page) { continuation.resume(returning: ScriptValue($0)) }
        }
        return try output.result.get()
    }

    func callAsyncJavaScript(_ body: String, arguments: [String: Any],
                             in world: World, completionHandler: ScriptReply?) {
        guard arguments.keys.allSatisfy({ $0.wholeMatch(of: /[a-zA-Z_$][a-zA-Z_$0-9]*/) != nil }),
              JSONSerialization.isValidJSONObject(arguments),
              let values = try? JSONSerialization.data(withJSONObject: arguments) else {
            completionHandler?(.failure(WorkspaceError("Invalid script arguments.")))
            return
        }
        let source = "(async ({\(arguments.keys.joined(separator: ","))}) => {\n\(body)\n})(\(String(decoding: values, as: UTF8.self)))"
        evaluateJavaScript(source, in: world) { completionHandler?($0) }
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
        historyBlock = .historyUnavailable
        guard traversal == nil, !isLoading, scroll.x.isFinite, scroll.y.isFinite else { return nil }
        var before = earlier, after = later
        var current: URL?
        var complete = false
        var block: HibernationBlock?
        visitHistory { address, selected, unsafeToRestore, last in
            complete = last
            guard block == nil else { return }
            if address == "about:blank" && !selected && current == nil && before.count == self.earlier.count { return }
            guard !unsafeToRestore else { block = .historyForm; return }
            guard let entry = URL(string: address), entry.sanitizedAddress == entry else {
                block = .historyAddress
                return
            }
            guard !self.sameDocumentEntries.contains(entry) else { block = .historyState; return }
            if selected {
                guard current == nil else { block = .historyUnavailable; return }
                current = entry
            } else if current == nil { before.append(entry) }
            else { after.append(entry) }
        }
        if let block { historyBlock = block; return nil }
        guard complete, let current, current == url else { return nil }
        return Restorable(url: current, earlier: before, later: after, scroll: scroll)
    }

    func restore(_ state: Restorable) {
        earlier = state.earlier
        later = state.later
        restoredScroll = (state.url, state.scroll)
    }

    func restorePosition() {
        guard let restoredScroll else { return }
        self.restoredScroll = nil
        guard restoredScroll.url == url else { return }
        callAsyncJavaScript("if (location.href === address) scrollTo(x, y)",
                            arguments: ["address": restoredScroll.url.absoluteString,
                                        "x": restoredScroll.point.x, "y": restoredScroll.point.y],
                            in: .defaultClient, completionHandler: nil)
    }

    func goBack() {
        if hasBackEntry { traversal = nil; back(); return }
        guard let destination = earlier.last else { return }
        replace(with: destination, forward: false)
    }

    func goForward() {
        // Replacing the first native entry on Back leaves Chromium's forward
        // entries beyond the synthetic ones, not between them.
        guard let destination = later.first else {
            if hasForwardEntry { traversal = nil; forward() }
            return
        }
        replace(with: destination, forward: true)
    }

    private func replace(with destination: URL, forward: Bool) {
        guard !isLoading, let source = url, destination.sanitizedAddress == destination else { return }
        // A restored page can replace its URL with a search or script state.
        // Allow Back to a safe destination without saving that state as a GET.
        var remember = false
        visitHistory { address, selected, unsafeToRestore, _ in
            if selected {
                remember = !unsafeToRestore && URL(string: address) == source
                    && source.sanitizedAddress == source && !self.sameDocumentEntries.contains(source)
            }
        }
        let request = Traversal(source: source, rememberSource: remember, destination: destination, forward: forward)
        traversal = request
        // Stop or another navigation can win before dispatch or while the
        // isolated world opens. Don't send a stale location.replace to CEF.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.traversal?.id == request.id else { return }
            clientWorld { [weak self] result in
                guard let self, self.traversal?.id == request.id else { return }
                guard case .success = result, url == source else { traversal = nil; return }
                callAsyncJavaScript("location.replace(address)", arguments: ["address": destination.absoluteString],
                                    in: .defaultClient) { [weak self] result in
                    if case .failure = result, self?.traversal?.id == request.id { self?.traversal = nil }
                }
            }
        }
    }

    #if DEBUG
    func loadHTMLString(_ html: String, baseURL: URL?) {
        loadFixture(html, address: baseURL?.absoluteString ?? "https://fixture.invalid/\(UUID())")
    }
    #endif
}
