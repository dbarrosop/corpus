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
    var payloadEncoding: String?
    var previewEncoding: String?
    var apiID: String?
    var wasObservedDuringCapture = false
    var payloadState: String?
    var previewState: String?

    func missingBody(response: Bool) -> String {
        guard category == "Fetch/XHR" else {
            return "This is a browser-managed \(type) load. WebKit did not expose this body. Use Safari Web Inspector for this resource."
        }
        guard apiID != nil else {
            if wasObservedDuringCapture {
                return "WebKit reported timing only. The request may have used a worker or a cached API. Reload the page and try again."
            }
            return "This request predates capture. Repeat the action or reload the page to capture a new request."
        }
        if response {
            if let failure { return failure }
            if duration == nil { return "Waiting for the response…" }
            if method == "HEAD" || [204, 205, 304].contains(status ?? 0) { return "This response has no body." }
            switch previewState {
            case "reading": return "Reading the response…"
            case "empty": return "This response has no body."
            case "opaque": return "WebKit returned an opaque response. The page cannot read its body."
            default: return "The browser did not provide a readable response body."
            }
        }
        if method == "GET" || method == "HEAD" || payloadState == "empty" { return "This request has no payload." }
        if payloadState == "reading" { return "Reading the request body…" }
        if payloadState == "stream" { return "The page supplied a live upload stream." }
        return "WebKit did not provide the request body."
    }
    var redirects: [URL] = []

    mutating func setPayload(_ data: Data?) {
        guard let data else { return }
        if let text = String(data: data, encoding: .utf8), !text.contains("\0") { payload = text }
        else { payload = data.base64EncodedString(); payloadEncoding = "base64" }
    }

    func bodyData(response: Bool) -> Data? {
        guard let text = response ? preview : payload else { return nil }
        return (response ? previewEncoding : payloadEncoding) == "base64" ? Data(base64Encoded: text) : Data(text.utf8)
    }

    var name: String {
        let path = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        return path + (url.query(percentEncoded: true).map { "?" + $0 } ?? "")
    }
    var queryItems: [URLQueryItem] {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    }
    var domain: String { url.host ?? "" }
    var failed: Bool { failure != nil || (status ?? 0) >= 400 }
    // Highlight redirects and informational responses without classifying them as errors.
    var shouldHighlight: Bool {
        if let status, !(200..<300).contains(status) { return true }
        return failure != nil
    }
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

    static func requestURL(_ url: URL?) -> URL? {
        guard let url, url.isWebAddress else { return nil }
        return url
    }

    // Fragments can appear in the page URL but aren't sent over HTTP.
    // Queries, on the other hand, distinguish otherwise identical requests.
    func matchesURL(_ other: URL) -> Bool {
        if url == other { return true }
        guard url.fragment != nil || other.fragment != nil else { return false }
        return url.absoluteString.prefix { $0 != "#" } == other.absoluteString.prefix { $0 != "#" }
    }

    static func headers(_ values: [AnyHashable: Any]?) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in values ?? [:] {
            guard let name = (key as? String)?.lowercased() else { continue }
            let text = (value as? [String])?.joined(separator: "\n") ?? String(describing: value)
            if let previous = result[name] { result[name] = previous + "\n" + text }
            else { result[name] = text }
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
    let payloadEncoding: String?
    let previewEncoding: String?
    let payloadState: String?
    let previewState: String?
}
