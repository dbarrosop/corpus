# Developer tools

Open **Develop → Developer Tools** (⇧⌘J) or go straight to **Network** (⇧⌘E). The tools dock below the page, beside the sidebar. Network and Console start recording immediately and follow the inspected browser pane through reloads and navigations.

- **Resize:** drag the horizontal divider above the tools. The window remembers the dock height when you minimize, maximize or reopen it.
- **Minimize (−):** collapse the tools to a bar showing the network request count. Network and Console keep capturing. Click the bar or press ⇧⌘J to restore the previous section. ⇧⌘E restores directly to Network.
- **Maximize (diagonal arrows):** fill the area beside the sidebar. Click the arrows again to return to the previous height.
- **Close (×):** stop capture and discard the logs. Switching panes or layouts, or terminating the page process, also ends the inspection session.

Capture stays in memory. Long sessions, large bodies and live streams can use substantial memory. Clear the logs or close the panel to release them. **URLs, headers, bodies, copied commands and HAR files can contain credentials.** Clipboard copies and saved files are not private, even in a private pane.

## Network

1. Reproduce the request or reload from origin (⌥⌘R). Existing pages can backfill timings from WebKit’s resource buffer, but not earlier headers or bodies. Corpus never reissues a request to fill in missing data.
2. Sort by clicking a column heading, filter by resource type, or search for terms like `POST /api`, a query parameter or `404`. Non-2xx statuses and failed requests appear in red. **Errors only** shows HTTP failures and captured errors, not redirects. The waterfall is relative to the earliest visible request. The pale part represents time to first byte when available.
3. Select a row to inspect **Headers**, **Payload**, **Response** and **Timing**. Timing includes DNS, connection, TLS, waiting, download, encoded and decoded sizes where available. TLS is included in connection time.
4. **Preserve Log** keeps rows when navigating in the same pane. **Pause** stops Network recording without affecting Console. **Clear** discards the current network log without clearing the page’s timing buffer. Corpus does not evict requests at a fixed row count.

### Inspecting requests

**Headers** shows the full URL, decoded query parameters (including repeated names), and all available request and response headers. Right-click a value to copy it. Navigation headers come from WebKit. For Fetch and XHR, the panel shows headers supplied by the page and response headers WebKit lets it read. This includes authorization, cookies and custom headers when exposed. WebKit can add or remove headers before sending, and normally hides browser-managed cookies and Set-Cookie from page scripts.

**Payload** and **Response** show captured bodies without a preview length limit, including cross-origin requests. You can format JSON, copy the original content, or use **Save Body** to write it to a file. Binary content is displayed as Base64 and saved as bytes. Multipart form payloads are reconstructed with a matching boundary. Fetch reads clones, not the page’s original streams. Event streams update as data arrives. A live upload stream supplied directly by the page may not be readable without changing the request.

### Copy and export

- Right-click a row and choose **Copy as cURL** to copy the captured method, URL, headers and request body as a shell-quoted command. Corpus never runs it. Check it before running or sharing: it can include authentication material and repeat a state-changing request. If WebKit only provided a URL, the command is a GET. Binary bodies use macOS `base64 -D`.
- **Export HAR** saves the filtered rows in HAR 1.2 format with captured query parameters, headers, cookies, bodies and timings. Binary responses use HAR’s Base64 encoding; binary requests use `postData._encoding`. Select **Omit queries, headers, cookies and bodies** in the save panel for a smaller, redacted archive. Hosts and paths can still identify people or contain secrets. Missing methods are marked UNKNOWN. Missing sizes and timings use -1 or zero; phase totals may not cover full duration.

## Console

Console captures new messages and uncaught errors as soon as the tools open, including at document start on subsequent pages. It keeps output and command history across navigation. **Clear** removes output, not command history. Run JavaScript in the current page with Return or **Run**. Use ↑/↓ to recall commands.

Objects are snapshots of their own properties at log time, not live references. Nested objects, arrays, maps, sets and circular references are represented in the output. Accessors are labeled rather than invoked.

## Elements and Overview

**Elements** follows DOM mutations while open. Enter a CSS selector and press Return to list matching elements. Select a node to inspect its dimensions, all computed properties reported by WebKit, or its full outer HTML. Filter computed properties by name or value. **Edit Inline CSS** edits the element’s style attribute; **Edit HTML** replaces its outer HTML. Apply with ⌘Return or cancel. Changes affect the live document, not the site’s source files, and the site may overwrite them.

**Overview** shows document, viewport, security and navigation metrics. Use **Refresh** for a new snapshot.

## WebKit coverage

The panel combines main-frame navigation events, Resource Timing and instrumentation of the top page’s Fetch, XMLHttpRequest and console APIs. The page can detect, alter or bypass instrumentation. Timing rows and API events are paired by document, initiator type, request URL (including the query, ignoring the fragment) and nearby start time. Simultaneous identical requests may be ambiguous.

WebKit can withhold status, size, timing, browser-added headers and opaque response bodies. A dash means not available, not necessarily a failure or a cache hit. The panel cannot show all redirect hops, worker and iframe traffic, WebSocket frames or every early or failed request. CORS still applies. For engine-level inspection, enable developer features under **Safari → Settings → Advanced**, allow Web Inspector for the Corpus page (⌥⌘I), then select the page under Safari’s **Develop** menu for this Mac.
