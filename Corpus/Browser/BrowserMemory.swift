import Foundation

/// Counts only: the Performance panel doesn't need titles, URLs or form contents.
enum HibernationBlock: String, CaseIterable {
    case active = "Active tab"
    case split = "Browser panes in splits"
    case pinned = "Pinned tabs"
    case expanded = "Expanded workspaces"
    case recent = "Recent tabs kept by the limit"
    case download = "Download in progress"
    case popup = "Popups and their openers"
    case input = "Keyboard or mouse interaction"
    case attached = "Still attached to a window"
    case loading = "Page still loading"
    case blank = "No page loaded"
    case navigation = "Not a confirmed, completed GET"
    case address = "Current address unsafe to restore"
    case historyAddress = "Unsafe address in Back or Forward history"
    case historyForm = "Form submission in history"
    case historyState = "Script-managed history"
    case historyUnavailable = "Incomplete or changing history"
    case inspector = "Chromium DevTools open"
    case capture = "Camera or microphone in use"
    case media = "Audio or video elements"
    case player = "Possibly active Chromium media player"
    case webAudio = "Web Audio context"
    case mediaUnavailable = "Could not verify media activity"
    case controls = "Form fields or editors"
    case embedded = "Frames, embeds or canvases"
    case unavailable = "Could not verify page state"
}

extension BrowserSession {
    var hibernationBlock: HibernationBlock? {
        if isPopup || openedPopup { return .popup }
        if context.profile.isPrivate || !webView.hasBrowser { return .unavailable }
        if webView.window != nil { return .attached }
        if receivedInput { return .input }
        if webView.isLoading { return .loading }
        guard let url = webView.url else { return .blank }
        if !finishedGET { return .navigation }
        if webView.hasDevTools { return .inspector }
        if webView.capturingCamera || webView.capturingMicrophone { return .capture }
        guard url.sanitizedAddress == url else { return .address }
        return nil
    }

    /// Check only detached pages. Never send field values out of the web process.
    func checkPageForHibernation(collapsed: Bool) async -> HibernationBlock? {
        if let block = hibernationBlock { return block }
        guard !Task.isCancelled, webView.mediaActivity == nil else { return .unavailable }
        let document = webView.document, address = webView.url
        // The inspector domains report existing players and audio contexts on
        // enable, including those not reachable from document.querySelector.
        // Subscribe only for this check; never collect player URLs or events.
        var media: HibernationBlock?
        webView.mediaActivity = { method in
            media = method == "WebAudio.contextCreated" ? .webAudio : .player
        }
        defer {
            webView.mediaActivity = nil
            webView.command("WebAudio.disable")
            webView.command("Media.disable")
        }
        for method in ["Media.enable", "WebAudio.enable"] {
            let enabled = await withCheckedContinuation { continuation in
                webView.command(method) { result in continuation.resume(returning: (try? result.get()) != nil) }
            }
            guard enabled else { return .mediaUnavailable }
            guard !Task.isCancelled, document == webView.document else { return .unavailable }
        }
        let block = await inspectDocument(collapsed: collapsed)
        guard !Task.isCancelled, document == webView.document, address == webView.url else { return .unavailable }
        return hibernationBlock ?? block ?? media
    }

    private func inspectDocument(collapsed: Bool) async -> HibernationBlock? {
        let script = """
        (() => {
            if (document.readyState !== 'complete') return 'unavailable';
            if (history.state !== null || navigation.entries().some(entry =>
                entry.sameDocument && entry !== navigation.currentEntry)) return 'historyState';
            if (document.designMode === 'on') return 'controls';

            // A collapsed page has already passed the native interaction check.
            // Compare controls with their initial state, even in hidden dialogs.
            function pristine(field) {
                if (field instanceof HTMLInputElement) {
                    switch (field.type) {
                    case 'button': case 'submit': case 'reset': case 'image': case 'hidden':
                        return true;
                    case 'checkbox': case 'radio':
                        return !field.indeterminate && field.checked === field.defaultChecked;
                    case 'text': case 'search':
                        // Sites often prefill their filter or search combobox.
                        if (field.matches('[role=combobox]') || field.readOnly)
                            return field.value === field.defaultValue;
                    }
                    return !field.value && !field.defaultValue;
                }
                if (field instanceof HTMLTextAreaElement) return !field.value && !field.defaultValue;
                if (field instanceof HTMLSelectElement) {
                    const options = Array.from(field.options);
                    // A single-select implicitly chooses the first enabled option.
                    if (!field.multiple && field.size <= 1 && !options.some(o => o.defaultSelected))
                        return field.selectedIndex === options.findIndex(o => !o.matches(':disabled'));
                    return options.every(o => o.selected === o.defaultSelected);
                }
                // A non-editable wrapper isn't an editor. Keep custom editors
                // unless they're empty (Chromium may leave a single line break).
                if (!field.isContentEditable && !field.matches('[role=textbox]')) return true;
                return !field.textContent && !field.querySelector(':not(br)');
            }
            const roots = [document];
            for (const root of roots) {
                if (root.querySelector('audio,video')) return 'media';
                if (root.querySelector('iframe,frame,object,embed,canvas')) return 'embedded';
                for (const field of root.querySelectorAll('input,textarea,select,[contenteditable],[role=textbox]')) {
                    if (!\(collapsed) || !pristine(field)) return 'controls';
                }
                for (const element of root.querySelectorAll('*')) {
                    if (element.shadowRoot) roots.push(element.shadowRoot);
                }
            }
            return {x: scrollX, y: scrollY};
        })()
        """
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script, in: .defaultClient) { result in
                if let point = (try? result.get()) as? [String: Double],
                   let x = point["x"], let y = point["y"], x.isFinite, y.isFinite {
                    self.hibernationScroll = CGPoint(x: x, y: y)
                    continuation.resume(returning: nil)
                    return
                }
                let block: HibernationBlock? = switch try? result.get() as? String {
                case "historyState": .historyState
                case "controls": .controls
                case "embedded": .embedded
                case "media": .media
                default: .unavailable
                }
                continuation.resume(returning: block)
            }
        }
    }
}
