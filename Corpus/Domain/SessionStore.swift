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
    let database: DatabaseQueue
    private let writer = DispatchQueue(label: "dev.corpus.session", qos: .utility)

    static func open() throws -> SessionStore {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SessionStore(file: folder.appendingPathComponent("session.sqlite"))
    }

    init(file: URL) throws {
        database = try DatabaseQueue(path: file.path)
        try database.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS session (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS running (id INTEGER PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS browserLink (
                    profile BLOB NOT NULL, kind TEXT NOT NULL, url TEXT NOT NULL,
                    date DATETIME NOT NULL, label TEXT, PRIMARY KEY (profile, kind, url)
                );
                """)
        }
    }

    func load() throws -> Session {
        try database.read { db in try Self.read(db).session }
    }

    private static func read(_ db: Database) throws -> (session: Session, fallback: Bool) {
        let rows = try Row.fetchAll(db, sql: "SELECT id, CAST(snapshot AS BLOB) AS snapshot FROM session ORDER BY id")
        if rows.isEmpty { return (Session(), false) }
        for row in rows {
            let data: Data = row["snapshot"]
            if let session = try? JSONDecoder().decode(Session.self, from: data), session.isValid {
                return (session, (row["id"] as Int) != 1)
            }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    /// Keep a durable launch marker until the final checkpoint commits.
    func begin() throws -> (session: Session, needsRecovery: Bool) {
        try database.write { db in
            let result = try Self.read(db)
            let interrupted = try Int.fetchOne(db, sql: "SELECT id FROM running WHERE id = 1") != nil
            if result.fallback { try db.execute(sql: "DELETE FROM session WHERE id = 1") }
            try db.execute(sql: "INSERT OR REPLACE INTO running VALUES (1)")
            return (result.session, interrupted || result.fallback)
        }
    }

    func updateLibrary(_ block: @escaping @Sendable (Database) throws -> Void,
                       onFailure: @escaping @MainActor @Sendable (Error) -> Void) {
        writer.async {
            do { try self.database.write(block) }
            catch { DispatchQueue.main.async { onFailure(error) } }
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
        try writer.sync { try write(session, final: true) }
    }

    private func write(_ session: Session, final: Bool = false) throws {
        let snapshot = session.snapshot
        guard snapshot.isValid else { throw CocoaError(.fileWriteUnknown) }
        let data = try JSONEncoder().encode(snapshot)
        try database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO session SELECT 2, snapshot FROM session WHERE id = 1 AND snapshot != ?", arguments: [data])
            try db.execute(sql: "INSERT OR REPLACE INTO session (id, snapshot) VALUES (1, ?)", arguments: [data])
            if final { try db.execute(sql: "DELETE FROM running") }
        }
    }
}
