# Chromium DevTools

Focus a browser pane and choose **Develop → Show Chromium DevTools** (⇧⌘J). CorpusLab docks Chromium’s own DevTools below the page, beside the sidebar. Use **⌥⌘I** to toggle the dock or **⇧⌘E** to open the Network panel directly. On narrow windows, open the **»** menu in the DevTools tab strip to find more panels.

- **Resize:** drag the divider above the dock. CorpusLab remembers the height for this window.
- **Minimize (−):** collapse the dock without detaching the inspector. Click the bar or press ⇧⌘J to restore it. Network recording continues if enabled.
- **Maximize (diagonal arrows):** fill the area beside the sidebar. Click again to return to the previous height.
- **Close (×):** detach DevTools and return to the page. Switching tabs, panes or layouts also closes the dock. Reloading or navigating in the inspected pane keeps it attached.

## Inspecting a request

Open Network **before** reproducing the request. Use **⌥⌘R** to reload from origin, and enable **Preserve log** in Network if you need requests from before a navigation. Select a request to examine its headers, payload, response, initiator and timing. To copy it, right-click the request and choose **Copy → Copy as cURL**. The separate **Develop → Copy Page URL as cURL** command copies only the page URL as a GET.

Use **Elements** to inspect live DOM and styles, **Console** to evaluate JavaScript, **Sources** to debug, **Performance** to record a profile and **Application** to inspect storage. Chromium controls the panels, recording options, log retention and exports. CorpusLab does not wrap the page’s Fetch, XHR or Console APIs or open a remote debugging port.

## Sharing a HAR

Use **Network → Export HAR** in Chromium DevTools. Its sanitized export omits sensitive headers such as `Cookie`, `Set-Cookie` and `Authorization`, **not all private data**. URLs and query strings, other headers, request payloads and response bodies can still be present. CorpusLab does not apply a second redaction pass. Inspect the file locally and remove sensitive fields before sharing it.

**Only run code you trust.** Copied commands and exported files can contain credentials and private page data, even when the inspected page is private. Review them before sharing.
