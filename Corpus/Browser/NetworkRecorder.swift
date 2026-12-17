import Observation
import WebKit

/// Owned by one developer panel. Only the inspected view can receive the
/// optional main-frame probe; no profile-wide scripts or message handlers.
@MainActor @Observable
final class NetworkRecorder {
    static let capacity = 500
    private(set) var entries: [NetworkEntry] = []
    private(set) var recording = true
    private(set) var apiOrigin: String?
    private(set) var notice: String?
    var preserveLog = false
    var onDocumentChange: (() -> Void)?
    var onDocumentReady: (() -> Void)?
    var onErrors: (([String]) -> Void)?
    @ObservationIgnored private weak var browser: BrowserSession?
    @ObservationIgnored private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var key = UUID().uuidString
    private var probeKey = UUID().uuidString
    private var installedScript: WKUserScript?
    private(set) var probeStarted: Double?
    private var documentID: UUID?
    private var currentStart = 0
    private var nextRequest: NetworkEntry?
    private var provisional = false

    init(browser: BrowserSession) {
        self.browser = browser
        browser.network = self
        startSampling()
    }

    var origin: String? {
        guard let url = browser?.webView.url, url.isWebAddress,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        return parts.string
    }

    func reload() { browser?.webView.reloadFromOrigin() }

    func record(_ enabled: Bool) {
        guard enabled != recording else { return }
        recording = enabled
        if enabled {
            startSampling(backfill: false)
        } else {
            stopSampling()
            finishPending()
        }
    }

    func captureAPI(_ enabled: Bool) {
        guard enabled != (apiOrigin != nil) else { return }
        if !enabled { removeProbe() }
        notice = nil
        apiOrigin = enabled ? origin : nil
        if enabled && recording { installProbe() }
    }

    func clear() {
        stopSampling(keepProbe: true)
        if apiOrigin != nil {
            browser?.webView.callAsyncJavaScript("window[key]?.clear()", arguments: ["key": probeKey],
                                                in: nil, in: .page, completionHandler: nil)
        }
        resetLog()
        startSampling(backfill: false)
    }

    private func resetLog() {
        entries.removeAll()
        nextRequest = nil
        documentID = nil
        currentStart = 0
        notice = nil
    }

    func close() {
        stopSampling()
        resetLog()
        recording = false
        apiOrigin = nil
        browser?.network = nil
        browser = nil
        onDocumentChange = nil
        onDocumentReady = nil
        onErrors = nil
    }

    // MARK: Main frame (WKNavigationDelegate)

    func willNavigate(_ request: URLRequest) {
        guard recording, let url = NetworkEntry.sanitized(request.url) else { nextRequest = nil; return }
        var entry = NetworkEntry(url: url, type: "navigation", start: NetworkEntry.now())
        entry.method = request.httpMethod
        entry.requestHeaders = NetworkEntry.headers(request.allHTTPHeaderFields)
        nextRequest = entry
    }

    func started() {
        // Keep the origin-guarded document-start script armed for reloads.
        stopSampling(keepProbe: true)
        probeStarted = nil
        provisional = true
        finishPending()
        let next = nextRequest
        nextRequest = nil
        if recording && !preserveLog { entries.removeAll() }
        currentStart = entries.count
        documentID = nil
        if recording, let next {
            documentID = next.id
            append(next)
        }
        onDocumentChange?()
    }

    func response(_ response: URLResponse) {
        guard let response = response as? HTTPURLResponse, let index = documentIndex,
              let url = NetworkEntry.sanitized(response.url) else { return }
        if entries[index].url != url {
            entries[index].redirects.append(entries[index].url)
            entries[index].url = url
            entries[index].requestHeaders = [:]
            entries[index].method = nil
        }
        entries[index].status = response.statusCode
        entries[index].responseHeaders = NetworkEntry.headers(response.allHeaderFields as? [String: String])
    }

    func committed() {
        provisional = false
        nextRequest = nil
        if apiOrigin != origin { captureAPI(false) }
        startSampling()
    }

    func finished(error: Error? = nil) {
        onDocumentReady?()
        if let index = documentIndex {
            entries[index].duration = max(0, NetworkEntry.now() - entries[index].start)
            if let error {
                let failure = error as NSError
                entries[index].failure = "\(failure.domain) \(failure.code)"
            }
        }
        if provisional {
            provisional = false
            nextRequest = nil
            // A failed provisional load can leave the old document visible.
            startSampling(backfill: false)
        }
    }

    private var documentIndex: Int? {
        guard let documentID else { return nil }
        return entries.firstIndex { $0.id == documentID }
    }

    private func append(_ item: NetworkEntry) {
        if entries.count >= Self.capacity {
            entries.removeFirst()
            currentStart = max(0, currentStart - 1)
        }
        entries.append(item)
    }

    private func finishPending() {
        for index in entries.indices where entries[index].duration == nil {
            entries[index].duration = max(0, NetworkEntry.now() - entries[index].start)
            entries[index].failure = "Recording interrupted"
        }
        documentID = nil
    }

    // MARK: Resource Timing + optional page instrumentation

    private struct Batch: Decodable {
        let samples: [ResourceSample]
        let errors: [String]
    }

    private static let probe = Bundle.main.url(forResource: "NetworkProbe", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private func startSampling(backfill: Bool = true) {
        guard recording, !provisional, let view = browser?.webView else { return }
        worker?.cancel()
        // Queue the observer synchronously before the caller can start a
        // new request. Native and WebKit clocks have different precision.
        view.callAsyncJavaScript(Self.timing, arguments: ["key": key, "prime": true, "backfill": backfill],
                                 in: nil, in: .defaultClient, completionHandler: nil)
        if apiOrigin != nil { installProbe() }
        let token = generation
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let view = self?.browser?.webView, self?.generation == token, let key = self?.key else { return }
                do {
                    if self?.apiOrigin != nil { await self?.readProbe(view) }
                    guard self?.generation == token else { return }
                    let result = try await view.callAsyncJavaScript(Self.timing, arguments: [
                        "key": key, "prime": false, "backfill": backfill
                    ], in: nil, contentWorld: .defaultClient)
                    guard self?.generation == token else { return }
                    if let json = result as? String {
                        let batch = try JSONDecoder().decode(Batch.self, from: Data(json.utf8))
                        self?.receive(batch.samples)
                        if !batch.errors.isEmpty { self?.onErrors?(batch.errors) }
                    }
                } catch {
                    if self?.generation == token { self?.notice = "Some page diagnostics are unavailable." }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func installProbe() {
        guard let origin = apiOrigin, let probe = Self.probe, let view = browser?.webView else {
            captureAPI(false)
            notice = "API probe unavailable. Rebuild Corpus with its resources."
            return
        }
        let args: [String: Any] = ["key": probeKey, "origin": origin, "allowed": Array(NetworkEntry.allowed)]
        if installedScript == nil, let data = try? JSONSerialization.data(withJSONObject: args) {
            // Use serialized arguments, never interpolate a page URL as code.
            let source = "(({key, origin, allowed}) => {\n\(probe)\n})(\(String(decoding: data, as: UTF8.self)))"
            let script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            view.configuration.userContentController.addUserScript(script)
            installedScript = script
        }
        let id = probeKey, token = generation
        // Also attach to an already loaded document. On reload this only
        // acknowledges the early probe; it must not drain its queued requests.
        view.callAsyncJavaScript(probe, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self, self.probeKey == id, self.generation == token else { return }
            guard let start = try? result.get() as? Double, start.isFinite, start > 0 else {
                self.captureAPI(false)
                self.notice = "Could not install API Details in this document."
                return
            }
            self.probeStarted = start
        }
    }

    private func readProbe(_ view: WKWebView) async {
        let id = probeKey, token = generation
        do {
            let result = try await view.callAsyncJavaScript("return window[key]?.drain()", arguments: ["key": id],
                                                           in: nil, contentWorld: .page)
            guard id == probeKey, token == generation else { return }
            guard let json = result as? String, json.utf8.count <= 3_000_000 else {
                captureAPI(false)
                notice = "API Details stopped. The page no longer provides capture data."
                return
            }
            receive(try JSONDecoder().decode([APISample].self, from: Data(json.utf8)))
        } catch {
            if id == probeKey { notice = "This page did not provide API details." }
        }
    }

    private func removeProbe() {
        probeStarted = nil
        if let script = installedScript, let content = browser?.webView.configuration.userContentController {
            // WebKit exposes only removeAllUserScripts; preserve unrelated scripts.
            let others = content.userScripts.filter { $0.source != script.source }
            content.removeAllUserScripts()
            for other in others { content.addUserScript(other) }
            installedScript = nil
        }
        guard apiOrigin != nil else { return }
        browser?.webView.callAsyncJavaScript("window[key]?.close();", arguments: ["key": probeKey],
                                             in: nil, in: .page, completionHandler: nil)
        probeKey = UUID().uuidString
    }

    private func stopSampling(keepProbe: Bool = false) {
        generation = UUID()
        worker?.cancel()
        worker = nil
        let remove = "window[key]?.close();"
        if let view = browser?.webView {
            view.callAsyncJavaScript(remove, arguments: ["key": key], in: nil, in: .defaultClient, completionHandler: nil)
        }
        if !keepProbe { removeProbe() }
        key = UUID().uuidString
    }

    // Pair each JS operation with at most one timing in this document.
    // Repeated URLs remain distinct, including requests in the same tick.
    private func match(url: URL, type: String, start: Double, needsTiming: Bool) -> Int? {
        entries.indices.dropFirst(currentStart).filter { index in
            let row = entries[index]
            return row.url == url && row.type == type && abs(row.start - start) < 100
                && (needsTiming ? row.timing == nil : row.apiID == nil)
        }.min { abs(entries[$0].start - start) < abs(entries[$1].start - start) }
    }

    func receive(_ samples: [ResourceSample]) {
        guard recording else { return }
        for sample in samples {
            guard let url = NetworkEntry.sanitized(URL(string: sample.url)) else { continue }
            let doc = sample.type == "navigation"
            let index = doc ? documentIndex : match(url: url, type: sample.type, start: sample.start, needsTiming: true)
            var entry = index.map { entries[$0] } ?? NetworkEntry(url: url, type: sample.type, start: sample.start)
            if doc { documentID = entry.id }
            entry.timing = sample
            entry.wasObservedDuringCapture = probeStarted.map { sample.start >= $0 } ?? false
            entry.start = sample.start
            if sample.duration > 0 || !doc { entry.duration = sample.duration }
            if entry.status == nil { entry.status = sample.status }
            if let index { entries[index] = entry } else { append(entry) }
        }
    }

    private func receive(_ samples: [APISample]) {
        guard recording, let apiOrigin else { return }
        for sample in samples {
            guard let url = NetworkEntry.sanitized(URL(string: sample.url)),
                  ["fetch", "xmlhttprequest"].contains(sample.type),
                  abs(NetworkEntry.now() - sample.start) < 86_400_000 else { continue }
            let id = probeKey + ":" + String(sample.id)
            let index = entries.indices.dropFirst(currentStart).last { entries[$0].apiID == id }
                ?? match(url: url, type: sample.type, start: sample.start, needsTiming: false)
            var entry = index.map { entries[$0] } ?? NetworkEntry(url: url, type: sample.type, start: sample.start)
            entry.apiID = id
            entry.method = String(sample.method.prefix(24)).uppercased()
            entry.status = sample.status ?? entry.status
            entry.duration = entry.timing?.duration ?? sample.duration
            entry.failure = sample.failure.map { String($0.prefix(128)) }
            let local = url.absoluteString.hasPrefix(apiOrigin + "/")
            entry.requestHeaders = local ? NetworkEntry.headers(sample.request) : [:]
            entry.responseHeaders = NetworkEntry.headers(sample.response)
            entry.payload = local ? sample.payload.map { String($0.prefix(16_400)) } : nil
            entry.payloadState = local ? sample.payloadState : "crossOrigin"
            entry.previewState = sample.previewState
            entry.preview = sample.preview.map { String($0.prefix(16_400)) }
            if let index { entries[index] = entry } else { append(entry) }
        }
    }
}
