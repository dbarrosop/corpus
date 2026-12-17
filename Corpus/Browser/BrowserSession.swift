import AppKit
import WebKit

@MainActor
final class BrowserSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    var onChange: (() -> Void)?
    var onOpen: ((URL) -> Void)?
    private var observations: [NSKeyValueObservation] = []
    private let message = NSTextField(wrappingLabelWithString: "")
    private(set) var requestedURL: URL?

    var address: String { (webView.url ?? requestedURL)?.absoluteString ?? "" }
    var title: String {
        if let title = webView.title, !title.isEmpty { return title }
        return webView.url?.host ?? requestedURL?.host ?? "New Tab"
    }

    init(url: URL?) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.underPageBackgroundColor = .textBackgroundColor

        message.alignment = .center
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        webView.addSubview(message)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: webView.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: webView.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: webView.widthAnchor, multiplier: 0.8)
        ])
        message.stringValue = "Search or enter an address with ⌘L"
        watch(\.title)
        watch(\.url)
        watch(\.canGoBack)
        watch(\.canGoForward)
        watch(\.estimatedProgress)
        watch(\.isLoading)
        if let url { load(url) }
    }

    private func watch<T>(_ path: KeyPath<WKWebView, T>) {
        observations.append(webView.observe(path) { [weak self] _, _ in
            DispatchQueue.main.async { self?.onChange?() }
        })
    }

    func load(_ url: URL) {
        guard url.isWebAddress else { return }
        requestedURL = url
        message.isHidden = true
        webView.load(URLRequest(url: url))
        onChange?()
    }

    func reload() {
        if webView.url != nil { webView.reload() }
        else if let requestedURL { load(requestedURL) }
    }

    func close() {
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        onChange = nil
        onOpen = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.targetFrame?.isMainFrame == false {
            let internalFrame = ["about", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
            return url.isWebAddress || internalFrame ? .allow : .cancel
        }
        guard url.isWebAddress || url.absoluteString == "about:blank" else { return .cancel }
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command) || action.buttonNumber == 2 || action.targetFrame == nil {
            if url.isWebAddress { onOpen?(url) }
            return .cancel
        }
        return action.targetFrame == nil ? .cancel : .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        message.isHidden = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        requestedURL = webView.url
        onChange?()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        message.stringValue = error.localizedDescription
        message.isHidden = false
        onChange?()
    }
}
