# Corpus

A native, single-window developer browser for Apple Silicon Macs. Phase 1 uses real WKWebViews and Ghostty's embedded Metal terminal, including mixed, resizable split panes. It is an ad-hoc signed development build, **not** a notarized daily-browser release.

## Build and run

Requires macOS 15+ (arm64), full Xcode with Swift 6.2 or newer and the Metal toolchain, XcodeGen, and internet on first build. Use a graphical macOS login for the app and hosted tests. Verified with Xcode 27.3, Swift 6.4.4 and XcodeGen 2.49.0.

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain  # if xcrun -sdk macosx metal -v fails
make run
```

- `make setup` downloads checksum-pinned Zig 0.17.1 and Ghostty 1.4.0, builds the native XCFramework/resources, and generates `Corpus.xcodeproj` from **project.yml**. The first run can take several minutes and several GB. No installed Ghostty app is required. See [Ghostty build and API notes](Docs/Ghostty.md).
- `make build` creates `.build/DerivedData/Build/Products/Debug/Corpus.app`. Alternatively, open the generated project and run the Corpus scheme. GRDB.swift 7.12.1 is resolved by SwiftPM. Re-run setup after adding source files. Generated artifacts are ignored.
- `make test` runs the hosted XCTest suite, including a real localhost HTTP listener, WebKit document and history, keyboard/menu routing, real PTY and Metal surface, mixed-pane continuity, layout edits and SQLite round-trips. The tests open temporary windows and start real login shells, including your normal shell startup files. They don't submit shell commands or load your saved Corpus workspace.

## Using the prototype

| Shortcut | Action |
| --- | --- |
| ⌘T / ⌥⌘T | New browser / terminal tab |
| ⌘L | Focus location; from a terminal, open a browser tab |
| ⌘R | Reload page; use the stop button during loading |
| ⌘D / ⇧⌘D | Split right / below with a new pane of the focused type |
| ⌘W / ⇧⌘T | Close focused pane or last tab / reopen most recently closed whole tab |
| ⌘1…⌘9 | Select by position within this workspace |
| ⌃Tab / ⌃⇧Tab | Next / previous tab, wrapping |
| ⇧⌘S | Toggle sidebar |
| ⌘C / ⌘V | Copy / paste; ⌃C remains terminal interrupt |

Use the split menu at the right of the toolbar to choose **either** type in either direction. Click a pane to focus it, drag a divider to resize it, and drag the sidebar edge to change width. Right-click a tab or workspace name to rename it. Clearing a tab's custom name restores automatic titles. Closing a tab from the sidebar closes the entire tree. Reopening restores layout, not a closed process.

Enter HTTP(S) addresses, hostnames, localhost ports or a DuckDuckGo query. Localhost and loopback addresses default to HTTP; use an explicit scheme for other plain HTTP hosts. All sites and workspaces currently share the persistent default WebKit data store.

## Architecture and data boundaries

- **Corpus/Domain** contains Codable value state. Each tab owns a recursive binary layout with stable pane/split IDs, divider proportions and a focused leaf. Workspaces independently remember their selected tabs. Removing a leaf promotes its sibling.
- **WorkspaceController** is the main-actor owner of live panes by ID. Tabs are materialized on first selection after launch. **UI/PaneCanvas.swift** positions flat native view siblings from the tree. Inactive instances are detached, not destroyed. Their shell, scrollback, page DOM, scroll position and history are retained subject to WebKit's own process lifecycle. Switching does not issue a reload. SwiftUI owns the observed sidebar; AppKit owns the window, toolbar, native responder chain and commands.
- **Browser** has no script-message bridge, native shell bindings, or custom execution URL schemes. Only HTTP(S) destinations are passed to new tabs. The web-content-only ATS exception permits plain HTTP developer sites; it does not relax TLS validation. WebKit manages site data. **Terminal** owns all Ghostty ABI calls. Copy and paste are explicit AppKit actions; terminal-origin clipboard requests are blocked, and control-character pastes prompt. HTTP(S) terminal links open in a browser. No project configuration files are read or run. The app is unsandboxed so shells run with your normal user permissions. Your own Ghostty configuration and shell startup files are trusted.
- **SessionStore** writes a debounced, atomic JSON snapshot via GRDB to `~/Library/Application Support/Corpus/session.sqlite`, then flushes on normal termination. Window geometry uses AppKit autosave. The snapshot contains workspace/tab names, ordering, selection, layout, sidebar state, terminal working directories and sanitized web locations. It excludes live titles, scrollback, typed commands, cookies and credential stores. URL userinfo is rejected, query and fragment are removed, and likely sensitive paths are reduced to the origin. This sacrifices exact restoration for searches and some routes. Arbitrary path segments and user-entered names can still contain private information; don't put secrets there. The database is not encrypted. If loading fails the app reports the error and runs without overwriting the existing store.
- Restarting opens **fresh shells**, not previous processes. Use tmux inside a shell and explicitly reattach if you need process continuity after quitting. Automatic tmux attachment would require opt-in session identity and cleanup policies and is not included.

## Scope and compatibility

This is not Safari. WKWebView has a separate cookie jar; Safari logins, AutoFill, passkeys, extensions, media permissions and OAuth acceptance are not implied. Some identity providers block embedded user agents. GitHub sign-in, Google/Gmail, Apple Passwords, camera/mic and screen sharing have **not** been certified. Link-activated new tabs are supported, but not a full popup or authentication-window lifecycle. No download manager, permissions UI, history/bookmarks, find, profiles, private mode, content blocking or extension manager yet.

Phase 1 uses generic site icons, one window, manual workspace names and a shared profile. Pinned tabs, drag-and-drop, project settings, command palette, custom settings UI, crash recovery, notarization and distribution work are deferred. Ghostty user fonts/themes and supported bindings are loaded on startup; this is not Ghostty's complete app UI. Full IME, SSH, modifier-layout and multi-display behavior still need hands-on testing.
