<img src="Corpus/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="Corpus" width="112" align="right">

# Corpus

A native, single-window developer browser for Apple Silicon Macs. Phase 4 uses real WKWebViews and Ghostty's embedded Metal terminal, including mixed, resizable split panes. This is a local development build, **not** a notarized daily-browser release.

## Build and run

Requires macOS 15+ (arm64), full Xcode with Swift 6.2 or newer and the Metal toolchain, XcodeGen, and internet on first build. Use a graphical macOS login for the app and hosted tests. Verified with Xcode 27.3, Swift 6.4.4 and XcodeGen 2.49.0.

```sh
brew install xcodegen
xcodebuild -downloadComponent MetalToolchain  # if xcrun -sdk macosx metal -v fails
make run
```

- `make setup` downloads checksum-pinned Zig 0.17.1 and Ghostty 1.4.0, builds the native XCFramework/resources, and generates `Corpus.xcodeproj` from **project.yml**. The first run can take several minutes and several GB. No installed Ghostty app is required. See [Ghostty build and API notes](Docs/Ghostty.md).
- `make build` creates `.build/DerivedData/Build/Products/Debug/Corpus.app`. Alternatively, open the generated project and run the Corpus scheme. GRDB.swift 7.12.1 is resolved by SwiftPM. Re-run setup after adding source files. Generated artifacts are ignored.
- `make install` builds the Release configuration and installs or updates `/Applications/Corpus.app`. Quit Corpus before updating, then open the installed copy. For a per-user install without administrator access, run `make install INSTALL_DIR="$HOME/Applications"`. This installs only the app, not the optional [CLI](#projects-and-cli).
- `make test` runs the hosted XCTest suite, including a real localhost HTTP listener, WebKit document and history, keyboard/menu routing, real PTY and Metal surface, mixed-pane continuity, layout edits and SQLite round-trips. The tests open temporary windows and start real login shells, including your normal shell startup files. They don't submit shell commands or load your saved Corpus workspace. When tmux is installed, the reattachment test uses a separate temporary tmux server with an empty configuration. The SSH detection test starts OpenSSH suspended and stops it before it can connect.

If macOS blocks `grdb.swift-manifest` in an older Corpus terminal, run `make install` once from a fresh Terminal.app shell outside tmux with Corpus closed. Reopen Corpus and use a new shell. An existing tmux server started by the old version can still mark new build products as downloads even after you reconnect.

### Keep macOS permissions across installs

By default, builds are signed ad hoc. macOS can treat each changed build as a different app and ask for permissions again. To use a stable local identity, create an **Apple Development** certificate in Xcode for the team you want to use. Put these two lines in `Signing.local.xcconfig` at the repository root (ignored by Git), replacing the placeholder with your team ID:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
```

Only `make install` uses this file. Keep using the same team and signing identity for subsequent installs. Switching from ad-hoc signing can require approving access once more. Debug builds and hosted tests remain ad hoc.

## Default web browser

Quit Corpus, run `make install`, then open `/Applications/Corpus.app`. In **Corpus → Settings → General → Browsing**, click **Make Default…** and confirm the macOS prompt. Alternatively, choose **Corpus** under **System Settings → Desktop & Dock → Default web browser**. If System Settings was open during the update, quit and reopen it to refresh the list. Installation alone doesn't change your default. To try it first, run `open -a /Applications/Corpus.app https://example.com`.

Open an HTTP(S) link from macOS, a terminal, bookmarks, history, `corpus open`, or by ⌘-clicking or middle-clicking a web link. If the URL is already open anywhere in the **current profile**, Corpus focuses that tab and pane instead of opening a duplicate. The query and fragment must match. Explicit split requests still create a pane.

⌘-click a web link to load a new tab in the background. ⇧⌘-click to switch to the new tab instead. New tabs opened by a web page or terminal appear immediately to the right of their opener. If the opener is pinned, the new tab goes just after the pinned group.

New links from macOS open in the first workspace named **default** in the current profile (case-insensitive), creating it if needed. Other links open in the current workspace. Private links stay private. A link that launches Corpus uses the restored profile. If the matching pane shares a split with a dormant terminal, Corpus zooms the browser pane so the shell or SSH session won’t start until you restore the split (⌥⌘Z).

## Using the prototype

| Shortcut | Action |
| --- | --- |
| ⌘T / ⌥⌘T | New browser / terminal tab |
| ⌘L | Edit the full address or start a search, including from a terminal |
| ⇧⌘C | Copy the current page URL, including its query and fragment |
| ⌘Return / ⌥Return | Open the address or selected result in a new tab / split to the right |
| ⇧⌘L | Toggle Adaptive Dark Mode for the current site in this pane (macOS 27.3+ with supported WebKit) |
| ⌘K | Search tabs, workspaces and commands. If the page handles ⌘K, press it again within two seconds to send Escape to the page and open the Corpus palette. |
| ⌘, | Settings (General, Performance, Profiles and Extensions) |
| ⌘O | Open project folder |
| ⌥⌘[ / ⌥⌘] | Focus previous / next pane |
| ⌥⌘Z | Zoom focused pane / restore split layout |
| ⇧⌘J / ⇧⌘E / ⌥⌘R | Developer tools / Network / reload from origin |
| ⌘R | Reload page, or hover over the active tab’s icon and click Reload. The same button stops a page while it loads. |
| ⌘F / ⌘G / ⇧⌘G | Find / next / previous (Escape to dismiss) |
| ⌘B / ⇧⌘B | Add or remove a bookmark / show bookmarks |
| ⌘Y / ⌥⌘J | Show history / downloads |
| ⇧⌘N | Private workspace |
| ⌥⌘I / ⌥⌘U | Toggle Web Inspector access / view the live page DOM |
| ⌘D / ⇧⌘D | New browser pane to the right / below |
| ⌥⌘D / ⌥⇧⌘D | New terminal pane to the right / below |
| ⌘W / ⇧⌘T | Close focused pane or last tab / reopen most recently closed whole tab |
| ⌘1…⌘9 | Select by position within this workspace. Hold ⌘ to see the numbers in place of tab icons in the toolbar and sidebar. |
| ⌃Tab / ⌃⇧Tab | Next / previous tab, wrapping |
| ⇧⌘S | Toggle sidebar |
| ⌘C / ⌘V | Copy / paste; ⌃C remains terminal interrupt |

The toolbar keeps the current workspace’s tabs in one row. The selected browser tab emphasizes the hostname and port, shows plain HTTP in orange and shortens long paths from the middle. Reload/Stop is on the right. Hover a tab to show its close button. Drag a tab left or right to the insertion line to reorder it within its pinned or unpinned group. Click **+** for a new browser tab or Option-click for a terminal. When tabs don’t fit, use the down arrow beside **+** to see all of them. Click the workspace name beside the sidebar toggle to switch workspaces.

If ⌥⌘D toggles the Dock, disable or reassign the Dock hiding shortcut in **System Settings → Keyboard → Keyboard Shortcuts**.

Use the split menu at the right of the toolbar to choose **either** type in either direction. Click a pane to focus it, drag a divider to resize it, and drag the sidebar edge to change width. Right-click a tab or workspace name in the sidebar to rename it. Clearing a tab's custom name restores automatic titles. Closing a tab with its × in the sidebar or toolbar closes the entire tree. Reopening restores layout, not a closed process.

Enter HTTP(S) addresses, hostnames, localhost ports or a search query. DuckDuckGo is the default. Localhost and loopback addresses default to HTTP; use an explicit scheme for other plain HTTP hosts. The sidebar and its **Move to Workspace** menu show only workspaces belonging to the active profile. Switch profiles at the foot of the sidebar, or use the toolbar workspace picker to switch directly across profiles.

Click the selected browser tab or press **⌘L** to select the full URL in a floating editor. The tabs underneath stay put. Click again to position the caret. From a terminal, Return opens a browser tab and ⌥Return opens a page beside the terminal. Escape cancels the edit without creating a tab.

As you type, the first row shows what Return will do: visit the typed address or search with the configured engine. Below it, Corpus suggests matching browser tabs and panes, bookmarks and history from this profile. Use ↑/↓ then Return, or click a result. **Switch to tab** focuses the existing pane, even across workspaces. Tab fills in a result without opening it. Press → at the end of the field to accept a faint domain hint for a frequently visited site. Local matches use cached icons, make no network requests and are disabled in Private or when **Suggest open tabs, bookmarks and history** is off.

## Settings, performance and accessibility

**Corpus → Settings…** (⌘,) opens native settings. General saves appearance, blank-tab startup, terminal completion notices, search provider (DuckDuckGo, Google or Bing), address suggestions and page zoom in macOS user defaults. Zoom applies to live and newly opened pages. Disabling suggestions does not clear history. Profiles uses the same profile-specific permissions, site data and blocking rules as the Browser Library.

**Permissions** shows macOS access for Developer Tools, camera, microphone and location. Status refreshes when you return to Corpus. Website requests still follow the active profile’s rules and WebKit consent.

- **Developer Tools** is optional for running local builds that macOS would otherwise block. The first new terminal tab or split outside private browsing checks access. Corpus requests registration only if macOS reports the decision is undetermined. Click **Open Settings…** in the banner or use **Settings → Permissions** to turn on Corpus under **Privacy & Security → Developer Tools**. This is separate from the browser’s network and DOM tools.
- **Not active** means macOS does not grant Developer Tools access to the running copy. If the switch is already on, it may refer to an older signing identity. Quit Corpus, remove the old entry with **−**, add the installed `/Applications/Corpus.app` with **+**, turn it on and reopen that copy. If Corpus isn't listed, just add it. Toggling a stale entry off and on doesn't replace its signing requirement.
- **App Management**, **Files and Folders** and **Full Disk Access** link to System Settings without probing protected files. Commands launched in a Corpus terminal can cause macOS to ask on behalf of Corpus. Only grant the access your tools need. Normal browsing and terminal use don’t require Full Disk Access or App Management.

**General → Browsing → Adaptive Dark Mode** is off by default. Turn it on to let WebKit darken light websites when Corpus uses a dark appearance. WebKit checks the page’s appearance so it can leave already-dark pages alone, even when they don’t declare a dark color scheme. Corpus uses private WebKit preferences, not injected CSS or JavaScript. The controls appear only on macOS 27.3 or later when WebKit supports both detection and adaptation.

Click the **moon** in the toolbar or choose **View → Adaptive Dark Mode for This Site** (⇧⌘L) to switch it on or off instantly, regardless of the global setting. A filled moon means adaptation is enabled, not necessarily that WebKit changed the page. The override applies only to this pane and survives reloads and navigation on the same hostname. It is not saved and ends when you change hosts, close the pane or hibernate the tab.

**Performance → Keep live in background** defaults to **All tabs**. WebKit throttles inactive views. Choose 3, 8, 16 or 32 to let older single-pane browser tabs hibernate. Corpus checks the least recently shown pages outside the retained set after tab changes. With a limit enabled, memory-pressure events and **Hibernate Eligible Tabs Now** can also reclaim more recent inactive pages. This is a soft target, not a cap on total memory or processes.

- **Hibernate tabs in collapsed workspaces** is off by default. Turn it on to release eligible inactive pages about two seconds after you collapse a workspace in the sidebar, even with **All tabs** selected. Expanding the workspace doesn't reload its tabs; selecting a tab does. With a background limit, collapsed workspaces don't use up the slots for recent pages. With only this option on, **Hibernate Eligible Tabs Now** affects only collapsed workspaces.
- The active tab, pinned tabs, terminals, splits, private pages, popups and their openers stay live. Corpus skips loading or inspectable pages, media, capture, keyboard or mouse interaction, form fields, frames, non-GET loads and sensitive locations. In collapsed workspaces, empty fields and unchanged controls such as search filters, checkboxes and dropdowns don't by themselves keep a page live. Changed values, populated text areas and nonempty editors still block hibernation. It avoids hibernation during active downloads.
- A moon on a collapsed workspace shows how many tabs are sleeping. **Performance → Browser memory** shows the sleeping total and why browser panes stayed live at the last check, across non-private profiles. Select **Hibernate Eligible Tabs Now** to refresh the breakdown. Tabs not loaded since launch have no web view to release. Activity Monitor counts processes, not tabs; WebKit can keep processes around for reuse.
- A moon marks a hibernated tab. The web view is released. WebKit interaction state (including navigation history) stays **in memory only** and is applied to a new view on selection. A page may reload. There is no general way to detect all unsaved JavaScript state, editors, sockets or background jobs. Pin important pages or leave both hibernation options off.
- Tabs → Move Tab Up/Down, the tab context menu and ⌘K provide alternatives to dragging. The sidebar exposes selected, pinned, sleeping and split state. Splitters support accessibility increment/decrement actions. Find failures, address choices and web-process failures have accessibility announcements. The terminal exposes visible text on demand, not detached scrollback; full VoiceOver cursor tracking in interactive terminal apps isn't implemented.

## Organizing a workspace

Drag a workspace heading onto the upper or lower half of another heading to move it before or after that workspace. Drop below the list to move it to the end. You can also right-click the heading and choose **Move Workspace Up** or **Move Workspace Down**. Reordering only affects the current profile.

Right-click a workspace heading and choose **Delete Workspace…**, or use **File → Delete Workspace…** for the active workspace. Confirmation closes all its tabs (including pins), stops terminal shells and removes its closed-tab history. Project files and browser profiles are not deleted. If no regular workspace remains, Corpus creates a blank one.

- **Duplicate Tab** (right-click a tab, **Tabs** menu or ⌘K) opens an unpinned copy beside the original, after any pins. Browser pages open at the exact current URL, including query and fragment, with fresh navigation history. Split tabs keep their layout. To copy just one pane, right-click its sidebar row and choose **Duplicate Pane to New Tab**.
- A duplicated terminal starts in its last reported local directory. For a live local tmux client it opens the same window and pane without detaching the original. With tmux 3.2+ each copy can switch windows independently. Input and the active pane within a window are still shared. For a recognized SSH login it opens another connection to the same destination and port. This one-time lookup works even with restart restoration off. Private terminals and unrecognized commands get a fresh local shell.
- When **Corpus attached to remote tmux over SSH**, Duplicate looks up the original client’s current session and opens the same live window and pane. With tmux 3.2+ you can then switch windows independently. A tmux session started manually inside an SSH shell isn’t visible to Corpus; only an explicit attachment target can be reused in that case.
- Split tabs expand into a list of their browser and terminal panes in layout order. Click a pane to focus it, or use the chevron to collapse the list. Right-click a pane to move it to a new or existing tab or close just that pane.
- Drag a pane or an unpinned tab onto the **centre** of another tab to split to the right of its focused pane. A highlighted outline means join. Drop above or below a child row to place it beside that pane. Reordering within a tab preserves the split sizes and directions.
- Drop at the **top or bottom edge** of a tab row (insertion line) to move a whole tab or pull a pane out into a standalone tab. Drop on a workspace heading to append there, or on **New Tab** or the blank area below the list to append to the current workspace. Moves preserve live views and are limited to workspaces sharing a browser profile.
- **Shift-click** a tab to select a range across expanded workspaces. **⌘-click** to add or remove individual tabs. A plain click returns to one tab. Right-click any selected tab to duplicate, pin, unpin, move or close the selection. **Move to Workspace** offers **New Workspace…** and existing workspaces, preserving sidebar order with pinned tabs first. **Close** includes pins and all panes in the selected tabs, with one confirmation if running terminals require it.
- **Explain in ChatGPT** opens a separate right-hand split for each selected tab whose focused pane has a web address. The menu shows how many pages qualify. Blank pages and terminals are skipped. If any URLs need confirmation, you can review all of them together before opening any splits.
- **Pin Tab** in File or the tab menu keeps the tab at the top of its workspace. Drops and reopening respect the pinned/unpinned boundary. ⌘W can close a split but not the last pane of a pin. Use the tab menu to explicitly close the whole pin, or unpin it first.
- To combine two live layouts, select the destination pane and right-click an unpinned sibling tab → **Join to Right of Active Pane** or **Join Below Active Pane**. View → **Rotate Split** or **Swap Sides** edits the focused pane’s nearest divider, **Balance All Splits** resets ratios, and **Move Pane to New Tab** detaches a live leaf. Zoom is temporary; the full tree is always saved.
- **⌘K** searches open tabs (including hosts), workspace names and currently available menu commands. Tabs appear under their workspaces. With the search field empty, use ←/→ to collapse or expand a workspace. Type to filter, use ↑/↓ and Return or click a result to open it, and press Escape to dismiss. Private and regular tab results are kept separate. The palette never executes shell text.

## Projects and CLI

Choose **File → Open Project Folder…** in a persistent profile. A plain folder starts a workspace with a terminal there. New terminal tabs use the workspace root; splitting a terminal inherits its last reported directory. **Reveal Workspace Folder** opens the root in Finder. Opening an existing project switches to it without replacing the live layout or re-reading configuration.

A folder may contain a [`.corpus.json` configuration](Docs/project-example.json). On first import, review the sites and terminal folders and approve the layout. There is no background discovery or automatic command execution. A minimal file:

```json
{
  "name": "Frontend",
  "tabs": [
    {
      "name": "Preview", "pinned": true,
      "layout": {
        "split": "right", "fraction": 0.4,
        "children": [{"terminal": "."}, {"url": "http://localhost:3000"}]
      }
    }
  ]
}
```

Each layout is a terminal directory relative to the project, an HTTP(S) URL without credentials, or a `right` or `below` split with two child layouts. Fractions default to 0.5 (allowed: 0.05–0.95). Folders must exist inside the resolved root. Limits: one regular file of up to 64 KiB, 1–32 tabs, 16 panes per tab, eight levels of splits. Pinning determines initial order. Configuration is a starting template, not a live synchronization mechanism. Unknown keys are ignored; no shell, scripts, environment variables or native browser capabilities are accepted. Use only trusted folders: normal login-shell startup files and directory hooks still run and websites use the selected profile’s cookies.

The build also creates the native `corpus` executable beside the app. In the repository root:

```sh
make build
export PATH="$PWD/.build/DerivedData/Build/Products/Debug:$PATH"
corpus --help
corpus list                         # persistent workspaces
corpus workspace "Project Alpha"    # select or create by exact name
corpus project .                    # open the current directory
corpus terminal . --below           # also accepts --right
corpus open localhost:3000 --right  # omit --right to reuse an open URL or create a tab
```

The client launches Corpus if needed. Project and terminal paths default to the caller’s working directory; new tabs and splits open in the current workspace. Duplicate workspace names are rejected. The app and client exchange bounded JSON over a mode-0600 Unix socket in the macOS user’s private temporary directory and verify peer UIDs. Other processes running as your user can also invoke these actions. There is no TCP port, custom URL scheme, shell command or terminal-input API. Avoid putting secrets in CLI arguments, which may be visible to local processes or saved in shell history.

## Terminal and browser integrations

- **tmux tab titles:** Regular terminals attached to the local default tmux server show `session · window` in the sidebar and toolbar. Names update even when restoration is off, stay in memory, and give way to a manual tab name. For tmux running over SSH, enable `set -g set-titles on` and `set -g set-titles-string '#S · #W'` on the remote host to send the same title through the terminal.
- **Resume tmux:** Enable **Settings → General → Reattach to tmux sessions on restart** (off by default). Start or attach to tmux in a regular Corpus terminal as usual. Leave it attached and quit Corpus with ⌘Q. When you next open that tab, each pane reconnects to its running session, even if it was renamed. Detach first or close the pane if you don’t want to reconnect. For a busy session, Corpus creates a temporary grouped session on tmux 3.2+ rather than joining the other client. Copies remember their own window by its numeric ID and can reopen before the original. Corpus never disconnects the other clients.
- Local reattachment works with the **local default tmux server** and common Homebrew, MacPorts and Nix installs, not custom sockets or private workspaces. If the session or server is gone (including after a reboot), you get a fresh shell. If you run SSH *inside local tmux*, reattaching can bring back the same live connection.
- **SSH on restart or disconnect** (Settings → General) is off by default and excludes private workspaces. Quit with SSH connected. The selected tab reconnects at launch; other tabs wait until you open them.
  - During use, if an observed OpenSSH connection exits with an error (status 255), Corpus applies the same choice the next time you focus that pane or return to Corpus with it selected. There are no background retries. A clean logout or tmux detach stays disconnected. For SSH started from an interactive shell, Corpus preserves the local shell behind the retry and returns to it when you dismiss the finished connection. Typing at the local prompt first cancels the retry.
  - Corpus checks for SSH about once a second. Very short attempts can be missed. It never kills a live connection: if a broken network leaves SSH hanging, set `ServerAliveInterval` and `ServerAliveCountMax` for that host in `~/.ssh/config` so OpenSSH can detect the loss. Local tmux sessions do not depend on the network; Corpus cannot observe SSH running inside a local tmux window.
  - **Ask before connecting** keeps the previous prompt: reconnect normally, attach to remote tmux (optionally by name), or open a local shell. Existing users who enabled SSH restoration keep this setting.
  - **Reconnect automatically** repeats the saved login or tmux attachment without the Corpus prompt. For a specific session, use `ssh -t work tmux attach -t build` or enter `build` in the prompt once before switching to automatic mode.
  - **Reconnect and attach to tmux** also tries tmux for ordinary logins like `ssh work`. Use this if you start tmux *after* logging in. Corpus can't observe which session you pick inside SSH, so remote tmux chooses when there's no saved name. If the attachment fails, you get a remote login shell. A fresh SSH login alone can't recover an old shell.
  - When a remote tmux session is busy, Corpus opens a temporary **grouped session** directly on tmux 3.2+, including on reconnect. For duplication, Corpus records the remote terminal device in memory at attachment time using a one-time title message. It doesn’t install anything on the server or save that identifier across restarts.
- **Grouped sessions (local and SSH):** Clients share running windows and jobs but switch windows independently. Closing a window still closes it for the group. Temporary sessions go away on detach (on 3.4+, the last session in a group stays). Older tmux versions and clients explicitly switched to the same session share window selection. To check for this, run `tmux list-clients -F '#{client_tty} #{session_id} #{window_index}'` on the tmux host. Clients with the same session ID switch together.
- Corpus doesn’t intercept `tmux attach-session` commands you type after logging in over SSH. If you attach to a busy session this way, tmux normally shares window selection with the other clients.
- Corpus recognizes simple foreground `ssh [user@]host` logins, including aliases, `-l`, `-p`, `-t` and direct `tmux attach` commands with an optional `-t name`. Other flags and remote commands are skipped, not replayed. Reconnecting uses `/usr/bin/ssh` with your normal configuration, authentication and host-key checks, which may still prompt. Use `~/.ssh/config` aliases for keys and jump hosts. Remote attachment requires `tmux` on the server’s command path.
- **Drop files into a terminal:** Drag files or folders from Finder onto a terminal pane to insert their shell-escaped paths at the cursor. This doesn't press Return or change the clipboard. Over SSH, it inserts the local paths without uploading anything.
- **Copy from tmux:** The focused terminal accepts plain-text clipboard writes (OSC 52), including from remote sessions. Enable `set -s set-clipboard on` in tmux to forward copies from nested programs. Try `tmux set-buffer -w -- 'clipboard test'` inside tmux, then paste into a text editor. Ghostty’s `clipboard-write` setting controls OSC 52 writes (`allow` by default, `ask` to confirm or `deny` to block).
- Use Ghostty’s link gesture to switch to an open URL or open it in a new tab. **Develop → Open Selected URL Beside Terminal** opens the selected address on the right. **Open Local Server Beside Terminal…** suggests loopback origins with ports from the visible terminal; choose one or type your own. No output is monitored, persisted or automatically opened.
- ⌥⌘-click a web link to open it beside its source. **Copy Page URL as cURL** copies a shell-quoted GET command for the current address, including any query string. For a specific captured request including headers and payload, use **Network → right-click → Copy as cURL**.
- **Terminal alerts:** A bell (BEL) or desktop notification (OSC 9 or OSC 777) reaching Ghostty marks the terminal with an orange bell in the tab strip and sidebar. The mark follows the pane until you focus it or interact with it. For tmux, the program must send the notification via passthrough with `allow-passthrough` enabled, or tmux must forward the bell. Test outside tmux with `printf '\033]9;Ready\007'`.
- With compatible shell integration, commands lasting at least ten seconds also mark unfocused terminals in both places with a check or an exclamation point. Toggle this separately under **Settings → General**. If Corpus is inactive it requests Dock attention. These are in-app indicators, not macOS banners; no message text is saved.

## Browser features

- **Explain in ChatGPT:** Right-click a browser tab or pane in the sidebar, choose **Browser → Explain in ChatGPT**, or use **⌘K**. Corpus opens ChatGPT to the right of that page with the prompt `explain <full URL>`. It sends the URL, not the page contents or your login session. Corpus asks before sharing private or loopback pages, addresses with queries or fragments, and potentially sensitive paths.
- **Open in an app:** Click a link or button such as **Open Claude** on an HTTPS page (or a loopback site). For a custom URL scheme such as `claude:`, Corpus asks before handing the link to the registered macOS app. Check the site and app name before choosing **Open**. The app receives the full link, including any sign-in code, even when browsing privately. Corpus does not save the app link in history or the session. The address bar, terminal and CLI still accept only web destinations.
- **Profiles:** Browser → Profiles and Website Settings opens the browser library. Creating a profile opens a new workspace with its own persistent WebKit data store. Additional workspaces created under that profile share its cookies, history, bookmarks and rules. Switching profiles selects an existing workspace rather than moving open tabs or replaying requests in another account. Phase 1 workspaces retain the original default store. Clear Website Data removes site storage for the active profile; reload open pages afterwards.
- **Private:** ⇧⌘N opens a temporary workspace. Moving private tabs to a new workspace keeps them private. All private workspaces share a nonpersistent WebKit store. Closing the last private tab discards the store and cancels outstanding private downloads. Private tabs, including closed ones, are excluded from SQLite; history and bookmarks are disabled there. Saved files and external effects such as shell history are not private.
- **Proton Pass:** Enable the installed Proton Pass for Safari extension under **Settings → Extensions**. Use **Extensions → Proton Pass** in a browser tab to sign in, then reload the site. See [web-only mode, limitations and how to verify a passkey sign-in](Docs/WebExtensions.md#proton-pass-and-passkeys).
- **Safari Web Extensions (macOS 15.4+):** Open **Settings → Extensions**, turn on a compatible extension from Applications and review its permissions. Click the extension’s icon beside the address field or use the **Extensions** menu. Use **Options…** in Settings for configuration. Corpus remembers approvals per profile, checks for updates from the original app, and pauses updates that need more access. Reload open pages after changes. Private browsing never loads extensions.
- **History and bookmarks:** The star saves or removes a bookmark. Use the book button to search and open records, delete individual entries, or clear this profile’s history. History keeps a visit count and the most recent visit for up to 1,000 distinct sanitized locations per profile. Records use host/path and optional user-entered bookmark names, not site-supplied page titles. Clearing the history list is separate from site data, active and recently closed tabs, and recovery snapshots.
- **Downloads:** WebKit handles explicit downloads and attachments, including responses that cannot display inline. Choose a new destination in the native save dialog. Use the download button for progress, cancellation, failure details and Reveal in Finder. Downloads and Developer Tools exports are quarantined by macOS, without marking files created in the terminal as downloads. Downloads are never opened automatically, existing files are not overwritten and resume data is not persisted. The list is per profile and lasts for the running application.
- **Permissions and filtering:** Under Profiles choose whether camera and microphone requests are blocked or left to WebKit and macOS consent. Location controls require the macOS 27 SDK and runtime. Only a visible, same-origin main frame on HTTPS or loopback can request these permissions through the delegates. Uploads use an explicit system chooser. Content blocking is opt-in. Edit the initial sample list or enter up to 500 hostnames, one per line. Apply compiles native WebKit rules for the domains and subdomains; reload existing pages. These are domain filters, not a maintained ad-block subscription. Disable filtering for troubleshooting sign-in.
- **Developer tools:** ⇧⌘J docks Developer Tools below the current page. ⇧⌘E opens Network directly. Drag the divider to resize, or use the minimize and maximize buttons. Network and Console keep recording while minimized. Inspect full URLs, available headers and bodies, edit live HTML and CSS, or copy a request as cURL. Copied commands and HAR exports can include credentials. See [Developer tools](Docs/DeveloperTools.md) for details and WebKit limitations. **Develop → Allow Web Inspector for This Page** still enables the full Safari Web Inspector for this pane through Safari’s Develop menu.
- **Recovery:** After interruption or a damaged checkpoint, restore the latest valid layout, start on a blank tab with the other tabs dormant, or restore an earlier layout when available. Starting blank is the default after a second interrupted launch. SQLite keeps a previous distinct snapshot and a separate last-clean-exit snapshot. These protect against bad rows, not loss of the database itself. Up to 20 closed whole tabs are recoverable with ⇧⌘T; closing a single split is not a whole-tab close. Use Reload Page or ⌘R after a web-process failure. Relaunch restores sanitized locations, not form submissions, popup relationships or complete page state.

## Architecture and data boundaries

- **Corpus/Domain** contains Codable value state. Each tab owns a recursive binary layout with stable pane/split IDs, divider proportions and a focused leaf. Workspaces independently remember their selected tabs. Removing a leaf promotes its sibling.
- **WorkspaceController** is the main-actor owner of live panes by ID. Tabs are materialized on first selection after launch. **UI/PaneCanvas.swift** positions flat native view siblings from the tree. By default inactive instances are detached, not destroyed. Their shell, scrollback, page DOM, scroll position and history are retained subject to WebKit's own process lifecycle and the optional hibernation policy. WebKit property changes are coalesced per main-queue turn, bookmark lookup is indexed by profile and URL, and URL/title updates avoid flattening every layout. SwiftUI owns the observed sidebar; AppKit owns the window, toolbar, native responder chain and commands.
- **Browser** has no script-message bridge, native shell bindings, or custom execution URL schemes. Only HTTP(S) destinations or blank WebKit popup pages can open new browser views. The web-content-only ATS exception permits plain HTTP developer sites; it does not relax TLS validation. WebKit manages site data. **Terminal** owns all Ghostty ABI calls. Programs in the focused terminal can replace clipboard text, but terminal-origin reads and background writes are blocked. Paste is an explicit AppKit action and control-character pastes prompt. HTTP(S) terminal links open in a browser. Project configuration is read only when explicitly importing a folder; it cannot provide commands. The app is unsandboxed so shells run with your normal user permissions. Your own Ghostty configuration and shell startup files are trusted.
- **SessionStore** coalesces changes into atomic JSON checkpoints via GRDB at `~/Library/Application Support/Corpus/session.sqlite` (350 ms batching, checkpoint on app deactivation, synchronous flush on normal termination). Window geometry uses AppKit autosave. The snapshot contains workspace/tab names, ordering, selection, layout, sidebar state, terminal working directories and sanitized web locations. Browser page titles are saved only when their address survives sanitizing unchanged (no query, fragment or sensitive path); terminal titles are never saved. It excludes scrollback, typed commands, cookies and credential stores. URL userinfo is rejected, query and fragment are removed, and likely sensitive paths are reduced to the origin. This sacrifices exact restoration for searches and some routes. Arbitrary path segments and user-entered names can still contain private information; don't put secrets there. The database is not encrypted. If loading fails the app reports the error and runs without overwriting the existing store.
- Restarting opens **fresh shells** by default. With tmux restoration enabled, Corpus matches Ghostty TTYs to `tmux list-clients` at checkpoints and before quitting. It saves only the numeric tmux session ID, server PID and session creation time per open terminal pane, not session names or TTYs. After an interruption the last checkpoint may not reflect a recent attach, switch or detach.
- SSH restoration inspects the foreground SSH process arguments for nonprivate terminal panes while enabled and at checkpoints. It saves only the destination (including any explicit username), optional port and explicit tmux attachment choice (including a session name if supplied), not the command line, credentials or terminal contents. Treat this information in the local database and recovery snapshots as private.

## Scope and compatibility

Corpus is not Safari. WKWebView uses its own website stores. There is no Safari cookie import, user-agent impersonation, TLS exception or credential database. HTTP Basic/Digest prompts are limited to HTTPS and loopback; credentials are supplied without persistence. Other challenges, including server trust, use platform handling. User-initiated popups use the configuration supplied by WebKit so the opener, form data, cookies and postMessage channel can work. Automatically spawned windows are restricted. Some providers prohibit embedded logins or require capabilities not available in a third-party WKWebView.

The hosted tests run local HTTP, popup callback, attachment download, HTTP auth prompt, content-rule, find, profile, recovery and terminal checks. Anonymous checks on this development Mac also rendered GitHub and Google sign-in and the Gmail redirect to Google Accounts. No accounts were used. A loaded sign-in form **does not** verify end-to-end OAuth, MFA, Apple Passwords, passkeys or account-specific behavior. Camera/mic hardware, screen sharing and all permission prompts still require hands-on validation. macOS TCC decisions can override website preferences.

[Web extension support and limits](Docs/WebExtensions.md): Corpus reuses signed extension bundles, not Safari’s enabled list, permissions, storage or sign-ins. Extensions requesting native messaging can run in web-only mode, without access to their native helpers. Website messaging and HTTPS tab requests use approved manifest rules. Legacy Safari App Extensions, standalone Safari content blockers and optional permission grants are not supported.

Phase 4 still uses generic site icons and a single main window. Automatic updates for Corpus itself, notarization and distribution work are deferred. Ghostty user fonts/themes and supported bindings are loaded on startup; this is not Ghostty's complete app UI. Full IME, remote SSH authentication, modifier-layout and multi-display behavior still need hands-on testing.
