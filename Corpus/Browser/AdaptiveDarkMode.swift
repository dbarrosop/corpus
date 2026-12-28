import Foundation

@MainActor
final class AdaptiveDarkMode {
    static let isSupported = true
    private weak var view: BrowserView?
    private(set) var host: String?
    private var siteOverride: Bool?
    private var generation = 0
    var defaultEnabled: Bool { didSet { apply() } }
    var canToggle: Bool { host != nil }
    var isEnabled: Bool { siteOverride ?? defaultEnabled }

    init(view: BrowserView, defaultEnabled: Bool) {
        self.view = view
        self.defaultEnabled = defaultEnabled
    }

    func didCommit(_ url: URL?) {
        let next = url?.isWebAddress == true ? url?.host?.lowercased() : nil
        if next != host {
            host = next
            siteOverride = nil
        }
        generation += 1
        view?.command("Emulation.setAutoDarkModeOverride", ["enabled": false])
    }

    func documentReady() { if isEnabled { apply() } }

    func toggle() {
        guard canToggle else { return }
        siteOverride = isEnabled == defaultEnabled ? !defaultEnabled : nil
        apply()
    }

    private func apply() {
        generation += 1
        guard let view, let host else { return }
        guard isEnabled else {
            view.command("Emulation.setAutoDarkModeOverride", ["enabled": false])
            return
        }
        // Chromium can force light foregrounds to black even on already
        // dark content. Sample the author's canvas before opting in.
        let detect = """
        (() => {
            for (const e of [document.body, document.documentElement]) {
                if (!e) continue;
                const style = getComputedStyle(e);
                if (/^dark( |$)/.test(style.colorScheme)) return true;
                const c = style.backgroundColor.match(/[\\d.]+/g)?.map(Number);
                if (c && (c[3] ?? 1) > .5) return .2126*c[0] + .7152*c[1] + .0722*c[2] < 128;
            }
            return false;
        })()
        """
        view.evaluateJavaScript(detect, in: nil, in: .defaultClient) { [weak self, generation] result in
            guard let self, self.generation == generation, self.host == host,
                  case .success(let value) = result, let dark = value as? Bool else { return }
            self.view?.command("Emulation.setAutoDarkModeOverride", ["enabled": !dark])
        }
    }
}
