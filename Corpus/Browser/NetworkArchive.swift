import Foundation

/// Deliberately lossy HAR. Build an explicit list of exported fields so
/// extending the in-memory inspector cannot leak previews or header values.
enum NetworkArchive {
    static func data(_ rows: [NetworkEntry]) throws -> Data {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries = rows.sorted { $0.start < $1.start }.map { row -> [String: Any] in
            let timing = row.timing
            let request: [String: Any] = [
                "method": row.method ?? "UNKNOWN", "url": row.url.absoluteString,
                "httpVersion": timing?.transport ?? "", "cookies": [], "headers": [],
                "queryString": [], "headersSize": -1, "bodySize": -1
            ]
            let content: [String: Any] = [
                "size": timing?.decoded ?? -1, "mimeType": row.responseHeaders["content-type"]?.components(separatedBy: ";").first ?? ""
            ]
            let response: [String: Any] = [
                "status": row.status ?? 0, "statusText": "", "httpVersion": timing?.transport ?? "",
                "cookies": [], "headers": [], "content": content, "redirectURL": "",
                "headersSize": -1, "bodySize": timing?.encoded ?? -1, "_transferSize": timing?.transfer ?? -1
            ]
            let phases: [String: Double] = [
                "dns": timing?.dns ?? -1, "connect": timing?.connect ?? -1, "ssl": timing?.tls ?? -1,
                "send": 0, "wait": timing?.wait ?? 0, "receive": timing?.download ?? 0
            ]
            return [
                "startedDateTime": clock.string(from: Date(timeIntervalSince1970: row.start / 1000)),
                "time": row.duration ?? 0, "request": request, "response": response,
                "cache": [String: String](), "timings": phases, "_initiatorType": row.type,
                "_failed": row.failed, "_pending": row.duration == nil
            ]
        }
        let log: [String: Any] = [
            "version": "1.2", "creator": ["name": "Corpus", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"],
            "comment": "Partial WebKit data. Queries, headers, cookies and bodies omitted. UNKNOWN, -1 and zero can represent unavailable measurements. Phase totals may not cover full duration.",
            "entries": entries
        ]
        return try JSONSerialization.data(withJSONObject: ["log": log], options: [.prettyPrinted, .withoutEscapingSlashes])
    }
}
