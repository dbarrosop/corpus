import AppKit

extension WorkspaceController {
    func confirmClose(_ ids: [UUID]? = nil) -> Bool {
        guard (ids ?? Array(live.keys)).contains(where: { live[$0]?.needsConfirmation == true }) else { return true }
        let alert = NSAlert()
        alert.messageText = "Close running terminal sessions?"
        alert.informativeText = "Closing these panes stops their shells. Processes in tmux can keep running after detaching."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Close")
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func confirmDeletion(_ group: Workspace) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete workspace “\(group.name)”?"
        var details = "This closes all tabs, including pinned tabs, and clears this workspace’s recently closed tabs."
        if group.tabs.contains(where: { $0.root.panes.contains { !$0.content.isBrowser } }) {
            details += " Terminal shells will stop. Processes in tmux can keep running after detaching."
        }
        if group.directory != nil { details += " Project files won’t be deleted." }
        if group.profileID == BrowserProfile.ephemeral.id {
            details += " Closing the last private workspace cancels private downloads."
        }
        alert.informativeText = details
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Workspace").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
