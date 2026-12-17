import XCTest
@testable import Corpus

final class RecoveryTests: XCTestCase {
    func testInterruptedRecoveryAndLastCleanLayout() throws {
        let path = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SessionStore(file: path)
        let clean = try store.begin().session
        try store.flush(clean)
        var state = try store.begin().session
        state.workspace.name = "Work in progress"
        store.schedule(state) { XCTFail($0.localizedDescription) }
        state.workspace.name = "Recent"
        store.schedule(state) { XCTFail($0.localizedDescription) }
        let saved = expectation(description: "Checkpoint written")
        // The serialized library writer acts as a barrier after both saves.
        store.updateLibrary({ _ in saved.fulfill() }, onFailure: { XCTFail($0.localizedDescription) })
        wait(for: [saved], timeout: 5)
        let interrupted = try store.begin()
        XCTAssertTrue(interrupted.needsRecovery)
        XCTAssertFalse(interrupted.repeatedInterruption)
        XCTAssertEqual(interrupted.session, state)
        XCTAssertEqual(interrupted.earlier, clean)
        let repeated = try store.begin()
        XCTAssertTrue(repeated.repeatedInterruption)
        try store.database.write { db in try db.execute(sql: "UPDATE session SET snapshot = X'00' WHERE id IN (1, 2)") }
        let fallback = try store.begin()
        XCTAssertTrue(fallback.needsRecovery)
        XCTAssertEqual(fallback.session, clean)
        try store.flush(fallback.session)
        XCTAssertFalse(try store.begin().needsRecovery)
    }

    func testInvalidLayoutAndTotalCorruptionFailClosed() throws {
        var state = Session()
        state.editTab { tab in
            tab.root = .split(id: tab.focus, direction: .below, fraction: 0.4,
                              first: tab.root, second: .leaf(Pane(.browser(nil))))
        }
        XCTAssertFalse(state.isValid)
        let path = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SessionStore(file: path)
        try store.flush(Session())
        try store.database.write { db in try db.execute(sql: "UPDATE session SET snapshot = X'00'") }
        XCTAssertThrowsError(try store.begin())
        XCTAssertThrowsError(try store.load())
    }
}
