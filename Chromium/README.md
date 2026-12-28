# Embedded Chromium in CorpusLab

Use `make build`, `make run`, `make install`, `make test` and `make test-proton-pass` at the repository root. See [setup, switching and privacy](../README.md) and [extension settings](../Docs/WebExtensions.md).

## Runtime

- The main executable is the native Swift/AppKit workspace, not a second browser shell. `Corpus/main.swift` initializes Ghostty, locks the Chromium profile directory and stages reviewed extensions. `Bridge.mm` loads CEF dynamically, owns the NSApplication event loop and closes Chromium browsers before shutdown. Command-line switches are not inherited from arbitrary application arguments.
- Each web pane hosts an Alloy child view. Related popups keep their Chromium opener, form body and storage context. Profile data settings use a separate Chrome-style window. On macOS CEF requires Chrome style for DevTools but forces Alloy for native child views. CorpusLab attaches the frameless DevTools window to the workspace and sizes it to the dock. The Network shortcut selects a panel in the bundled frontend, never in the inspected page. Toolbar extensions use frameless Chrome-style Views popups attached to the workspace so that sign-in can use `chrome.tabs.create`. No remote debugging port is needed: the app exchanges DevTools messages with the local page in process.
- Regular Chromium profiles have persistent storage below `~/Library/Application Support/CorpusLab/Chromium`; private workspaces share a transient context. Chromium never receives the Corpus SQLite database as its profile. Hosted tests use temporary roots and synthetic pages, not personal storage. After XCTest, `make test` launches a separate Debug host with disposable panes and checks that a real renderer responds and the application quits cleanly.
- The terminal host runs as the current user. The helper starts the CEF sandbox before loading the framework. Do not disable sandboxing for development or tests.

## Updating

`build.sh` pins the Apple Silicon CEF minimal distribution (including the matching C++ wrapper) by version and SHA-256. Verify the official release, security fixes, API and license changes before updating both values. Clear a corrupted cache by removing the generated `.build/cef` directory with the app closed. `embed.sh` packages the versioned framework, licenses and role-specific helper applications. It signs nested code before Xcode signs the application. Personal signing overrides for installation belong in the ignored `Signing.local.xcconfig`.

The pinned Proton Pass package is an optional dependency, not an automatic update feed. A new upstream release may make a cold build stop on a digest mismatch. Review the publisher, package signature, extension ID, permissions and files; update the archive pin in `prepare_pass.py` and the extracted-tree pin in `ExtensionDiscovery.swift` together. Never remove the integrity checks to make the build pass. `make build PROTON_PASS=0` builds without it.

Before deploying a new version, run the hosted suite, exercise the release build with an isolated account, switch back to the original app, and verify a hardware key, a real sign-in, downloads, permission prompts, a project, terminal reattachment and clean shutdown. Local signing and automated tests do not replace notarization or an update mechanism.
