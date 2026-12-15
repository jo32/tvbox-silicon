import vm from 'node:vm';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import http from 'node:http';
import { createRequire } from 'node:module';
import zlib from 'node:zlib';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import { Worker, MessageChannel, receiveMessageOnPort } from 'node:worker_threads';
import { inspect } from 'node:util';

const serving = process.argv[2] === '--serve';
const input = JSON.parse(fs.readFileSync(process.argv[serving ? 3 : 2], 'utf8'));
const cache = input.cache;
const profile = input.profile || path.join(cache, 'profile');
const assets = path.join(path.dirname(fileURLToPath(import.meta.url)), 'assets');
fs.mkdirSync(profile, { recursive: true });
fs.mkdirSync(path.join(cache, 'responses'), { recursive: true });
const prefsFile = path.join(profile, 'preferences.json');
let preferences = {};
try { preferences = JSON.parse(fs.readFileSync(prefsFile, 'utf8')); } catch { }
let lastFailure;
function writeJSON(file, object) {
    fs.writeFileSync(file + '.tmp', JSON.stringify(object));
    fs.renameSync(file + '.tmp', file);
}
// Bundles log anything through console, also from their own uncaughtException listeners, and Node ends the process
// (exit code 7; in the app, the app itself) when an uncaughtException listener throws. So logging never throws: what JSON
// can't write (a circular object, a BigInt) is written as Node's own console writes it, and a failed write is dropped.
function logText(value) {
    if (typeof value === 'string') return value;
    try { return JSON.stringify(value); } catch { return inspect(value); }
}
function log(...values) {
    try { process.stderr.write(values.map(logText).join(' ') + '\n'); } catch { }
}
// A thrown value need not be an Error: one without a prototype has no string form.
function thrownText(error) {
    try { return error?.stack || String(error); } catch { return error; }
}
function envelope(error) {
    log(error.stack || error.message || error);
    // A spider that parses a failed response (an HTML error page, an empty body) throws a SyntaxError.
    // The failed request is the real cause, so report it instead (by name: spiders may run in another realm).
    if (error?.name === 'SyntaxError' && lastFailure) error = lastFailure;
    if (error.remote) return { error: error.message, errorCode: error.status ? 'source_http' : 'source_network', host: error.remote, status: error.status };
    return { error: String(error), errorCode: 'script_error' };
}
function remoteError(host, status, message) { return Object.assign(new Error(message), { remote: host, status }); }

// Spiders and the module loader call HTTP synchronously (drpy's `http(url, {async: false})`,
// `sourceFor`). Node has no synchronous `fetch`, so the real `fetch` runs on a worker thread and
// this thread blocks on it with `Atomics.wait`, then drains the reply with `receiveMessageOnPort`.
// This keeps HTTP in-process with no child process, so the macOS sandbox can deny all exec.
const fetchWorkerSource = `
'use strict';
const { parentPort, workerData } = require('node:worker_threads');
const { port, shared } = workerData;
const signal = new Int32Array(shared);
function wake(message) { port.postMessage(message); Atomics.store(signal, 0, 1); Atomics.notify(signal, 0); }
parentPort.on('message', async (req) => {
    try {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), req.timeout + 2000);
        // Redirects are followed hop by hop, as URLSession does on iOS: a login's 302 carries the
        // Set-Cookie a named jar must keep, and fetch's own following would hide every hop but the last.
        let method = req.method, sendHeaders = { ...req.headers }, body = req.bodyBase64, current = req.url, response;
        const hops = [];
        // The named jar's cookies ride each hop for their own host; the jar itself lives on the main thread,
        // which stores every hop's Set-Cookie when the answer returns.
        const jarByHost = new Map();
        if (Array.isArray(req.jarCookies) && req.jarCookies.length) jarByHost.set(new URL(current).hostname, new Map(req.jarCookies));
        for (let hop = 0; ; hop++) {
            const jarLine = jarByHost.get(new URL(current).hostname);
            if (jarLine && jarLine.size && !Object.keys(sendHeaders).some(name => name.toLowerCase() === 'cookie')) {
                sendHeaders = { ...sendHeaders, Cookie: [...jarLine].map(([name, value]) => name + '=' + value).join('; ') };
            }
            const init = { method, headers: sendHeaders, redirect: 'manual', signal: controller.signal };
            if (body !== undefined) init.body = Buffer.from(body, 'base64');
            response = await fetch(current, init);
            const setCookies = typeof response.headers.getSetCookie === 'function' ? response.headers.getSetCookie() : [];
            if (setCookies.length) {
                hops.push({ url: current, setCookies });
                const host = new URL(current).hostname;
                if (!jarByHost.has(host)) jarByHost.set(host, new Map());
                for (const header of setCookies) {
                    const pair = header.split(';')[0], equals = pair.indexOf('=');
                    if (equals > 0) jarByHost.get(host).set(pair.slice(0, equals).trim(), pair.slice(equals + 1).trim());
                }
            }
            const location = response.headers.get('location');
            if (req.redirect !== 'follow' || !location || ![301, 302, 303, 307, 308].includes(response.status)) break;
            if (hop >= 16) throw new Error('too many redirects');
            await response.arrayBuffer().catch(() => { });
            if ((response.status === 303 && method !== 'GET' && method !== 'HEAD') || ((response.status === 301 || response.status === 302) && method === 'POST')) {
                method = 'GET'; body = undefined;
                for (const name of Object.keys(sendHeaders)) if (/^content-(encoding|language|location|type|length)$/i.test(name)) delete sendHeaders[name];
            }
            const next = new URL(location, current);
            if (next.origin !== new URL(current).origin) {
                for (const name of Object.keys(sendHeaders)) if (name.toLowerCase() === 'authorization') delete sendHeaders[name];
            }
            current = next.href;
        }
        const chunks = []; let total = 0; let overflow = false;
        if (response.body) {
            const reader = response.body.getReader();
            for (;;) {
                const { done, value } = await reader.read();
                if (done) break;
                total += value.byteLength;
                if (total > 20000000) { overflow = true; controller.abort(); break; }
                chunks.push(Buffer.from(value.buffer, value.byteOffset, value.byteLength));
            }
        }
        clearTimeout(timer);
        const headers = {};
        for (const [name, value] of response.headers) {
            if (name.toLowerCase() === 'set-cookie') continue;
            const key = name.toLowerCase();
            headers[key] = headers[key] === undefined ? value : [].concat(headers[key], value);
        }
        const cookies = typeof response.headers.getSetCookie === 'function' ? response.headers.getSetCookie() : [];
        if (cookies.length) headers['set-cookie'] = cookies.length === 1 ? cookies[0] : cookies;
        if (overflow) { wake({ error: 'Script response exceeded 20 MB' }); return; }
        wake({ status: response.status, url: current, headers, hops, bodyBase64: Buffer.concat(chunks).toString('base64') });
    } catch (error) {
        wake({ error: String((error && error.message) || error) });
    }
});
`;
const fetchChannel = new MessageChannel();
const fetchSignal = new Int32Array(new SharedArrayBuffer(4));
const fetchWorker = new Worker(fetchWorkerSource, { eval: true, workerData: { port: fetchChannel.port2, shared: fetchSignal.buffer }, transferList: [fetchChannel.port2] });
fetchWorker.unref();
let fetchWorkerError;
fetchWorker.on('error', error => { fetchWorkerError = error; Atomics.store(fetchSignal, 0, 1); Atomics.notify(fetchSignal, 0); });
function syncFetch(request) {
    if (fetchWorkerError) throw fetchWorkerError;
    Atomics.store(fetchSignal, 0, 0);
    fetchWorker.postMessage(request);
    Atomics.wait(fetchSignal, 0, 0);
    if (fetchWorkerError) throw fetchWorkerError;
    const message = receiveMessageOnPort(fetchChannel.port1);
    if (!message) throw new Error('The fetch worker returned no response');
    return message.message;
}

/** Native AES/hash/HMAC, as ScriptCrypto.swift on QuickJS. Binary fields are base64. */
function nativeCrypto(request) {
    const bytes = name => request[name + 'Text'] != null ? Buffer.from(String(request[name + 'Text']), 'utf8')
        : request[name + 'Hex'] != null ? Buffer.from(String(request[name + 'Hex']), 'hex') : Buffer.from(String(request[name] || ''), 'base64');
    const alg = String(request.alg || '').toLowerCase();
    if (request.op === 'aes') {
        const key = bytes('key'), ecb = String(request.mode || '').toUpperCase() === 'ECB';
        const name = `aes-${key.length * 8}-${ecb ? 'ecb' : 'cbc'}`;
        const cipher = (request.encrypt ? crypto.createCipheriv : crypto.createDecipheriv)(name, key, ecb ? null : bytes('iv'));
        cipher.setAutoPadding(request.padding !== false);
        const result = Buffer.concat([cipher.update(bytes('data')), cipher.final()]);
        if (request.output === 'hex') return { hex: result.toString('hex') };
        if (request.output === 'text') return { text: result.toString('utf8') };
        return { data: result.toString('base64') };
    }
    if (request.op === 'inflate') {
        const result = request.raw ? zlib.inflateRawSync(bytes('data')) : zlib.inflateSync(bytes('data'));
        if (request.output === 'hex') return { hex: result.toString('hex') };
        if (request.output === 'base64') return { data: result.toString('base64') };
        return { text: result.toString('utf8') };
    }
    if (request.op === 'hash') return { hex: crypto.createHash(alg).update(bytes('data')).digest('hex') };
    if (request.op === 'hmac') return { hex: crypto.createHmac(alg, bytes('key')).update(bytes('data')).digest('hex') };
    if (request.op === 'pow') {
        // First nonce whose hex digest of prefix+nonce starts with / equals target (ScriptCrypto.proofOfWork).
        const target = String(request.target || '').toLowerCase(), prefix = String(request.prefix || '');
        const end = Number(request.end ?? 2100000), deadline = Date.now() + Number(request.limitMs ?? 20000);
        for (let nonce = Number(request.start || 0); target && nonce <= end; nonce++) {
            const hex = crypto.createHash(alg === 'md5' ? 'md5' : 'sha256').update(prefix + nonce).digest('hex');
            if (request.match === 'equal' ? hex === target : hex.startsWith(target)) return { nonce: String(nonce) };
            if ((nonce & 1023) === 0 && Date.now() > deadline) break;
        }
        return { nonce: '' };
    }
    throw new Error('unsupported crypto operation');
}

// The viewer's cookies (Source Variables › Cookies, SourceCookies.swift), which each call brings in its `drives` under
// '@cookies': a JSON list of [domain, name, value], a site before its subdomains. Sent with every request to the site or
// a subdomain, in place of a cookie of the same name the request names itself. Mirrored in Sources/TVCore/ScriptAssets/tvbox/prelude.js and PythonHost/host.py.
let siteCookies = [];
// `given` without the cookies, which `ENV` doesn't show; the cookies are kept for this call's requests.
function takeCookies(given) {
    const rest = given && typeof given === 'object' ? { ...given } : {};
    try { siteCookies = typeof rest['@cookies'] === 'string' ? JSON.parse(rest['@cookies']).filter(item => Array.isArray(item) && item.length === 3) : []; } catch { siteCookies = []; }
    delete rest['@cookies'];
    return rest;
}
function withSiteCookies(address, headers) {
    if (!siteCookies.length) return headers;
    const host = (/^[a-z][a-z0-9+.-]*:\/\/(?:[^@\/?#]*@)?([^:\/?#]*)/i.exec(String(address))?.[1] || '').toLowerCase();
    const mine = new Map();
    for (const [domain, name, value] of siteCookies) if (host && (host === domain || host.endsWith('.' + domain))) mine.set(String(name), String(value));
    if (!mine.size) return headers;
    const field = Object.keys(headers).find(key => key.toLowerCase() === 'cookie');
    const own = field == null ? [] : String(headers[field]).split(';').map(part => part.trim())
        .filter(part => part && !mine.has(part.split('=')[0].trim()));
    if (field != null) delete headers[field];
    headers.Cookie = [...own, ...[...mine].map(([name, value]) => `${name}=${value}`)].join('; ');
    return headers;
}
// Named cookie jars (`jar` in a request's options, the Yingxia extension prelude.js sends): requests naming
// the same jar share its cookies and no others, and the answer carries the jar's `cookies` for the answered
// address (or `cookiesFor`). Mirrored in Sources/TVCore/ScriptRuntime.swift and the CLI's scripthttp.mjs;
// the store's rules are Tools/yingxia-cli/src/cookies.mjs.
class CookieJar {
    constructor() { this.cookies = new Map(); }
    store(url, setCookies) {
        for (const header of setCookies) {
            const [pair, ...attributes] = header.split(';');
            const equals = pair.indexOf('=');
            if (equals <= 0) continue;
            const name = pair.slice(0, equals).trim(), value = pair.slice(equals + 1).trim();
            let domain = url.hostname, hostOnly = true, path = defaultCookiePath(url), expires = null, secure = false;
            for (const attribute of attributes) {
                const [k, ...v] = attribute.split('='); const key = k.trim().toLowerCase(), val = v.join('=').trim();
                if (key === 'domain' && val) {
                    const d = val.replace(/^\./, '').toLowerCase();
                    if (url.hostname !== d && !url.hostname.endsWith('.' + d)) { domain = null; break; }
                    domain = d; hostOnly = false;
                } else if (key === 'path' && val.startsWith('/')) path = val;
                else if (key === 'max-age') { const secs = Number(val); if (!Number.isNaN(secs)) expires = Date.now() + secs * 1000; }
                else if (key === 'expires' && expires === null) { const t = Date.parse(val); if (!Number.isNaN(t)) expires = t; }
                else if (key === 'secure') secure = true;
            }
            if (!domain) continue;
            const id = `${domain};${path};${name}`;
            if (expires !== null && expires <= Date.now()) this.cookies.delete(id);
            else this.cookies.set(id, { name, value, domain, hostOnly, path, expires, secure });
        }
    }
    matching(url) {
        const now = Date.now(), found = [];
        for (const [id, c] of this.cookies) {
            if (c.expires !== null && c.expires <= now) { this.cookies.delete(id); continue; }
            const domainOK = c.hostOnly ? url.hostname === c.domain : url.hostname === c.domain || url.hostname.endsWith('.' + c.domain);
            const pathOK = url.pathname === c.path || url.pathname.startsWith(c.path.endsWith('/') ? c.path : c.path + '/');
            if (domainOK && pathOK && (!c.secure || url.protocol === 'https:')) found.push(c);
        }
        return found.sort((a, b) => b.path.length - a.path.length);
    }
    header(url) { return this.matching(url).map(c => `${c.name}=${c.value}`).join('; '); }
}
function defaultCookiePath(url) { const p = url.pathname; const i = p.lastIndexOf('/'); return i <= 0 ? '/' : p.slice(0, i); }
const cookieJars = new Map();
function cookieJar(name) {
    if (!cookieJars.has(name)) { cookieJars.set(name, new CookieJar()); while (cookieJars.size > 8) cookieJars.delete(cookieJars.keys().next().value); }
    return cookieJars.get(name);
}
function request(address, options = {}) {
    const url = new URL(String(address));
    if (!['http:', 'https:'].includes(url.protocol)) throw new Error('Only HTTP and HTTPS script requests are supported');
    const timeout = Math.max(1000, Math.min(30000, Number(options.timeout || 20000)));
    const method = String(options.method || 'GET').toUpperCase();
    if (!/^[A-Z]+$/.test(method)) throw new Error('Invalid HTTP method');
    const jar = typeof options.jar === 'string' && options.jar && options.jar.length <= 80 ? cookieJar(options.jar) : null;
    let headers = withSiteCookies(url.href, { ...(options.headers || options.header || {}) });
    const jarCookies = jar && options.cookies !== false && !Object.keys(headers).some(key => key.toLowerCase() === 'cookie')
        ? jar.matching(url).map(c => [c.name, c.value]) : undefined;
    if (!Object.keys(headers).some(key => key.toLowerCase() === 'user-agent')) headers['User-Agent'] = 'Mozilla/5.0';
    let body = options.body;
    if (options.data != null) {
        if (options.postType === 'json') { body = JSON.stringify(options.data); headers['Content-Type'] ||= 'application/json'; }
        else { body = new URLSearchParams(options.data).toString(); headers['Content-Type'] ||= 'application/x-www-form-urlencoded'; }
    }
    const sendHeaders = {};
    for (const [key, value] of Object.entries(headers)) {
        if (/[\r\n]/.test(key + value)) throw new Error('Invalid HTTP header');
        sendHeaders[key] = String(value);
    }
    // `bodyBase64` carries binary request bodies (for example protobuf) that a string would corrupt.
    const bodyBase64 = options.bodyBase64 != null ? String(options.bodyBase64)
        : body == null ? undefined : Buffer.from(String(body), 'utf8').toString('base64');
    const sendMethod = method === 'HEADER' ? 'HEAD' : method;
    try {
        const result = syncFetch({
            url: url.href,
            method: sendMethod,
            headers: sendHeaders,
            bodyBase64: (sendMethod === 'GET' || sendMethod === 'HEAD') ? undefined : bodyBase64,
            // `fetch` only ever follows http(s) redirects; 'manual' returns the 3xx untouched.
            redirect: (options.redirect !== 0 && options.redirect !== false) ? 'follow' : 'manual',
            jarCookies,
            timeout
        });
        if (jar && options.cookies !== false && Array.isArray(result.hops)) {
            for (const hop of result.hops) jar.store(new URL(hop.url), hop.setCookies);
        }
        if (result.error) throw remoteError(url.host, 0, 'Network request failed: ' + result.error);
        const code = result.status;
        const responseHeaders = result.headers || {};
        const bytes = Buffer.from(result.bodyBase64 || '', 'base64');
        if (bytes.length > 20_000_000) throw new Error('Script response exceeded 20 MB');
        let content;
        if (options.buffer === 1) content = Array.from(bytes);
        else if (options.buffer === 2) content = bytes.toString('base64');
        else if (options.buffer === 3) content = new Uint8Array(bytes);
        else content = new TextDecoder(options.encoding || 'utf-8').decode(bytes);
        log('SCRIPT_HTTP', url.host + url.pathname, code);
        if (code >= 400) lastFailure = remoteError(url.host, code, `The source ${url.host} returned HTTP ${code}`);
        else if (lastFailure?.remote === url.host) lastFailure = undefined;
        const response = { code, headers: responseHeaders, content, url: result.url || url.href };
        if (jar) {
            let about;
            try { about = new URL(String(options.cookiesFor ?? response.url)); } catch { about = url; }
            response.cookies = Object.fromEntries(jar.matching(about).filter(c => c.value).map(c => [c.name, c.value]));
        }
        if (typeof options.complete === 'function') options.complete(response);
        return response;
    } catch (error) {
        lastFailure = error.remote ? error : remoteError(url.host, 0, String(error));
        log('SCRIPT_HTTP_FAILED', url.host, error.message);
        const response = { code: 0, headers: {}, content: '', url: url.href };
        if (typeof options.complete === 'function') options.complete(response);
        return response;
    }
}

const local = {
    get(group, key) { return preferences[JSON.stringify([group, key])] || ''; },
    set(group, key, value) { preferences[JSON.stringify([group, key])] = String(value); writeJSON(prefsFile, preferences); },
    delete(group, key) { delete preferences[JSON.stringify([group, key])]; writeJSON(prefsFile, preferences); }
};
// drpy-node's `ENV`: the app's drive sign-ins by key (Sources/TVCore/DriveAccess.swift; keep these keys in step), only
// those the source's subscription may read, which come with each command. A key read without a value is reported with
// the answer, and the app asks the viewer whether this subscription may read that drive; `set` hands a renewed sign-in
// back. Any other key is the source's own value, kept like `local`. Mirrored in the app's prelude.js and worker.mjs.
const driveKeys = new Set(['quark_cookie', 'quark_service_ticket', 'uc_cookie', 'uc_token', 'ali_token', 'baidu_cookie',
    'pan115_cookie', 'tianyi_token', 'pan123_token', 'yun139_authorization',
    // The viewer's Yingxia account (read-only), under its own question.
    'yingxia_tier', 'yingxia_points', 'yingxia_telegram_id', 'yingxia_skus']);
// The starting call's sign-ins: a drpy spider's init() may read `ENV` too.
let drives = takeCookies(input.drives), driveRequests = new Set(), driveUpdates = {};
const ENV = Object.freeze({
    get(key, fallback = '') {
        key = String(key);
        // What the call brought first: allowed sign-ins and the viewer's own values (Source Variables).
        if (typeof drives[key] === 'string' && drives[key]) return drives[key];
        if (!driveKeys.has(key)) return local.get('ENV', key) || fallback;
        driveRequests.add(key);
        return fallback;
    },
    set(key, value) {
        key = String(key);
        if (driveKeys.has(key)) driveUpdates[key] = value == null ? '' : String(value);
        else local.set('ENV', key, value == null ? '' : String(value));
    },
    delete(key) { key = String(key); if (!driveKeys.has(key)) local.delete('ENV', key); }
});
// CatPaw bundles run in this realm, drpy scripts in `context` below.
globalThis.ENV = ENV;
// What the source asked of `ENV` since the last answer (init() included), then forgotten.
function withDriveReport(answer) {
    if (answer && typeof answer === 'object') {
        if (driveRequests.size) answer.driveRequests = [...driveRequests].sort();
        if (Object.keys(driveUpdates).length) answer.driveUpdates = { ...driveUpdates };
    }
    driveRequests = new Set(); driveUpdates = {};
    return answer;
}
// Local proxy, as FongMi's getProxy(): addresses a spider hands out under it (an encrypted site's posters, say) come back
// to its `proxy(params)`, through the app (SpiderProxy.swift). Nothing listens on the port. Mirrored in prelude.js.
const proxyPort = 9978;
const proxyAddress = `http://127.0.0.1:${proxyPort}/proxy?do=js` + (input.key ? '&siteKey=' + encodeURIComponent(input.key) : '');
// `proxy(params)`'s answer, `[status, mime, body, headers?, base64?]` as FongMi takes it, as the app reads it: the body
// as base64, and where a redirect goes. A body is text (base64 with a 1 in fifth place), bytes, or a list of bytes.
// The spider runs in its own realm, so nothing here asks `instanceof`.
function proxyAnswer(result) {
    if (typeof result === 'string') result = JSON.parse(result);
    const [status, mime, body, headers, encoded] = Array.isArray(result) ? result : [];
    let bytes;
    if (body == null) bytes = Buffer.alloc(0);
    else if (typeof body === 'string') {
        bytes = encoded === 1 || encoded === true || encoded === '1' ? Buffer.from(body.replace(/^data:[^,]*;base64,/i, ''), 'base64') : Buffer.from(body, 'utf8');
    } else if (Object.prototype.toString.call(body) === '[object ArrayBuffer]') bytes = Buffer.from(body);
    else if (ArrayBuffer.isView(body)) bytes = Buffer.from(body.buffer, body.byteOffset, body.byteLength);
    else if (Array.isArray(body)) bytes = Buffer.from(body.map(value => Number(value) & 255));
    else bytes = Buffer.from(JSON.stringify(body), 'utf8');
    let fields = headers;
    if (typeof fields === 'string') { try { fields = JSON.parse(fields); } catch { fields = {}; } }
    const location = fields && typeof fields === 'object' ? Object.entries(fields).find(([name]) => name.toLowerCase() === 'location')?.[1] : undefined;
    const answer = { status: Number(status) || 404, mime: String(mime || ''), body: bytes.toString('base64') };
    if (location) answer.location = String(location);
    return answer;
}
const globals = {
    console: { log, info: log, warn: log, error: log, debug: log }, print: log, log,
    req: request, _http: request, fetch: request,
    http: (url, options = {}) => options.async === false ? request(url, options) : Promise.resolve(request(url, options)),
    local, ENV, URL, URLSearchParams, TextEncoder, TextDecoder, Buffer, crypto: crypto.webcrypto,
    setTimeout, clearTimeout, setInterval, clearInterval,
    joinUrl: (parent, child) => new URL(child, parent).href,
    base64Encode: text => Buffer.from(String(text)).toString('base64'),
    base64Decode: text => Buffer.from(String(text), 'base64').toString('utf8'),
    btoa: text => Buffer.from(String(text), 'latin1').toString('base64'),
    atob: text => Buffer.from(String(text), 'base64').toString('latin1'),
    md5X: text => crypto.createHash('md5').update(String(text)).digest('hex'),
    nativeCrypto,
    gzip: text => zlib.gzipSync(Buffer.from(String(text))).toString('base64'),
    ungzip: text => zlib.gunzipSync(Buffer.from(String(text), 'base64')).toString('utf8'),
    getProxy: () => proxyAddress, getPort: () => proxyPort,
    s2t: text => text, t2s: text => text
};
const context = vm.createContext(globals);
// Scripts assign the undeclared global `__JS_SPIDER__`, which strict module code allows only once it exists.
vm.runInContext('globalThis.global = globalThis; globalThis.window = globalThis; globalThis.self = globalThis; globalThis.__JS_SPIDER__ = undefined;', context);
const modules = new Map();
// Widely shared drpy2 builds import their helper libraries from a qu.ax mirror that no longer
// serves them. They are drpy's standard bundled libraries, so load the bundled copies instead.
const retiredLibraries = { 'cLFE.js': 'jsencrypt.js', 'kOUW.js': 'node-rsa.js', 'ucoN.js': 'pako.min.js', 'XUKQ.js': '模板.js', 'wYCz.js': 'gbk.js' };
function moduleURL(specifier, parent) {
    if (specifier.startsWith('lib/')) return 'assets://js/' + specifier;
    const url = new URL(specifier, parent).href;
    const retired = url.match(/\/qu\.ax\/(\w+\.js)$/);
    if (retired && retiredLibraries[retired[1]]) return 'assets://js/lib/' + retiredLibraries[retired[1]];
    return url;
}
let scriptSource;
function sourceFor(url) {
    if (url === input.api) {
        if (scriptSource === undefined) {
            scriptSource = fs.readFileSync(input.script, 'utf8');
            // A private script's opened source: read once, then gone from the disk (Docs/PRIVATE_SCRIPTS.md).
            if (input.scriptEphemeral) fs.rmSync(input.script, { force: true });
        }
        if (/^\uFEFF?\s*YXS1\./.test(scriptSource.slice(0, 96))) throw new Error('This is a Yingxia private script: only the Yingxia app opens it. Run the original .js file instead.');
        return scriptSource;
    }
    if (url.startsWith('assets://')) {
        const relative = url.slice('assets://'.length);
        const file = path.resolve(assets, relative);
        if (!file.startsWith(assets + path.sep)) throw new Error('Invalid asset path');
        return fs.readFileSync(file, 'utf8');
    }
    if (!/^https?:/.test(url)) throw new Error('Unsupported module URL: ' + url);
    const folder = path.join(profile, 'modules'); fs.mkdirSync(folder, { recursive: true });
    const file = path.join(folder, crypto.createHash('sha256').update(url).digest('hex') + '.js');
    if (fs.existsSync(file) && Date.now() - fs.statSync(file).mtimeMs < 300_000) return fs.readFileSync(file, 'utf8');
    const response = request(url);
    if (response.code < 200 || response.code >= 300) throw lastFailure || new Error('Cannot load module ' + url);
    fs.writeFileSync(file, response.content); return response.content;
}
function getModule(url) {
    if (modules.has(url)) return modules.get(url);
    const source = sourceFor(url);
    const module = new vm.SourceTextModule(source, {
        context, identifier: url,
        initializeImportMeta(meta) { meta.url = url; },
        importModuleDynamically: async (specifier, reference) => {
            const dependency = getModule(moduleURL(specifier, reference.identifier));
            if (dependency.status === 'unlinked') await dependency.link(linker);
            if (dependency.status === 'linked') await dependency.evaluate({ timeout: 20_000 });
            return dependency;
        }
    });
    modules.set(url, module); return module;
}
const linker = (specifier, reference) => getModule(moduleURL(specifier, reference.identifier));
async function initialize() {
    const parser = getModule('assets://js/lib/cheerio.min.js');
    await parser.link(linker); await parser.evaluate({ timeout: 20_000 });
    context.__cheerio = parser.namespace;
    vm.runInContext(`
        function selectNodes(html, expression, single) {
            const $ = __cheerio.load(String(html));
            let node = $.root();
            for (const selector of expression.split('&&').filter(Boolean)) {
                node = node.find(selector.trim());
                if (single) node = node.first();
            }
            return {$, node};
        }
        globalThis.pdfh = function(html, expression) {
            const parts = expression.split('&&');
            const attribute = parts.pop();
            const {node} = selectNodes(html, parts.join('&&'), true);
            if (attribute === 'Text') return node.text().trim();
            if (attribute === 'Html') return node.html() || '';
            return node.attr(attribute) || '';
        };
        globalThis.pdfa = function(html, expression) {
            const {$, node} = selectNodes(html, expression, false);
            return node.toArray().map(element => $.html(element));
        };
        globalThis.pd = function(html, expression, base) {
            const value = pdfh(html, expression);
            try { return new URL(value, base).href; } catch { return value; }
        };
    `, context);

    const module = getModule(input.api);
    await module.link(linker); await module.evaluate({ timeout: 20_000 });
    const namespace = module.namespace;
    let spider = context.__JS_SPIDER__;
    let extension = input.ext || '';
    if (namespace.__jsEvalReturn) {
        spider ||= namespace.__jsEvalReturn();
        extension = { stype: 3, skey: input.key, ext: extension };
    } else if (!spider) spider = typeof namespace.default === 'function' ? namespace.default() : namespace.default;
    if (!spider) throw new Error('The script exports no spider');
    if (typeof spider.init === 'function') await spider.init(extension);
    return spider;
}
async function call(spider, params) {
    lastFailure = undefined;
    // An address the spider handed out under `getProxy()`, as its query (SpiderProxy.swift).
    if ('proxy' in params) {
        if (typeof spider.proxy !== 'function') throw new Error('The script does not implement proxy');
        const query = {};
        for (const [name, value] of new URLSearchParams(params.proxy)) query[name] = value;
        return { result: JSON.stringify(proxyAnswer(await spider.proxy(query))) };
    }
    let method, args;
    if ('play' in params) { method = 'play'; args = [params.flag || '', params.play, []]; }
    else if ('ids' in params) { method = 'detail'; args = [params.ids]; }
    else if ('wd' in params) { method = 'search'; args = [params.wd, false, params.pg || '1']; }
    else if ('t' in params) { method = 'category'; args = [params.t, params.pg || '1', true, params.filters ? JSON.parse(params.filters) : {}]; }
    else { method = 'home'; args = [true]; }
    if (typeof spider[method] !== 'function') {
        // A spider without `search` has nothing to find there, as on FongMi and in CatVod's Spider, whose searchContent
        // returns nothing by default. Thrown, it made every global search list the source as failed and report it.
        if (method === 'search') return { result: JSON.stringify({ list: [] }) };
        throw new Error(`The script does not implement ${method}`);
    }
    let result = await spider[method](...args);
    if (result == null || result === '') {
        if (lastFailure) throw lastFailure;
        result = {};
    }
    if (method === 'home' && typeof spider.homeVod === 'function') {
        const home = typeof result === 'string' ? JSON.parse(result) : result;
        const raw = await spider.homeVod();
        const videos = typeof raw === 'string' && raw ? JSON.parse(raw) : raw;
        if (videos?.list?.length) home.list = videos.list;
        result = home;
    }
    return { result: typeof result === 'string' ? result : JSON.stringify(result) };
}
// Bundles ask the app for things by POSTing {action, opt} to http://127.0.0.1:<catDartServerPort()>/msg, as the CatVod
// Open apps take them. The host's `messages` server answers that address (`answerMessage`). The one request kept is a
// page to open: a config center entry asks for its page that way ("openInternalWebview") and may say nothing else
// about it (#315). Keep in step with NodeHost/main.mjs.
// The 豆儿 and Lmentor bundles ask for their own page at the device's network address, as a phone would scan it
// (http://192.168.1.5:<port>/website, #385): it counts once it is on the bundle's server (`loopbackPage`).
const pageWatchers = new Set(); // the detail calls under way, each told the pages asked for
async function answerMessage(req, res) {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    let message = {};
    try { message = JSON.parse(Buffer.concat(chunks).toString('utf8')) || {}; } catch { }
    const page = String(message.opt?.url || '');
    if (message.action === 'getPlayInfo') {
        catPlaying.asked = Date.now();
        const { title, episodeName, flag } = catPlaying;
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ title, episodeName, flag }));
        return;
    }
    if (message.action === 'danmuPush' && loopbackPage(page)) catPushed = { url: page.replace('//localhost:', '//127.0.0.1:'), at: Date.now() };
    if (['openInternalWebview', 'openWeb'].includes(message.action) && /^http:\/\/(127\.0\.0\.1|localhost|\d+\.\d+\.\d+\.\d+):\d+(\/|$)/.test(page)) {
        for (const watch of pageWatchers) watch(page);
    }
    // Anything else gets nothing back, as when no one answered: the bundle carries on without it.
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end('null');
}
// The page on loopback, as the app opens it, or undefined when it is served anywhere else.
const loopbackPage = page => page && /^http:\/\/(127\.0\.0\.1|localhost):\d+(\/|$)/.test(page) ? page : undefined;
const isMessage = req => req.method === 'POST' && req.url === '/msg';

// CatPawOpen bundles find danmaku for what plays, as the CatVod Open apps take it (#506): a moment after a play the
// 9280.kstore.vip bundle asks the app what plays ("getPlayInfo": {title, episodeName, flag}), matches that in its own
// danmu_api and sends the comments' address back ("danmuPush": http://127.0.0.1:<port>/danmu/auto?name=…&episode=…).
// The host names each play from the detail answers it passed on; the app asks for the address with `catDanmaku` and
// fetches the comments itself. A bundle that never asks gets no answer it didn't get before. Keep in step with NodeHost/main.mjs.
const catTitles = new Map(); // play id -> {title, episodeName, flag}, from the latest detail answers
let catPlaying = { title: '', episodeName: '', flag: '', at: 0, asked: 0 }, catPushed = { url: '', at: 0 };
function rememberTitles(text) {
    let list;
    try { list = JSON.parse(text)?.list; } catch { return; }
    for (const video of Array.isArray(list) ? list : []) {
        const title = String(video?.vod_name ?? '').trim();
        if (!title) continue;
        const flags = String(video.vod_play_from ?? '').split('$$$');
        String(video.vod_play_url ?? '').split('$$$').forEach((line, index) => {
            for (const item of line.split('#')) {
                const cut = item.indexOf('$');
                const episodeName = cut < 0 ? '' : item.slice(0, cut).trim(), id = cut < 0 ? item : item.slice(cut + 1);
                if (!id.trim()) continue;
                catTitles.delete(id);
                catTitles.set(id, { title, episodeName, flag: flags[index] || '' });
            }
        });
    }
    while (catTitles.size > 3000) catTitles.delete(catTitles.keys().next().value);
}
function startedPlaying(flag, id) {
    const known = catTitles.get(id);
    catPlaying = { title: known?.title || '', episodeName: known?.episodeName || '', flag: flag || known?.flag || '', at: Date.now(), asked: 0 };
}
// The comments' address for an episode: the one the bundle sent for this play, or else its /danmu/auto for the name
// the app asks with (a bundle without it answers 404). `pending` while the bundle may still send one: it asks what
// plays 800 ms after the play and sends the address straight after the answer.
function danmakuAddress(port, params) {
    const now = Date.now(), name = String(params.name || ''), episode = String(params.episode || '');
    const current = catPlaying.title === name && catPlaying.episodeName === episode;
    const pushed = current && catPushed.at >= catPlaying.at && catPushed.url.startsWith(`http://127.0.0.1:${port}/`) ? catPushed.url : '';
    const pending = current && !pushed && now - catPlaying.at < 3000 && !(catPlaying.asked && now - catPlaying.asked > 500);
    const query = new URLSearchParams({ name });
    if (episode) query.set('episode', episode);
    return { result: JSON.stringify({ url: pushed || `http://127.0.0.1:${port}/danmu/auto?${query}`, pushed: !!pushed, pending }) };
}
// Messages go to a server of the host's own: a bundle that finds its own port behind catDartServerPort() skips the call
// as a call to itself (BRIDGE_SELF_CALL in the 豆儿 and Lmentor bundles), so pages they ask for never arrived (#385).
const messages = http.createServer((req, res) => {
    if (isMessage(req)) return answerMessage(req, res);
    res.writeHead(404); res.end();
});
messages.on('error', error => log('CATPAW_MESSAGES', error?.stack || String(error)));
// A detail answer for which the bundle asked to open a page: the page's address joins the video's synopsis, where the
// app finds a config center (CatPawOpen.configCenter). Some bundles answer such an entry with an empty list.
function withPage(text, page) {
    let answer;
    try { answer = JSON.parse(text); } catch { return text; }
    if (!answer || typeof answer !== 'object' || Array.isArray(answer)) return text;
    const list = Array.isArray(answer.list) ? answer.list : [];
    const video = list[0] && typeof list[0] === 'object' ? list[0] : {};
    if (!`${video.vod_content ?? ''}\n${video.vod_remarks ?? ''}`.includes(page)) {
        video.vod_content = [video.vod_content, page].filter(Boolean).join('\n');
    }
    answer.list = [video, ...list.slice(1)];
    return JSON.stringify(answer);
}
// The detail calls collect what pages the bundle asks to open while it answers. The 豆儿 and Lmentor bundles answer a
// config entry with an empty video first and ask for its page a moment later (#385), so an answer with nothing to play
// waits briefly for that; a video's details come back at once.
async function watchingPages(route, send) {
    if (!route.endsWith('/detail')) return { text: await send() };
    let page, arrived;
    const watch = address => { page = address; arrived?.(); };
    pageWatchers.add(watch);
    try {
        const text = await send();
        if (!page && !playable(text)) await new Promise(resolve => { arrived = resolve; setTimeout(resolve, 300); });
        return { text, page };
    } finally { pageWatchers.delete(watch); }
}
function playable(text) {
    try { return (JSON.parse(text)?.list ?? []).some(video => video?.vod_play_url); } catch { return true; }
}
// CatPawOpen bundles (猫源) are Node servers in the CatVod Open format: `start(config)` builds a Fastify app
// on the server `catServerFactory` makes, the app lists its sources at GET /config and serves each at
// POST /spider/<key>/<type>/{init,home,category,detail,play,search}. The server only listens on loopback.
let catServer, catProxyTouched = 0;
const catStarted = new Map(); // source route → its init call
async function startCatPaw() {
    process.env.NODE_ENV = 'development'; // Fastify then skips its per-request logger
    process.env.NODE_PATH = profile; // where the bundle keeps its settings database
    // Bundles log with console.log; stdout carries the one-shot answer, so their logs join the host's on stderr.
    Object.assign(console, { log, info: log, warn: log, error: log, debug: log });
    // Some bundles' handlers answer a request twice; the CatVod apps keep serving, so this does too.
    process.on('uncaughtException', error => log('CATPAW_UNCAUGHT', thrownText(error)));
    await new Promise(resolve => messages.listen(0, '127.0.0.1', resolve));
    globalThis.catDartServerPort = () => messages.address()?.port || 0;
    globalThis.catServerFactory = handler => {
        catServer = http.createServer((req, res) => {
            // Anything but the host's own calls is the player reading the bundle's media proxy.
            if (!req.headers['x-yingxia-host'] && Date.now() - catProxyTouched > 5000) {
                catProxyTouched = Date.now();
                fs.writeFileSync(path.join(cache, 'proxy-active'), '');
            }
            handler(req, res);
        });
        const listen = catServer.listen.bind(catServer);
        catServer.listen = (...args) => listen(0, '127.0.0.1', args.find(arg => typeof arg === 'function'));
        return catServer;
    };
    const require = createRequire(input.script);
    // The bundle's settings sit beside it (index.js -> index.config.js); without them it starts with none.
    let config = {};
    const configResponse = request(new URL(input.api.replace(/\.js(?=$|[?#])/, '.config.js')).href);
    if (configResponse.code >= 200 && configResponse.code < 300 && configResponse.content) {
        const file = path.join(cache, 'index.config.js');
        fs.writeFileSync(file, configResponse.content);
        try { const module = require(file); config = module?.default ?? module ?? {}; } catch (error) { log('CATPAW_CONFIG', error.message); }
    }
    const bundle = require(input.script);
    if (typeof bundle.start !== 'function') throw new Error('The script is not a CatPawOpen bundle');
    await bundle.start(config);
    const deadline = Date.now() + 20_000;
    while (!catServer?.listening) {
        if (Date.now() > deadline) throw new Error('The CatPawOpen server did not start');
        await new Promise(resolve => setTimeout(resolve, 50));
    }
}
// The app's cloud-drive sign-ins, for bundles that keep their own and sign in through a config center the app can't
// show. Bundles of the wexfnw family take a drive's cookie at PUT /website/api/credential/<drive>/cookie as {value}, and
// the Xunlei sign-in (its device and tokens) as their whole Xunlei config. The catpaw.douer.me bundle (豆儿) takes the
// cookie at PUT /website/<drive>/cookie as {cookie} (#651). 115's address is its own in each (#1075). Each sign-in
// passes on once per change in the app, so the bundle's own refreshes of it stay. Keep in step with NodeHost/main.mjs.
const sharedDrives = { quark: 'quarkCookie', uc: 'ucCookie', baidu: 'baiduCookie', pan115: 'pan115Cookie' };
// Drives shared since a bundle's layout was first told apart; a bundle that takes the others may lack these.
const laterDrives = new Set(['pan115']);
const cookieRoutes = [
    { route: drive => `/website/api/credential/${drive}/cookie`, body: value => ({ value }), thunder: true, routes: { pan115: '/website/api/pan115/cookie' } },
    { route: drive => `/website/${drive}/cookie`, body: value => ({ cookie: value }), routes: { pan115: '/website/115/cookie' } },
];
function sharedSignIns(accounts, layout) {
    const shares = Object.entries(sharedDrives)
        .map(([drive, key]) => ({ drive, route: layout.routes?.[drive] ?? layout.route(drive), value: String(accounts[key] || '').trim(), body: layout.body, later: laterDrives.has(drive) }));
    // A bundle from before Xunlei sign-ins lacks this address; the other drives still pass.
    if (layout.thunder) shares.push({ drive: 'thunder', route: '/website/api/thunder/config', value: accounts.xunlei ? JSON.stringify(accounts.xunlei) : '', body: value => ({ value }), optional: true });
    return shares;
}
let catTakesAccounts = true, catAccountsStamp, catCookieLayout, catSharing;
async function shareCatPawAccounts(port) {
    if (!input.cloudAccounts || !catTakesAccounts) return;
    let stamp;
    try { stamp = fs.statSync(input.cloudAccounts).mtimeMs; } catch { return; }
    if (stamp === catAccountsStamp) return;
    catAccountsStamp = stamp;
    const accounts = JSON.parse(fs.readFileSync(input.cloudAccounts, 'utf8'));
    const givenFile = path.join(profile, 'yingxia-accounts.json');
    let given = {};
    try { given = JSON.parse(fs.readFileSync(givenFile, 'utf8')); } catch { }
    const digest = text => crypto.createHash('sha256').update(text).digest('hex');
    let changed = false;
    // The bundle's layout is the first that takes a cookie; until then each is tried in turn.
    for (const layout of catCookieLayout ? [catCookieLayout] : cookieRoutes) {
        let missing = false, unsure = false;
        for (const { drive, route, value, body, optional, later } of sharedSignIns(accounts, layout)) {
            if (!value || given[drive] === digest(value)) continue;
            const response = await fetch(`http://127.0.0.1:${port}${route}`, {
                method: 'PUT', headers: { 'x-yingxia-host': '1', 'content-type': 'application/json' }, body: JSON.stringify(body(value)),
            });
            // The config center answers {code: 0}. Its refusal ({code: -1, message}) leaves the other drives to pass; any
            // other answer is a bundle without a config center at this address.
            let answer;
            try { answer = JSON.parse(await response.text()); } catch { }
            if (!(response.ok && answer?.code === 0)) {
                if (optional || (response.status !== 404 && answer?.code !== undefined)) continue;
                // A later drive missing from a bundle whose layout is known is skipped; before that, it may be the
                // other layout's, or a bundle without that drive, so the next layout is tried but the bundle keeps
                // its accounts.
                if (later) { if (!catCookieLayout) unsure = true; continue; }
                missing = true; break;
            }
            catCookieLayout = layout;
            given[drive] = digest(value); changed = true; log('CATPAW_ACCOUNT', drive);
        }
        if (!missing && !(unsure && !catCookieLayout)) break;
        if (catCookieLayout || layout === cookieRoutes.at(-1)) { if (missing) catTakesAccounts = false; break; }
    }
    if (changed) writeJSON(givenFile, given);
}
// Bundles keep their sites' connections open in their own keep-alive agents (the 9280.kstore.vip bundle's shared axios,
// used by its 秒播 sites), and reuse one the far end has since dropped: a server's idle timeout, or a proxy or NAT
// between. That request fails at once with "socket hang up" and the bundle answers HTTP 500. One more try opens a
// fresh connection. A slow hang-up is a server that drops every request, so it isn't asked twice. Keep in step with
// NodeHost/main.mjs.
async function sendFresh(send, route, body) {
    const started = Date.now();
    try { return await send(route, body); } catch (error) {
        if (error.status !== 500 || !/socket hang up|ECONNRESET|EPIPE/.test(error.message) || Date.now() - started > 2500) throw error;
        log('CATPAW_RETRY', route, error.message);
        return send(route, body);
    }
}
async function callCatPaw(params) {
    const port = catServer.address().port;
    // Calls run side by side: they all wait for the one hand-off of changed sign-ins, so none asks the bundle before it.
    catSharing ??= shareCatPawAccounts(port).catch(error => log('CATPAW_ACCOUNT', error?.stack || String(error)))
        .finally(() => { catSharing = undefined; });
    await catSharing;
    const send = async (route, body) => {
        const headers = { 'x-yingxia-host': '1' };
        const init = body === undefined ? { headers } : { method: 'POST', headers: { ...headers, 'content-type': 'application/json' }, body: JSON.stringify(body) };
        const response = await fetch(`http://127.0.0.1:${port}${route}`, init);
        const text = await response.text();
        if (!response.ok) {
            let message = text;
            try { message = JSON.parse(text).message || text; } catch { }
            throw Object.assign(new Error(`The source failed (HTTP ${response.status}): ${String(message).slice(0, 300)}`), { status: response.status });
        }
        return text;
    };
    if (params.catConfig) return { result: await send('/config') };
    // A sign-in the bundle's config center runs with its own QR code (UC's TV token), for accounts the app has no
    // sign-in page for. Keep in step with NodeHost/main.mjs.
    if (params.catLogin) {
        if (!['start', 'poll', 'cancel'].includes(params.catLogin)) throw new Error('Invalid CatPawOpen sign-in');
        return { result: await send(`/website/api/login/${params.catLogin}`, { provider: params.provider || '', taskId: params.taskId || '' }) };
    }
    if (params.catDanmaku) return danmakuAddress(port, params);
    const api = String(params.catPawOpen || '');
    if (!/^\/spider\/[^?#]+$/.test(api)) throw new Error('Invalid CatPawOpen source');
    // A site without an init route is ready as it is: the xiaosage.361123.xyz bundle's drive sites (玩偶, 花卷, 原盘…)
    // answer its POST with HTTP 404 "站点或接口不存在" and serve everything else (#446). Keep in step with NodeHost/main.mjs.
    // Calls to one source that arrive together share its one init; a failed init is tried again by the next call.
    if (!catStarted.has(api)) {
        catStarted.set(api, send(api + '/init', {}).catch(error => {
            if (error.status === 404) return;
            catStarted.delete(api);
            throw error;
        }));
    }
    await catStarted.get(api);
    let route, body;
    if ('play' in params) { route = '/play'; body = { flag: params.flag || '', id: params.play }; startedPlaying(body.flag, body.id); }
    else if ('ids' in params) { route = '/detail'; body = { id: params.ids }; }
    else if ('wd' in params) { route = '/search'; body = { wd: params.wd, page: Number(params.pg || 1), quick: params.quick === 'true' }; }
    else if ('t' in params) { route = '/category'; body = { id: params.t, page: Number(params.pg || 1), filter: true, filters: params.filters ? JSON.parse(params.filters) : {} }; }
    else { route = '/home'; body = {}; }
    // A search that finds nothing answers HTTP 404 in some bundles: the 9280.kstore.vip sites (木偶, 虎斑, 蜡笔…) pass on
    // their site's 404 for a search without matches, and a source without search has no route. Sources whose search
    // returns nothing at all (its 少儿 and 体育 sites) answer 200 with an empty body. None of these is a failure.
    const { text, page } = await watchingPages(route, () => sendFresh(send, api + route, body)
        .then(text => route === '/search' && !text.trim() ? '{"list":[]}' : text)
        .catch(error => { if (route === '/search' && error.status === 404) return '{"list":[]}'; throw error; }));
    if (route === '/detail') rememberTitles(text);
    // Sources address the bundle's own proxy by the Mac's network address, but the server is on loopback.
    const local = address => address.replace(new RegExp(`http://\\d+\\.\\d+\\.\\d+\\.\\d+:${port}/`, 'g'), `http://127.0.0.1:${port}/`);
    const result = local(text), shown = loopbackPage(page && local(page));
    return { result: shown ? withPage(result, shown) : result };
}
try {
    const spider = input.catPawOpen ? await startCatPaw() : await initialize();
    const answer = params => input.catPawOpen ? callCatPaw(params) : call(spider, params);
    if (serving) {
        writeJSON(path.join(cache, 'ready.json'), { ready: true });
        // A CatPawOpen bundle is one server for all of its sources, and its calls only wait on that server: they run side
        // by side, as wide as Global Search asks (`SearchWidths`). One at a time, a search of a 90-source bundle took two
        // minutes on the Mac. A script source's spider is one object that may keep state between calls: its calls take
        // turns, as before.
        let turn = Promise.resolve();
        const running = new Set();
        for await (const line of readline.createInterface({ input: process.stdin })) {
            const command = JSON.parse(line);
            if (!/^[A-Za-z0-9-]{1,80}$/.test(command.id)) throw new Error('Invalid request identifier');
            const run = async () => {
                // The drive sign-ins this command may read through `ENV`.
                drives = takeCookies(command.drives);
                let response;
                try { response = await answer(command.params); } catch (error) { response = envelope(error); }
                writeJSON(path.join(cache, 'responses', command.id + '.json'), withDriveReport(response));
            };
            const call = (input.catPawOpen ? run() : turn.then(run))
                .catch(error => log('HOST_RESPONSE', error?.stack || String(error)));
            if (!input.catPawOpen) turn = call;
            running.add(call);
            call.finally(() => running.delete(call));
        }
        await Promise.allSettled([...running]);
    } else process.stdout.write(JSON.stringify(await answer(input.params)) + '\n');
    process.exit(0);
} catch (error) {
    const response = envelope(error);
    if (serving) writeJSON(path.join(cache, 'ready.json'), response);
    else process.stdout.write(JSON.stringify(response) + '\n');
    process.exit(1);
}
