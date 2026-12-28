import AppKit

/// The toolbar popup displays the extension’s static manifest page.
/// This is not a browser-action click and cannot grant activeTab or run onClicked.
struct ExtensionAction {
    let id: String
    let name: String
    let url: String
    let isProtonPass: Bool
    private let icon: URL?

    init?(_ package: ExtensionPackage, directory: URL) {
        guard let popup = package.popup else { return nil }
        isProtonPass = package.id == .protonPass
        name = package.approval.name
        id = isProtonPass ? ExtensionDiscovery.protonID : ExtensionDiscovery.identifier(for: Data(directory.path.utf8))
        var components = URLComponents()
        components.scheme = "chrome-extension"
        components.host = id
        components.path = "/" + popup
        guard let address = components.string else { return nil }
        url = address
        icon = isProtonPass ? directory.appendingPathComponent("assets/protonpass-icon-32.png") : nil
    }

    @MainActor func image(size: CGFloat) -> NSImage? {
        let image = icon.flatMap { NSImage(contentsOf: $0) }
            ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: name)
        image?.size = NSSize(width: size, height: size)
        return image
    }
}
