# Corpus

A native, single-window developer browser for Apple Silicon Macs. Phase 2 uses real WKWebViews and Ghostty's embedded Metal terminal, including mixed, resizable split panes. It is an ad-hoc signed development build, **not** a notarized daily-browser release.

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
| ⌘F / ⌘G / ⇧⌘G | Find / next / previous (Escape to dismiss) |
| ⌘B / ⇧⌘B | Add or remove a bookmark / show bookmarks |
| ⌘Y / ⌥⌘J | Show history / downloads |
| ⌘, / ⇧⌘N | Profiles and website settings / private workspace |
| ⌥⌘I / ⌥⌘U | Toggle Web Inspector access / view the live page DOM |
| ⌘D / ⇧⌘D | Split right / below with a new pane of the focused type |
| ⌘W / ⇧⌘T | Close focused pane or last tab / reopen most recently closed whole tab |
| ⌘1…⌘9 | Select by position within this workspace |
| ⌃Tab / ⌃⇧Tab | Next / previous tab, wrapping |
| ⇧⌘S | Toggle sidebar |
| ⌘C / ⌘V | Copy / paste; ⌃C remains terminal interrupt |

Use the split menu at the right of the toolbar to choose **either** type in either direction. Click a pane to focus it, drag a divider to resize it, and drag the sidebar edge to change width. Right-click a tab or workspace name to rename it. Clearing a tab's custom name restores automatic titles. Closing a tab from the sidebar closes the entire tree. Reopening restores layout, not a closed process.

Enter HTTP(S) addresses, hostnames, localhost ports or a DuckDuckGo query. Localhost and loopback addresses default to HTTP; use an explicit scheme for other plain HTTP hosts. The profile selector at the foot of the sidebar switches to a workspace using the selected profile.

The address bar suggests up to six recently visited URLs from the current profile as you type. Use ↑/↓ then Return, or click a match to open it. Tab fills in the selected or first suggestion without navigating. Escape dismisses the list. Return without a selection still uses your typed address or search. Matching is local and disabled in private browsing.

## Browser features

- **Profiles:** Browser → Profiles and Website Settings opens the browser library. Creating a profile opens a new workspace with its own persistent WebKit data store. Additional workspaces created under that profile share its cookies, history, bookmarks and rules. Switching profiles selects an existing workspace rather than moving open tabs or replaying requests in another account. Phase 1 workspaces retain the original default store. Clear Website Data removes site storage for the active profile; reload open pages afterwards.
- **Private:** ⇧⌘N opens a shared temporary workspace. Closing its last tab discards its nonpersistent WebKit store and cancels outstanding private downloads. Private tabs, including closed ones, are excluded from SQLite; history and bookmarks are disabled there. Saved files and external effects such as shell history are not private.
- **History and bookmarks:** The star saves or removes a bookmark. Use the book button to search and open records, delete individual entries, or clear this profile’s history. History keeps the most recent visit to up to 1,000 distinct sanitized locations per profile. Records use host/path and optional user-entered bookmark names, not site-supplied page titles. Clearing the history list is separate from site data, active and recently closed tabs, and recovery snapshots.
- **Downloads:** WebKit handles explicit downloads and attachments, including responses that cannot display inline. Choose a new destination in the native save dialog. Use the download button for progress, cancellation, failure details and Reveal in Finder. Downloads are never opened automatically, existing files are not overwritten and resume data is not persisted. The list is per profile and lasts for the running application.
- **Permissions and filtering:** Under Profiles choose whether camera and microphone requests are blocked or left to WebKit and macOS consent. Location controls require the macOS 27 SDK and runtime. Only a visible, same-origin main frame on HTTPS or loopback can request these permissions through the delegates. Uploads use an explicit system chooser. Content blocking is opt-in. Edit the initial sample list or enter up to 500 hostnames, one per line. Apply compiles native WebKit rules for the domains and subdomains; reload existing pages. These are domain filters, not a maintained ad-block subscription. Disable filtering for troubleshooting sign-in.
- **Developer tools:** Develop → Allow Web Inspector makes only the focused pane inspectable until disabled or closed. In Safari enable developer features under Settings → Advanced, then select the Corpus page in Develop. Public WKWebView APIs do not open Safari’s inspector directly. View Page DOM shows a read-only snapshot of the live document (first two million characters), not the original response bytes.
- **Recovery:** An interrupted run or invalid current snapshot triggers Restore or Start with Blank Tab. The latter keeps previous tabs dormant. SQLite retains a previous distinct layout for fallback. Up to 20 closed whole tabs are recoverable with ⇧⌘T across launches; closing a single split is not a whole-tab close. A terminated web process can be reloaded with ⌘R. Relaunch restores safe locations, not complete page state, form submissions, popup relationships or running processes.

## Architecture and data boundaries

- **Corpus/Domain** contains Codable value state. Each tab owns a recursive binary layout with stable pane/split IDs, divider proportions and a focused leaf. Workspaces independently remember their selected tabs. Removing a leaf promotes its sibling.
- **WorkspaceController** is the main-actor owner of live panes by ID. Tabs are materialized on first selection after launch. **UI/PaneCanvas.swift** positions flat native view siblings from the tree. Inactive instances are detached, not destroyed. Their shell, scrollback, page DOM, scroll position and history are retained subject to WebKit's own process lifecycle. Switching does not issue a reload. SwiftUI owns the observed sidebar; AppKit owns the window, toolbar, native responder chain and commands.
- **Browser** has no script-message bridge, native shell bindings, or custom execution URL schemes. Only HTTP(S) destinations or blank WebKit popup pages can open new browser views. The web-content-only ATS exception permits plain HTTP developer sites; it does not relax TLS validation. WebKit manages site data. **Terminal** owns all Ghostty ABI calls. Copy and paste are explicit AppKit actions; terminal-origin clipboard requests are blocked, and control-character pastes prompt. HTTP(S) terminal links open in a browser. No project configuration files are read or run. The app is unsandboxed so shells run with your normal user permissions. Your own Ghostty configuration and shell startup files are trusted.
- **SessionStore** writes a debounced, atomic JSON snapshot via GRDB to `~/Library/Application Support/Corpus/session.sqlite`, then flushes on normal termination. Window geometry uses AppKit autosave. The snapshot contains workspace/tab names, ordering, selection, layout, sidebar state, terminal working directories and sanitized web locations. It excludes live titles, scrollback, typed commands, cookies and credential stores. URL userinfo is rejected, query and fragment are removed, and likely sensitive paths are reduced to the origin. This sacrifices exact restoration for searches and some routes. Arbitrary path segments and user-entered names can still contain private information; don't put secrets there. The database is not encrypted. If loading fails the app reports the error and runs without overwriting the existing store.
- Restarting opens **fresh shells**, not previous processes. Use tmux inside a shell and explicitly reattach if you need process continuity after quitting. Automatic tmux attachment would require opt-in session identity and cleanup policies and is not included.

## Scope and compatibility

Corpus is not Safari. WKWebView uses its own website stores. There is no Safari cookie import, user-agent impersonation, TLS exception or credential database. HTTP Basic/Digest prompts are limited to HTTPS and loopback; credentials are supplied without persistence. Other challenges, including server trust, use platform handling. User-initiated popups use the configuration supplied by WebKit so the opener, form data, cookies and postMessage channel can work. Automatically spawned windows are restricted. Some providers prohibit embedded logins or require capabilities not available in a third-party WKWebView.

The hosted tests run local HTTP, popup callback, attachment download, HTTP auth prompt, content-rule, find, profile, recovery and terminal checks. Anonymous checks on this development Mac also rendered GitHub and Google sign-in and the Gmail redirect to Google Accounts. No accounts were used. A loaded sign-in form **does not** verify end-to-end OAuth, MFA, Apple Passwords, passkeys or account-specific behavior. Camera/mic hardware, screen sharing and all permission prompts still require hands-on validation. macOS TCC decisions can override website preferences.

Phase 2 still uses generic site icons and a single main window. Pinned tabs, drag-and-drop, project settings, command palette, an extension manager, notarization and distribution work are deferred. Ghostty user fonts/themes and supported bindings are loaded on startup; this is not Ghostty's complete app UI. Full IME, SSH, modifier-layout and multi-display behavior still need hands-on testing.
