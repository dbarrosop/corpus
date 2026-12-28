// Main frame of the inspected pane only. Never retry a request or read
// the page's original streams. Treat all results as untrusted in Swift.
if (!/^https?:$/.test(location.protocol)) return false;
if (window[key]) return window[key].started;

const originalFetch = window.fetch;
const proto = XMLHttpRequest.prototype;
const {open, send, setRequestHeader} = proto;
const requests = new WeakMap();
const queue = new Map();
const readers = new Set();
let active = true;
let serial = 0, discarded = 0, pending = "";
const now = () => performance.timeOrigin + performance.now();
function target(value) {
    const url = new URL(value, document.baseURI);
    return /^https?:$/.test(url.protocol) && !url.username && !url.password ? url.href : null;
}
function headers(source) {
    return Object.fromEntries(new Headers(source));
}
function appendHeader(fields, name, value) {
    name = name.toLowerCase();
    fields[name] = name in fields ? fields[name] + ", " + value : value;
}
function publish(item) {
    if (active && item.id > discarded) queue.set(item.id, item);
}
function setBytes(item, field, bytes) {
    // Preserve arbitrary binary data, including non-UTF8 text, losslessly.
    try {
        const text = new TextDecoder("utf-8", {fatal: true, ignoreBOM: true}).decode(bytes);
        if (!text.includes("\0")) { item[field] = text; return; }
    } catch {}
    const parts = [];
    for (let i = 0; i < bytes.length; i += 24576) {
        parts.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 24576))));
    }
    item[field] = parts.join("");
    item[field + "Encoding"] = "base64";
}
async function readStream(item, field, stream, events = false) {
    const reader = stream.getReader();
    const state = field + "State";
    const chunks = [], decoder = events ? new TextDecoder() : null;
    readers.add(reader);
    item[state] = "reading";
    try {
        while (active && item.id > discarded) {
            const {done, value} = await reader.read();
            if (done) break;
            if (decoder) {
                item[field] = (item[field] || "") + decoder.decode(value, {stream: true});
                publish(item);
            } else chunks.push(value);
        }
        if (!active || item.id <= discarded) return;
        if (decoder) item[field] = (item[field] || "") + decoder.decode();
        else setBytes(item, field, new Uint8Array(await new Blob(chunks).arrayBuffer()));
        delete item[state];
    } finally {
        readers.delete(reader);
        publish(item);
    }
}
function unavailable(item, field) {
    item[field + "State"] = "unavailable";
    publish(item);
}
function begin(type, url, method, request, body, clone) {
    const item = {id: ++serial, start: now(), type, url, method, request};
    try {
        if (clone?.body) {
            readStream(item, "payload", clone.body).catch(() => unavailable(item, "payload"));
        } else if (body == null) item.payloadState = "empty";
        else if (typeof body === "string") item.payload = body;
        else if (body instanceof URLSearchParams) item.payload = body.toString();
        else if (body instanceof ReadableStream) item.payloadState = "stream";
        else if (body instanceof Document) item.payload = new XMLSerializer().serializeToString(body);
        else {
            // Chromium can serialize FormData (including files), blobs and byte
            // buffers without sending them. Keep the matching multipart boundary.
            const encoded = new Response(body);
            const mime = encoded.headers.get("content-type");
            if (mime) request["content-type"] ??= mime;
            readStream(item, "payload", encoded.body).catch(() => unavailable(item, "payload"));
        }
    } catch { unavailable(item, "payload"); }
    publish(item);
    return item;
}
function complete(item, status, failure) {
    item.status = status || undefined;
    item.failure = failure;
    item.duration = Math.max(0, now() - item.start);
    publish(item);
}
function fetchWrapper(input, init) {
    // A Request is already consumed by the time fetch returns.
    let clone;
    try {
        if (active && input instanceof Request && input.body && init?.body == null && target(input.url))
            clone = input.clone();
    } catch {}
    const result = originalFetch.apply(this, arguments);
    try {
        if (!active) return result;
        const request = input instanceof Request ? input : null;
        const url = target(request ? request.url : input);
        if (!url) return result;
        const item = begin("fetch", url, init?.method ?? request?.method ?? "GET",
                           headers(init?.headers ?? request?.headers), init?.body, clone);
        result.then(response => {
            if (!active || item.id <= discarded) return;
            complete(item, response.status);
            if (response.type.startsWith("opaque")) { item.previewState = "opaque"; return; }
            item.response = headers(response.headers);
            if (!response.body) { item.previewState = "empty"; return; }
            const events = /^text\/event-stream/i.test(item.response["content-type"] || "");
            return readStream(item, "preview", response.clone().body, events);
        }, () => complete(item, 0, "Fetch failed or was cancelled")).catch(() => unavailable(item, "preview"));
    } catch {}
    return result;
}
function openWrapper(method, url) {
    const result = open.apply(this, arguments);
    requests.delete(this);
    try {
        const path = target(url);
        if (active && path) requests.set(this, {method, url: path, headers: Object.create(null)});
    } catch {}
    return result;
}
function setHeaderWrapper(name, value) {
    const result = setRequestHeader.apply(this, arguments);
    const request = requests.get(this);
    if (request && typeof name === "string" && typeof value === "string")
        appendHeader(request.headers, name, value);
    return result;
}
function sendWrapper(body) {
    const request = requests.get(this);
    if (!active || !request) return send.apply(this, arguments);
    const item = begin("xmlhttprequest", request.url, request.method, request.headers, body);
    const done = () => {
        if (!active || item.id <= discarded) return;
        complete(item, this.status, this.status ? undefined : "XHR failed or was cancelled");
        try {
            item.response = Object.create(null);
            for (const line of this.getAllResponseHeaders().split(/\r?\n/)) {
                const colon = line.indexOf(":");
                if (colon > 0) appendHeader(item.response, line.slice(0, colon), line.slice(colon + 1).trim());
            }
            if (!this.status) return;
            if (!this.responseType || this.responseType === "text") item.preview = this.responseText;
            else if (this.responseType === "json") item.preview = JSON.stringify(this.response);
            else if (this.response == null) item.previewState = "empty";
            else if (this.responseType === "arraybuffer") setBytes(item, "preview", new Uint8Array(this.response));
            else if (this.responseType === "blob") {
                readStream(item, "preview", this.response.stream()).catch(() => unavailable(item, "preview"));
            } else if (this.responseType === "document") item.preview = new XMLSerializer().serializeToString(this.response);
        } catch { unavailable(item, "preview"); }
    };
    this.addEventListener("loadend", done, {once: true});
    try { return send.apply(this, arguments); }
    catch (error) {
        this.removeEventListener("loadend", done);
        complete(item, 0, "XHR send failed");
        throw error;
    }
}
function clear() {
    discarded = serial;
    pending = "";
    queue.clear();
    for (const reader of readers) reader.cancel().catch(() => {});
    readers.clear();
}
function close() {
    active = false;
    clear();
    if (window.fetch === fetchWrapper) window.fetch = originalFetch;
    if (proto.open === openWrapper) proto.open = open;
    if (proto.send === sendWrapper) proto.send = send;
    if (proto.setRequestHeader === setHeaderWrapper) proto.setRequestHeader = setRequestHeader;
    removeEventListener("pagehide", close);
    delete window[key];
}
function drain() {
    // Page the transport, not the content. Don't split a surrogate pair
    // between Chromium string conversions.
    if (!pending) {
        const batch = [];
        for (const [id, item] of queue) {
            batch.push(item);
            queue.delete(id);
            if (batch.length === 32) break;
        }
        pending = JSON.stringify(batch);
    }
    let end = 512 * 1024;
    if (/[\uD800-\uDBFF]/.test(pending.charAt(end - 1))) end--;
    const part = pending.slice(0, end);
    pending = pending.slice(end);
    return {part, continued: !!pending, more: queue.size > 0};
}
const started = now();
Object.defineProperty(window, key, {value: {close, drain, clear, started}, configurable: true});
addEventListener("pagehide", close, {once: true});
window.fetch = fetchWrapper;
proto.open = openWrapper;
proto.send = sendWrapper;
proto.setRequestHeader = setHeaderWrapper;
if (window.fetch !== fetchWrapper || proto.open !== openWrapper || proto.send !== sendWrapper) {
    close();
    return false;
}
return started;
