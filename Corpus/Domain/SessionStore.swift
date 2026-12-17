import Foundation
import GRDB

extension URL {
    var isWebAddress: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host, !host.isEmpty else { return false }
        return user == nil && password == nil
    }

    // Persist only a navigable location, not userinfo, search parameters,
    // OAuth callbacks, fragment credentials, or likely link tokens.
    var restorationAddress: URL? {
        guard isWebAddress, var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        parts.fragment = nil
        let sensitive = ["token", "password", "reset", "oauth", "callback", "invite", "magic-link"]
        if sensitive.contains(where: parts.path.lowercased().contains) || pathComponents.contains(where: { $0.count >= 32 }) {
            parts.path = "/"
        }
        return parts.url
    }
}

final class SessionStore: Sendable {
    private let database: DatabaseQueue
    private let writer = DispatchQueue(label: "dev.corpus.session", qos: .utility)

    static func open() throws -> SessionStore {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SessionStore(file: folder.appendingPathComponent("session.sqlite"))
    }

    init(file: URL) throws {
        database = try DatabaseQueue(path: file.path)
        try database.write { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS session (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL)")
        }
    }

    func load() throws -> Session {
        try database.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT snapshot FROM session WHERE id = 1") else {
                return Session()
            }
            let session = try JSONDecoder().decode(Session.self, from: data)
            guard session.isValid else { throw CocoaError(.fileReadCorruptFile) }
            return session
        }
    }

    // Only the last write (on quit) needs to block the UI. Serializing both
    // paths here prevents a pending background save overwriting that write.
    func schedule(_ session: Session, onFailure: @escaping @MainActor @Sendable (Error) -> Void) {
        writer.async {
            do { try self.write(session) }
            catch { DispatchQueue.main.async { onFailure(error) } }
        }
    }

    func flush(_ session: Session) throws {
        try writer.sync { try write(session) }
    }

    private func write(_ session: Session) throws {
        var snapshot = session
        for pane in session.panes {
            if case let .browser(url?) = pane.content {
                snapshot.update(pane.id, content: .browser(url.restorationAddress))
            }
        }
        let data = try JSONEncoder().encode(snapshot)
        try database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO session (id, snapshot) VALUES (1, ?)", arguments: [data])
        }
    }
}
