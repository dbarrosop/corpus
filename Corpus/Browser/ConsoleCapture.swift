import Foundation

/// CDP applies a document-start script to every frame. Keep the probes in
/// the inspected top page, and remove only the registration we created.
@MainActor
final class DeveloperScript {
    private weak var view: BrowserView?
    private var identifier: String?

    init(in view: BrowserView, key: String, body: String, onFailure: @escaping @MainActor () -> Void) {
        self.view = view
        let source = "if (window === window.top) { (key => {\n\(body)\n})('\(key)'); }"
        view.registerDocumentScript(source) { [weak self, weak view] result in
            guard let identifier = (try? result.get())?["identifier"] as? String else {
                if self?.view != nil { onFailure() }
                return
            }
            // Pause or close can race the registration reply.
            if let self, self.view != nil { self.identifier = identifier }
            else { view?.command("Page.removeScriptToEvaluateOnNewDocument", ["identifier": identifier]) }
        }
    }

    func remove() {
        if let identifier {
            view?.command("Page.removeScriptToEvaluateOnNewDocument", ["identifier": identifier])
        }
        view = nil
    }
}

/// Installed only in the inspected pane, independently of Network's Pause.
@MainActor
final class ConsoleCapture {
    private weak var view: BrowserView?
    private var worker: Task<Void, Never>?
    private let key = UUID().uuidString
    private var script: DeveloperScript?
    private var revision = 0

    func start(on view: BrowserView, receive: @escaping @MainActor (String) -> Void) {
        self.view = view
        script = DeveloperScript(in: view, key: key, body: Self.install) {
            receive("[warning] Could not capture console messages at document start.\n")
        }
        attach()
        worker = Task { [weak self, weak view, key] in
            while !Task.isCancelled {
                guard let view, let revision = self?.revision else { return }
                let result = try? await view.callAsyncJavaScript("return window[key]?.drain()",
                                                                arguments: ["key": key], in: nil, contentWorld: .page)
                if revision == self?.revision, let text = result as? String, !text.isEmpty { receive(text) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func attach() {
        // Already-loaded documents and back/forward cache restorations don't
        // run a newly registered document-start script.
        view?.callAsyncJavaScript(Self.install, arguments: ["key": key], in: nil, in: .page, completionHandler: nil)
    }

    func clear() {
        revision += 1
        view?.callAsyncJavaScript("window[key]?.clear()", arguments: ["key": key], in: nil, in: .page, completionHandler: nil)
    }

    func stop() {
        revision += 1
        worker?.cancel()
        worker = nil
        script?.remove()
        view?.callAsyncJavaScript("window[key]?.close()", arguments: ["key": key], in: nil, in: .page, completionHandler: nil)
        script = nil
        view = nil
    }

    private static let install = #"""
    if (window[key]) return;
    const target = window.console;
    const queue = [], restore = [], timers = new Map(), counters = new Map();
    let active = true;
    // Snapshot own properties without invoking application getters or toJSON.
    function format(value, seen = new WeakSet(), nested = false) {
        if (typeof value === 'string') return nested ? JSON.stringify(value) : value;
        if (typeof value === 'bigint') return value + 'n';
        if (typeof value === 'function') return Function.prototype.toString.call(value);
        if (value === null || typeof value !== 'object') return String(value);
        if (seen.has(value)) return '[Circular]';
        seen.add(value);
        try {
            const child = v => format(v, seen, true);
            if (value instanceof Element) return value.outerHTML;
            if (value instanceof Date) return Date.prototype.toString.call(value);
            if (value instanceof Map) return 'Map ' + child(Array.from(Map.prototype.entries.call(value)));
            if (value instanceof Set) return 'Set ' + child(Array.from(Set.prototype.values.call(value)));
            const desc = Object.getOwnPropertyDescriptors(value);
            const array = Array.isArray(value);
            const fields = [];
            for (const name of Reflect.ownKeys(desc)) {
                if (array && name === 'length') continue;
                const field = desc[name];
                const text = 'value' in field ? child(field.value) : '[Accessor]';
                fields.push(array && /^\d+$/.test(String(name)) ? text : JSON.stringify(String(name)) + ': ' + text);
            }
            return (array ? '[' : '{') + fields.join(', ') + (array ? ']' : '}');
        } catch { return '[Unable to inspect]'; }
        finally { seen.delete(value); }
    }
    function report(event) {
        if (!event.isTrusted) return;
        const detail = event.type === 'error' ? event.message + ' ' + event.filename + ':' + event.lineno + ':' + event.colno
                                              : 'Unhandled promise rejection: ' + format(event.reason);
        queue.push('[error] ' + detail + '\n');
    }
    function close() {
        active = false;
        for (const undo of restore) undo();
        queue.length = 0;
        removeEventListener('error', report);
        removeEventListener('unhandledrejection', report);
        removeEventListener('pagehide', close);
        delete window[key];
    }
    Object.defineProperty(window, key, {configurable:true, value:{
        close, clear() { queue.length = 0; }, drain() { return queue.splice(0).join(''); }
    }});
    addEventListener('pagehide', close, {once:true});
    addEventListener('error', report);
    addEventListener('unhandledrejection', report);
    function record(name, args) {
        if (name === 'assert' && args.shift()) return;
        const label = args.length && (name.startsWith('time') || name.startsWith('count')) ? format(args[0]) : 'default';
        if (name === 'time') { timers.set(label, performance.now()); return; }
        if (name === 'countReset') { counters.delete(label); return; }
        let text = args.map(arg => format(arg)).join(' ');
        if (name === 'count') {
            counters.set(label, (counters.get(label) || 0) + 1);
            text = label + ': ' + counters.get(label);
        } else if (name === 'timeLog' || name === 'timeEnd') {
            if (timers.has(label)) text += ': ' + (performance.now() - timers.get(label)) + ' ms';
            if (name === 'timeEnd') timers.delete(label);
        } else if (name === 'trace') text += '\n' + new Error().stack;
        queue.push('[' + name + '] ' + text + '\n');
    }
    for (const name of ['log','info','warn','error','debug','trace','assert','dir','dirxml','table',
                        'group','groupCollapsed','groupEnd','count','countReset','time','timeLog','timeEnd','clear']) {
        const original = target[name];
        if (typeof original !== 'function') continue;
        const wrapped = function(...args) {
            const result = original.apply(this, args);
            if (active) { try { record(name, args); } catch {} }
            return result;
        };
        restore.push(() => { if (target[name] === wrapped) target[name] = original; });
        target[name] = wrapped;
    }
    """#
}
