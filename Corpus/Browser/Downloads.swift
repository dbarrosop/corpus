import AppKit
import Observation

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
    var transfer: ChromiumDownload?

    init(_ transfer: ChromiumDownload) { self.transfer = transfer }

    func finish(_ status: Status) {
        self.status = status
        pendingFile = nil
        transfer?.finished = nil
        transfer = nil
    }

    func cancel() {
        let active = transfer
        finish(.cancelled)
        active?.cancel()
    }
}

/// Retains downloads independently of the initiating tab. No URLs, cookies,
/// resume data or local file paths are written to the session database.
@MainActor @Observable
final class Downloads {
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

    func start(_ download: ChromiumDownload, suggestedFilename: String) {
        let item = DownloadItem(download)
        items.insert(item, at: 0)
        download.finished = { [weak item] result in
            guard let item, item.transfer != nil else { return }
            switch result {
            case .complete:
                guard let file = item.pendingFile else { return item.finish(.failed("Missing download file.")) }
                do {
                    try file.publishDownload()
                    item.file = file.destination
                    item.finish(.complete)
                } catch {
                    item.finish(.failed(error.localizedDescription))
                }
            case .cancelled: item.finish(.cancelled)
            default: item.finish(.failed("Download interrupted."))
            }
        }
        let name = (suggestedFilename as NSString).lastPathComponent
        item.name = ["", ".", "..", "/"].contains(name) ? "Download" : name
        Task { await chooseFile(for: item) }
    }

    func clearFinished() { items.removeAll { $0.transfer == nil } }

    func cancelAll() {
        for item in items where item.transfer != nil { item.cancel() }
    }

    private func chooseFile(for item: DownloadItem) async {
        guard let download = item.transfer else { return }
        let destination = await chooseDestination(item.name)
        guard item.transfer != nil else { return }
        guard let destination else { return item.cancel() }
        // Never let Chromium write directly to a user-selected path.
        guard destination.isFileURL, !FileManager.default.fileExists(atPath: destination.path) else {
            item.finish(.failed("Choose a new file name. Existing files are never overwritten."))
            download.cancel()
            return
        }
        do {
            let file = try WebFile(destination: destination)
            item.pendingFile = file
            item.name = destination.lastPathComponent
            item.status = .running
            download.save(to: file.stagingURL.path)
        } catch {
            item.finish(.failed(error.localizedDescription))
            download.cancel()
        }
    }
}
