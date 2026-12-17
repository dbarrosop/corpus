import AppKit
import CryptoKit
import Observation
import WebKit

/// Site icons keyed by scheme, host and port. A tab that hasn't loaded yet
/// (restored or hibernated) still finds its icon by URL. Private profiles
/// keep icons in memory only.
@MainActor @Observable
final class Favicons {
    /// Hosted tests use their own local servers and must not touch the
    /// user's icon cache, so the shared store is inert under XCTest.
    static let shared: Favicons = NSClassFromString("XCTestCase") == nil ? Favicons() : Favicons(directory: nil, fetches: false)
    static let didChange = Notification.Name("Corpus.FaviconsDidChange")

    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private var missing: Set<String> = []
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let fetches: Bool
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Corpus")
        .appendingPathComponent("Favicons"), fetches: Bool = true) {
        self.directory = directory
        self.fetches = fetches
    }

    nonisolated static func key(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        return url.port.map { "\(scheme)://\(host):\($0)" } ?? "\(scheme)://\(host)"
    }

    func image(for url: URL?) -> NSImage? {
        guard let key = Self.key(for: url) else { return nil }
        if let image = images[key] { return image }
        guard !missing.contains(key) else { return nil }
        if let file = file(for: key), let data = try? Data(contentsOf: file), let image = NSImage(data: data) {
            // Mutating observed state while a view reads it would warn.
            DispatchQueue.main.async { [weak self] in self?.store(image, for: key, persist: false) }
            return image
        }
        missing.insert(key)
        return nil
    }

    /// Fetch the icon a loaded page declares, once per site per launch.
    func refresh(from webView: WKWebView, isPrivate: Bool) {
        guard fetches, let page = webView.url, let key = Self.key(for: page), attempted.insert(key).inserted else { return }
        let script = """
        return [...document.querySelectorAll('link[rel]')].filter(l => /(^|\\s)(icon|apple-touch-icon)(\\s|$)/i.test(l.rel))
            .map(l => ({ href: l.href, rel: l.rel.toLowerCase(), sizes: l.getAttribute('sizes') || '', type: l.type || '' }))
        """
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            let links = (try? result.get()) as? [[String: String]] ?? []
            let candidates = Self.candidates(links, page: page)
            Task { @MainActor [weak self] in await self?.load(candidates, key: key, persist: !isPrivate) }
        }
    }

    nonisolated static func candidates(_ links: [[String: String]], page: URL) -> [URL] {
        func score(_ link: [String: String]) -> Int {
            let sizes = (link["sizes"] ?? "").lowercased()
            if sizes == "any" || link["type"]?.contains("svg") == true { return 0 }
            let size = sizes.split(separator: " ").compactMap { Int($0.split(separator: "x").first ?? "") }.max() ?? 16
            let base = link["rel"]?.contains("apple-touch-icon") == true ? 200 : 0
            return base + (size >= 32 ? size - 32 : (32 - size) * 4)
        }
        var urls = links.sorted { score($0) < score($1) }.compactMap { link -> URL? in
            guard let href = link["href"], let url = URL(string: href),
                  ["http", "https", "data"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return url
        }
        if let fallback = URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL { urls.append(fallback) }
        var seen = Set<URL>()
        return Array(urls.filter { seen.insert($0).inserted }.prefix(4))
    }

    private func load(_ candidates: [URL], key: String, persist: Bool) async {
        for url in candidates {
            guard let (data, response) = try? await session.data(from: url), data.count < 1_000_000,
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let source = NSImage(data: data), source.isValid, let png = Self.render(source) else { continue }
            if persist, let file = file(for: key) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? png.write(to: file, options: .atomic)
            }
            if let image = NSImage(data: png) { store(image, for: key, persist: persist) }
            return
        }
    }

    /// Icons whose visible pixels are mostly dark (e.g. GitHub's black mark)
    /// vanish on a dark sidebar. They get a light plate in dark mode.
    @ObservationIgnored private var dark: Set<ObjectIdentifier> = []

    func isDark(_ image: NSImage) -> Bool { dark.contains(ObjectIdentifier(image)) }

    private func store(_ image: NSImage, for key: String, persist: Bool) {
        missing.remove(key)
        if Self.luminance(of: image).map({ $0 < 0.3 }) == true { dark.insert(ObjectIdentifier(image)) }
        images[key] = image
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Mean luminance of the mostly opaque pixels, or nil for a blank image.
    nonisolated static func luminance(of image: NSImage) -> Double? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        var total = 0.0, count = 0.0
        for column in 0..<rep.pixelsWide {
            for row in 0..<rep.pixelsHigh {
                guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.5 else { continue }
                total += 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                count += 1
            }
        }
        return count == 0 ? nil : total / count
    }

    /// Normalize to a 32×32 pixel PNG (16pt at 2×).
    private static func render(_ source: NSImage) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private func file(for key: String) -> URL? {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory?.appendingPathComponent(name + ".png")
    }
}

extension PaneContent {
    var pageURL: URL? {
        if case .browser(let url) = self { return url }
        return nil
    }
}

extension NSImage {
    /// An independent copy at a point size; the cached image is shared.
    /// Dark icons draw on a light plate when the drawing appearance is dark.
    @MainActor
    func sized(_ points: CGFloat) -> NSImage {
        let size = NSSize(width: points, height: points)
        let dark = Favicons.shared.isDark(self)
        return NSImage(size: size, flipped: false) { [self] rect in
            let darkAppearance = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if dark && darkAppearance {
                NSColor(white: 0.92, alpha: 1).setFill()
                NSBezierPath(roundedRect: rect, xRadius: points * 0.25, yRadius: points * 0.25).fill()
                draw(in: rect.insetBy(dx: points * 0.14, dy: points * 0.14), from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            }
            return true
        }
    }
}
