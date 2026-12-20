import SwiftUI
import WebKit

/// The isolated world owns the node references. An element's identity survives
/// insertions and sorting, and an edit never targets a reused list position.
@MainActor @Observable
final class ElementInspector {
    struct Node: Decodable, Identifiable {
        let id: Int
        let depth: Int
        let label: String
    }
    enum Edit: String { case html, css }
    private struct Update: Decodable {
        let nodes: [Node]?
        let selected: Int?
        let markup: String?
        let styles: String
        let inline: String
    }
    private weak var browser: BrowserSession?
    @ObservationIgnored private var worker: Task<Void, Never>?
    private let key = UUID().uuidString
    private var revision = 0
    private var query = "*"
    private var inline = ""
    var selector = ""
    private(set) var selection: Int?
    private(set) var rows: [Node] = []
    private(set) var summary = ""
    private(set) var markup = ""
    private(set) var styles = ""
    private(set) var editing: Edit?
    var draft = ""

    init(_ browser: BrowserSession) { self.browser = browser }

    func suspend() {
        revision += 1
        worker?.cancel()
        worker = nil
    }

    func clear() {
        suspend()
        browser?.webView.callAsyncJavaScript("window[key]?.close()", arguments: ["key": key],
                                            in: nil, in: .defaultClient, completionHandler: nil)
        selection = nil
        rows = []
        markup = ""
        styles = ""
        inline = ""
        summary = ""
        selector = ""
        query = "*"
        editing = nil
        draft = ""
    }

    func refresh() {
        guard editing == nil else { return }
        let css = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        query = css.isEmpty ? "*" : css
        summary = "Reading DOM…"
        observe()
    }

    func inspect(_ id: Int?) {
        guard let id, selection != id, editing == nil else { return }
        selection = id
        markup = ""
        styles = ""
        observe()
    }

    private func observe() {
        revision += 1
        let token = revision
        worker?.cancel()
        worker = Task { [weak self] in
            var force = true
            while !Task.isCancelled {
                guard await self?.read(token, force: force) == true else { return }
                force = false
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    private func read(_ token: Int, force: Bool) async -> Bool {
        guard token == revision, let view = browser?.webView else { return false }
        do {
            let result = try await view.callAsyncJavaScript(Self.readDOM, arguments: [
                "key": key, "selector": query, "selected": selection ?? -1, "force": force
            ], in: nil, contentWorld: .defaultClient)
            guard revision == token else { return false }
            guard let json = result as? String else { return true }
            let update = try JSONDecoder().decode(Update.self, from: Data(json.utf8))
            if let nodes = update.nodes { rows = nodes }
            selection = update.selected
            if let html = update.markup { markup = html }
            styles = update.styles
            inline = update.inline
            summary = "\(rows.count) elements"
            return true
        } catch {
            if revision == token {
                selection = nil
                rows = []
                markup = ""
                styles = ""
                summary = "Could not read the DOM. Check the CSS selector."
            }
            return false
        }
    }

    func edit(_ kind: Edit) {
        guard selection != nil else { return }
        revision += 1
        worker?.cancel()
        editing = kind
        draft = kind == .html ? markup : inline
    }

    func cancel() {
        editing = nil
        draft = ""
        observe()
    }

    func apply() {
        guard let selection, let editing else { return }
        revision += 1
        let token = revision
        browser?.webView.callAsyncJavaScript("return window[key]?.edit(selected, kind, value)", arguments: [
            "key": key, "selected": selection, "kind": editing.rawValue, "value": draft
        ], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, revision == token else { return }
            if (try? result.get() as? Bool) == true { cancel() }
            else { summary = "Edit failed. Check the markup or reselect the element." }
        }
    }

    private static let readDOM = #"""
    if (!window[key]) {
        const ids = new WeakMap(), matches = new Map();
        let serial = 0, dirty = true, previousStyles, previousID;
        const observer = new MutationObserver(() => { dirty = true; });
        observer.observe(document, {subtree:true, childList:true, attributes:true, characterData:true});
        function close() {
            observer.disconnect();
            matches.clear();
            removeEventListener('pagehide', close);
            delete window[key];
        }
        function list(selector) {
            const nodes = [], depths = new WeakMap();
            matches.clear();
            for (const node of document.querySelectorAll(selector)) {
                if (!ids.has(node)) ids.set(node, ++serial);
                const id = ids.get(node);
                matches.set(id, node);
                const depth = (depths.get(node.parentElement) ?? -1) + 1;
                depths.set(node, depth);
                const label = node.localName + (node.id ? '#' + node.id : '')
                    + Array.from(node.classList, name => '.' + name).join('');
                nodes.push({id, depth, label});
            }
            return nodes;
        }
        function read(selector, selected, force) {
            const changed = dirty || force;
            const nodes = changed ? list(selector) : undefined;
            dirty = false;
            if (!matches.has(selected)) selected = matches.keys().next().value;
            const node = matches.get(selected);
            if (!node) return changed ? {nodes, markup:'', styles:'', inline:''} : null;
            const rect = node.getBoundingClientRect(), computed = getComputedStyle(node);
            const box = [rect.x, rect.y, rect.width, rect.height].map(n => Math.round(n * 10) / 10 + 'px');
            const values = Array.from(computed).sort().map(p => p + ': ' + computed.getPropertyValue(p));
            const styles = 'x: '+box[0]+'   y: '+box[1]+'   '+box[2]+' × '+box[3]+'\n\n'+values.join('\n');
            if (!changed && selected === previousID && styles === previousStyles) return null;
            const markup = changed || selected !== previousID ? node.outerHTML : undefined;
            previousID = selected;
            previousStyles = styles;
            return {nodes, selected, markup, styles, inline:node.getAttribute('style') || ''};
        }
        function edit(id, kind, value) {
            const node = matches.get(id);
            if (!node?.isConnected) return false;
            if (kind === 'css') node.setAttribute('style', value);
            else {
                const parent = node.parentElement, previous = node.previousElementSibling, next = node.nextElementSibling;
                node.outerHTML = value;
                const replacement = previous ? previous.nextElementSibling : parent?.firstElementChild;
                if (replacement && replacement !== next) ids.set(replacement, id);
            }
            dirty = true;
            return true;
        }
        window[key] = {close, read, edit};
        addEventListener('pagehide', close, {once:true});
    }
    const update = window[key].read(selector, selected, force);
    return update ? JSON.stringify(update) : null;
    """#
}

struct ElementsView: View {
    @Bindable var inspector: ElementInspector
    @State private var showStyles = true
    @State private var filter = ""

    var body: some View {
        VStack {
            HStack {
                TextField("CSS selector, e.g. main > article", text: $inspector.selector)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { inspector.refresh() }
                Button("Find") { inspector.refresh() }
                Text(inspector.summary).foregroundStyle(.secondary)
            }.disabled(inspector.editing != nil)
            GeometryReader { area in
                if area.size.width < 560 {
                    VSplitView {
                        tree.frame(minHeight: 40)
                        details.frame(minHeight: 85)
                    }
                } else {
                    HSplitView {
                        tree.frame(minWidth: 230, idealWidth: 320)
                        details.frame(minWidth: 320)
                    }
                }
            }
            .font(.system(size: 12, design: .monospaced))
        }
    }

    private var tree: some View {
        List(inspector.rows, selection: Binding(get: { inspector.selection }, set: { inspector.inspect($0) })) { row in
            Text(verbatim: row.label).lineLimit(1).padding(.leading, CGFloat(row.depth * 10))
                .help(row.label)
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .disabled(inspector.editing != nil)
    }

    private var details: some View {
        VStack(alignment: .leading) {
            if let editing = inspector.editing {
                HStack {
                    Text(editing == .html ? "Edit outer HTML" : "Edit inline CSS")
                    Spacer()
                    Button("Cancel") { inspector.cancel() }
                    Button("Apply") { inspector.apply() }.keyboardShortcut(.return, modifiers: .command)
                }
                TextEditor(text: $inspector.draft).autocorrectionDisabled()
            } else {
                HStack {
                    Picker("Details", selection: $showStyles) {
                        Text("Computed").tag(true)
                        Text("HTML").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer()
                    Button(showStyles ? "Edit Inline CSS…" : "Edit HTML…") {
                        inspector.edit(showStyles ? .css : .html)
                    }.disabled(inspector.selection == nil)
                }
                if showStyles { TextField("Filter properties", text: $filter).textFieldStyle(.roundedBorder) }
                ScrollView {
                    Text(verbatim: showStyles ? filteredStyles : inspector.markup)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.id(inspector.selection)
            }
        }
        .padding(8)
    }

    private var filteredStyles: String {
        if filter.isEmpty { return inspector.styles }
        return inspector.styles.components(separatedBy: "\n")
            .filter { $0.localizedCaseInsensitiveContains(filter) }.joined(separator: "\n")
    }
}
