import Foundation

extension ChromeWebStore {
    /// A page or download can request a review but cannot supply the package,
    /// its identity, or approval. Derive the ID from the current HTTPS listing.
    static func reviewID(page: URL, request: URL, filename: String? = nil, mimeType: String? = nil) -> String? {
        guard page.scheme == "https", page.host == "chromewebstore.google.com" || page.host == "chrome.google.com",
              let id = try? identifier(page.absoluteString) else { return nil }
        if request.scheme == "https", request.host == "clients2.google.com",
           request.path == "/service/update2/crx", request.port == nil,
           request.user == nil, request.password == nil {
            let parameters = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let items = parameters.filter { $0.name == "x" }
            guard items.count == 1, let value = items.first?.value else { return nil }
            let ids = value.split(separator: "&").filter { $0.hasPrefix("id=") }
            return ids == ["id=\(id)"] ? id : nil
        }

        // Some store versions hand CEF a blob or the final CDN URL instead
        // of navigating to the update endpoint. Never intercept generic files.
        guard let filename, filename.lowercased().hasSuffix(".crx") || mimeType == "application/x-chrome-extension" else {
            return nil
        }
        if request.absoluteString.hasPrefix("blob:https://chromewebstore.google.com/") { return id }
        guard request.scheme == "https", request.host == "clients2.googleusercontent.com",
              request.port == nil, request.user == nil, request.password == nil,
              request.path.hasPrefix("/crx/blobs/") else { return nil }
        return id
    }
}

extension BrowserSession {
    /// The Web Store may disable its own Chrome-only control in embedded
    /// browsers. Supply an explicitly labeled action, not a simulated Chrome
    /// install. The store is a single-page app and can replace the listing.
    func prepareStoreButton(on page: URL) {
        guard context.extensions != nil, onExtensionReview != nil, page.host == "chromewebstore.google.com",
              let id = try? ChromeWebStore.identifier(page.absoluteString),
              let request = try? ChromeWebStore.packageURL(id) else { return }
        webView.offerStoreReview(on: page, request: request)
    }

    /// Intercept before navigation where possible, or cancel the pending CEF
    /// transfer before it appears in Downloads. The manager fetches and verifies
    /// its own signed copy and waits for explicit user approval.
    func reviewStoreRequest(_ request: URL, filename: String? = nil, mimeType: String? = nil) -> Bool {
        guard context.extensions != nil, onExtensionReview != nil, let page = webView.url,
              let id = ChromeWebStore.reviewID(page: page, request: request, filename: filename, mimeType: mimeType),
              BrowserPrompts.allowRequest(page, in: webView),
              appLinks.consumeActivation(within: filename == nil ? .seconds(2) : .seconds(10)) else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self, webView.url == page else { return }
            onExtensionReview?(id)
        }
        return true
    }
}

extension BrowserView {
    func offerStoreReview(on page: URL, request: URL) {
        callAsyncJavaScript("""
            const page = new URL(listing);
            if (location.origin !== page.origin || location.pathname !== page.pathname) return;
            globalThis.stopCorpusStoreReview?.();
            let original, button;
            const stop = () => {
                observer.disconnect();
                // The store can reuse the same control on the next listing.
                if (button?.isConnected) button.replaceWith(original);
                delete globalThis.stopCorpusStoreReview;
            };
            const match = () => {
                if (location.pathname !== page.pathname) return stop();
                if (button?.isConnected) return;
                // The second selector is the current localized listing action.
                // Don't repurpose the separate "Install Chrome" browser link.
                original = [...document.querySelectorAll('main button')].find(button =>
                    button.textContent.trim().toLowerCase() === 'add to chrome' ||
                    button.matches('[jscontroller="ri2s0b"] button[data-idom-class="Bd8P3"]'));
                if (!original) return;
                button = document.createElement('button');
                button.type = 'button';
                button.className = original.className;
                button.textContent = 'Add to CorpusLab';
                button.addEventListener('click', event => {
                    event.stopImmediatePropagation();
                    if (event.isTrusted && location.pathname === page.pathname) location.assign(request);
                });
                original.replaceWith(button);
            };
            const observer = new MutationObserver(match);
            globalThis.stopCorpusStoreReview = stop;
            observer.observe(document, {childList:true, subtree:true});
            match();
            """, arguments: ["listing": page.absoluteString, "request": request.absoluteString], in: nil,
            in: .defaultClient, completionHandler: nil)
    }
}
