extension NetworkRecorder {
    // Runs only in the inspected web view's isolated main-frame world.
    // Backfill the existing buffer once, then drain an independent bounded
    // observer without clearing or resizing the page's timing buffer.
    static let timing = #"""
    if (!window[key]) {
        const samples = [], errors = [];
        const positive = n => Number.isFinite(n) && n > 0 ? n : undefined;
        function push(e) {
            let url;
            try { url = new URL(e.name); } catch { return; }
            if (!/^https?:$/.test(url.protocol) || url.pathname.length > 4000) return;
            const elapsed = (a, b) => a > 0 && b >= a ? b - a : undefined;
            samples.push({
                url: url.origin + url.pathname,
                type: e.entryType === "navigation" ? "navigation" : e.initiatorType || "other",
                start: performance.timeOrigin + e.startTime, duration: Math.max(0, e.duration),
                status: positive(e.responseStatus), transfer: positive(e.transferSize),
                encoded: positive(e.encodedBodySize), decoded: positive(e.decodedBodySize),
                transport: e.nextHopProtocol || undefined,
                dns: elapsed(e.domainLookupStart, e.domainLookupEnd),
                connect: elapsed(e.connectStart, e.connectEnd), tls: elapsed(e.secureConnectionStart, e.connectEnd),
                wait: elapsed(e.requestStart, e.responseStart), download: elapsed(e.responseStart, e.responseEnd),
                firstByte: positive(e.responseStart - e.startTime)
            });
            if (samples.length > 500) samples.shift();
        }
        let lastNavigation;
        function navigation() {
            const nav = performance.getEntriesByType("navigation")[0];
            if (nav && nav.loadEventEnd !== lastNavigation) {
                lastNavigation = nav.loadEventEnd;
                push(nav);
            }
        }
        function report(event) {
            if (!event.isTrusted) return;
            errors.push(String(event.message || "Unhandled promise rejection").slice(0, 1000)
                + (event.lineno ? " (line " + event.lineno + ")" : ""));
            if (errors.length > 50) errors.shift();
        }
        const observer = new PerformanceObserver(list => list.getEntries().forEach(push));
        observer.observe({entryTypes: ["resource"]});
        if (backfill) performance.getEntriesByType("resource").slice(-499).forEach(push);
        function close() {
            observer.disconnect();
            removeEventListener("error", report);
            removeEventListener("unhandledrejection", report);
            removeEventListener("pagehide", close);
            delete window[key];
        }
        addEventListener("pagehide", close, {once:true});
        addEventListener("error", report);
        addEventListener("unhandledrejection", report);
        window[key] = {close, drain() {
            if (backfill) navigation();
            return JSON.stringify({samples: samples.splice(0, 125), errors: errors.splice(0)});
        }};
    }
    return prime ? null : window[key].drain();
    """#
}
