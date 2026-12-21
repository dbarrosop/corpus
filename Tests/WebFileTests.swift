import XCTest
@testable import Corpus

final class WebFileTests: XCTestCase {
    func testShellOutputIsNotAWebDownload() throws {
        // The app-wide setting is inherited even by shell grandchildren.
        XCTAssertNotEqual(Bundle.main.object(forInfoDictionaryKey: "LSFileQuarantineEnabled") as? Bool, true)
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #"printf local > "$1""#, "sh", file.path]
        try shell.run()
        shell.waitUntilExit()
        XCTAssertEqual(shell.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "local")
        XCTAssertNil(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
    }

    func testDownloadDoesNotReplaceAFileCreatedDuringTransfer() throws {
        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let staged: URL
        do {
            let download = try WebFile(destination: destination)
            staged = download.stagingURL
            try Data("download".utf8).write(to: staged)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            try Data("local".utf8).write(to: destination)
            XCTAssertThrowsError(try download.publishDownload())
            XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "local")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    func testExportQuarantinesNewAndReplacedFiles() throws {
        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        for content in [Data("original".utf8), Data([0, 1, 0xff])] {
            try WebFile.saveExport(content, to: destination)
            XCTAssertEqual(try Data(contentsOf: destination), content)
            let file = URL(fileURLWithPath: destination.path)
            XCTAssertNotNil(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        }
    }
}
