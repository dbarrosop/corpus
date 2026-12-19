import WebKit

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
    case navigation = "Loading, blank or not a completed GET"
    case address = "Address not safe to restore"
    case inspector = "Web Inspector enabled"
    case media = "Media or capture"
    case controls = "Form fields or editors"
    case embedded = "Frames, embeds or canvases"
    case unavailable = "Could not verify or save page state"
}

extension BrowserSession {
    var hibernationBlock: HibernationBlock? {
        if isPopup || openedPopup { return .popup }
        if context.profile.isPrivate || webView.window != nil { return .unavailable }
        if receivedInput { return .input }
        if webView.isLoading || !finishedGET { return .navigation }
        if webView.isInspectable { return .inspector }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return .media }
        guard let url = webView.url, url.restorationAddress == url else { return .address }
        return nil
    }

    /// Check only detached pages. Never send field values out of the web process.
    func checkPageForHibernation(collapsed: Bool) async -> HibernationBlock? {
        if let block = hibernationBlock { return block }
        let playing = await webView.requestMediaPlaybackState()
        guard playing == .none else { return .media }
        guard !Task.isCancelled, hibernationBlock == nil else { return .unavailable }
        let script = """
        (() => {
            if (document.readyState !== 'complete') return 'unavailable';
            if (document.querySelector('audio,video')) return 'media';
            if (document.designMode === 'on') return 'controls';
            if (document.querySelector('iframe,frame,object,embed,canvas')) return 'embedded';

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
                // unless they're empty (WebKit may leave a single line break).
                if (!field.isContentEditable && !field.matches('[role=textbox]')) return true;
                return !field.textContent && !field.querySelector(':not(br)');
            }
            for (const field of document.querySelectorAll('input,textarea,select,[contenteditable],[role=textbox]')) {
                if (!\(collapsed) || !pristine(field)) return 'controls';
            }
            return 'ok';
        })()
        """
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                let block: HibernationBlock? = switch try? result.get() as? String {
                case "ok": nil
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
