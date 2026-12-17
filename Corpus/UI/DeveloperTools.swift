import AppKit
import WebKit

/// Diagnostics are pull-only. No injected scripts, native message handlers,
/// private inspector selectors or persistent console history.
final class DeveloperTools: NSPanel {
    enum Section: Int { case overview, resources, console }
    private weak var browser: BrowserSession?
    private let sections = NSSegmentedControl(labels: ["Overview", "Resources", "Console"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let refresh = NSButton(title: "Refresh", target: nil, action: nil)
    private let output = NSTextView()
    private let editor = NSTextField()
    private let run = NSButton(title: "Run", target: nil, action: nil)
    private let consoleRow = NSStackView()
    private var transcript = ""
    private var request = 0
    var text: String { output.string }

    init(browser: BrowserSession) {
        self.browser = browser
        super.init(contentRect: NSRect(x: 0, y: 0, width: 820, height: 480),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "Developer Tools · " + (browser.webView.url?.host ?? "Page")
        minSize = NSSize(width: 520, height: 260)
        isReleasedWhenClosed = false
        sections.target = self
        sections.action = #selector(changeSection)
        refresh.target = self
        refresh.action = #selector(refreshContent)
        let header = NSStackView(views: [sections, NSView(), refresh])
        let scroll = NSScrollView()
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
        editor.cell?.isScrollable = true
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        run.target = self
        run.action = #selector(runScript)
        consoleRow.addArrangedSubview(editor)
        consoleRow.addArrangedSubview(run)
        let stack = NSStackView(views: [header, scroll, consoleRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        for view in [header, scroll, consoleRow] {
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

    @objc private func changeSection() {
        request += 1
        let console = sections.selectedSegment == Section.console.rawValue
        consoleRow.isHidden = !console
        refresh.title = console ? "Clear" : "Refresh"
        if console {
            output.string = transcript
            run.isEnabled = true
            makeFirstResponder(editor)
        } else { refreshContent() }
    }

    @objc private func refreshContent() {
        switch Section(rawValue: sections.selectedSegment) {
        case .overview: evaluate(Self.overview, console: false)
        case .resources: evaluate(Self.resources, console: false)
        default:
            request += 1
            transcript = ""
            output.string = ""
            run.isEnabled = true
        }
    }

    @objc private func runScript() {
        guard run.isEnabled, !editor.stringValue.isEmpty else { return }
        evaluate(editor.stringValue, console: true)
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
                self.transcript = String((self.transcript + "› " + source + "\n" + value + "\n\n").suffix(200_000))
                self.output.string = self.transcript
                self.output.scrollToEndOfDocument(nil)
            } else {
                self.output.string = String(value.prefix(500_000))
                self.output.scrollToBeginningOfDocument(nil)
            }
        }
    }

    override func close() {
        request += 1
        transcript = ""
        output.string = ""
        editor.stringValue = ""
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

    private static let resources = #"""
    (() => {
      const entries = performance.getEntriesByType('resource').slice(-500);
      const rows = entries.map(e => {
        const url = new URL(e.name, location.href);
        const path = /^https?:$/.test(url.protocol) ? url.origin + url.pathname : url.protocol;
        return [e.initiatorType.padEnd(10), String(e.responseStatus || '—').padStart(6),
                Math.round(e.duration).toString().padStart(8), String(e.transferSize || '—').padStart(10),
                path.slice(0, 800)].join('  ');
      });
      return ['Resource Timing · last ' + rows.length + ' entries · unavailable or zero values shown as —',
              '', 'Type        Status        ms       Bytes  URL', ...rows].join('\n');
    })()
    """#
}

extension WorkspaceWindowController {
    @objc func showDeveloperTools() {
        guard let browser = model.browser else { return }
        if developerPanel?.isVisible != true { developerPanel = DeveloperTools(browser: browser) }
        developerPanel?.makeKeyAndOrderFront(nil)
    }

    @objc func reloadOrigin() { model.browser?.webView.reloadFromOrigin() }
}
