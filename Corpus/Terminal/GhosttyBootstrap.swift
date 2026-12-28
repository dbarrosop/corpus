import Foundation
import GhosttyKit

// Initialize before Chromium or the UI starts background work. Never interpret
// command-line arguments as Ghostty CLI actions or as terminal commands.
@MainActor
enum GhosttyBootstrap {
    static let ready: Bool = {
        guard let resources = Bundle.main.resourceURL else { return false }
        setenv("GHOSTTY_RESOURCES_DIR", resources.appendingPathComponent("ghostty").path, 1)
        return ghostty_init(1, CommandLine.unsafeArgv) == GHOSTTY_SUCCESS
    }()
}
