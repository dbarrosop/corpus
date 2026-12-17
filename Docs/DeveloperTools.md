# Developer tools

Open **Develop → Developer Tools** (⇧⌘J), or go straight to **Network** (⇧⌘E). The native panel follows the current browser pane through reloads and navigations. Switching panes or layouts, closing the panel or terminating the page process ends the inspection session. Closing the panel discards the log. Private panes use the same explicit tools; clipboard copies and exported files are not private.

## Network

1. Open Network and reload (⌥⌘R) to see the main document request, selected headers and resource timings. Existing pages can backfill only what remains in the browser's timing buffer. The inspector doesn't reissue requests to get missing data.
2. Click column headings to sort, choose a resource type, or type terms like `POST /api`, a hostname or `404`. **Errors only** shows known HTTP failures and captured errors. The waterfall is relative to the earliest visible request. The pale part of each bar represents time to first byte when available.
3. Select a request for **Headers**, **Payload**, **Response** and **Timing**. Timing includes DNS, connection, TLS, waiting, download, encoded and decoded sizes where available. TLS is included in connection time. JSON previews can be formatted. Right-click a row to copy the URL or a URL-only cURL command; this is not authenticated request replay.
4. **Preserve Log** keeps rows when navigating in the same pane. **Pause** stops recording. **Clear** removes the current rows without clearing the page's timing buffer. The log holds at most 500 requests in memory, and bursts beyond the capture queues may be dropped.
5. **Export HAR** saves the filtered rows as a partial HAR 1.2 file. It omits queries, fragments, cookies, headers and body previews. Hostnames and paths can still identify people or contain secrets; inspect before sharing. Missing methods are marked UNKNOWN. Missing sizes and timings use -1 or zero; phase totals may not cover full duration.

### Inspecting API calls

For more detail, turn on **API Details** on a trusted HTTP(S) page *before* reproducing the request. This explicitly wraps the top page’s Fetch and XMLHttpRequest APIs. It captures same-origin request headers and string or URL-encoded request bodies. Response previews (up to 16K characters) include text and JSON the page can read, including CORS-readable responses from a separate API origin. No cross-origin request bodies or request headers are collected. Fetch previews read a clone, not the page’s response stream. Opaque responses remain inaccessible. Query strings and fragments are stripped from displayed URLs. The header allow-list excludes authorization, cookies, arbitrary custom headers and referrers.

Bodies can still contain passwords, tokens or personal data. Instrumentation can affect page behavior; the page can detect, alter or bypass it. Turning it off stops future collection; clear the log to discard previous previews. The probe starts immediately for the current page and at document start on same-origin reloads in this pane only. Earlier requests have timings only: repeat the action or reload after turning on capture. Changing origin turns the option off. With Preserve Log on, previous rows remain visible until cleared.

### Coverage

The public WKWebView APIs do not expose a complete browser network trace. The panel combines main-frame navigation delegate events with the main document’s PerformanceObserver and Resource Timing entries in an isolated content world. Data is sampled while the tools are open, not captured by a proxy or a profile-wide user script. Timing rows and API events are paired by document, initiator type, sanitized URL and nearby start time. Simultaneous identical requests may be ambiguous.

WebKit may withhold status, size or timing, especially for cross-origin and cached resources. A dash means not available, not necessarily a failure or a cache hit. The panel cannot show all redirect hops, automatic headers, worker and iframe traffic, WebSocket frames, binary bodies or every early/failed request. For deeper inspection, enable developer features under **Safari → Settings → Advanced**, allow Web Inspector for the Corpus page (⌥⌘I), then select the page under Safari’s **Develop** menu for this Mac. Disable access again when finished.

## Other tabs

- **Overview:** refresh a snapshot of document, viewport, security and navigation metrics.
- **Elements:** browse an indented DOM snapshot or enter a CSS selector and press Return. Select an element for its dimensions, common computed styles or HTML. The list is limited to 1,000 matches and HTML to 50,000 characters. Refresh after dynamic page changes.
- **Console:** run JavaScript in the actual page with Return or Run. Use ↑/↓ for this document’s command history. Only run code you trust. While recording, the isolated observer also collects available uncaught page errors. **Capture Console** optionally wraps log, info, warn, error and debug for this document. It records new messages, not earlier ones, and shows placeholders instead of invoking object getters. Navigation clears the console, command history and element snapshot and stops console wrapping.

No native script message handler, terminal access, private WebKit inspector selector or persistent diagnostics database is used.
