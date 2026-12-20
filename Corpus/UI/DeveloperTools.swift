import AppKit
import SwiftUI
import WebKit

/// Bound to one live browser pane, never to the profile's shared script controller.
final class DeveloperTools: NSView, NSTextFieldDelegate {
    enum Mode { case docked, minimized, maximized }
    static let barHeight: CGFloat = 36
    private(set) var mode: Mode = .docked
    var onClose: (() -> Void)?
    let contentView = NSStackView()
    private let minimizeButton = NSButton()
    private let maximizeButton = NSButton()
    private let closeButton = NSButton()
    private let compactSections = NSPopUpButton()
    private lazy var status = NSHostingView(rootView: DeveloperStatus(log: network) { [weak self] in self?.restore() })
    enum Section: Int { case overview, elements, network, console }
    let network: NetworkRecorder
    let elements: ElementInspector
    private let networkView: NSHostingView<NetworkView>
    private let elementsView: NSHostingView<ElementsView>
    private let scroll = NSScrollView()
    private var history: [String] = []
    private var position = 0
    private var draft = ""
    private weak var browser: BrowserSession?
    private let sections = NSSegmentedControl(labels: ["Overview", "Elements", "Network", "Console"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let refresh = NSButton(title: "Refresh", target: nil, action: nil)
    private let output = NSTextView()
    private let editor = NSTextField()
    private let run = NSButton(title: "Run", target: nil, action: nil)
    private let consoleRow = NSStackView()
    private let consoleCapture = ConsoleCapture()
    private var transcript = ""
    private var request = 0
    var text: String { output.string }

    init(browser: BrowserSession) {
        self.browser = browser
        network = NetworkRecorder(browser: browser)
        elements = ElementInspector(browser)
        networkView = NSHostingView(rootView: NetworkView(log: network))
        elementsView = NSHostingView(rootView: ElementsView(inspector: elements))
        super.init(frame: NSRect(x: 0, y: 0, width: 920, height: 370))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Developer Tools")
        networkView.sizingOptions = []
        elementsView.sizingOptions = []
        network.onDocumentChange = { [weak self] in self?.resetDocument() }
        network.onDocumentReady = { [weak self] in
            guard let self else { return }
            self.consoleCapture.attach()
            if self.mode != .minimized && (self.section == .overview || self.section == .elements) {
                self.refreshContent()
            }
        }
        consoleCapture.start(on: browser.webView) { [weak self] text in self?.appendConsole(text) }
        network.onClose = { [weak self] in
            self?.consoleCapture.stop()
            self?.elements.clear()
        }
        configure(minimizeButton, "minus", "Minimize Developer Tools", #selector(minimize))
        configure(maximizeButton, "arrow.up.left.and.arrow.down.right", "Maximize Developer Tools", #selector(maximize))
        configure(closeButton, "xmark", "Close Developer Tools", #selector(dismiss))
        compactSections.addItems(withTitles: (0..<sections.segmentCount).compactMap { sections.label(forSegment: $0) })
        compactSections.target = self
        compactSections.action = #selector(chooseSection)
        compactSections.controlSize = .small
        sections.controlSize = .small
        refresh.controlSize = .small
        sections.target = self
        sections.action = #selector(changeSection)
        refresh.target = self
        refresh.action = #selector(refreshContent)
        status.sizingOptions = []
        for view in [sections, compactSections, refresh, status, minimizeButton, maximizeButton, closeButton] as [NSView] {
            addSubview(view)
        }
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        output.isEditable = false
        output.isRichText = false
        output.usesFindBar = true
        output.isVerticallyResizable = true
        output.autoresizingMask = .width
        output.textContainer?.widthTracksTextView = true
        output.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        output.textContainerInset = NSSize(width: 8, height: 8)
        scroll.documentView = output
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.placeholderString = "JavaScript in this page — only run code you trust"
        editor.usesSingleLineMode = true
        editor.target = self
        editor.action = #selector(runScript)
        editor.delegate = self
        editor.cell?.isScrollable = true
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        run.target = self
        run.action = #selector(runScript)
        consoleRow.addArrangedSubview(editor)
        consoleRow.addArrangedSubview(run)
        contentView.frame = bounds.insetBy(dx: 8, dy: 8)
        contentView.orientation = .vertical
        contentView.alignment = .leading
        for view in [scroll, networkView, elementsView, consoleRow] as [NSView] {
            contentView.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentView.widthAnchor).isActive = true
        }
        addSubview(contentView)
        show(.overview)
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.contentTintColor = .secondaryLabelColor
        button.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
    }

    override func layout() {
        super.layout()
        let top = bounds.height - Self.barHeight
        let compact = bounds.width < 500
        let minimized = mode == .minimized
        let controls = [minimizeButton, maximizeButton, closeButton]
        let right = bounds.width - 6 - CGFloat(controls.count * 26)
        for (index, button) in controls.enumerated() {
            button.frame = NSRect(x: right + CGFloat(index * 26), y: top + 5, width: 26, height: 26)
        }
        status.isHidden = !minimized
        sections.isHidden = compact || minimized
        compactSections.isHidden = !compact || minimized
        refresh.isHidden = minimized || section == .network
        contentView.isHidden = minimized
        if minimized {
            status.frame = NSRect(x: 10, y: top, width: max(0, right - 16), height: Self.barHeight)
            return
        }
        let picker: NSControl = compact ? compactSections : sections
        picker.sizeToFit()
        picker.setFrameOrigin(NSPoint(x: 8, y: top + floor((Self.barHeight - picker.frame.height) / 2)))
        refresh.sizeToFit()
        refresh.setFrameOrigin(NSPoint(x: right - refresh.frame.width - 6,
                                       y: top + floor((Self.barHeight - refresh.frame.height) / 2)))
        contentView.frame = NSRect(x: 8, y: 8, width: max(0, bounds.width - 16), height: max(0, top - 8))
    }

    @objc func minimize() {
        setMode(mode == .minimized ? .docked : .minimized)
    }

    @objc func maximize() {
        setMode(mode == .maximized ? .docked : .maximized)
    }

    func restore() { setMode(.docked) }

    private func setMode(_ next: Mode) {
        guard next != mode else { return }
        let wasMinimized = mode == .minimized
        mode = next
        let minimized = next == .minimized
        let maximized = next == .maximized
        configure(minimizeButton, minimized ? "chevron.up" : "minus",
                  minimized ? "Restore Developer Tools" : "Minimize Developer Tools", #selector(minimize))
        configure(maximizeButton, maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  maximized ? "Restore Developer Tools" : "Maximize Developer Tools", #selector(maximize))
        needsLayout = true
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
        // Minimize changes presentation only. The recorder and Console stay
        // attached to the same web view, even across a reload.
        if minimized {
            elements.suspend()
            window?.makeFirstResponder(browser?.webView)
            return
        }
        if wasMinimized { changeSection() }
        if maximized, let responder = window?.firstResponder as? NSView, !responder.isDescendant(of: self) {
            window?.makeFirstResponder(section == .console ? editor : nil)
        }
    }

    @objc private func dismiss() {
        let parent = window
        close()
        parent?.makeFirstResponder(browser?.webView)
    }

    @objc private func chooseSection() {
        show(Section(rawValue: compactSections.indexOfSelectedItem) ?? .overview)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    func show(_ section: Section) {
        sections.selectedSegment = section.rawValue
        if mode == .minimized { restore() } else { changeSection() }
    }

    var section: Section { Section(rawValue: sections.selectedSegment) ?? .overview }

    @objc private func changeSection() {
        request += 1
        let console = section == .console
        if !console, editor.currentEditor() != nil {
            window?.makeFirstResponder(mode == .maximized ? nil : browser?.webView)
        }
        consoleRow.isHidden = !console
        scroll.isHidden = !console && section != .overview
        networkView.isHidden = section != .network
        elementsView.isHidden = section != .elements
        if section != .elements { elements.suspend() }
        compactSections.selectItem(at: sections.selectedSegment)
        needsLayout = true
        refresh.title = console ? "Clear" : "Refresh"
        if console {
            output.string = transcript
            run.isEnabled = true
            layoutSubtreeIfNeeded()
            window?.makeFirstResponder(editor)
        } else { refreshContent() }
    }

    @objc private func refreshContent() {
        switch section {
        case .overview: evaluate(Self.overview, console: false)
        case .elements: elements.refresh()
        case .network: break
        case .console:
            consoleCapture.clear()
            transcript = ""
            output.string = ""
        }
    }

    @objc private func runScript() {
        guard run.isEnabled, !editor.stringValue.isEmpty else { return }
        let source = editor.stringValue
        if source != history.last { history.append(source) }
        position = history.count
        draft = ""
        editor.stringValue = ""
        evaluate(source, console: true)
        window?.makeFirstResponder(editor)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText(), !history.isEmpty else { return false }
        let up = command == #selector(NSResponder.moveUp(_:))
        guard up || command == #selector(NSResponder.moveDown(_:)) else { return false }
        if position == history.count { draft = textView.string }
        position = max(0, min(history.count, position + (up ? -1 : 1)))
        textView.string = position == history.count ? draft : history[position]
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        return true
    }

    private func evaluate(_ source: String, console: Bool) {
        guard let browser else { return }
        request += 1
        let token = request
        if console { run.isEnabled = false }
        else { output.string = "Reading page…" }
        // Only a deliberate Run action uses the page's actual JS globals.
        browser.webView.evaluateJavaScript(source, in: nil, in: console ? .page : .defaultClient) {
            [weak self] result in
            guard let self, self.request == token else { return }
            let value: String
            switch result {
            case .success(let object):
                if let string = object as? String { value = string }
                else if JSONSerialization.isValidJSONObject(object),
                        let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
                    value = String(decoding: data, as: UTF8.self)
                } else { value = String(describing: object) }
            case .failure(let error):
                value = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
            }
            if console {
                self.run.isEnabled = true
                self.appendConsole("› " + source + "\n" + value + "\n\n")
            } else {
                self.output.string = value
                self.output.scrollToBeginningOfDocument(nil)
            }
        }
    }

    private func appendConsole(_ text: String) {
        transcript += text
        guard section == .console, mode != .minimized else { return }
        output.textStorage?.append(NSAttributedString(string: text, attributes: output.typingAttributes))
        output.scrollToEndOfDocument(nil)
    }

    private func resetDocument() {
        request += 1
        run.isEnabled = true
        appendConsole("\n— Navigation —\n")
        elements.clear()
    }

    func close() {
        request += 1
        network.close()
        history.removeAll()
        transcript = ""
        output.string = ""
        editor.abortEditing()
        editor.stringValue = ""
        onClose?()
        onClose = nil
    }

    private static let overview = #"""
    (() => {
      const nav = performance.getEntriesByType('navigation')[0];
      const ms = v => v > 0 ? Math.round(v) + ' ms' : '—';
      return [
        'Origin           ' + location.origin,
        'Title            ' + document.title,
        'Document         ' + document.contentType + ' · ' + document.characterSet,
        'Secure context   ' + window.isSecureContext,
        'Viewport         ' + innerWidth + ' × ' + innerHeight + ' @' + devicePixelRatio + 'x',
        'DOM elements     ' + document.getElementsByTagName('*').length,
        'Resources        ' + performance.getEntriesByType('resource').length,
        '',
        'First byte       ' + ms(nav?.responseStart),
        'DOM interactive  ' + ms(nav?.domInteractive),
        'DOMContentLoaded ' + ms(nav?.domContentLoadedEventEnd),
        'Load complete    ' + ms(nav?.loadEventEnd)
      ].join('\n');
    })()
    """#
}

private struct DeveloperStatus: View {
    let log: NetworkRecorder
    let restore: () -> Void

    var body: some View {
        Button(action: restore) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.up")
                Text("Developer Tools").fontWeight(.medium)
                Circle().fill(log.recording ? Color.red : Color.secondary).frame(width: 7, height: 7)
                Text(log.recording ? "\(log.entries.count) requests" : "Network paused")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .font(.system(size: 12)).lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Restore Developer Tools")
    }
}

extension WorkspaceWindowController {
    @objc func showDeveloperTools() {
        guard let browser = model.browser else { return }
        if let developerPanel {
            if developerPanel.mode == .minimized { developerPanel.restore() }
        } else {
            workspace.dock(DeveloperTools(browser: browser))
        }
    }

    @objc func showNetwork() {
        if developerPanel == nil { showDeveloperTools() }
        developerPanel?.show(.network)
    }

    @objc func reloadOrigin() { model.browser?.webView.reloadFromOrigin() }
}
