import SwiftUI
import WebKit

/// Snapshot only. Never edit the page or retain live DOM references between
/// documents. CSS selectors go through WebKit arguments, not string evaluation.
@MainActor @Observable
final class ElementInspector {
    struct Node: Decodable, Identifiable {
        let id: Int
        let depth: Int
        let label: String
    }
    private struct ResultList: Decodable {
        let nodes: [Node]
        let count: Int
    }
    private weak var browser: BrowserSession?
    private var revision = 0
    var selector = ""
    var selection: Int?
    private(set) var rows: [Node] = []
    private(set) var summary = ""
    private(set) var markup = ""
    private(set) var styles = ""

    init(_ browser: BrowserSession) { self.browser = browser }

    func clear() {
        revision += 1
        selection = nil
        rows = []
        markup = ""
        styles = ""
        summary = ""
        selector = ""
        query = "*"
    }

    private var query = "*"
    func refresh() {
        revision += 1
        let token = revision
        let css = selector.trimmingCharacters(in: .whitespacesAndNewlines)
        query = css.isEmpty ? "*" : css
        summary = "Reading DOM…"
        selection = nil
        markup = ""
        styles = ""
        rows = []
        browser?.webView.callAsyncJavaScript(Self.list, arguments: ["selector": query], in: nil, in: .defaultClient) {
            [weak self] result in
            guard let self, revision == token else { return }
            guard let json = try? result.get() as? String,
                  let list = try? JSONDecoder().decode(ResultList.self, from: Data(json.utf8)) else {
                summary = "Could not read the DOM. Check the CSS selector."
                return
            }
            rows = list.nodes
            summary = "\(rows.count) of \(list.count) elements"
            inspect(rows.first?.id)
        }
    }

    func inspect(_ index: Int?) {
        guard selection != index else { return }
        revision += 1
        let token = revision
        selection = index
        markup = ""
        styles = ""
        guard let index, rows.indices.contains(index) else { return }
        browser?.webView.callAsyncJavaScript(Self.details, arguments: ["selector": query, "index": index],
                                             in: nil, in: .defaultClient) { [weak self] result in
            guard let self, revision == token else { return }
            guard let info = try? result.get() as? [String: String], info["label"] == rows[index].label else {
                markup = "The page changed. Refresh the element list."
                return
            }
            markup = info["markup"] ?? ""
            styles = info["styles"] ?? ""
        }
    }

    private static let label = #"""
    function label(node) {
        const id = node.id ? "#" + node.id : "";
        const classes = Array.from(node.classList).slice(0, 5).map(c => "." + c).join("");
        return (node.localName + id + classes).slice(0, 200);
    }
    """#

    private static let list = label + #"""

    const matches = document.querySelectorAll(selector), nodes = [];
    for (let id = 0; id < Math.min(1000, matches.length); id++) {
        const node = matches[id];
        let depth = 0;
        if (selector === "*") for (let p = node.parentElement; p && depth < 16; p = p.parentElement) depth++;
        nodes.push({id, depth, label:label(node)});
    }
    return JSON.stringify({nodes, count:matches.length});
    """#

    private static let details = label + #"""

    const node = document.querySelectorAll(selector)[index];
    if (!node) return null;
    const rect = node.getBoundingClientRect(), computed = getComputedStyle(node);
    const box = [rect.x, rect.y, rect.width, rect.height].map(n => Math.round(n * 10) / 10 + 'px');
    const props = ['display','position','box-sizing','margin','border','padding','width','height',
        'overflow','visibility','opacity','color','background-color','font','line-height','z-index',
        'flex','grid-template-columns','transform','pointer-events'];
    const values = props.map(p => p + ': ' + computed.getPropertyValue(p).slice(0, 512));
    return {label:label(node), markup:node.outerHTML.slice(0, 50000),
            styles:'x: '+box[0]+'   y: '+box[1]+'   '+box[2]+' × '+box[3]+'\n\n'+values.join('\n')};
    """#
}

struct ElementsView: View {
    @Bindable var inspector: ElementInspector
    @State private var showStyles = true

    var body: some View {
        VStack {
            HStack {
                TextField("CSS selector, e.g. main > article", text: $inspector.selector)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { inspector.refresh() }
                Button("Find") { inspector.refresh() }
                Text(inspector.summary).foregroundStyle(.secondary)
            }
            HSplitView {
                List(inspector.rows, selection: Binding(get: { inspector.selection }, set: { inspector.inspect($0) })) { row in
                    Text(verbatim: row.label).lineLimit(1).padding(.leading, CGFloat(row.depth * 10))
                        .help(row.label)
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minWidth: 230, idealWidth: 320)
                VStack(alignment: .leading) {
                    Picker("Details", selection: $showStyles) {
                        Text("Computed").tag(true)
                        Text("HTML").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    ScrollView {
                        Text(verbatim: showStyles ? inspector.styles : inspector.markup)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.id(inspector.selection)
                }
                .padding(8)
                .frame(minWidth: 320)
            }
            .font(.system(size: 12, design: .monospaced))
        }
    }
}
