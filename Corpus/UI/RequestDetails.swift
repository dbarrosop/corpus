import SwiftUI

struct RequestDetails: View {
    let row: NetworkEntry
    let apiEnabled: Bool
    @Binding var section: String
    let dismiss: () -> Void
    @State private var pretty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Close details", systemImage: "xmark.circle", action: dismiss)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                Picker("Details", selection: $section) {
                    ForEach(["Headers", "Payload", "Response", "Timing"], id: \.self) { Text($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Text(verbatim: row.url.absoluteString)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.url.absoluteString)
                Spacer()
                Button("Copy URL", systemImage: "doc.on.doc") { NetworkFormat.copy(row.url.absoluteString) }
                    .buttonStyle(.borderless)
            }
            Divider()
            ScrollView {
                Group {
                    switch section {
                    case "Payload": content(row.payload, response: false)
                    case "Response": content(row.preview, response: true)
                    case "Timing": timing
                    default: headers
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .id(row.id)
        }.padding(.vertical, 7)
    }

    private var headers: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Summary").bold()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 3) {
                pair("URL", row.url.absoluteString)
                pair("Method", row.method ?? "—")
                pair("Status", row.failure ?? row.statusText)
                pair("Initiator", row.type)
                pair("Protocol", row.timing?.transport ?? "—")
                if let original = row.redirects.first { pair("Redirected from", original.absoluteString) }
            }
            Divider()
            HStack(alignment: .top, spacing: 15) {
                fields("Request Headers", row.requestHeaders)
                Divider()
                fields("Response Headers", row.responseHeaders)
            }
            Text("Only selected headers are shown. Query strings, cookies and authorization headers are omitted.")
                .foregroundStyle(.secondary)
        }.padding(5)
    }

    private func fields(_ title: String, _ values: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).bold()
            if values.isEmpty { Text("Not exposed").foregroundStyle(.secondary) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(values.keys.sorted(), id: \.self) { key in pair(key, values[key] ?? "") }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pair(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 12, design: .monospaced))
        }
    }

    private var timing: some View {
        let t = row.timing
        return HStack(alignment: .top, spacing: 40) {
            Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 4) {
                pair("DNS lookup", NetworkFormat.time(t?.dns))
                pair("Connect (incl. TLS)", NetworkFormat.time(t?.connect))
                pair("TLS handshake", NetworkFormat.time(t?.tls))
                pair("Waiting for response", NetworkFormat.time(t?.wait))
                pair("Download", NetworkFormat.time(t?.download))
            }
            Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 4) {
                pair("Started", Date(timeIntervalSince1970: row.start / 1000).formatted(date: .omitted, time: .standard))
                pair("First byte", NetworkFormat.time(t?.firstByte))
                pair("Duration", NetworkFormat.time(row.duration))
                pair("Transferred", NetworkFormat.bytes(t?.transfer))
                pair("Encoded body", NetworkFormat.bytes(t?.encoded))
                pair("Decoded body", NetworkFormat.bytes(t?.decoded))
            }
        }.padding(5)
    }

    @ViewBuilder private func content(_ value: String?, response: Bool) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Format JSON", isOn: $pretty)
                    Button("Copy original") { NetworkFormat.copy(value) }
                    Text("Text preview · up to 16K characters").foregroundStyle(.secondary)
                }
                Text(verbatim: pretty ? Self.format(value) : value)
                    .font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(value == "" ? "The body is empty." : row.missingBody(response: response, apiEnabled: apiEnabled))
                .foregroundStyle(.secondary)
        }
    }

    static func format(_ value: String) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return value }
        return String(decoding: data, as: UTF8.self)
    }
}
