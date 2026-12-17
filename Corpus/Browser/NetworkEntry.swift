import Foundation

/// A missing value means WebKit did not expose it, not a zero-byte GET.
struct NetworkEntry: Identifiable {
    let id = UUID()
    var url: URL
    let type: String
    var start: Double // milliseconds since epoch, shared by successive documents
    var method: String?
    var status: Int?
    var failure: String?
    var duration: Double?
    var timing: ResourceSample?
    var requestHeaders: [String: String] = [:]
    var responseHeaders: [String: String] = [:]
    var payload: String?
    var preview: String?
    var apiID: String?
    var wasObservedDuringCapture = false
    var payloadState: String?
    var previewState: String?

    func missingBody(response: Bool, apiEnabled: Bool) -> String {
        guard category == "Fetch/XHR" else {
            return "This is a browser-managed \(type) load. API Details only captures Fetch and XHR. Use Safari Web Inspector for this resource."
        }
        guard apiID != nil else {
            if wasObservedDuringCapture {
                return "WebKit reported timing only. The request may have used a worker or a cached API. Reload with API Details on and try again."
            }
            return apiEnabled
                ? "This request predates API capture. Repeat the action or reload the page to capture a new request."
                : "This request was recorded without API Details. Turn it on and repeat the action."
        }
        if response {
            if let failure { return failure }
            if duration == nil { return "Waiting for the response…" }
            if method == "HEAD" || [204, 205, 304].contains(status ?? 0) { return "This response has no body." }
            switch previewState {
            case "reading": return "Reading the response…"
            case "empty": return "This response has no body."
            case "opaque": return "WebKit returned an opaque response. The page cannot read its body."
            case "stream": return "Live event streams are not previewed."
            case "large": return "This JSON response is too large to preview."
            case "busy": return "Too many concurrent previews. Repeat the request when traffic slows."
            case "unsupported": return "No text preview for this response type (\(responseHeaders["content-type"] ?? "unknown"))."
            default: return "The browser did not provide a readable response body."
            }
        }
        if method == "GET" || method == "HEAD" || payloadState == "empty" { return "This request has no payload." }
        if payloadState == "crossOrigin" { return "Request bodies sent to another origin are not captured." }
        if payloadState == "request" { return "The body belongs to a Request stream. Corpus does not consume it." }
        return "Only text and URL-encoded request payloads can be previewed."
    }
    var redirects: [URL] = []

    var name: String { url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent }
    var domain: String { url.host ?? "" }
    var failed: Bool { failure != nil || (status ?? 0) >= 400 }
    var statusText: String {
        if failure != nil { return "Failed" }
        if let status { return String(status) }
        return duration == nil ? "Pending" : "—"
    }
    var category: String {
        switch type {
        case "navigation": return "Doc"
        case "fetch", "xmlhttprequest": return "Fetch/XHR"
        case "script": return "JS"
        case "img", "image": return "Images"
        case "audio", "video": return "Media"
        default:
            switch url.pathExtension.lowercased() {
            case "css": return "CSS"
            case "js", "mjs": return "JS"
            case "woff", "woff2", "ttf", "otf": return "Fonts"
            case "jpg", "jpeg", "gif", "webp", "svg", "png", "avif", "ico": return "Images"
            default: return "Other"
            }
        }
    }

    func matches(_ search: String, kind: String, errorsOnly: Bool) -> Bool {
        guard (!errorsOnly || failed), kind == "All" || kind == category else { return false }
        if search.isEmpty { return true }
        let haystack = "\(url.absoluteString) \(method ?? "") \(type) \(statusText) \(category)"
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }

    static func sanitized(_ url: URL?) -> URL? {
        guard let url, url.isWebAddress, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        parts.fragment = nil
        guard let clean = parts.url, clean.absoluteString.utf8.count <= 4096 else { return nil }
        return clean
    }

    // Apply this allow-list both in the probe and again on native receipt.
    // Avoid Cookie, credentials, Referer, redirect URLs and arbitrary tokens.
    static let allowed: Set<String> = [
        "accept", "accept-encoding", "accept-language", "accept-ranges", "age", "allow",
        "access-control-allow-origin", "cache-control", "connection", "content-encoding",
        "content-language", "content-length", "content-range", "content-type", "date",
        "expires", "last-modified", "origin", "pragma", "priority", "retry-after", "server",
        "strict-transport-security", "transfer-encoding", "user-agent", "vary", "x-content-type-options"
    ]

    static func headers(_ values: [String: String]?) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in values ?? [:] where allowed.contains(key.lowercased()) {
            result[key.lowercased()] = String(value.prefix(512))
        }
        return result
    }

    static func now() -> Double { Date().timeIntervalSince1970 * 1000 }
}

struct ResourceSample: Decodable {
    let url: String
    let type: String
    let start: Double
    let duration: Double
    let status: Int?
    let transfer: Int64?
    let encoded: Int64?
    let decoded: Int64?
    let transport: String?
    let dns: Double?
    let connect: Double?
    let tls: Double?
    let wait: Double?
    let download: Double?
    let firstByte: Double?
}

struct APISample: Decodable {
    let id: Int
    let url: String
    let method: String
    let type: String
    let start: Double
    let status: Int?
    let duration: Double?
    let failure: String?
    let request: [String: String]?
    let response: [String: String]?
    let payload: String?
    let preview: String?
    let payloadState: String?
    let previewState: String?
}
