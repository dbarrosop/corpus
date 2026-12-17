import WebKit

/// Explicit, document-scoped console capture. No serialization of objects:
/// reading getters, toString or toJSON could itself change the application.
@MainActor
final class ConsoleCapture {
    private weak var view: WKWebView?
    private var worker: Task<Void, Never>?
    private var key: String?

    func start(on view: WKWebView, receive: @escaping @MainActor (String) -> Void) {
        stop()
        self.view = view
        let key = UUID().uuidString
        self.key = key
        view.callAsyncJavaScript(Self.install, arguments: ["key": key], in: nil, in: .page, completionHandler: nil)
        worker = Task { [weak self, weak view] in
            while !Task.isCancelled {
                guard let view, self?.key == key else { return }
                let result = try? await view.callAsyncJavaScript("return window[key]?.drain()",
                                                                arguments: ["key": key], in: nil, contentWorld: .page)
                guard self?.key == key else { return }
                guard let text = result as? String else {
                    receive("Console capture unavailable in this document.\n")
                    self?.stop()
                    return
                }
                if !text.isEmpty { receive(String(text.prefix(100_000))) }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        if let key {
            view?.callAsyncJavaScript("window[key]?.close()", arguments: ["key": key],
                                      in: nil, in: .page, completionHandler: nil)
        }
        key = nil
        view = nil
    }

    private static let install = #"""
    const methods = ["log", "info", "warn", "error", "debug"];
    const target = window.console;
    const queue = [], restore = [];
    let active = true;
    function format(value) {
        if (value === null) return "null";
        if (typeof value === "object" || typeof value === "function") return "[" + typeof value + "]";
        return String(value).slice(0, 2048);
    }
    function close() {
        active = false;
        for (const undo of restore) undo();
        queue.length = 0;
        removeEventListener("pagehide", close);
        delete window[key];
    }
    Object.defineProperty(window, key, {configurable:true, value:{
        close, drain() { return queue.splice(0).join(""); }
    }});
    addEventListener("pagehide", close, {once:true});
    for (const name of methods) {
        const original = target[name];
        if (typeof original !== "function") continue;
        const wrapped = function(...args) {
            if (active) {
                try {
                    const text = args.slice(0, 16).map(format).join(" ").slice(0, 4096);
                    queue.push("[" + name + "] " + text + "\n");
                    if (queue.length > 100) queue.shift();
                } catch {}
            }
            return original.apply(this, args);
        };
        restore.push(() => { if (target[name] === wrapped) target[name] = original; });
        target[name] = wrapped;
    }
    """#
}
