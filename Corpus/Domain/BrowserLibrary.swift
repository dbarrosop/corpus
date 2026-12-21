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
    let visits: Int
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

    /// Score the in-memory, sanitized links. Frequency matters less as a
    /// visit ages, and never lifts a substring above a prefix or exact hit.
    func suggestions(for input: String, in profile: BrowserProfile, kind: BrowserLink.Kind = .history) -> [BrowserLink] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !profile.isPrivate, !query.isEmpty else { return [] }
        let now = Date()
        var hits: [(link: BrowserLink, rank: Int, weight: Double)] = []
        for link in links where link.kind == kind && link.profile == profile.id {
            guard let rank = AddressMatch.rank(query, url: link.url, label: link.label) else { continue }
            let days = max(0, now.timeIntervalSince(link.date)) / 86_400
            let weight = (1 + log2(Double(max(1, link.visits)))) / (1 + days / 7)
            hits.append((link, rank, weight))
        }
        hits.sort { $0.rank != $1.rank ? $0.rank > $1.rank : $0.weight > $1.weight }
        return hits.prefix(6).map(\.link)
    }

    func bookmark(_ url: URL, in profile: BrowserProfile) -> BrowserLink? {
        guard let address = url.restorationAddress else { return nil }
        return bookmarks[profile.id]?[address]
    }

    func add(_ url: URL, kind: BrowserLink.Kind, in profile: BrowserProfile, label: String? = nil) {
        guard !profile.isPrivate, let address = url.restorationAddress else { return }
        var visits = 1
        if let index = links.firstIndex(where: { $0.profile == profile.id && $0.kind == kind && $0.url == address }) {
            let previous = links.remove(at: index)
            if kind == .history { visits += previous.visits }
        }
        let link = BrowserLink(profile: profile.id, kind: kind, url: address, date: Date(), visits: visits,
                               label: kind == .bookmark ? label : nil)
        if kind == .bookmark { bookmarks[profile.id, default: [:]][address] = link }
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
