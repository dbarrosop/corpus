import Foundation

/// Export what the panel captured. Redaction happens only when explicitly
/// selected in the save panel, not during collection or display.
enum NetworkArchive {
    private typealias Fields = [String: Any]

    static func data(_ rows: [NetworkEntry], sanitized: Bool = false) throws -> Data {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries = rows.sorted { $0.start < $1.start }.map { row -> Fields in
            let timing = row.timing
            let phases: [String: Double] = [
                "dns": timing?.dns ?? -1, "connect": timing?.connect ?? -1, "ssl": timing?.tls ?? -1,
                "send": 0, "wait": timing?.wait ?? 0, "receive": timing?.download ?? 0
            ]
            return [
                "startedDateTime": clock.string(from: Date(timeIntervalSince1970: row.start / 1000)),
                "time": row.duration ?? 0, "request": request(row, sanitized), "response": response(row, sanitized),
                "cache": [String: String](), "timings": phases, "_initiatorType": row.type,
                "_failed": row.failed, "_pending": row.duration == nil
            ]
        }
        let log: Fields = [
            "version": "1.2", "creator": ["name": "Corpus", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"],
            "comment": sanitized ? "Queries, headers, cookies and bodies omitted." : "Chromium data. UNKNOWN and -1 indicate unavailable measurements.",
            "entries": entries
        ]
        return try JSONSerialization.data(withJSONObject: ["log": log], options: [.prettyPrinted, .withoutEscapingSlashes])
    }

    private static func headers(_ fields: [String: String]) -> [[String: String]] {
        fields.keys.sorted().flatMap { name in
            (fields[name] ?? "").components(separatedBy: "\n").map { ["name": name, "value": $0] }
        }
    }

    private static func request(_ row: NetworkEntry, _ sanitized: Bool) -> Fields {
        var url = URLComponents(url: row.url, resolvingAgainstBaseURL: false)
        if sanitized { url?.query = nil; url?.fragment = nil }
        let fields = sanitized ? [:] : row.requestHeaders
        let cookies = (fields["cookie"] ?? "").split(separator: ";").compactMap { cookie -> [String: String]? in
            guard let equal = cookie.firstIndex(of: "=") else { return nil }
            return ["name": cookie[..<equal].trimmingCharacters(in: .whitespaces),
                    "value": String(cookie[cookie.index(after: equal)...])]
        }
        let query = (url?.queryItems ?? []).map { ["name": $0.name, "value": $0.value ?? ""] }
        var result: Fields = [
            "method": row.method ?? "UNKNOWN", "url": url?.string ?? "", "queryString": query,
            "httpVersion": row.timing?.transport ?? "", "cookies": cookies, "headers": headers(fields),
            "headersSize": -1, "bodySize": sanitized ? -1 : row.bodyData(response: false)?.count ?? -1
        ]
        if !sanitized, let payload = row.payload {
            var post = ["mimeType": fields["content-type"] ?? "", "text": payload]
            post["_encoding"] = row.payloadEncoding
            result["postData"] = post
        }
        return result
    }

    private static func response(_ row: NetworkEntry, _ sanitized: Bool) -> Fields {
        let fields = sanitized ? [:] : row.responseHeaders
        let cookies = (fields["set-cookie"] ?? "").split(separator: "\n").flatMap { line in
            HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": String(line)], for: row.url).map { cookie -> Fields in
                ["name": cookie.name, "value": cookie.value, "path": cookie.path, "domain": cookie.domain,
                 "httpOnly": cookie.isHTTPOnly, "secure": cookie.isSecure]
            }
        }
        let timing = row.timing
        let mime = fields["content-type"]?.components(separatedBy: ";").first ?? ""
        var content: Fields = ["size": timing?.decoded ?? -1, "mimeType": mime]
        if !sanitized, let body = row.preview {
            content["text"] = body
            content["encoding"] = row.previewEncoding
            if timing?.decoded == nil { content["size"] = row.bodyData(response: true)?.count ?? -1 }
        }
        return [
            "status": row.status ?? 0, "statusText": sanitized ? "" : row.failure ?? "", "httpVersion": timing?.transport ?? "",
            "cookies": cookies, "headers": headers(fields), "content": content, "redirectURL": fields["location"] ?? "",
            "headersSize": -1, "bodySize": timing?.encoded ?? -1, "_transferSize": timing?.transfer ?? -1
        ]
    }
}
