# Chromium extensions

In any regular profile, open **CorpusLab → Settings → Extensions**. Choose **Review and Enable…** for Proton Pass, or **Add Unpacked Extension…** for a trusted local folder. Check the version, requested permissions, site access and digest. **Enable on Restart** records your approval. Quit CorpusLab completely and reopen it. Disabling an extension also requires a restart.

## Proton Pass and passkeys

- The default build bundles the pinned Chrome extension but does not enable it. `PROTON_PASS=0` omits it from the app. A previously enabled copy is skipped if its files are missing or changed.
- From a regular browser tab, click the toolbar icon, choose **Extensions → Proton Pass**, or press **⇧⌘X**. The popup opens below the toolbar button. Press **Esc**, click outside, or click the button again to dismiss it. Proton Account can still open separately for sign-in. Return to your page and reload it after signing in.
- This is a separate Chromium installation. You will need to sign in again even if you previously used the experimental app. Extension storage is not shared with the other Corpus app.
- A hardware security key uses Chromium’s WebAuthn implementation. If a password manager takes over the request, use its option to switch providers or disable the extension and restart. Test on a site where the key is registered.
- `make test-proton-pass` exercises the signed-out popup, dismissal, shortcut routing and profile switching in disposable profiles. A local test extension checks that a popup can open an account page. It does not sign in, touch a vault or validate a security key.

## Trust and compatibility

**Approvals apply to all current and future regular profiles.** Each uses separate extension storage. Private browsing is excluded. Chromium loads extensions at startup, not when you click the toolbar. Approving an extension can give it the ability to read or change pages. Treat an unpacked extension like installed software. CorpusLab stages a private copy under its Chromium directory and checks its contents against the reviewed digest on each launch. Changed files require review again. Removing approval is not an uninstall of stored data.

User-selected folders must contain a Manifest V3 extension **without** a manifest key. The pinned Proton Pass package is the exception: its key is checked against the expected Web Store ID. Folder packages use a content-derived path; changing contents changes their Chromium ID and storage. Symlinks and non-regular files are rejected. Limits: 10,000 files, 128 MiB.

Only static manifest popup pages appear in the native toolbar and Extensions menu. This is not a full Chrome toolbar: dynamic badges, click-only actions, active-tab grants and exact selected-tab semantics are not guaranteed. Chromium may reject incompatible extensions. There is no Web Store installer, automatic updater, or approval import from the original app. Review updates to CEF and the bundled package before rebuilding.
