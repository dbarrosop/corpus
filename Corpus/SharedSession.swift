import AppKit

private let corpusBundleIdentifier = "dev.corpus.browser"

extension SessionStore {
    @MainActor
    static func openShared() throws -> SessionStore {
        func requireCorpusClosed() throws {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: corpusBundleIdentifier).isEmpty else {
                throw WorkspaceError("Quit Corpus before opening its session here.")
            }
        }

        try requireCorpusClosed()
        let store = try SessionStore(file: sessionFile(), exclusive: true)
        // Corpus may have launched during open and released its lock between saves.
        try requireCorpusClosed()
        return store
    }
}

extension AppSettings {
    static let sharedDefaults = UserDefaults(suiteName: corpusBundleIdentifier)!
}
