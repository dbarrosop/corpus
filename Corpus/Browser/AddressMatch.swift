import Foundation

struct AddressMatch: Equatable {
    enum Source: Equatable {
        case address, search(SearchEngine), tab(UUID, workspace: String?), bookmark, history
    }

    let url: URL
    let label: String?
    let source: Source

    var action: String {
        switch source {
        case .address: "Open address"
        case .search(let engine): "Search \(engine.rawValue)"
        case .tab(_, let name): name.map { "Switch to tab · \($0)" } ?? "Switch to tab"
        case .bookmark: "Bookmark"
        case .history: "History"
        }
    }

    var isTyped: Bool {
        switch source {
        case .address, .search: true
        default: false
        }
    }

    // Only the presentation drops the web scheme. Keep the exact URL for
    // switching panes, completing the field and modified Return shortcuts.
    var displayAddress: String {
        let string = url.absoluteString
        return string.hasPrefix("https://") ? String(string.dropFirst(8)) : string
    }

    static func rank(_ query: String, url: URL, label: String?) -> Int? {
        let absolute = url.absoluteString.lowercased()
        guard let scheme = absolute.range(of: "://") else { return nil }
        let bare = absolute[scheme.upperBound...]
        let site = bare.hasPrefix("www.") ? bare.dropFirst(4) : bare
        let title = label?.lowercased()
        if absolute == query || bare == query || site == query || title == query { return 3 }
        if bare.hasPrefix(query) || site.hasPrefix(query) || title?.hasPrefix(query) == true ||
            (query.contains("://") && absolute.hasPrefix(query)) { return 2 }
        return bare.contains(query) || title?.contains(query) == true ? 1 : nil
    }
}

struct AddressResults {
    let rows: [AddressMatch]
    let inlineSuffix: String?

    /// Suggest only an origin, never silently change a typed search or path.
    static func suffix(for input: String, history: [BrowserLink]) -> String? {
        guard input.count >= 2 else { return nil }
        for link in history where link.visits > 1 {
            guard let host = link.url.host else { continue }
            let authority = host + (link.url.port.map { ":\($0)" } ?? "")
            let origin = input.contains("://") ? "\(link.url.scheme ?? "https")://\(authority)" : authority
            guard origin.count > input.count, origin.lowercased().hasPrefix(input.lowercased()),
                  Address.webURL(origin)?.scheme == link.url.scheme else { continue }
            return String(origin.dropFirst(input.count))
        }
        return nil
    }
}

extension WorkspaceController {
    func addressResults(for input: String) -> AddressResults {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = text.lowercased()
        var rows: [AddressMatch] = []
        if let url = Address.resolve(text, engine: settings.searchEngine) {
            let source: AddressMatch.Source = Address.webURL(text) == nil ? .search(settings.searchEngine) : .address
            rows.append(AddressMatch(url: url, label: text, source: source))
        }
        guard !query.isEmpty, !profile.isPrivate, settings.suggestHistory else {
            return AddressResults(rows: rows, inlineSuffix: nil)
        }
        var seen = Set<URL>()
        func append(_ matches: [AddressMatch], limit: Int) {
            var count = 0
            for match in matches where rows.count < 7 && count < limit {
                guard seen.insert(Address.linkKey(match.url)).inserted else { continue }
                rows.append(match)
                count += 1
            }
        }

        append(matchingTabs(query), limit: 3)
        let bookmarks = library.suggestions(for: query, in: profile, kind: .bookmark)
        append(bookmarks.map { AddressMatch(url: $0.url, label: $0.label, source: .bookmark) }, limit: 2)
        let history = library.suggestions(for: query, in: profile)
        append(history.map { AddressMatch(url: $0.url, label: nil, source: .history) }, limit: 6)
        return AddressResults(rows: rows, inlineSuffix: AddressResults.suffix(for: input, history: history))
    }

    private func matchingTabs(_ query: String) -> [AddressMatch] {
        var hits: [(match: AddressMatch, rank: Int)] = []
        let current = session.workspace
        let focused = session.tab?.focus
        for group in [current] + session.profileWorkspaces.filter({ $0.id != current.id }) {
            for tab in group.tabs {
                for pane in tab.root.panes where pane.id != focused && pane.content.isBrowser {
                    guard let url = browserAddress(for: pane), url.isWebAddress else { continue }
                    let label = tab.focus == pane.id ? title(for: tab) : paneTitle(pane)
                    guard let rank = AddressMatch.rank(query, url: url, label: label) else { continue }
                    let source = AddressMatch.Source.tab(pane.id, workspace: group.id == current.id ? nil : group.name)
                    hits.append((AddressMatch(url: url, label: label, source: source), rank))
                }
            }
        }
        return hits.sorted { $0.rank > $1.rank }.map(\.match)
    }
}
