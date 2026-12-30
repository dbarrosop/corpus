# Managing Chromium extensions

In a regular profile, open **Extensions → Manage Extensions…** (also **Settings → Extensions**). Installations apply to **all current and future regular profiles**, each with its own extension data. Private browsing is excluded.

## Install

- **Chrome Web Store:** Choose **Extensions → Browse Chrome Web Store** and open a public listing. Click **Add to CorpusLab** in place of **Add to Chrome** to open the permission review. If the listing layout isn’t recognized, open **Manage Extensions…** from the listing and click **Review…**. You can also paste a listing URL or its 32-letter ID. Google’s separate **Install Chrome** button downloads the browser, not the extension.
- **Local development:** Click **Add Folder…** and choose a trusted unpacked Manifest V3 folder containing `manifest.json` **without** a manifest key. A local folder cannot claim another extension’s Web Store identity.

Check the name, version, source, requested permissions and website access. **Install on Restart** records your approval. **Quit CorpusLab completely and reopen it** to apply changes. Chromium reads the extension list at startup; closing a tab or the settings window is not a restart.

## Update, disable or remove

- **Check for Update…** downloads the current public package for that ID or rereads the original local folder. The manager compares versions and shows new and removed permissions before you choose **Approve Update**. There are no scheduled checks or automatic installs. Canceling keeps the installed version. A disabled extension stays disabled after an update.
- **Details and permissions** shows the approved access, package digest and store ID or source path. Turn off the switch to keep an installation without loading it at the next launch. Turn it back on to re-enable it. The row shows pending changes and the restart reminder applies to all regular profiles.
- **Options…** opens the installed extension’s `options_ui.page` or legacy `options_page` in a separate Chromium window using the selected regular profile’s data. No toolbar popup is required. The button appears only for an enabled, verified startup version with a packaged options page. Restart after installing, updating or re-enabling it.
- **Trash** removes the installation and its managed package. Original folders and Chromium’s per-profile extension data are not deleted. A removed or disabled extension may still run **until you restart**.

New folder installations use a private copy. Keep the original folder at the same path for updates. Editing that folder does not change the installed package until you approve the update. Approval preserves the Chromium ID and storage even when the version label hasn’t changed. Existing folder approvals retain their original file checks until you review them in the manager. Removing and reinstalling a folder creates a new ID.

## If Chromium blocks an extension after it reloads

CorpusLab stages even verified Web Store packages as unpacked files. With Chromium 156, an extension that calls `chrome.runtime.reload()` can change from a command-line extension to an unpacked installation. Chromium may then disable it. Both its toolbar popup and Options can show `ERR_BLOCKED_BY_CLIENT`, and restarting alone may not restore it.

When Chromium reports **only** this Developer mode restriction, clicking the toolbar icon opens **Extensions → Manage Extensions…** instead. Check the affected extension and profile. If you trust all the unpacked extensions in that profile, switch on **Extension Developer mode** and confirm **Turn On**, then reopen the popup. This is Chromium’s own setting for the selected regular profile. It can allow **other unpacked extensions** to run too. You can turn it off in the same place. This may leave a running extension active until it reloads, at which point Chromium can block it again.

This does not change the installation's shared approval, unlock a password manager, or grant access to a desktop app. For Proton Pass, complete its normal unlock flow. If the manager doesn't list this restriction, don't assume Developer mode will fix a different block.

## Toolbar popups and passkeys

No third-party extensions are bundled. If you previously used an extension supplied with the app, install it from the Web Store to keep using it. Existing Web Store and folder installations do not need to be reinstalled.

From a regular browser tab, click the extension’s toolbar icon or select it from **Extensions**. The popup follows the size of its content as it changes, up to Chrome’s 800 × 600 limit or the available screen space. Press **Esc**, click outside the popup, or click the button again to dismiss it. Tabs created by extensions, including sign-in pages, open in Chromium windows rather than CorpusLab panes. Extension data is not shared with the other Corpus app.

Hardware security keys use Chromium’s WebAuthn implementation. If a password manager takes over the request, use its option to switch providers or disable the extension and restart.

On ordinary web pages, popups asking for the active tab in the current or last-focused window get the focused pane, even when two panes show the same URL. This includes `WINDOW_ID_CURRENT` and simple filters such as `windowType: "normal"`, `highlighted`, `pinned` and `status`. URL and title pattern queries stay with Chromium. This doesn’t grant extra access to the site. Blank pages, the Web Store and other restricted pages may still be unavailable. A popup’s site display and Chromium’s request filtering are separate: filtering rules can run even when the popup cannot inspect a page.

`make test-extensions` checks popup sizing and targeting, Options, recovery after an extension reload, opening a tab, dismissal, content scripts, network blocking and profile isolation with a local test extension in disposable profiles.

### Hands-on checks before release

The local fixture does not test a password manager’s service or a physical authenticator. Use a disposable macOS account and test credentials for these checks:

1. Install a trusted manager such as Proton Pass, restart, and complete sign-in in the Chromium window it opens. Check that the popup reflects the signed-in state after the window closes.
2. Open the same test site in two panes. Switch focus and verify the popup targets the selected pane. Open **Options…** in a second profile and check that its account and settings are independent. Verify that no extension button appears in Private.
3. On a test site that supports WebAuthn, register and use a passkey. Repeat with a hardware key, selecting the system provider if necessary. Check both success and cancellation, and confirm the page remains usable after cancellation.

## Trust and compatibility

Store requests send the extension ID and embedded Chromium version to Google on demand. CorpusLab verifies the CRX3 signature for the requested ID and the Chrome Web Store signature before unpacking. A valid signature does not make an extension safe. Extensions may read or change matching pages, including sign-in forms. Local folders have no publisher verification. Symlinks and non-regular files are rejected. Limits: 10,000 files, 128 MiB.

CorpusLab checks enabled installations against the reviewed SHA-256 digest on each launch and stages a separate writable copy for Chromium. If it skips a changed or missing package, check for an update to review a replacement. A missing installation can be restored this way even while disabled. Review any newly requested permissions carefully.

When a toolbar extension is enabled, CorpusLab generates a local tab adapter at startup. Its isolated script runs in the top frame of regular HTTP(S) pages. It reads no page content, stores nothing and makes no network requests. On a toolbar action it obtains the focused tab’s numeric ID from Chromium. The popup asks Chromium for the tab using the extension’s own permissions.

Only static manifest popup pages appear in the native toolbar and Extensions menu. This is not a full Chrome toolbar: dynamic badges, click-only actions, `activeTab` grants, background tab queries and enumerating CorpusLab’s windows and tabs are not supported by this adapter. Chromium may reject incompatible extensions. There is no import from another browser.
