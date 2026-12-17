import WebKit

extension BrowserSession {
    var mayHibernate: Bool {
        guard !isPopup, !openedPopup, !context.profile.isPrivate, !receivedInput, finishedGET,
              webView.window == nil, !webView.isLoading, !webView.isInspectable,
              webView.cameraCaptureState == .none, webView.microphoneCaptureState == .none,
              let url = webView.url, url.restorationAddress == url else { return false }
        return true
    }

    /// Reject ambiguous pages rather than assume that a missing script
    /// result, paused player, child frame or custom editor is safe to reload.
    func isReadOnlyPage() async -> Bool {
        let playing = await webView.requestMediaPlaybackState()
        guard playing == .none, mayHibernate, !Task.isCancelled else { return false }
        let script = """
        document.readyState === 'complete' && document.designMode !== 'on' &&
        !document.querySelector('input,textarea,select,iframe,frame,object,embed,canvas,audio,video,[contenteditable],[role=textbox]')
        """
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(returning: (try? result.get() as? Bool) == true)
            }
        }
    }
}
