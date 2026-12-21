import AppKit
import Observation
import WebKit

@MainActor @Observable
final class DownloadItem: Identifiable {
    enum Status: Equatable {
        case choosing, running, complete, cancelled, failed(String)
    }

    let id = UUID()
    var name = "Download"
    var status = Status.choosing
    var file: URL?
    @ObservationIgnored var pendingFile: WebFile?
    var transfer: WKDownload?

    init(_ transfer: WKDownload) { self.transfer = transfer }

    func finish(_ status: Status) {
        self.status = status
        pendingFile = nil
        transfer?.delegate = nil
        transfer = nil
    }

    func cancel() {
        let active = transfer
        finish(.cancelled)
        active?.cancel(nil)
    }
}

/// Retains downloads independently of the initiating tab. No URLs, cookies,
/// resume data or local file paths are written to the session database.
@MainActor @Observable
final class Downloads: NSObject, WKDownloadDelegate {
    private(set) var items: [DownloadItem] = []
    var hasActive: Bool { items.contains { $0.transfer != nil } }
    var chooseDestination: @MainActor (String) async -> URL? = { name in
        let panel = NSSavePanel()
        panel.title = "Save Download"
        panel.nameFieldStringValue = name
        panel.directoryURL = .downloadsDirectory
        panel.canCreateDirectories = true
        guard await panel.begin() == .OK else { return nil }
        return panel.url
    }

    func start(_ download: WKDownload) {
        let item = DownloadItem(download)
        items.insert(item, at: 0)
        download.delegate = self
    }

    func clearFinished() { items.removeAll { $0.transfer == nil } }

    func cancelAll() {
        for item in items where item.transfer != nil { item.cancel() }
    }

    private func item(for download: WKDownload) -> DownloadItem? {
        items.first { $0.transfer === download }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard let item = item(for: download) else { return nil }
        let name = (suggestedFilename as NSString).lastPathComponent
        item.name = ["", ".", "..", "/"].contains(name) ? "Download" : name
        guard let destination = await chooseDestination(item.name) else {
            item.finish(.cancelled)
            return nil
        }
        guard item.transfer != nil else { return nil }
        // WKDownload requires a new file. Never unlink an existing document.
        guard destination.isFileURL, !FileManager.default.fileExists(atPath: destination.path) else {
            item.finish(.failed("Choose a new file name. Existing files are never overwritten."))
            return nil
        }
        do {
            let file = try WebFile(destination: destination)
            item.pendingFile = file
            item.name = destination.lastPathComponent
            item.status = .running
            return file.stagingURL
        } catch {
            item.finish(.failed(error.localizedDescription))
            return nil
        }
    }

    func download(_ download: WKDownload, decidedPolicyForHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy {
        request.url?.isWebAddress == true ? .allow : .cancel
    }

    func download(_ download: WKDownload, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        await BrowserPrompts.authenticate(challenge, window: download.webView?.window)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download), let file = item.pendingFile else { return }
        do {
            try file.publishDownload()
            item.file = file.destination
            item.finish(.complete)
        } catch {
            item.finish(.failed(error.localizedDescription))
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        item(for: download)?.finish(.failed(error.localizedDescription))
    }
}
