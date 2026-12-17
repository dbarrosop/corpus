import Foundation
import GRDB
import Observation

struct BrowserLink: Codable, Equatable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "browserLink"
    enum Kind: String, Codable, Sendable { case history, bookmark }

    let profile: UUID
    let kind: Kind
    let url: URL
    let date: Date
    // Only user-provided bookmark labels are saved. Page titles can include
    // search terms, credentials or one-time codes and stay in memory.
    let label: String?
    var id: String { "\(profile):\(kind.rawValue):\(url.absoluteString)" }
}

@MainActor @Observable
final class BrowserLibrary {
    private(set) var links: [BrowserLink] = []
    private var bookmarks: [UUID: [URL: BrowserLink]] = [:]
    private let store: SessionStore?
    var onError: ((Error) -> Void)?

    init(store: SessionStore?) {
        self.store = store
    }

    func load() throws {
        if let store {
            links = try store.database.read { db in
                try BrowserLink.fetchAll(db, sql: "SELECT * FROM browserLink ORDER BY date DESC")
            }
            bookmarks.removeAll()
            for link in links where link.kind == .bookmark { bookmarks[link.profile, default: [:]][link.url] = link }
        }
    }

    func entries(_ kind: BrowserLink.Kind, in profile: BrowserProfile) -> [BrowserLink] {
        links.filter { $0.kind == kind && $0.profile == profile.id }
    }

    /// Links are already newest-first. Keep that order within each rank,
    /// without sorting or hitting SQLite on each keystroke.
    func suggestions(for input: String, in profile: BrowserProfile) -> [URL] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !profile.isPrivate, !query.isEmpty else { return [] }
        let limit = 6
        let includesScheme = query.contains("://")
        var prefixes: [URL] = []
        var partials: [URL] = []
        for link in links where link.kind == .history && link.profile == profile.id {
            let address = link.url.absoluteString.lowercased()
            guard let scheme = address.range(of: "://") else { continue }
            let bare = address[scheme.upperBound...]
            if bare.hasPrefix(query) || (bare.hasPrefix("www.") && bare.dropFirst(4).hasPrefix(query))
                || (includesScheme && address.hasPrefix(query)) {
                prefixes.append(link.url)
                if prefixes.count == limit { break }
            } else if partials.count < limit && bare.contains(query) {
                partials.append(link.url)
            }
        }
        return prefixes + partials.prefix(limit - prefixes.count)
    }

    func bookmark(_ url: URL, in profile: BrowserProfile) -> BrowserLink? {
        guard let address = url.restorationAddress else { return nil }
        return bookmarks[profile.id]?[address]
    }

    func add(_ url: URL, kind: BrowserLink.Kind, in profile: BrowserProfile, label: String? = nil) {
        guard !profile.isPrivate, let address = url.restorationAddress else { return }
        let link = BrowserLink(profile: profile.id, kind: kind, url: address, date: Date(),
                               label: kind == .bookmark ? label : nil)
        if kind == .bookmark { bookmarks[profile.id, default: [:]][address] = link }
        links.removeAll { $0.profile == link.profile && $0.kind == kind && $0.url == link.url }
        links.insert(link, at: 0)
        var expired: BrowserLink?
        if kind == .history, entries(.history, in: profile).count > 1000,
           let index = links.lastIndex(where: { $0.profile == profile.id && $0.kind == .history }) {
            expired = links.remove(at: index)
        }
        store?.updateLibrary({ [expired] db in
            try link.save(db)
            if let expired { _ = try expired.delete(db) }
        }, onFailure: failure)
    }

    func remove(_ link: BrowserLink) {
        if link.kind == .bookmark { bookmarks[link.profile]?[link.url] = nil }
        links.removeAll { $0.profile == link.profile && $0.kind == link.kind && $0.url == link.url }
        store?.updateLibrary({ db in _ = try link.delete(db) }, onFailure: failure)
    }

    func clearHistory(in profile: BrowserProfile) {
        links.removeAll { $0.kind == .history && $0.profile == profile.id }
        store?.updateLibrary({ db in
            try db.execute(sql: "DELETE FROM browserLink WHERE profile = ? AND kind = 'history'", arguments: [profile.id])
        }, onFailure: failure)
    }

    private var failure: @MainActor @Sendable (Error) -> Void {
        { [weak self] error in self?.onError?(error) }
    }
}
