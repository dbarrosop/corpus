import SwiftUI
import UniformTypeIdentifiers

struct NetworkView: View {
    @Bindable var log: NetworkRecorder
    @State private var selection: NetworkEntry.ID?
    @State private var sort = [KeyPathComparator(\NetworkEntry.start)]
    @State private var search = ""
    @State private var kind = "All"
    @State private var errorsOnly = false
    @State private var detail = "Headers"
    private let kinds = ["All", "Doc", "Fetch/XHR", "JS", "CSS", "Images", "Fonts", "Media", "Other"]

    var body: some View {
        let rows = log.entries.filter { $0.matches(search, kind: kind, errorsOnly: errorsOnly) }.sorted(using: sort)
        GeometryReader { area in
            let compact = area.size.width < 690
            let range = NetworkRange(rows)
            VStack(spacing: 0) {
                if compact { controls(rows).labelStyle(.iconOnly) }
                else { controls(rows) }
                Divider()
                HStack(spacing: 12) {
                    let picker = Picker("Type", selection: $kind) {
                        ForEach(kinds, id: \.self) { Text($0) }
                    }.labelsHidden()
                    if compact { picker.pickerStyle(.menu); Spacer() }
                    else { picker.pickerStyle(.segmented) }
                    Toggle("Errors only", isOn: $errorsOnly)
                }.padding(.vertical, 7)
                results(rows, range: range, size: area.size)
                Divider()
                HStack(spacing: 14) {
                    Text("\(rows.count) of \(log.entries.count) requests")
                    let sizes = rows.compactMap(\.timing?.transfer)
                    if !compact && !sizes.isEmpty {
                        Text("\(NetworkFormat.bytes(sizes.reduce(0, +))) transferred")
                            .help("Sum of transfer sizes exposed by WebKit")
                    }
                    if !compact && !rows.isEmpty { Text("Span: \(NetworkFormat.time(range.span))") }
                    Spacer()
                    Text(log.notice ?? (log.recording ? "— = not exposed" : "Recording paused"))
                        .foregroundStyle(.secondary)
                }.lineLimit(1).monospacedDigit().padding(.top, 6)
            }
        }
        .controlSize(.small)
        .font(.system(size: 12))
    }

    @ViewBuilder private func results(_ rows: [NetworkEntry], range: NetworkRange, size: CGSize) -> some View {
        let table = requests(rows, range)
        let selected = rows.first(where: { $0.id == selection })
        if size.width >= 800 && size.height < 440 {
            HSplitView {
                table.frame(minWidth: 350)
                if let selected {
                    details(selected).frame(minWidth: 330, idealWidth: 400)
                }
            }
        } else if size.height >= 270 {
            VSplitView {
                table.frame(minHeight: 75)
                if let selected {
                    details(selected).frame(minHeight: 90, idealHeight: min(235, size.height * 0.4))
                }
            }
        } else if let selected {
            details(selected)
        } else {
            table
        }
    }

    private func details(_ row: NetworkEntry) -> some View {
        RequestDetails(row: row, section: $detail, dismiss: { selection = nil })
    }

    private func export(_ rows: [NetworkEntry]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Network.har"
        if let type = UTType(filenameExtension: "har", conformingTo: .data) { panel.allowedContentTypes = [type] }
        panel.message = "Exports visible requests, including captured credentials and bodies."
        let sanitize = NSButton(checkboxWithTitle: "Omit queries, headers, cookies and bodies", target: nil, action: nil)
        sanitize.sizeToFit()
        panel.accessoryView = sanitize
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try NetworkArchive.data(rows, sanitized: sanitize.state == .on).write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }

    private func controls(_ rows: [NetworkEntry]) -> some View {
        HStack(spacing: 10) {
            Button { log.record(!log.recording) } label: {
                Label(log.recording ? "Pause" : "Record", systemImage: log.recording ? "pause.fill" : "record.circle")
                    .foregroundStyle(log.recording ? Color.red : Color.primary)
            }
            .help(log.recording ? "Pause recording" : "Resume recording")
            Button("Clear", systemImage: "trash") { log.clear(); selection = nil }
                .help("Clear network log")
            Button("Reload", systemImage: "arrow.clockwise") { log.reload() }
                .help("Reload from origin")
            Button("Export HAR", systemImage: "square.and.arrow.up") { export(rows) }
                .disabled(rows.isEmpty)
                .help("Export all captured details for the filtered list")
            Divider().frame(height: 15)
            Toggle("Preserve Log", isOn: $log.preserveLog)
                .help("Keep requests across navigations in this pane")
            Spacer()
            TextField("Filter URL, method, status", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 65, maxWidth: 245)
            if !search.isEmpty {
                Button("Clear filter", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.borderless)
        .padding(.bottom, 8)
    }

    private func requests(_ rows: [NetworkEntry], _ range: NetworkRange) -> some View {
        Table(rows, selection: $selection, sortOrder: $sort) {
            TableColumn("Name", value: \.name) { row in
                HStack(spacing: 5) {
                    Image(systemName: row.symbol).foregroundStyle(row.color).frame(width: 14)
                    Text(verbatim: row.name).lineLimit(1).truncationMode(.middle)
                }.foregroundStyle(row.statusColor).help(row.url.absoluteString)
            }.width(min: 95, ideal: 175)
            TableColumn("Domain", value: \.domain).width(min: 85, ideal: 148)
            TableColumn("Method", value: \.methodText).width(min: 52, ideal: 65)
            TableColumn("Status", value: \.statusText) { row in
                Text(row.statusText).monospacedDigit().foregroundStyle(row.statusColor)
            }.width(min: 49, ideal: 62)
            TableColumn("Type", value: \.category).width(min: 50, ideal: 75)
            TableColumn("Transfer", value: \.byteSort) { row in
                Text(NetworkFormat.bytes(row.timing?.transfer)).monospacedDigit()
            }.width(min: 62, ideal: 82)
            TableColumn("Time", value: \.timeSort) { row in
                Text(NetworkFormat.time(row.duration)).monospacedDigit()
            }.width(min: 56, ideal: 74)
            TableColumn("Waterfall", value: \.start) { row in
                Waterfall(row: row, range: range)
            }.width(min: 110, ideal: 225)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) {
                Button("Copy URL") { NetworkFormat.copy(row.url.absoluteString) }
                Button("Copy as cURL") { NetworkFormat.copy(TerminalLinks.curl(for: row)) }
                    .help("Includes captured headers, credentials and request body")
                if let payload = row.payload {
                    Button("Copy Payload") { NetworkFormat.copy(payload) }
                }
                if let preview = row.preview {
                    Button("Copy Response") { NetworkFormat.copy(preview) }
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                Text(log.entries.isEmpty ? "Reload the page or make a request to see activity." : "No matching requests.")
                    .foregroundStyle(.secondary).allowsHitTesting(false)
            }
        }
    }
}

extension NetworkEntry {
    var statusColor: Color { shouldHighlight ? .red : .primary }
}

private extension NetworkEntry {
    var methodText: String { method ?? "—" }
    var timeSort: Double { duration ?? -1 }
    var byteSort: Int64 { timing?.transfer ?? -1 }
    var symbol: String {
        if failed { return "exclamationmark.triangle.fill" }
        switch category {
        case "Doc": return "doc"
        case "Fetch/XHR": return "arrow.left.arrow.right"
        case "Images": return "photo"
        case "CSS": return "paintbrush"
        case "JS": return "chevron.left.forwardslash.chevron.right"
        case "Fonts": return "textformat"
        case "Media": return "play.rectangle"
        default: return "globe"
        }
    }
    var color: Color {
        if shouldHighlight { return .red }
        switch category {
        case "JS": return .orange
        case "CSS": return .purple
        case "Fetch/XHR": return .teal
        case "Images", "Media": return .green
        default: return .blue
        }
    }
}

private struct NetworkRange {
    let start: Double
    let span: Double

    init(_ rows: [NetworkEntry]) {
        start = rows.map(\.start).min() ?? 0
        let end = rows.map { $0.start + ($0.duration ?? 0) }.max() ?? start
        span = max(0, end - start)
    }
}

private struct Waterfall: View {
    let row: NetworkEntry
    let range: NetworkRange

    var body: some View {
        let delay = row.start - range.start
        Canvas { context, size in
            let scale = size.width / max(1, range.span)
            for i in 1...3 {
                context.fill(Path(CGRect(x: size.width * Double(i) / 4, y: 0, width: 1, height: size.height)),
                             with: .color(.secondary.opacity(0.14)))
            }
            let start = min(size.width - 3, delay * scale)
            let width = max(3, (row.duration ?? 0) * scale)
            let bar = CGRect(x: start, y: size.height / 2 - 4, width: width, height: 8)
            context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(row.color))
            if let firstByte = row.timing?.firstByte {
                let wait = CGRect(x: start, y: bar.minY, width: min(width, firstByte * scale), height: 8)
                context.fill(Path(wait), with: .color(.white.opacity(0.45)))
            }
        }
        .frame(height: 18)
        .accessibilityLabel("Starts at \(NetworkFormat.time(delay)), duration \(NetworkFormat.time(row.duration))")
        .help("Start +\(NetworkFormat.time(delay)) · First byte \(NetworkFormat.time(row.timing?.firstByte)) · Total \(NetworkFormat.time(row.duration))")
    }
}

enum NetworkFormat {
    static func time(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value >= 1000 { return String(format: "%.2f s", value / 1000) }
        return String(format: value < 10 ? "%.1f ms" : "%.0f ms", value)
    }

    static func bytes(_ value: Int64?) -> String {
        guard let value else { return "—" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
