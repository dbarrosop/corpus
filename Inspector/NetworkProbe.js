// Optional, top-frame only. Called with callAsyncJavaScript arguments key,
// origin and allowed. No native bridge. Do not retry requests or consume
// their original streams. Treat all results from this world as untrusted.
if (location.origin !== origin || !/^https?:$/.test(location.protocol)) return false;
if (window[key]) return window[key].started;

const originalFetch = window.fetch;
const proto = XMLHttpRequest.prototype;
const {open, send, setRequestHeader} = proto;
const requests = new WeakMap();
const queue = new Map();
const readers = new Set();
let active = true;
let serial = 0, discarded = 0;
const limit = 16384;
const clip = s => s.length > limit ? s.slice(0, limit) + "\n… (truncated)" : s;
const now = () => performance.timeOrigin + performance.now();
const textual = type => /^(text\/|application\/(?:[\w.-]+\+)?(?:json|xml|javascript|x-www-form-urlencoded)\b)/i.test(type);
function target(value) {
    const url = new URL(value, document.baseURI);
    return /^https?:$/.test(url.protocol) && !url.username && !url.password && url.pathname.length < 4000
        ? url.origin + url.pathname : null;
}
function headers(source) {
    const fields = {};
    if (source) for (const [name, value] of new Headers(source)) {
        if (allowed.includes(name)) fields[name] = value.slice(0, 512);
    }
    return fields;
}
function publish(item) {
    if (!active || item.id <= discarded) return;
    queue.set(item.id, item);
    if (queue.size > 80) queue.delete(queue.keys().next().value);
}
function begin(type, url, method, request, body) {
    const item = {id: ++serial, start: now(), type, url, method};
    if (url.startsWith(origin + "/")) {
        item.request = request;
        if (typeof body === "string" && textual(request["content-type"] || "text/plain")) item.payload = clip(body);
        else if (body instanceof URLSearchParams) item.payload = clip(body.toString());
        else item.payloadState = body == null ? "empty" : "unsupported";
    }
    publish(item);
    return item;
}
function complete(item, status, failure) {
    if (!active) return;
    item.status = status || undefined;
    item.failure = failure;
    item.duration = Math.max(0, now() - item.start);
    publish(item);
}
async function preview(item, response) {
    const type = item.response["content-type"] || "";
    if (!active || !response.body) { item.previewState = "empty"; return; }
    if (/^text\/event-stream/i.test(type)) { item.previewState = "stream"; return; }
    if (!textual(type)) { item.previewState = "unsupported"; return; }
    if (readers.size >= 16) { item.previewState = "busy"; return; }
    item.previewState = "reading";
    const reader = response.clone().body.getReader();
    readers.add(reader);
    const decoder = new TextDecoder();
    let text = "";
    try {
        while (active && text.length <= limit) {
            const {done, value} = await reader.read();
            if (done) break;
            text += decoder.decode(value.subarray(0, limit + 1), {stream: true});
            if (value.length > limit) { text += "\n… (truncated)"; break; }
        }
        item.preview = clip(text + decoder.decode());
        delete item.previewState;
        publish(item);
    } finally {
        readers.delete(reader);
        reader.cancel().catch(() => {});
    }
}
function fetchWrapper(input, init) {
    const result = originalFetch.apply(this, arguments);
    try {
        if (!active) return result;
        const request = input instanceof Request ? input : null;
        const url = target(request ? request.url : input);
        if (!url) return result;
        const item = begin("fetch", url, init?.method ?? request?.method ?? "GET",
                           headers(init?.headers ?? request?.headers), init?.body);
        if (request?.body && init?.body == null && item.request) item.payloadState = "request";
        result.then(response => {
            if (!active) return;
            complete(item, response.status);
            // Never retry or bypass CORS. Only inspect a response that
            // WebKit exposes to the calling page itself.
            if (response.type.startsWith("opaque")) { item.previewState = "opaque"; return; }
            item.response = headers(response.headers);
            preview(item, response).catch(() => { item.previewState = "unavailable"; publish(item); });
        }, () => complete(item, 0, "Fetch failed or was cancelled")).catch(() => {});
    } catch {}
    return result;
}
function openWrapper(method, url) {
    const result = open.apply(this, arguments);
    requests.delete(this);
    try {
        const path = target(url);
        if (active && path) requests.set(this, {method, url: path, headers: {}});
    } catch {}
    return result;
}
function setHeaderWrapper(name, value) {
    const result = setRequestHeader.apply(this, arguments);
    const request = requests.get(this);
    if (request && typeof name === "string" && allowed.includes(name.toLowerCase()) && typeof value === "string")
        request.headers[name.toLowerCase()] = value.slice(0, 512);
    return result;
}
function sendWrapper(body) {
    const request = requests.get(this);
    if (!active || !request) return send.apply(this, arguments);
    const item = begin("xmlhttprequest", request.url, request.method, request.headers, body);
    const done = () => {
        if (!active) return;
        complete(item, this.status, this.status ? undefined : "XHR failed or was cancelled");
        try {
            if (!target(this.responseURL)) return;
            item.response = {};
            for (const line of this.getAllResponseHeaders().split(/\r?\n/)) {
                const colon = line.indexOf(":");
                const name = line.slice(0, colon).toLowerCase();
                if (allowed.includes(name)) item.response[name] = line.slice(colon + 1).trim().slice(0, 512);
            }
            if (this.responseType === "json") {
                if (this.response == null) item.previewState = "empty";
                else if (Number(item.response["content-length"]) > 1048576) item.previewState = "large";
                else item.preview = clip(JSON.stringify(this.response));
            } else if ((!this.responseType || this.responseType === "text") && textual(item.response["content-type"] || "")) {
                item.preview = clip(this.responseText);
            } else item.previewState = "unsupported";
        } catch { item.previewState = "unavailable"; }
    };
    this.addEventListener("loadend", done, {once: true});
    try { return send.apply(this, arguments); }
    catch (error) {
        this.removeEventListener("loadend", done);
        complete(item, 0, "XHR send failed");
        throw error;
    }
}
function close() {
    active = false;
    queue.clear();
    for (const reader of readers) reader.cancel().catch(() => {});
    readers.clear();
    if (window.fetch === fetchWrapper) window.fetch = originalFetch;
    if (proto.open === openWrapper) proto.open = open;
    if (proto.send === sendWrapper) proto.send = send;
    if (proto.setRequestHeader === setHeaderWrapper) proto.setRequestHeader = setRequestHeader;
    removeEventListener("pagehide", close);
    delete window[key];
}
function drain() {
    const batch = [...queue.values()].slice(0, 16);
    const json = JSON.stringify(batch);
    for (const item of batch) queue.delete(item.id);
    return json;
}
const started = now();
function clear() { discarded = serial; queue.clear(); }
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
