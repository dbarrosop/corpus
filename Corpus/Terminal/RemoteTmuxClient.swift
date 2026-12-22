import Foundation

/// A remote PTY identifies this SSH connection even after switching sessions.
/// It stays in memory and is never part of a saved SSH destination.
struct RemoteTmuxClient: Equatable, Sendable {
    static let marker = "Corpus-tmux-tty:"
    static let announcement = #"printf "\033]2;\#(marker)%s\007" "$(tty)"; "#
    let tty: String

    init?(title: String) {
        guard title.hasPrefix(Self.marker) else { return nil }
        let value = title.dropFirst(Self.marker.count)
        // The title is untrusted. Only permit a device identifier, never
        // arbitrary text in a shell command or tmux format expression.
        guard value.hasPrefix("/dev/"), (6...128).contains(value.utf8.count),
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/_-".contains($0)) })
        else { return nil }
        tty = String(value)
    }

    static func attach(session: String?, duplicating client: RemoteTmuxClient?) -> String {
        // Report our own PTY once, before tmux takes over terminal titles.
        // No remote config, hooks, temporary files or title polling needed.
        var remote = announcement
        if let client {
            // Look up the live client, not the login's initial session. A
            // missing client must not silently attach to an unrelated project.
            let matches = "#{==:#{client_tty},\(client.tty)}"
            remote += ##"source_id=$(tmux list-clients -f "\##(matches)" -F "#{session_id}")"##
            remote += #" && test -n "$source_id" && tmux attach-session -t "$source_id""#
        } else {
            remote += "tmux attach-session"
            if let session, !session.isEmpty {
                // SSHDestination validated this exact name. Quote it for zsh.
                remote += #" -t "=\#(session)""#
            }
        }
        // run-shell -C expands the *source* selection before new-session
        // changes the target. A grouped session otherwise opens its first
        // window. Linked windows already share their active pane; don't
        // select a pane explicitly and risk changing the original client.
        let shared = "#{&&:#{session_many_attached},#{>=:#{version},3.2}}"
        let cleanup = "#{?#{>=:#{version},3.4},keep-last,on}"
        let group = "new-session -t #{session_id} ; set-option destroy-unattached \(cleanup)"
            + " ; select-window -t :#{window_index}"
        remote += #" \; if-shell -F "\#(shared)" "run-shell -C \"\#(group)\"""#
        return remote
    }
}
