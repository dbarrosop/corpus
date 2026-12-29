# Embedded Chromium in CorpusLab

Use `make build`, `make run`, `make install`, `make test` and `make test-extensions` at the repository root. See [setup, switching and privacy](../README.md) and [extension settings](../Docs/WebExtensions.md).

## Runtime

- The main executable is the native Swift/AppKit workspace, not a second browser shell. `Corpus/main.swift` initializes Ghostty, locks the Chromium profile directory and stages reviewed extensions. `Bridge.mm` loads CEF dynamically, owns the NSApplication event loop and closes Chromium browsers before shutdown. Command-line switches are not inherited from arbitrary application arguments.
- Each web pane hosts an Alloy child view. Related popups keep their Chromium opener, form body and storage context. Profile data settings use a separate Chrome-style window. On macOS CEF requires Chrome style for DevTools but forces Alloy for native child views. CorpusLab attaches the frameless DevTools window to the workspace and sizes it to the dock. The Network shortcut selects a panel in the bundled frontend, never in the inspected page. Toolbar extensions use frameless Chrome-style Views popups attached to the workspace so that sign-in can use `chrome.tabs.create`. CEF’s `OnAutoResize` supplies the document size in points; AppKit keeps the popup anchored to the toolbar as the page changes. No remote debugging port is needed: the app exchanges DevTools messages with the local page in process.
- Regular Chromium profiles have persistent storage below `~/Library/Application Support/CorpusLab/Chromium`; private workspaces share a transient context. Chromium never receives the Corpus SQLite database as its profile. Hosted tests use temporary roots and synthetic pages, not personal storage. After XCTest, `make test` launches a separate Debug host with disposable panes and checks that a real renderer responds and the application quits cleanly.
- The terminal host runs as the current user. The helper starts the CEF sandbox before loading the framework. Do not disable sandboxing for development or tests.

## Updating

`build.sh` pins the Apple Silicon CEF minimal distribution (including the matching C++ wrapper) by version and SHA-256. Verify the official release, security fixes, API and license changes before updating both values. Clear a corrupted cache by removing the generated `.build/cef` directory with the app closed. `embed.sh` packages the versioned framework, licenses and role-specific helper applications. It signs nested code before Xcode signs the application. Personal signing overrides for installation belong in the ignored `Signing.local.xcconfig`.

The in-app manager uses Chromium’s HTTPS update service only on user request. It checks CRX3 signatures against the requested extension ID and the production Web Store signing key from Chromium’s `components/crx_file/crx_verifier.cc`. ZIPFoundation extracts the verified archive under file and byte limits. The manager stores approved packages separately from Chromium’s writable runtime copies. It never rewrites the application bundle.

When an approved popup is enabled, startup also stages a small local Manifest V3 adapter. CEF’s browser identifier is not the Chromium session tab ID on this build. The adapter returns only the sender’s tab ID from an isolated top-frame script on HTTP(S) pages. The native host looks up that world by its extension origin and unique context ID on demand, and passes the numeric ID to the popup renderer. Only the exact toolbar popup document reports no containing tab via `tabs.getCurrent`, even when no focused tab ID is available. When there is an ID, the popup also adapts active/current-window and active/last-focused-window queries. Chromium’s own `tabs.get` filters the response according to the requesting extension’s permissions. User extension files are not patched.

Builds do not download or bundle third-party extensions. The extension smoke tests use a temporary localhost fixture, not an installed package or a personal Chromium profile.

Before deploying a new version, run the hosted suite, exercise the release build with an isolated account, switch back to the original app, and verify a hardware key, a real sign-in, downloads, permission prompts, a project, terminal reattachment and clean shutdown. Local signing and automated tests do not replace notarization or an update mechanism.
