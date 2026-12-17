import AppKit
import SwiftUI
import WebKit

/// Bound to one live browser pane, never to the profile's shared script controller.
final class DeveloperTools: NSPanel, NSTextFieldDelegate {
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
    private let capture = NSButton(checkboxWithTitle: "Capture Console", target: nil, action: nil)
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
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 650),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "Developer Tools · " + (browser.webView.url?.host ?? "Page")
        minSize = NSSize(width: 825, height: 490)
        networkView.sizingOptions = []
        elementsView.sizingOptions = []
        network.onDocumentChange = { [weak self] in self?.resetDocument() }
        network.onDocumentReady = { [weak self] in
            guard let self else { return }
            self.title = "Developer Tools · " + (self.browser?.webView.url?.host ?? "Page")
            if self.section == .overview || self.section == .elements { self.refreshContent() }
        }
        network.onErrors = { [weak self] errors in
            self?.appendConsole(errors.map { "Error: " + $0 }.joined(separator: "\n") + "\n")
        }
        isReleasedWhenClosed = false
        sections.target = self
        sections.action = #selector(changeSection)
        refresh.target = self
        refresh.action = #selector(refreshContent)
        capture.target = self
        capture.action = #selector(toggleCapture)
        capture.toolTip = "Wrap console methods for this document. Messages may include sensitive data."
        let header = NSStackView(views: [sections, NSView(), capture, refresh])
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
        let views: [NSView] = [header, scroll, networkView, elementsView, consoleRow]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
        }
        contentView = stack
        center()
        show(.overview)
    }

    func show(_ section: Section) {
        sections.selectedSegment = section.rawValue
        changeSection()
    }

    var section: Section { Section(rawValue: sections.selectedSegment) ?? .overview }

    @objc private func changeSection() {
        request += 1
        let console = section == .console
        consoleRow.isHidden = !console
        capture.isHidden = !console
        scroll.isHidden = !console && section != .overview
        networkView.isHidden = section != .network
        elementsView.isHidden = section != .elements
        refresh.isHidden = section == .network
        refresh.title = console ? "Clear" : "Refresh"
        if console {
            output.string = transcript
            run.isEnabled = true
            makeFirstResponder(editor)
        } else { refreshContent() }
    }

    @objc private func refreshContent() {
        switch section {
        case .overview: evaluate(Self.overview, console: false)
        case .elements: elements.refresh()
        case .network: break
        case .console:
            clearConsole()
            if capture.state == .on { captureConsole(true) }
        }
    }

    @objc private func toggleCapture() {
        captureConsole(capture.state == .on)
    }

    func captureConsole(_ enabled: Bool) {
        capture.state = enabled ? .on : .off
        guard enabled, let browser else { consoleCapture.stop(); return }
        consoleCapture.start(on: browser.webView) { [weak self] text in self?.appendConsole(text) }
    }

    @objc private func runScript() {
        guard run.isEnabled, !editor.stringValue.isEmpty else { return }
        let source = editor.stringValue
        if source != history.last, source.utf8.count <= 16_384 {
            history.append(source)
            if history.count > 100 { history.removeFirst() }
        }
        position = history.count
        draft = ""
        editor.stringValue = ""
        evaluate(source, console: true)
        makeFirstResponder(editor)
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
                self.output.string = String(value.prefix(500_000))
                self.output.scrollToBeginningOfDocument(nil)
            }
        }
    }

    private func appendConsole(_ text: String) {
        transcript = String((transcript + text).suffix(200_000))
        guard section == .console else { return }
        output.string = transcript
        output.scrollToEndOfDocument(nil)
    }

    private func clearConsole() {
        request += 1
        transcript = ""
        history.removeAll()
        position = 0
        draft = ""
        output.string = ""
        editor.abortEditing()
        editor.stringValue = ""
        run.isEnabled = true
    }

    private func resetDocument() {
        captureConsole(false)
        clearConsole()
        elements.clear()
        title = "Developer Tools"
    }

    override func close() {
        network.close()
        resetDocument()
        super.close()
    }

    private static let overview = #"""
    (() => {
      const nav = performance.getEntriesByType('navigation')[0];
      const ms = v => v > 0 ? Math.round(v) + ' ms' : '—';
      return [
        'Origin           ' + location.origin,
        'Title            ' + document.title.slice(0, 512),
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

extension WorkspaceWindowController {
    @objc func showDeveloperTools() {
        guard let browser = model.browser else { return }
        if developerPanel?.isVisible != true {
            developerPanel?.close()
            developerPanel = DeveloperTools(browser: browser)
        }
        developerPanel?.makeKeyAndOrderFront(nil)
    }

    @objc func showNetwork() {
        showDeveloperTools()
        developerPanel?.show(.network)
    }

    @objc func reloadOrigin() { model.browser?.webView.reloadFromOrigin() }
}
