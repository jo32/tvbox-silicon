import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

// The app fetches subscriptions as Android TVBox does (HTTPClient.subscriptionUserAgent): some servers answer only it.
export const SUBSCRIPTION_UA = 'okhttp/3.12.13';
export const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';

// A subscription, script or JAR named by a path or an address. Local paths become file: URLs so that
// relative `api`/`ext`/`jar` entries resolve the same way the app resolves them against the subscription address.
export function toURL(input, base) {
    if (input instanceof URL) return input;
    const text = String(input).trim();
    if (/^[a-z][a-z0-9+.-]*:\/\//i.test(text) && !/^[a-z]:[\\/]/i.test(text)) return new URL(text);
    if (base) return new URL(text, base);
    return pathToFileURL(path.resolve(text));
}

export async function fetchBytes(url, { headers = {}, timeout = 30000, limit } = {}) {
    url = toURL(url);
    if (url.protocol === 'file:') {
        if (!limit) return { data: fs.readFileSync(fileURLToPath(url)), status: 200, headers: {}, url };
        // Only the head that was asked for: a local spider can be any size.
        const file = fs.openSync(fileURLToPath(url), 'r');
        try {
            const buffer = Buffer.alloc(limit);
            const read = fs.readSync(file, buffer, 0, limit, 0);
            return { data: buffer.subarray(0, read), status: 200, headers: {}, url };
        } finally { fs.closeSync(file); }
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(new Error(`timed out after ${timeout / 1000}s`)), timeout);
    const { url: bare, authorization } = takeCredentials(url);
    // Header names are case-insensitive: a site's own `user-agent` must replace the default,
    // not sit beside it (the two were joined into one header and the site's agent never took effect).
    const sent = {};
    for (const [name, value] of Object.entries(headers)) {
        for (const existing of Object.keys(sent)) if (existing.toLowerCase() === name.toLowerCase()) delete sent[existing];
        sent[name] = value;
    }
    if (!Object.keys(sent).some(name => name.toLowerCase() === 'user-agent')) sent['User-Agent'] = UA;
    if (authorization && !Object.keys(sent).some(h => h.toLowerCase() === 'authorization')) sent.Authorization = authorization;
    try {
        // Redirects follow fetch's own rule: the Authorization header is dropped when the origin changes.
        const response = await fetch(bare, { headers: sent, signal: controller.signal, redirect: 'follow' });
        let data;
        if (limit && response.body) {
            const chunks = []; let size = 0;
            for await (const chunk of response.body) { chunks.push(chunk); size += chunk.length; if (size >= limit) break; }
            data = Buffer.concat(chunks).subarray(0, limit);
            controller.abort();
        } else data = Buffer.from(await response.arrayBuffer());
        if (!response.ok) {
            const error = new Error(`HTTP ${response.status} from ${url.host}`);
            error.status = response.status; error.data = data;
            throw error;
        }
        // The address handed back keeps the login while it stays on the same origin, so relative `api`/`ext`/`jar`
        // entries resolve with it and authenticate the same way; a redirect elsewhere leaves it behind.
        const landed = new URL(response.url || bare);
        if (authorization && landed.origin === bare.origin) { landed.username = url.username; landed.password = url.password; }
        return { data, status: response.status, headers: Object.fromEntries(response.headers), url: landed };
    } catch (error) {
        if (error.name === 'AbortError' || error.name === 'TimeoutError') throw new Error(`${url.host}: timed out after ${timeout / 1000}s`);
        if (error.status) throw error;
        throw new Error(scrubbed(`${url.host || redact(url)}: ${error.cause?.code || error.cause?.message || error.message}`, url));
    } finally { clearTimeout(timer); }
}

export async function fetchText(url, options) { return (await fetchBytes(url, options)).data.toString('utf8'); }

// A subscription address can carry its login (`https://user:pass@host/…`, Xiaoya #1180): the app's URLSession
// answers the Basic challenge from it, but Node's fetch refuses a URL with credentials outright — and its error
// message repeats the password. So the userinfo comes out of the address and goes in an Authorization header
// instead, the way the challenge would have sent it.
// A password may contain a '%' that is not a valid escape (`pa%ss`): `new URL` keeps it, but `decodeURIComponent`
// throws, which used to abort the whole fetch with a bare "URI malformed". Keep the component verbatim in that
// case, as `scrubbed` below already does.
function decodeComponent(text) {
    try { return decodeURIComponent(text); } catch { return text; }
}
export function takeCredentials(url) {
    if (!url.username && !url.password) return { url, authorization: null };
    const user = decodeComponent(url.username), pass = decodeComponent(url.password);
    const bare = new URL(url);
    bare.username = ''; bare.password = '';
    return { url: bare, authorization: 'Basic ' + Buffer.from(`${user}:${pass}`).toString('base64') };
}

/// The address as it may be shown: never with its password.
export function redact(url) {
    const text = url instanceof URL ? url.href : String(url);
    try { return takeCredentials(new URL(text)).url.href; } catch { return text; }
}

/// An error's words with any password the address carried taken out.
function scrubbed(text, url) {
    let out = String(text);
    for (const secret of [url.password, url.username]) {
        if (!secret) continue;
        out = out.split(secret).join('…');
        try { out = out.split(decodeURIComponent(secret)).join('…'); } catch { }
    }
    return out;
}
