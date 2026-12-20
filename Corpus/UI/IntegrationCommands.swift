import AppKit
import WebKit

enum TerminalLinks {
    /// Suggest loopback origins only, never auto-load anything from PTY output.
    static func localServers(in text: String) -> [URL] {
        let pattern = #"(?<![\w.:@/-])(?:https?://)?(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):[0-9]{1,5}(?![\w.@:-])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text.lowercased() as NSString
        var urls: [URL] = []
        for match in regex.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
            guard let url = Address.webURL(source.substring(with: match.range)), let port = url.port, (1...65535).contains(port),
                  !urls.contains(url) else { continue }
            urls.append(url)
            if urls.count == 20 { break }
        }
        return urls
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func curl(for url: URL) -> String {
        "curl --globoff -- " + quote(url.absoluteString)
    }

    static func curl(for row: NetworkEntry) -> String {
        var command = "curl --globoff"
        if row.method == "HEAD" { command += " --head" }
        else if let method = row.method { command += " --request " + quote(method) }
        for name in row.requestHeaders.keys.sorted() {
            // curl interprets an -H argument starting with @ as a local file.
            guard !name.hasPrefix("@"), !name.contains(where: \.isNewline) else { continue }
            for value in (row.requestHeaders[name] ?? "").components(separatedBy: "\n") {
                command += " --header " + quote(value.isEmpty ? name + ";" : name + ": " + value)
            }
        }
        if let payload = row.payload {
            if row.payloadEncoding == "base64" || payload.contains("\0") {
                let encoded = row.payloadEncoding == "base64" ? payload : Data(payload.utf8).base64EncodedString()
                command = "printf '%s' " + quote(encoded) + " | base64 -D | " + command + " --data-binary @-"
            } else {
                // --data-raw sends a leading @ literally, never as a file name.
                command += " --data-raw " + quote(payload)
            }
        }
        return command + " -- " + quote(row.url.absoluteString)
    }
}

extension WorkspaceWindowController {
    @objc func openSelectionBeside() {
        guard let text = model.terminal?.text(selectionOnly: true)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = Address.webURL(text) else { NSSound.beep(); return }
        model.openPane(.browser(url), beside: .right)
    }

    @objc func openLocalServer() {
        guard let terminal = model.terminal else { return }
        let servers = TerminalLinks.localServers(in: terminal.text(selectionOnly: false) ?? "")
        let alert = NSAlert()
        alert.messageText = "Open Local Server Beside Terminal"
        alert.informativeText = servers.isEmpty ? "Enter the address of a loopback server." :
            "Choose a server from the visible terminal output, or enter another loopback address."
        let address = NSComboBox(frame: NSRect(x: 0, y: 0, width: 360, height: 26))
        address.addItems(withObjectValues: servers.map(\.absoluteString))
        address.stringValue = servers.first?.absoluteString ?? "http://localhost:3000"
        alert.accessoryView = address
        alert.window.initialFirstResponder = address
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, model.terminal === terminal else { return }
        guard let url = Address.webURL(address.stringValue), let host = url.host?.lowercased(),
              BrowserPrompts.isLoopback(host) || host == "0.0.0.0" else { NSSound.beep(); return }
        model.openPane(.browser(url), beside: .right)
    }

    @objc func copyAsCurl() {
        guard let url = model.browser?.webView.url, url.isWebAddress else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TerminalLinks.curl(for: url), forType: .string)
    }
}
