import Foundation

enum Address {
    static func resolve(_ input: String, engine: SearchEngine = .duckDuckGo) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let address = webURL(text) { return address }
        guard !text.contains("://") else { return nil }

        // Never reinterpret a pasted scripting URL as a navigation.
        if ["javascript:", "data:", "file:", "about:"].contains(where: text.lowercased().hasPrefix) {
            return nil
        }
        return query(text, at: engine.endpoint)
    }

    static func chatGPTExplanation(for page: URL) -> URL? {
        guard page.isWebAddress else { return nil }
        return query("explain \(page.absoluteString)", at: ("chatgpt.com", "/"))
    }

    private static func query(_ text: String, at endpoint: (host: String, path: String)) -> URL? {
        var search = URLComponents()
        search.scheme = "https"
        search.host = endpoint.host
        search.path = endpoint.path
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }

    // Chromium can canonicalize an origin during navigation. Keep the rest of
    // the URL intact: queries, fragments and non-root trailing slashes matter.
    static func linkKey(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.scheme = parts.scheme?.lowercased()
        parts.encodedHost = parts.encodedHost?.lowercased()
        if (parts.scheme == "http" && parts.port == 80) || (parts.scheme == "https" && parts.port == 443) {
            parts.port = nil
        }
        if parts.percentEncodedPath.isEmpty { parts.path = "/" }
        return parts.url ?? url
    }

    // Integrations accept destinations, not search terms.
    static func webURL(_ text: String) -> URL? {
        if text.contains("://") {
            guard let url = URL(string: text), url.isWebAddress else { return nil }
            return url
        }

        let authority = text.prefix { !"/?#".contains($0) }
        let host = authority.prefix { $0 != ":" }.lowercased()
        let local = host == "localhost" || host.hasSuffix(".localhost") ||
            host == "127.0.0.1" || host == "0.0.0.0" || authority.hasPrefix("[::1]")
        if !authority.contains(where: \.isWhitespace), !authority.contains("@"),
           local || host.contains(".") || authority.hasPrefix("[") {
            let scheme = local ? "http" : "https"
            guard let url = URL(string: "\(scheme)://\(text)"), url.isWebAddress else { return nil }
            return url
        }
        return nil
    }
}
