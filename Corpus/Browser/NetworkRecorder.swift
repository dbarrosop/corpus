import Observation
import Foundation

/// Owned by one developer panel. Only the inspected view can receive the
/// main-frame probe; no profile-wide scripts or message handlers.
@MainActor @Observable
final class NetworkRecorder {
    private(set) var entries: [NetworkEntry] = []
    private(set) var recording = true
    private(set) var notice: String?
    var preserveLog = false
    var onDocumentChange: (() -> Void)?
    var onDocumentReady: (() -> Void)?
    var onClose: (() -> Void)?
    @ObservationIgnored private weak var browser: BrowserSession?
    @ObservationIgnored private var worker: Task<Void, Never>?
    private var generation = UUID()
    private var key = UUID().uuidString
    private var probeKey = UUID().uuidString
    private var installedScript: DeveloperScript?
    private var probeStarted: Double?
    private var documentID: UUID?
    @ObservationIgnored private var apiRows: [String: Int] = [:]
    // Keyed by source and request URL so each lookup scans only potential partners.
    @ObservationIgnored private var unmatched: [String: Set<Int>] = [:]
    private var nextRequest: NetworkEntry?
    private var provisional = false

    init(browser: BrowserSession) {
        self.browser = browser
        browser.network = self
        startSampling()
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

    func clear() {
        stopSampling(keepProbe: true)
        if installedScript != nil {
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
        resetMatches()
        notice = nil
    }

    func close() {
        stopSampling()
        resetLog()
        recording = false
        browser?.network = nil
        browser = nil
        onDocumentChange = nil
        onDocumentReady = nil
        onClose?()
        onClose = nil
    }

    // MARK: Main frame navigation

    func willNavigate(_ request: URLRequest) {
        guard recording, let url = NetworkEntry.requestURL(request.url) else { nextRequest = nil; return }
        var entry = NetworkEntry(url: url, type: "navigation", start: NetworkEntry.now())
        entry.method = request.httpMethod
        entry.requestHeaders = NetworkEntry.headers(request.allHTTPHeaderFields)
        entry.setPayload(request.httpBody)
        nextRequest = entry
    }

    func started() {
        // Keep the document-start script armed for the next page in this pane.
        stopSampling(keepProbe: true)
        probeStarted = nil
        provisional = true
        finishPending()
        let next = nextRequest
        nextRequest = nil
        if recording && !preserveLog { entries.removeAll() }
        resetMatches()
        documentID = nil
        if recording, let next {
            documentID = next.id
            entries.append(next)
        }
        onDocumentChange?()
    }

    func response(_ response: URLResponse, requestHeaders: [String: String]? = nil) {
        guard let response = response as? HTTPURLResponse, let index = documentIndex,
              let url = NetworkEntry.requestURL(response.url) else { return }
        if !entries[index].matchesURL(url) {
            entries[index].redirects.append(entries[index].url)
            entries[index].url = url
            entries[index].requestHeaders = [:]
            entries[index].method = nil
            entries[index].payload = nil
            entries[index].payloadEncoding = nil
        }
        if let requestHeaders { entries[index].requestHeaders = NetworkEntry.headers(requestHeaders) }
        entries[index].status = response.statusCode
        entries[index].responseHeaders = NetworkEntry.headers(response.allHeaderFields)
    }

    func committed() {
        provisional = false
        nextRequest = nil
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
        } else if recording, probeStarted == nil, let view = browser?.webView {
            // Commit can precede the new URL or the renderer's execution context.
            installProbe(in: view)
        }
    }

    private var documentIndex: Int? {
        guard let documentID else { return nil }
        return entries.firstIndex { $0.id == documentID }
    }

    private func resetMatches() {
        apiRows.removeAll()
        unmatched.removeAll()
    }

    private func finishPending() {
        for index in entries.indices where entries[index].duration == nil {
            entries[index].duration = max(0, NetworkEntry.now() - entries[index].start)
            entries[index].failure = "Recording interrupted"
        }
        documentID = nil
    }

    // MARK: Resource Timing + Fetch/XHR instrumentation

    private struct Batch: Decodable {
        let samples: [ResourceSample]
    }

    private static let probe = Bundle.main.url(forResource: "NetworkProbe", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private func startSampling(backfill: Bool = true) {
        guard recording, !provisional, let view = browser?.webView else { return }
        worker?.cancel()
        notice = nil
        // Queue both observers before the caller can start a new request.
        view.callAsyncJavaScript(Self.timing, arguments: ["key": key, "prime": true, "backfill": backfill],
                                 in: nil, in: .defaultClient, completionHandler: nil)
        installProbe(in: view)
        let token = generation
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let view = self?.browser?.webView, self?.generation == token, let key = self?.key else { return }
                do {
                    if self?.probeStarted != nil { await self?.readProbe(view) }
                    guard self?.generation == token else { return }
                    let result = try await view.callAsyncJavaScript(Self.timing, arguments: [
                        "key": key, "prime": false, "backfill": backfill
                    ], in: nil, contentWorld: .defaultClient)
                    guard self?.generation == token else { return }
                    if let json = result as? String {
                        let batch = try JSONDecoder().decode(Batch.self, from: Data(json.utf8))
                        self?.receive(batch.samples)
                    }
                } catch {
                    if self?.generation == token { self?.notice = "Some page diagnostics are unavailable." }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func installProbe(in view: BrowserView) {
        guard let probe = Self.probe else {
            notice = "Fetch/XHR capture unavailable. Rebuild Corpus with its resources."
            return
        }
        let args = ["key": probeKey]
        if installedScript == nil {
            installedScript = DeveloperScript(in: view, key: probeKey, body: probe) { [weak self] in
                self?.notice = "Could not capture Fetch/XHR at document start."
            }
        }
        // Register for future navigations even if the current page is blank.
        // On a new document this acknowledges the early probe without draining it.
        guard view.url?.isWebAddress == true else { return }
        let id = probeKey, token = generation
        view.callAsyncJavaScript(probe, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self, self.probeKey == id, self.generation == token else { return }
            guard let start = try? result.get() as? Double, start.isFinite, start > 0 else {
                self.probeStarted = nil
                self.notice = "Could not capture Fetch/XHR in this document."
                return
            }
            self.probeStarted = start
        }
    }

    private func readProbe(_ view: BrowserView) async {
        let id = probeKey, token = generation
        do {
            var data = Data()
            while !Task.isCancelled {
                let result = try await view.callAsyncJavaScript("return window[key]?.drain()", arguments: ["key": id],
                                                               in: nil, contentWorld: .page)
                guard id == probeKey, token == generation else { return }
                guard let packet = result as? [String: Any], let part = packet["part"] as? String else {
                    probeStarted = nil
                    notice = "This page no longer provides Fetch/XHR data."
                    return
                }
                data.append(contentsOf: part.utf8)
                if packet["continued"] as? Bool == true { continue }
                receive(try JSONDecoder().decode([APISample].self, from: data))
                guard packet["more"] as? Bool == true else { return }
                data.removeAll()
            }
        } catch {
            if id == probeKey, token == generation { notice = "This page did not provide Fetch/XHR data." }
        }
    }

    private func removeProbe() {
        probeStarted = nil
        installedScript?.remove()
        installedScript = nil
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
        let key = (needsTiming ? "api:" : "timing:") + url.absoluteString.prefix { $0 != "#" }
        return unmatched[key]?.filter { index in
            let row = entries[index]
            return row.type == type && abs(row.start - start) < 100 && row.matchesURL(url)
                && (needsTiming ? row.timing == nil : row.apiID == nil)
        }.min { abs(entries[$0].start - start) < abs(entries[$1].start - start) }
    }

    private func store(_ entry: NetworkEntry, at index: Int?) {
        let position = index ?? entries.count
        if let index { entries[index] = entry } else { entries.append(entry) }
        guard entry.category == "Fetch/XHR" else { return }
        if let id = entry.apiID { apiRows[id] = position }
        let url = entry.url.absoluteString.prefix { $0 != "#" }
        if entry.apiID == nil || entry.timing == nil {
            let key = (entry.apiID == nil ? "timing:" : "api:") + url
            unmatched[key, default: []].insert(position)
        } else {
            for key in ["api:" + url, "timing:" + url] {
                unmatched[key]?.remove(position)
                if unmatched[key]?.isEmpty == true { unmatched[key] = nil }
            }
        }
    }

    func receive(_ samples: [ResourceSample]) {
        guard recording else { return }
        for sample in samples {
            guard let url = NetworkEntry.requestURL(URL(string: sample.url)) else { continue }
            let doc = sample.type == "navigation"
            let index = doc ? documentIndex : match(url: url, type: sample.type, start: sample.start, needsTiming: true)
            var entry = index.map { entries[$0] } ?? NetworkEntry(url: url, type: sample.type, start: sample.start)
            if doc { documentID = entry.id }
            entry.timing = sample
            entry.wasObservedDuringCapture = probeStarted.map { sample.start >= $0 } ?? false
            entry.start = sample.start
            if sample.duration > 0 || !doc { entry.duration = sample.duration }
            if entry.status == nil { entry.status = sample.status }
            store(entry, at: index)
        }
    }

    private func receive(_ samples: [APISample]) {
        guard recording else { return }
        for sample in samples {
            guard let url = NetworkEntry.requestURL(URL(string: sample.url)),
                  ["fetch", "xmlhttprequest"].contains(sample.type), sample.start.isFinite else { continue }
            let id = probeKey + ":" + String(sample.id)
            let index = apiRows[id]
                ?? match(url: url, type: sample.type, start: sample.start, needsTiming: false)
            var entry = index.map { entries[$0] } ?? NetworkEntry(url: url, type: sample.type, start: sample.start)
            if url.fragment != nil { entry.url = url }
            entry.apiID = id
            entry.method = sample.method
            entry.status = sample.status ?? entry.status
            entry.duration = entry.timing?.duration ?? sample.duration
            entry.failure = sample.failure
            entry.requestHeaders = NetworkEntry.headers(sample.request)
            entry.responseHeaders = NetworkEntry.headers(sample.response)
            entry.payload = sample.payload
            entry.payloadEncoding = sample.payloadEncoding
            entry.previewEncoding = sample.previewEncoding
            entry.payloadState = sample.payloadState
            entry.previewState = sample.previewState
            entry.preview = sample.preview
            store(entry, at: index)
        }
    }
}
