# Safari Web Extensions in Corpus

**macOS 15.4 or later.** Open **Settings → Extensions** in the profile where you want the extension. Turn on its switch, review the signing team, installation path, required permissions and website access, then choose **Enable**. No code runs just because an extension is listed. Use **Extensions** in the menu bar for actions on the active page and **Options…** in Settings if the extension provides an options page.

- Approve once per profile. Corpus runs the installed bundle directly. Update or uninstall the containing application as usual, then return to Corpus or click **Scan Again**.
- A change in signing team, lower build number, new permission, new site pattern or new execution capability pauses the extension for review. A narrower update reduces the saved grant. Missing, invalid and duplicate installations are disabled.
- Turning an extension off withdraws grants and unloads it; it does not delete its local configuration. Reload existing pages to apply changes. Unloading cannot undo changes a script already made to a page.
- Safari's enabled list, website consent, logins and extension storage are not imported. An extension may offer its own account sync. [Apple's Safari extension state API](https://developer.apple.com/documentation/safariservices/sfsafariextensionmanager) is not a general way to query other apps' extensions.

## Proton Pass and passkeys

Corpus can run **Proton Pass for Safari** in web-only mode. Only the signed extension with identifier `me.proton.pass.catalyst.safari-extension` and signing team `2SB5Z68H26` gets this exception. No one gets the `nativeMessaging` permission. Corpus doesn't import credentials or implement its own WebAuthn provider.

1. In a regular profile, choose **Settings → Extensions → Scan Again**, switch on Proton Pass and review the site access. Close Settings.
2. With a browser tab active, choose **Extensions → Proton Pass → Sign in with Proton**. Sign in to your Proton account in the new tab. Your Safari session is separate.
3. Reopen the extension, confirm that your vault is unlocked and check that passkeys are enabled in Proton Pass. Reload the destination site so Proton’s document-start script runs.
4. On an HTTPS site where you already have a saved passkey, select **Sign in with a passkey** and choose the matching account in **Proton Pass**. Confirm that the site signs you in. A system passkey dialog alone does not verify that Proton handled the request. Keep a second login method until you have tested your sites.

The installed extension supplies the [passkey UI and WebAuthn implementation](https://proton.me/support/pass-use-passkeys). Corpus starts its background worker before the first navigation, allows its own extension pages in a separate panel and allows it to request HTTPS tabs on `account.proton.me` in the active profile. WebKit checks access to embedded extension frames such as the picker. Normal top-level browser tabs cannot load extension URLs.

**Native helper limitation:** WebKit documents a [default route to the extension handler](https://developer.apple.com/documentation/webkit/wkwebextensioncontrollerdelegate), but macOS rejected this Safari handler for Corpus during testing because the host lacks a private Apple entitlement. Corpus does not request that entitlement, relay vault data or simulate native replies. Features that require the helper, such as desktop unlock, are unavailable. Do not rely on native clipboard fallback or related-origin passkey handling. Website support and Proton account policies may vary.

## Compatibility

Corpus discovers Safari Web Extensions in the PlugIns directories of apps in local, user and system Applications folders, including up to three levels of subfolders. Legacy native Safari App Extensions, standalone Safari content blockers, unpacked directories and downloads are not supported. No marketplace or second installation is needed.

This is a WebKit host, not Safari. Optional API or host requests are denied. Extensions requiring native messaging are rejected except for the verified web-only Proton Pass configuration above. Extensions relying on a companion app, extra site grants, browser-specific APIs, tab creation, commands or custom context menus may not work. The Extensions list reports signature, manifest and loading errors. Discovery is not a guarantee of compatibility. Top-level extension pages need the owning extension’s web view configuration; embedded frames are subject to WebKit’s web-accessible resource rules.

## Trust and storage

- `Corpus/Extensions/ExtensionDiscovery.swift` reads the extension point from Info.plist without loading an app executable. Security.framework checks the .appex signature and sealed resources, Apple signing chain, signing identifier and team ID. The scanner compares the code hash before and after [WebKit](https://developer.apple.com/documentation/webkit/wkwebextension) parses a new bundle. Explicit approval checks the bundle again. Scans are not a continuous filesystem monitor. Only approve trusted publishers.
- `ExtensionApproval.swift` stores the reviewed sets, signing identity, build and random extension origin in profile-keyed user defaults. This is separate from project and session data. The [extension controller](https://developer.apple.com/documentation/webkit/wkwebextensioncontroller) uses WebKit’s default persistent configuration for the default profile and a UUID-keyed configuration for each additional regular profile. Each uses its own profile’s website store. Its stable per-extension origin allows WebKit to restore extension storage. A different signing team gets a fresh origin.
- `ExtensionHost.swift` checks enabled extensions before first navigation, on app activation and on a Settings scan. Only approved capabilities are granted before loading. No host is attached in private browsing or if startup falls back to an unsaved session. Inactive regular profiles can still run background work; their extensions cannot see private tabs.
- `ExtensionBridge.swift` exposes one virtual window per profile with live web panes in creation order. Sleeping panes are closed and reopened from the extension’s perspective. Terminal panes, the CLI and project data are not exposed. Both native messaging delegate routes explicitly reject requests rather than falling back to an app extension handler.

## Verification

Run `make test`. Local fixtures cover discovery and signature rejection, permission and update rules, real WebKit injection on loopback, private browsing exclusion, profile isolation, actions, options, extension storage restoration and revocation. The standard suite does not enable third-party extensions.

`make test-proton-pass` is a separate, opt-in check. It runs the installed signed extension (tested with 1.45.0 and an English UI) in a fresh profile, checks both WebAuthn hooks with already-aborted signals, and clicks the sign-in action in the popup web view. The test stops the account tab before network navigation. It does not enter credentials, read a vault, create a passkey or verify a signed assertion. Use the manual steps above for an end-to-end check.

For manual compatibility checks, review a trusted extension, test its action and options, switch profiles, relaunch, then disable it and reload the site.
