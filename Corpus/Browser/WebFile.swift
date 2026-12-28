import CoreServices
import Foundation

/// LSFileQuarantineEnabled also quarantines files created by child processes,
/// including compilers running in the terminal. Mark only files from the web,
/// before making them visible at their final path.
final class WebFile {
    let destination: URL
    private let directory: URL
    var stagingURL: URL { directory.appendingPathComponent("payload") }

    init(destination: URL) throws {
        self.destination = destination
        directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: destination, create: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func publishDownload() throws {
        try publish(replacing: false)
    }

    static func saveExport(_ data: Data, to destination: URL) throws {
        let file = try WebFile(destination: destination)
        try data.write(to: file.stagingURL, options: .withoutOverwriting)
        // The export save panel confirms replacements, unlike downloads.
        try file.publish(replacing: true)
    }

    private func publish(replacing: Bool) throws {
        var file = stagingURL
        // Preserve any quarantine metadata Chromium already attached. Don't
        // add request URLs or other browsing data to the system record.
        if try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties == nil {
            var values = URLResourceValues()
            values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload]
            try file.setResourceValues(values)
        }

        // Staging is on the destination volume. Even a file created while
        // the download was in flight must not be overwritten.
        let flags = replacing ? 0 : UInt32(RENAME_EXCL)
        guard renamex_np(file.path, destination.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
