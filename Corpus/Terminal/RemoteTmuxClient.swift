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
        let target: String?
        let busy: String
        if let client {
            let matches = "#{==:#{client_tty},\(client.tty)}"
            remote += ##"source_id=$(tmux list-clients -f "\##(matches)" -F "#{session_id}")"##
            remote += #" && test -n "$source_id" && "#
            target = "$source_id"
            busy = "#{&&:#{==:#{session_id},$source_id},#{session_attached}}"
        } else if let session, !session.isEmpty {
            // if-shell can default to another session if this one is gone.
            // Only group an exact match; attach-session fails on missing names.
            target = "=\(session)"
            busy = "#{&&:#{==:#{session_name},\(session)},#{session_attached}}"
        } else {
            // attach-session prefers an idle session. Leave that decision to
            // tmux unless every session is busy, even during a reconnect.
            target = nil
            busy = "#{==:#{S:#{?session_attached,,x}},}"
        }
        let arguments = TmuxAttachment.arguments(target: target, busy: busy)
        // The entire remote payload is single-quoted on the Mac. Quote each
        // argument for the remote shell, leaving only $source_id to expand.
        return remote + "tmux " + arguments.map {
            "\"" + $0.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: " ")
    }
}
