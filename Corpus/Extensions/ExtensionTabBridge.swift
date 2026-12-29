import Foundation

/// Alloy panes have real Chromium tab IDs, but they aren't in a Chrome window's
/// tab strip. CefBrowser.GetIdentifier() is a different number. Ask Chromium
/// for the sender's ID from a top-frame isolated world, never from page JS.
enum ExtensionTabBridge {
    static func prepare(root: URL) throws -> URL {
        let directory = root.appendingPathComponent("CorpusExtensions/TabBridge", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let manifest = """
        {"manifest_version":3,"name":"CorpusLab tab adapter","version":"1",
         "background":{"service_worker":"worker.js"},
         "content_scripts":[{"matches":["http://*/*","https://*/*"],"js":["tab.js"],"run_at":"document_start"}]}
        """
        // No tabs, storage or network permissions. No DOM access, external
        // messages, or page data. Only the toolbar action triggers the lookup.
        let tab = "globalThis.corpusTabID = () => chrome.runtime.sendMessage('tab');"
        let worker = """
        chrome.runtime.onMessage.addListener((message, sender, reply) => {
            if (message === 'tab' && sender.frameId === 0 && sender.tab && !sender.tab.incognito)
                reply(sender.tab.id);
        });
        """
        for (file, text) in [("manifest.json", manifest), ("tab.js", tab), ("worker.js", worker)] {
            try Data(text.utf8).write(to: directory.appendingPathComponent(file), options: .withoutOverwriting)
        }
        return directory
    }
}

extension BrowserView {
    /// Runtime.enable reports existing contexts before its reply. Limit the
    /// subscription to that snapshot; use the unique ID across process swaps.
    func resolveExtensionTab(bridge: String, completion: @escaping (Int32?) -> Void) {
        guard url?.isWebAddress == true, scriptContextCreated == nil else { return completion(nil) }
        var world: String?
        scriptContextCreated = { data in
            guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let context = event["context"] as? [String: Any],
                  context["origin"] as? String == "chrome-extension://\(bridge)",
                  let aux = context["auxData"] as? [String: Any], aux["type"] as? String == "isolated"
            else { return }
            world = context["uniqueId"] as? String
        }
        command("Runtime.enable") { [weak self] result in
            guard let self else { return }
            scriptContextCreated = nil
            command("Runtime.disable")
            guard case .success = result, let world else { return completion(nil) }
            command("Runtime.evaluate", [
                "uniqueContextId": world, "expression": "globalThis.corpusTabID()",
                "returnByValue": true, "awaitPromise": true
            ]) { result in
                let value = (try? result.get())?["result"] as? [String: Any]
                completion(value?["value"] as? Int32)
            }
        }
    }
}
