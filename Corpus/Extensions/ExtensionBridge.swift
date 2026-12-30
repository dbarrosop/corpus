import AppKit

/// The toolbar popup displays the extension’s static manifest page.
/// This is not a browser-action click and cannot grant activeTab or run onClicked.
struct ExtensionAction {
    let id: String
    let name: String
    let url: String
    private let icons: [URL]

    init?(_ package: ExtensionPackage, directory: URL) {
        guard let popup = package.popup else { return nil }
        name = package.approval.name
        id = package.identifier(in: directory)
        url = "chrome-extension://\(id)/\(popup)"
        icons = package.iconPaths.map { directory.appendingPathComponent($0) }
    }

    @MainActor func image(size: CGFloat) -> NSImage? {
        let image = icons.lazy.compactMap { NSImage(contentsOf: $0) }.first
            ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: name)
        image?.size = NSSize(width: size, height: size)
        return image
    }
}
