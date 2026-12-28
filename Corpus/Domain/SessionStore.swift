import Foundation
import GRDB

extension URL {
    var isWebAddress: Bool {
        guard let scheme = scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host, !host.isEmpty else { return false }
        return user == nil && password == nil
    }

    // History and bookmarks deliberately omit search parameters, OAuth
    // callbacks and likely tokens. Session tabs keep their full web URLs.
    var sanitizedAddress: URL? {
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
        try SessionStore(file: sessionFile())
    }

    static func sessionFile() throws -> URL {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("session.sqlite")
    }

    init(file: URL, exclusive: Bool = false) throws {
        var configuration = Configuration()
        if exclusive {
            configuration.prepareDatabase { db in
                guard try String.fetchOne(db, sql: "PRAGMA locking_mode=EXCLUSIVE") == "exclusive" else {
                    throw WorkspaceError("Could not lock the shared Corpus session.")
                }
            }
        }
        database = try DatabaseQueue(path: file.path, configuration: configuration)
        // Acquire the lock even when the schema needs no writes. Exclusive
        // locking mode keeps it across commits until this connection closes.
        try database.inTransaction(exclusive ? .exclusive : .immediate) { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS session (id INTEGER PRIMARY KEY, snapshot BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS running (id INTEGER PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS browserLink (
                    profile BLOB NOT NULL, kind TEXT NOT NULL, url TEXT NOT NULL,
                    date DATETIME NOT NULL, label TEXT, visits INTEGER NOT NULL DEFAULT 1,
                    PRIMARY KEY (profile, kind, url)
                );
                """)
            if try !db.columns(in: "browserLink").contains(where: { $0.name == "visits" }) {
                try db.execute(sql: "ALTER TABLE browserLink ADD COLUMN visits INTEGER NOT NULL DEFAULT 1")
            }
            return .commit
        }
    }

    func load() throws -> Session {
        try database.read { db in try Self.read(db).session }
    }

    struct Startup {
        let session: Session
        let needsRecovery: Bool
        let repeatedInterruption: Bool
        let earlier: Session?
    }

    // Slots 1 and 2 are the current and previous distinct snapshots. Slot 3
    // survives all autosaves until the next successful, normal termination.
    private static func read(_ db: Database, interruptions: Int = 0) throws -> Startup {
        let rows = try Row.fetchAll(db, sql: "SELECT id, CAST(snapshot AS BLOB) AS snapshot FROM session ORDER BY id")
        func decode(_ row: Row) -> Session? {
            let data: Data = row["snapshot"]
            guard let state = try? JSONDecoder().decode(Session.self, from: data),
                  state.isValid, !state.workspaces.contains(where: { $0.profileID == BrowserProfile.ephemeral.id })
            else { return nil }
            return state
        }
        for row in rows {
            guard let current = decode(row) else { continue }
            let slot: Int = row["id"]
            let recovery = interruptions > 0 || slot != 1
            var earlier: Session?
            if recovery {
                for candidate in rows.reversed() where (candidate["id"] as Int) > slot {
                    if let state = decode(candidate), state != current { earlier = state; break }
                }
            }
            return Startup(session: current, needsRecovery: recovery,
                           repeatedInterruption: interruptions > 1, earlier: earlier)
        }
        guard rows.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return Startup(session: Session(), needsRecovery: interruptions > 0,
                       repeatedInterruption: interruptions > 1, earlier: nil)
    }

    /// Preserve the v1 launch marker. A second marker means a recovery
    /// attempt itself was interrupted. Only a final checkpoint clears both.
    func begin() throws -> Startup {
        try database.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM running") ?? 0
            let result = try Self.read(db, interruptions: count)
            if result.needsRecovery {
                // Don't let a corrupt latest row replace the good fallback.
                let current = try Self.encode(result.session)
                try db.execute(sql: "INSERT OR REPLACE INTO session VALUES (1, ?)", arguments: [current])
            }
            try db.execute(sql: "INSERT OR IGNORE INTO running VALUES (1)")
            if count > 0 { try db.execute(sql: "INSERT OR IGNORE INTO running VALUES (2)") }
            return result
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
    func schedule(_ session: Session, prepare: @escaping @Sendable (Session) -> Session = { $0 },
                  onFailure: @escaping @MainActor @Sendable (Error) -> Void) {
        writer.async {
            do { try self.write(prepare(session)) }
            catch { DispatchQueue.main.async { onFailure(error) } }
        }
    }

    func flush(_ session: Session, prepare: @Sendable (Session) -> Session = { $0 }) throws {
        try writer.sync { try write(prepare(session), final: true) }
    }

    private static func encode(_ session: Session) throws -> Data {
        let snapshot = session.snapshot
        guard snapshot.isValid else { throw CocoaError(.fileWriteUnknown) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(snapshot)
    }

    private func write(_ session: Session, final: Bool = false) throws {
        let data = try Self.encode(session)
        try database.write { db in
            if try Data.fetchOne(db, sql: "SELECT snapshot FROM session WHERE id = 1") != data {
                try db.execute(sql: "INSERT OR REPLACE INTO session SELECT 2, snapshot FROM session WHERE id = 1")
                try db.execute(sql: "INSERT OR REPLACE INTO session VALUES (1, ?)", arguments: [data])
            }
            if final {
                try db.execute(sql: "INSERT OR REPLACE INTO session VALUES (3, ?)", arguments: [data])
                try db.execute(sql: "DELETE FROM running")
            }
        }
    }
}
