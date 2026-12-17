import SwiftUI

struct SSHReconnectView: View {
    enum Choice { case reconnect, tmux(String), local }

    let destination: SSHDestination
    let choose: (Choice) -> Void
    @State private var session: String

    init(destination: SSHDestination, choose: @escaping (Choice) -> Void) {
        self.destination = destination
        self.choose = choose
        _session = State(initialValue: destination.tmuxSession ?? "")
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "terminal").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Reconnect over SSH?").font(.headline)
                    Text(destination.destination).font(.body.monospaced()).textSelection(.enabled)
                    if let port = destination.port { Text("Port \(String(port))").foregroundStyle(.secondary) }
                    Button("Reconnect") { choose(.reconnect) }.buttonStyle(.borderedProminent)
                    Divider()
                    TextField("Remote tmux session (optional)", text: $session)
                    Text(session.isEmpty ? "Leave blank to let remote tmux choose a session." :
                            "Use letters, numbers, periods, underscores or hyphens.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Connect and Attach to tmux") { choose(.tmux(session)) }
                        .disabled(!session.isEmpty && !SSHDestination.isName(session))
                    Divider()
                    Button("Open Local Shell") { choose(.local) }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
                .padding()
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(.background)
    }
}
