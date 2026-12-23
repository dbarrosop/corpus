import WebKit
import XCTest
@testable import Corpus

final class BrowserStoreTests: XCTestCase {
    @MainActor
    func testProfilesLibraryAndPrivateWorkspace() async throws {
        let path = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SessionStore(file: path)
        let model = WorkspaceController(session: try store.begin().session, store: store)
        model.createProfile("Project")
        let project = model.profile
        let browser = try XCTUnwrap(model.browser)
        XCTAssertEqual(browser.webView.configuration.websiteDataStore.identifier, project.id)
        let cookies = browser.context.store.httpCookieStore
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "corpus-test", .value: "local", .domain: "corpus.example", .path: "/"
        ]))
        await cookies.setCookie(cookie)
        model.addWorkspace("Second project window")
        let shared = try XCTUnwrap(model.browser)
        let sharedCookies = await shared.context.store.httpCookieStore.allCookies()
        XCTAssertTrue(sharedCookies.contains { $0.name == "corpus-test" })
        XCTAssertTrue(browser.context === shared.context)
        let address = try XCTUnwrap(URL(string: "https://example.com/doc?token=sensitive#secret"))
        model.library.add(address, kind: .bookmark, in: project, label: "Documentation")
        model.library.add(address, kind: .history, in: project)
        model.library.add(address, kind: .history, in: .standard)
        model.library.clearHistory(in: .standard)
        model.activateProfile(.ephemeral)
        let temporary = try XCTUnwrap(model.browser).webView.configuration.websiteDataStore
        XCTAssertFalse(temporary.isPersistent)
        let isolated = await temporary.httpCookieStore.allCookies()
        XCTAssertFalse(isolated.contains { $0.name == "corpus-test" })
        await cookies.deleteCookie(cookie)
        model.library.add(address, kind: .history, in: model.profile)
        XCTAssertTrue(model.library.entries(.history, in: .ephemeral).isEmpty)
        model.renameWorkspace(model.session.selectedWorkspace, name: "Do not save")
        model.shutdown()

        let restored = try store.begin()
        XCTAssertFalse(restored.needsRecovery)
        XCTAssertEqual(restored.session.workspaces.count, 3)
        XCTAssertFalse(restored.session.workspaces.contains { $0.name == "Do not save" })
        XCTAssertEqual(restored.session.profiles.last, project)
        let library = BrowserLibrary(store: store)
        try library.load()
        XCTAssertEqual(library.links.count, 2)
        XCTAssertEqual(library.entries(.history, in: project).first?.url.absoluteString, "https://example.com/doc")
        XCTAssertTrue(library.entries(.history, in: .standard).isEmpty)
        let bookmark = try XCTUnwrap(library.bookmark(address, in: project))
        XCTAssertEqual(bookmark.label, "Documentation")
        library.remove(bookmark)
        try store.flush(restored.session)
        try library.load()
        XCTAssertNil(library.bookmark(address, in: project))
    }

    @MainActor
    func testHistorySuggestionsRankAndIsolate() throws {
        let library = BrowserLibrary(store: nil)
        let other = BrowserProfile(id: UUID(), name: "Other")
        let older = try XCTUnwrap(URL(string: "https://www.example.org/docs"))
        let newer = try XCTUnwrap(URL(string: "https://example.net/wiki"))
        let partial = try XCTUnwrap(URL(string: "https://site.test/example"))
        library.add(older, kind: .history, in: .standard)
        library.add(newer, kind: .history, in: .standard)
        library.add(partial, kind: .history, in: .standard)
        library.add(older, kind: .history, in: other)
        XCTAssertEqual(library.suggestions(for: " ExAmPLe ", in: .standard).map(\.url), [newer, older, partial])
        XCTAssertEqual(library.suggestions(for: "example.org/d", in: .standard).map(\.url), [older])
        XCTAssertEqual(library.suggestions(for: "https://example.net", in: .standard).map(\.url), [newer])
        XCTAssertTrue(library.suggestions(for: " ", in: .standard).isEmpty)
        XCTAssertTrue(library.suggestions(for: "example", in: .ephemeral).isEmpty)
        for index in 0..<8 {
            let url = try XCTUnwrap(URL(string: "http://localhost:3000/page\(index)?token=secret"))
            library.add(url, kind: .history, in: .standard)
        }
        let matches = library.suggestions(for: "localhost:3", in: .standard).map(\.url)
        XCTAssertEqual(matches.count, 6)
        XCTAssertEqual(matches.first?.absoluteString, "http://localhost:3000/page7")
        library.clearHistory(in: .standard)
        XCTAssertTrue(library.suggestions(for: "example", in: .standard).isEmpty)
        XCTAssertEqual(library.suggestions(for: "example", in: other).map(\.url), [older])
    }

    func testInterruptedLaunchAndCorruptSnapshotRecovery() throws {
        let path = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SessionStore(file: path)
        var state = try store.begin().session
        XCTAssertTrue(try store.begin().needsRecovery)
        try store.flush(state)
        let original = state
        state.workspace.name = "Changed"
        try store.flush(state)
        try store.database.write { db in try db.execute(sql: "UPDATE session SET snapshot = X'00' WHERE id = 1") }
        let fallback = try store.begin()
        XCTAssertTrue(fallback.needsRecovery)
        XCTAssertEqual(fallback.session, original)
    }

    func testClosedTabsKeepFullRoutesButRejectUserInfoAndNonWebURLs() throws {
        var state = Session()
        let route = try XCTUnwrap(URL(string: "https://example.org/docs?code=123#chapter"))
        let urls = [route, URL(string: "https://user:pass@example.org/"), URL(string: "file:///tmp/private")]
        state.closedTabs = urls.map { ClosedTab(workspace: state.selectedWorkspace, index: 0, tab: Tab(.browser($0))) }
        let data = try JSONEncoder().encode(state.snapshot)
        let saved = try JSONDecoder().decode(Session.self, from: data)
        XCTAssertEqual(saved.closedTabs?.map { $0.tab.current.content }, [.browser(route), .browser(nil), .browser(nil)])
        XCTAssertTrue(saved.isValid)
    }
}
