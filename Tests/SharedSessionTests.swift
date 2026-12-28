import XCTest
@testable import Corpus

final class SharedSessionTests: XCTestCase {
    func testSharedSessionLocksAcrossCommitsAndRoundTripsWithOriginalStore() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = try SessionStore(file: file)
        var session = try original.begin().session
        session.workspace.name = "Original"
        try original.flush(session)

        let shared = try SessionStore(file: file, exclusive: true)
        XCTAssertThrowsError(try SessionStore(file: file).begin())
        let startup = try shared.begin()
        XCTAssertFalse(startup.needsRecovery)
        XCTAssertEqual(startup.session, session)
        XCTAssertThrowsError(try original.begin())
        session.workspace.name = "Shared"
        try shared.flush(session)
        XCTAssertThrowsError(try original.flush(Session()))
        XCTAssertThrowsError(try SessionStore(file: file).begin())
        XCTAssertEqual(try shared.load(), session)
        try shared.database.close()

        let reopened = try SessionStore(file: file)
        let restored = try reopened.begin()
        XCTAssertFalse(restored.needsRecovery)
        XCTAssertEqual(restored.session, session)
        try reopened.flush(restored.session)
        XCTAssertEqual(try original.load(), session)
    }

    @MainActor
    func testSharedSettingsRoundTripButDeveloperToolsSetupIsPerApp() throws {
        let suite = UUID().uuidString
        let localSuite = UUID().uuidString
        let original = try XCTUnwrap(UserDefaults(suiteName: suite))
        let shared = try XCTUnwrap(UserDefaults(suiteName: suite))
        let local = try XCTUnwrap(UserDefaults(suiteName: localSuite))
        defer {
            original.removePersistentDomain(forName: suite)
            local.removePersistentDomain(forName: localSuite)
        }
        AppSettings(defaults: original).pageZoom = 125
        let settings = AppSettings(defaults: shared, developerToolsDefaults: local)
        XCTAssertEqual(settings.pageZoom, 125)
        settings.searchEngine = .bing
        XCTAssertEqual(AppSettings(defaults: original).searchEngine, .bing)
        XCTAssertTrue(settings.beginDeveloperToolsSetup())
        XCTAssertFalse(AppSettings(defaults: shared, developerToolsDefaults: local).beginDeveloperToolsSetup())
        XCTAssertTrue(AppSettings(defaults: original).beginDeveloperToolsSetup())
    }
}
