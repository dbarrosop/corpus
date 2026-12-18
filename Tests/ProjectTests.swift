import WebKit
import XCTest
@testable import Corpus

final class ProjectTests: XCTestCase {
    func testDeclarativeProjectAndFolderBoundary() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let child = root.appendingPathComponent("src", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = root.appendingPathComponent(".corpus.json")
        let plain = try Project(folder: root, profile: .standard)
        XCTAssertFalse(plain.hasConfiguration)
        XCTAssertEqual(plain.workspace.tabs.first?.current.content, .terminal(directory: root.resolvingSymlinksInPath().path))
        let config = """
        {"name":"Dev", "tabs":[
          {"layout":{"url":"https://example.org"}},
          {"name":"Tools","pinned":true,"layout":{"split":"right","fraction":0.4,"children":[
            {"terminal":"src"},{"split":"below","children":[{"terminal":"."},{"url":"http://localhost:3000"}]}
          ]}}
        ]}
        """
        try Data(config.utf8).write(to: file)
        let project = try Project(folder: root, profile: .standard)
        let group = project.workspace
        XCTAssertTrue(project.hasConfiguration)
        XCTAssertEqual(group.name, "Dev")
        XCTAssertEqual(group.tabs.count, 2)
        XCTAssertEqual(group.selection, group.tabs.first?.id)
        XCTAssertEqual(group.tabs.first?.name, "Tools")
        XCTAssertTrue(group.tabs[0].isPinned)
        XCTAssertEqual(group.tabs[0].root.panes.count, 3)
        XCTAssertEqual(group.tabs[0].current.content, .terminal(directory: child.resolvingSymlinksInPath().path))
        XCTAssertThrowsError(try Project(folder: root, profile: .ephemeral))

        try manager.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: root.deletingLastPathComponent())
        for invalid in [#"{"terminal":".."}"#, #"{"terminal":"escape"}"#, #"{"terminal":"/tmp"}"#,
                        #"{"command":"not-a-real-command"}"#, #"{"url":"file:///tmp"}"#,
                        #"{"url":"https://user:pass@example.org"}"#, #"{"split":"right","children":[]}"#] {
            try Data("{\"tabs\":[{\"layout\":\(invalid)}]}".utf8).write(to: file)
            XCTAssertThrowsError(try Project(folder: root, profile: .standard), invalid)
        }
    }

    @MainActor
    func testLocalCLITransportAndCommands() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = WorkspaceController(session: Session())
        let controller = WorkspaceWindowController(model: model)
        defer { controller.window?.orderOut(nil); model.shutdown() }
        let control = LocalControl(name: UUID().uuidString)
        let server = try ControlServer(control: control) { try controller.handle($0) }
        defer { withExtendedLifetime(server) {} }
        func request(_ arguments: [String]) async throws -> CLIReply {
            try await Task.detached {
                let handle = try control.connect()
                try LocalControl.send(CLIRequest(arguments: arguments, directory: root.path), to: handle)
                return try LocalControl.receive(CLIReply.self, from: handle)
            }.value
        }
        let created = try await request(["workspace", "My project"])
        XCTAssertTrue(created.success, created.message)
        XCTAssertEqual(model.session.workspace.name, "My project")
        let opened = try await request(["open", "localhost:3456", "--right"])
        XCTAssertTrue(opened.success, opened.message)
        XCTAssertEqual(model.browser?.requestedURL?.absoluteString, "http://localhost:3456")
        XCTAssertEqual(model.session.tab?.root.panes.count, 2)
        let preview = try XCTUnwrap(model.browser)
        model.cyclePane(1)
        let reused = try await request(["open", "localhost:3456/"])
        XCTAssertTrue(reused.success, reused.message)
        XCTAssertTrue(model.browser === preview)
        let beside = try await request(["open", "localhost:3456", "--below"])
        XCTAssertTrue(beside.success, beside.message)
        XCTAssertEqual(model.session.tab?.root.panes.count, 3)
        let invalid = try await request(["open", "file:///tmp"])
        XCTAssertFalse(invalid.success)
        let execution = try await request(["terminal", "--command", "echo"])
        XCTAssertFalse(execution.success)
        let project = try await request(["project"])
        XCTAssertTrue(project.success, project.message)
        let id = model.session.selectedWorkspace
        let again = try await request(["project", "."])
        XCTAssertTrue(again.success)
        XCTAssertEqual(model.session.selectedWorkspace, id)
        let split = try await request(["terminal", ".", "--below"])
        XCTAssertTrue(split.success)
        XCTAssertNotNil(model.terminal?.surface)
        XCTAssertEqual(model.session.tab?.root.panes.count, 2)
        XCTAssertEqual(model.session.tab?.current.content, .terminal(directory: root.resolvingSymlinksInPath().path))
        model.activateProfile(.ephemeral)
        let list = try await request(["list"])
        XCTAssertTrue(list.message.contains("My project"))
        XCTAssertFalse(list.message.contains("Private"))
    }

    func testTerminalDestinations() {
        let input = "https://localhost:3000/x 127.0.0.1:8080 localhost:80000 [::1]:9000 127.0.0.1:8080 evil.localhost:41 http://localhost:20@evil.test"
        XCTAssertEqual(TerminalLinks.localServers(in: input).map(\.absoluteString),
                       ["https://localhost:3000", "http://127.0.0.1:8080", "http://[::1]:9000"])
        XCTAssertNil(Address.webURL("not an address"))
        XCTAssertEqual(TerminalLinks.curl(for: URL(string: "https://example.org/a'b")!), "curl --globoff -- 'https://example.org/a'\\''b'")
    }
}
