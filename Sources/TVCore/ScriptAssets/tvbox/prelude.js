// The TVBox script environment on QuickJS. It mirrors Runtime/ScriptHost/host.mjs (the Node host)
// and Android TVBox's QuickJS globals; native work goes through __host(operation, argument).
import * as cheerio from 'assets://js/lib/cheerio.min.js';
import 'assets://js/lib/pako.min.js';

const host = globalThis.__host;
globalThis.global = globalThis; globalThis.window = globalThis; globalThis.self = globalThis;
globalThis.__JS_SPIDER__ = undefined;

// --- Bytes and text -------------------------------------------------------------------------
const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
const lookup = new Uint8Array(256).fill(255);
for (let i = 0; i < 64; i++) lookup[alphabet.charCodeAt(i)] = i;
lookup['-'.charCodeAt(0)] = 62; lookup['_'.charCodeAt(0)] = 63;
function bytesToBase64(bytes) {
    let out = '';
    for (let i = 0; i < bytes.length; i += 3) {
        const a = bytes[i], b = bytes[i + 1], c = bytes[i + 2];
        out += alphabet[a >> 2] + alphabet[((a & 3) << 4) | ((b ?? 0) >> 4)]
            + (b === undefined ? '=' : alphabet[((b & 15) << 2) | ((c ?? 0) >> 6)])
            + (c === undefined ? '=' : alphabet[c & 63]);
    }
    return out;
}
function base64ToBytes(text) {
    const clean = String(text).replace(/[^A-Za-z0-9+/\-_]/g, '');
    const out = new Uint8Array(Math.floor(clean.length * 3 / 4));
    let bits = 0, value = 0, index = 0;
    for (let i = 0; i < clean.length; i++) {
        value = (value << 6) | lookup[clean.charCodeAt(i)]; bits += 6;
        if (bits >= 8) { bits -= 8; out[index++] = (value >> bits) & 255; }
    }
    return out.subarray(0, index);
}
const latin1Encode = text => Uint8Array.from(String(text), ch => ch.charCodeAt(0) & 255);
const latin1Decode = bytes => { let s = ''; for (let i = 0; i < bytes.length; i += 8192) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192)); return s; };
const utf8Encode = text => base64ToBytes(host('encode', String(text)));
const decodeBytes = (bytes, encoding = 'utf-8') => host('decode', JSON.stringify({ base64: bytesToBase64(bytes), encoding })) ?? '';

class TextEncoder { get encoding() { return 'utf-8'; } encode(text = '') { return utf8Encode(text); } }
class TextDecoder {
    constructor(encoding = 'utf-8') { this.encoding = String(encoding).toLowerCase(); }
    decode(input) {
        if (input == null) return '';
        const bytes = input instanceof Uint8Array ? input : new Uint8Array(input.buffer ?? input);
        return decodeBytes(bytes, this.encoding);
    }
}

class Buffer extends Uint8Array {
    static from(value, encoding = 'utf8') {
        if (typeof value === 'string') {
            const kind = String(encoding).toLowerCase();
            const bytes = kind === 'base64' || kind === 'base64url' ? base64ToBytes(value)
                : kind === 'hex' ? Uint8Array.from(value.match(/../g) || [], pair => parseInt(pair, 16))
                : kind === 'latin1' || kind === 'binary' || kind === 'ascii' ? latin1Encode(value) : utf8Encode(value);
            return Buffer.of(bytes);
        }
        if (value instanceof ArrayBuffer) return Buffer.of(new Uint8Array(value));
        return Buffer.of(Uint8Array.from(value ?? []));
    }
    static of(bytes) { const buffer = new Buffer(bytes.length); buffer.set(bytes); return buffer; }
    static alloc(size, fill = 0) { return new Buffer(size).fill(fill); }
    static isBuffer(value) { return value instanceof Buffer; }
    static byteLength(text, encoding) { return Buffer.from(text, encoding).length; }
    static concat(list) { const total = list.reduce((n, b) => n + b.length, 0); const out = new Buffer(total); let at = 0; for (const b of list) { out.set(b, at); at += b.length; } return out; }
    toString(encoding = 'utf8', start = 0, end = this.length) {
        const bytes = this.subarray(start, end);
        const kind = String(encoding).toLowerCase();
        if (kind === 'base64') return bytesToBase64(bytes);
        if (kind === 'base64url') return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
        if (kind === 'hex') return Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
        if (kind === 'latin1' || kind === 'binary' || kind === 'ascii') return latin1Decode(bytes);
        return decodeBytes(bytes, kind === 'utf8' ? 'utf-8' : kind);
    }
    toJSON() { return { type: 'Buffer', data: Array.from(this) }; }
}

// --- crypto ---------------------------------------------------------------------------------
// The global some sources expect: Node's hashes and random bytes with the browser's getRandomValues, which CryptoJS
// needs for its own random numbers. No `subtle`. Mirrored in host.mjs.
const nativeCrypto = request => JSON.parse(host('crypto', JSON.stringify(request)));
function randomBytes(count) {
    const out = Buffer.alloc(count);
    for (let at = 0; at < count; at += 1024) out.set(base64ToBytes(nativeCrypto({ op: 'random', count: Math.min(1024, count - at) }).data), at);
    return out;
}
class Digest {
    constructor(request) { this._request = request; this._parts = []; }
    update(data, encoding) { this._parts.push(cryptoBytes(data, encoding)); return this; }
    digest(encoding) {
        const hash = Buffer.from(nativeCrypto({ ...this._request, data: bytesToBase64(Buffer.concat(this._parts)) }).hex, 'hex');
        return encoding ? hash.toString(encoding) : hash;
    }
}
const cryptoBytes = (data, encoding) => typeof data === 'string' ? Buffer.from(data, encoding)
    : ArrayBuffer.isView(data) ? Buffer.of(new Uint8Array(data.buffer, data.byteOffset, data.byteLength)) : Buffer.from(data);
const cryptoName = name => String(name).toLowerCase().replace('-', '');
const scriptCrypto = {
    createHash: name => new Digest({ op: 'hash', alg: cryptoName(name) }),
    createHmac: (name, key) => new Digest({ op: 'hmac', alg: cryptoName(name), key: bytesToBase64(cryptoBytes(key)) }),
    randomBytes,
    getRandomValues(array) { new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(randomBytes(array.byteLength)); return array; },
    randomUUID() {
        const bytes = randomBytes(16);
        bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
        return bytes.toString('hex').replace(/^(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-');
    }
};

// --- URL ------------------------------------------------------------------------------------
const formEncode = text => encodeURIComponent(text).replace(/%20/g, '+');
const formDecode = text => { try { return decodeURIComponent(String(text).replace(/\+/g, ' ')); } catch { return text; } };
class URLSearchParams {
    constructor(init = '') {
        this._list = [];
        if (typeof init === 'string') {
            for (const part of init.replace(/^\?/, '').split('&')) {
                if (!part) continue;
                const at = part.indexOf('=');
                this._list.push(at < 0 ? [formDecode(part), ''] : [formDecode(part.slice(0, at)), formDecode(part.slice(at + 1))]);
            }
        } else if (init instanceof URLSearchParams) this._list = init._list.map(pair => [...pair]);
        else if (Array.isArray(init)) this._list = init.map(([k, v]) => [String(k), String(v)]);
        else if (init) for (const key of Object.keys(init)) this._list.push([key, String(init[key])]);
    }
    append(key, value) { this._list.push([String(key), String(value)]); this._onchange?.(); }
    delete(key) { this._list = this._list.filter(([k]) => k !== key); this._onchange?.(); }
    get(key) { const found = this._list.find(([k]) => k === key); return found ? found[1] : null; }
    getAll(key) { return this._list.filter(([k]) => k === key).map(([, v]) => v); }
    has(key) { return this._list.some(([k]) => k === key); }
    set(key, value) { const at = this._list.findIndex(([k]) => k === key); this.delete(key); this._list.splice(at < 0 ? this._list.length : at, 0, [String(key), String(value)]); this._onchange?.(); }
    forEach(callback, self) { for (const [k, v] of this._list) callback.call(self, v, k, this); }
    keys() { return this._list.map(([k]) => k)[Symbol.iterator](); }
    values() { return this._list.map(([, v]) => v)[Symbol.iterator](); }
    entries() { return this._list.map(pair => [...pair])[Symbol.iterator](); }
    [Symbol.iterator]() { return this.entries(); }
    toString() { return this._list.map(([k, v]) => formEncode(k) + '=' + formEncode(v)).join('&'); }
}
const parseURL = (href, base) => JSON.parse(host('url', JSON.stringify({ href: String(href), base: base == null ? null : String(base) })));
// Like a real URL: setting a part rewrites href and the parts that follow from it, and so does editing searchParams.
class URL {
    constructor(href, base) {
        const parts = parseURL(href, base), params = new URLSearchParams(parts.search);
        Object.defineProperty(this, '_parts', { value: parts });
        Object.defineProperty(this, 'searchParams', { value: params, enumerable: true });
        params._onchange = () => {
            const query = params.toString();
            parts.search = query ? '?' + query : '';
            parts.href = this._head() + parts.search + parts.hash;
        };
    }
    // Everything before the query. An address without a host (data:, assets:) has no parts to put it together from.
    _head(p = this._parts) {
        if (!p.hostname) return p.href.slice(0, p.href.length - p.hash.length).split('?')[0];
        const signIn = p.username ? p.username + (p.password ? ':' + p.password : '') + '@' : '';
        return `${p.protocol}//${signIn}${p.hostname}${p.port ? ':' + p.port : ''}${p.pathname}`;
    }
    _change(changes) {
        const next = { ...this._parts, ...changes };
        this._take(parseURL(this._head({ ...next, href: this._parts.href, hash: this._parts.hash }) + next.search + next.hash));
    }
    _take(parts) {
        Object.assign(this._parts, parts);
        this.searchParams._list = new URLSearchParams(parts.search)._list;
    }
    get href() { return this._parts.href; }
    set href(value) { this._take(parseURL(value)); }
    get origin() { return this._parts.origin; }
    toString() { return this.href; }
    toJSON() { return this.href; }
}
const led = mark => value => value && value !== mark ? (value.startsWith(mark) ? value : mark + value) : '';
for (const [name, read] of Object.entries({
    protocol: value => ({ protocol: value.replace(/:.*$/s, '') + ':' }),
    username: value => ({ username: encodeURIComponent(value) }),
    password: value => ({ password: encodeURIComponent(value) }),
    host: value => { const [, hostname, port] = /^([^:\/?#]+|\[[^\]]*\])(?::(\d*))?/.exec(value) ?? []; return hostname ? { hostname, ...(port === undefined ? {} : { port }) } : {}; },
    hostname: value => { const hostname = /^([^:\/?#]+|\[[^\]]*\])(?:$|[\/?#])/.exec(value)?.[1]; return hostname ? { hostname } : {}; },
    port: value => value === '' ? { port: '' } : /^\d/.test(value) ? { port: String(parseInt(value, 10)) } : {},
    pathname: value => ({ pathname: (value.startsWith('/') ? value : '/' + value).replace(/\?/g, '%3F').replace(/#/g, '%23') }),
    search: value => ({ search: led('?')(value).replace(/#/g, '%23') }),
    hash: value => ({ hash: led('#')(value) }),
})) {
    Object.defineProperty(URL.prototype, name, {
        get() { return this._parts[name]; },
        // A part that makes no address is ignored, as in a browser.
        set(value) { try { this._change(read(String(value))); } catch {} },
    });
}

// --- Network and storage --------------------------------------------------------------------
let lastFailure;
function remoteError(remote, status, message) { return Object.assign(new Error(message), { remote, status }); }
// The viewer's cookies (Source Variables › Cookies, SourceCookies.swift), which each call brings in its `drives` under
// '@cookies': a JSON list of [domain, name, value], a site before its subdomains. Sent with every request to the site or
// a subdomain, in place of a cookie of the same name the request names itself. Mirrored in Runtime/ScriptHost/host.mjs and PythonHost/host.py.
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
// `data` as a request body: in the format `postType` names (json, form, form-data), else in the one the request's own
// Content-Type names, else as a form. Text a script already wrote in that format goes as it is. Mirrored in Runtime/ScriptHost/host.mjs.
function dataBody(data, postType, headers) {
    const name = Object.keys(headers).find(key => key.toLowerCase() === 'content-type') ?? 'Content-Type';
    const declared = String(headers[name] || '').toLowerCase();
    const kind = postType || (/^[^;]*[/+]json\b/.test(declared) ? 'json' : declared.startsWith('multipart/form-data') ? 'form-data' : 'form');
    if (!postType && kind !== 'form' && typeof data === 'string') return data;
    if (kind === 'json') { headers[name] ||= 'application/json'; return JSON.stringify(data); }
    if (kind === 'form-data') {
        const boundary = '----YingxiaFormBoundary' + Math.random().toString(36).slice(2) + Date.now().toString(36);
        headers[name] = 'multipart/form-data; boundary=' + boundary;
        const quoted = key => key.replace(/\r?\n|\r/g, '%0D%0A').replace(/"/g, '%22');
        return [...new URLSearchParams(data)].map(([key, value]) =>
            `--${boundary}\r\nContent-Disposition: form-data; name="${quoted(key)}"\r\n\r\n${value}\r\n`).join('') + `--${boundary}--\r\n`;
    }
    headers[name] ||= 'application/x-www-form-urlencoded';
    return new URLSearchParams(data).toString();
}
function request(address, options = {}) {
    const headers = options.cookies === false ? { ...(options.headers || options.header || {}) }
        : withSiteCookies(address, { ...(options.headers || options.header || {}) });
    let body = options.body;
    if (options.data != null) body = dataBody(options.data, options.postType, headers);
    const payload = { url: String(address), method: String(options.method || 'GET').toUpperCase(), headers,
        body: body == null ? null : String(body), bodyBase64: options.bodyBase64 == null ? null : String(options.bodyBase64),
        timeout: Number(options.timeout || 20000),
        // Yingxia extension: race up to `racers` connections, `hedge` ms apart (see ScriptHTTP.race).
        racers: Number(options.racers || 1), hedge: Number(options.hedge || 0),
        redirect: !(options.redirect === 0 || options.redirect === false), encoding: options.encoding || 'utf-8',
        binary: options.buffer === 1 || options.buffer === 2 || options.buffer === 3,
        // Yingxia extensions: a cookie jar of the caller's own (`jar`, with the answer's `cookies` for the answered
        // address or `cookiesFor`), and `cookies: false` to send only the request's own Cookie header.
        jar: options.jar == null ? null : String(options.jar), cookiesFor: options.cookiesFor == null ? null : String(options.cookiesFor),
        cookies: options.cookies !== false };
    const answer = JSON.parse(host('http', JSON.stringify(payload)));
    let content = answer.content ?? '';
    if (answer.base64 != null) {
        // Decoding large bodies in JavaScript is slow on QuickJS: skip it when base64 is wanted.
        if (options.buffer === 2) content = answer.base64;
        else { const bytes = base64ToBytes(answer.base64); content = options.buffer === 1 ? Array.from(bytes) : bytes; }
    }
    if (answer.failed) lastFailure = remoteError(answer.host, 0, answer.failed);
    else if (answer.code >= 400) lastFailure = remoteError(answer.host, answer.code, `The source ${answer.host} returned HTTP ${answer.code}`);
    else if (lastFailure?.remote === answer.host) lastFailure = undefined;
    const response = { code: answer.code, headers: answer.headers || {}, content, url: answer.url };
    if (answer.cookies) response.cookies = answer.cookies;
    if (typeof options.complete === 'function') options.complete(response);
    return response;
}
const local = {
    get(group, key) { return host('local', JSON.stringify(['get', String(group), String(key)])) || ''; },
    set(group, key, value) { host('local', JSON.stringify(['set', String(group), String(key), String(value)])); },
    delete(group, key) { host('local', JSON.stringify(['delete', String(group), String(key)])); }
};
// drpy-node's `ENV`: the app's drive sign-ins by key (DriveAccess.swift; keep these keys in step), only those the
// source's subscription may read, which come with each call. A key read without a value is reported with the answer,
// and the app asks the viewer whether this subscription may read that drive. `set` hands a renewed sign-in back. Any
// other key is the source's own value, kept like `local`. Mirrored in host.mjs and NodeHost/worker.mjs.
const driveKeys = new Set(['quark_cookie', 'quark_service_ticket', 'uc_cookie', 'uc_token', 'ali_token', 'baidu_cookie',
    'pan115_cookie', 'tianyi_token', 'pan123_token', 'yun139_authorization',
    // The viewer's Yingxia account (read-only), under its own question.
    'yingxia_tier', 'yingxia_points', 'yingxia_telegram_id', 'yingxia_skus']);
let drives = {}, driveRequests = new Set(), driveUpdates = {};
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
// What the source asked of `ENV` since the last answer (init() included), then forgotten.
function withDriveReport(answer) {
    if (answer && typeof answer === 'object') {
        if (driveRequests.size) answer.driveRequests = [...driveRequests].sort();
        if (Object.keys(driveUpdates).length) answer.driveUpdates = { ...driveUpdates };
    }
    driveRequests = new Set(); driveUpdates = {};
    return answer;
}

// --- Timers (run by the native loop through __tvbox.tick) -----------------------------------
const timers = new Map();
const timerScope = globalThis.__tvboxTimerScope;
delete globalThis.__tvboxTimerScope;
let nextTimer = 1;
function addTimer(callback, delay, args, repeat) {
    const id = nextTimer++;
    timers.set(id, { scope: timerScope(), callback, args, delay: Math.max(0, Number(delay) || 0), due: Date.now() + Math.max(0, Number(delay) || 0), repeat });
    return id;
}

// --- Local proxy, as FongMi's getProxy() -----------------------------------------------------
// Addresses a spider hands out under `getProxy()` (an encrypted site's posters, say) come back to its `proxy(params)`:
// the app passes them to this source (SpiderProxy.swift) when a picture is shown. Nothing listens on the port.
// Mirrored in host.mjs.
const proxyPort = 9978;
let proxyKey = '';
const proxyAddress = () => `http://127.0.0.1:${proxyPort}/proxy?do=js` + (proxyKey ? '&siteKey=' + encodeURIComponent(proxyKey) : '');
// `proxy(params)`'s answer, `[status, mime, body, headers?, base64?]` as FongMi takes it, as the app reads it: the body
// as base64, and where a redirect goes. A body is text (base64 with a 1 in fifth place), bytes, or a list of bytes.
function proxyAnswer(result) {
    if (typeof result === 'string') result = JSON.parse(result);
    const [status, mime, body, headers, encoded] = Array.isArray(result) ? result : [];
    let bytes;
    if (body == null) bytes = new Uint8Array(0);
    else if (typeof body === 'string') {
        bytes = encoded === 1 || encoded === true || encoded === '1' ? base64ToBytes(body.replace(/^data:[^,]*;base64,/i, '')) : utf8Encode(body);
    } else if (Object.prototype.toString.call(body) === '[object ArrayBuffer]') bytes = new Uint8Array(body);
    else if (ArrayBuffer.isView(body)) bytes = new Uint8Array(body.buffer, body.byteOffset, body.byteLength);
    else if (Array.isArray(body)) bytes = Uint8Array.from(body, value => Number(value) & 255);
    else bytes = utf8Encode(JSON.stringify(body));
    let fields = headers;
    if (typeof fields === 'string') { try { fields = JSON.parse(fields); } catch { fields = {}; } }
    const location = fields && typeof fields === 'object' ? Object.entries(fields).find(([name]) => name.toLowerCase() === 'location')?.[1] : undefined;
    const answer = { status: Number(status) || 404, mime: String(mime || ''), body: bytesToBase64(bytes) };
    if (location) answer.location = String(location);
    return answer;
}

const log = (...values) => { host('log', values.map(v => typeof v === 'string' ? v : (() => { try { return JSON.stringify(v); } catch { return String(v); } })()).join(' ')); };
Object.assign(globalThis, {
    console: { log, info: log, warn: log, error: log, debug: log }, print: log, log,
    req: request, _http: request, fetch: request,
    http: (url, options = {}) => options.async === false ? request(url, options) : Promise.resolve(request(url, options)),
    local, ENV, URL, URLSearchParams, TextEncoder, TextDecoder, Buffer,
    setTimeout: (callback, delay, ...args) => addTimer(callback, delay, args, false),
    setInterval: (callback, delay, ...args) => addTimer(callback, delay, args, true),
    clearTimeout: id => { timers.delete(id); }, clearInterval: id => { timers.delete(id); },
    joinUrl: (parent, child) => new URL(child, parent).href,
    base64Encode: text => bytesToBase64(utf8Encode(text)),
    base64Decode: text => decodeBytes(base64ToBytes(text)),
    btoa: text => bytesToBase64(latin1Encode(text)),
    atob: text => latin1Decode(base64ToBytes(text)),
    md5X: text => host('md5', String(text)),
    // Native AES/hash/HMAC (ScriptCrypto.swift); binary fields are base64. Mirrored in host.mjs.
    nativeCrypto, crypto: scriptCrypto,
    gzip: text => bytesToBase64(globalThis.pako.gzip(utf8Encode(text))),
    ungzip: text => decodeBytes(globalThis.pako.ungzip(base64ToBytes(text))),
    getProxy: () => proxyAddress(), getPort: () => proxyPort,
    s2t: text => text, t2s: text => text
});

// --- HTML selection, as TVBox's pdfh/pdfa/pd ------------------------------------------------
function selectNodes(html, expression, single) {
    const $ = cheerio.load(String(html));
    let node = $.root();
    for (const selector of expression.split('&&').filter(Boolean)) {
        node = node.find(selector.trim());
        if (single) node = node.first();
    }
    return { $, node };
}
globalThis.pdfh = function (html, expression) {
    const parts = expression.split('&&');
    const attribute = parts.pop();
    const { node } = selectNodes(html, parts.join('&&'), true);
    if (attribute === 'Text') return node.text().trim();
    if (attribute === 'Html') return node.html() || '';
    return node.attr(attribute) || '';
};
globalThis.pdfa = function (html, expression) {
    const { $, node } = selectNodes(html, expression, false);
    return node.toArray().map(element => $.html(element));
};
// An address, as TVBox's pd: nothing found is an empty string, not the page's own address, and a style gives the
// picture in its url(...). Mirrored in host.mjs.
globalThis.pd = function (html, expression, base) {
    let value = globalThis.pdfh(html, expression);
    if (/(^|&&)\s*style$/i.test(expression)) value = /url\(\s*(["']?)(.*?)\1\s*\)/is.exec(value)?.[2] ?? '';
    if (!value) return '';
    try { return new URL(value, base).href; } catch { return value; }
};

// --- Spider lifecycle, as host.mjs initialize() and call() ----------------------------------
let spider;
function envelope(error) {
    log(String(error?.stack || error?.message || error));
    // A spider that parses a failed response (an HTML error page, an empty body) throws a SyntaxError.
    // The failed request is the real cause, so report it instead (by name: spiders may run in another realm).
    if (error?.name === 'SyntaxError' && lastFailure) error = lastFailure;
    if (error?.remote) return { error: error.message, errorCode: error.status ? 'source_http' : 'source_network', host: error.remote, status: error.status };
    return { error: String(error), errorCode: 'script_error' };
}
globalThis.__tvbox = {
    tick() {
        const now = Date.now();
        let next = -1;
        for (const [id, timer] of [...timers]) {
            if (timer.scope.cancelled) { timers.delete(id); continue; }
            if (timer.due <= now) {
                if (timer.repeat) timer.due = now + Math.max(1, timer.delay); else timers.delete(id);
                try { timer.callback(...timer.args); } catch (error) { log('timer', String(error)); }
            }
        }
        for (const timer of timers.values()) next = next < 0 ? timer.due - now : Math.min(next, timer.due - now);
        return next < 0 ? -1 : Math.max(0, next);
    },
    async init(input) {
        if (input.drives && typeof input.drives === 'object') drives = takeCookies(input.drives);
        proxyKey = String(input.key || '');
        try {
            const namespace = await import(input.api);
            spider = globalThis.__JS_SPIDER__;
            let extension = input.ext || '';
            if (namespace.__jsEvalReturn) {
                spider ||= namespace.__jsEvalReturn();
                extension = { stype: 3, skey: input.key, ext: extension };
            } else if (!spider) spider = typeof namespace.default === 'function' ? namespace.default() : namespace.default;
            if (!spider) throw new Error('The script exports no spider');
            if (typeof spider.init === 'function') await spider.init(extension);
            return { ready: true };
        } catch (error) { return envelope(error); }
    },
    // `given`: the drive sign-ins this call may read through `ENV`.
    async call(params, given) {
        drives = takeCookies(given);
        return withDriveReport(await this.answer(params));
    },
    async answer(params) {
        try {
            lastFailure = undefined;
            // An address the spider handed out under `getProxy()`, as its query (SpiderProxy.swift).
            if ('proxy' in params) {
                if (typeof spider?.proxy !== 'function') throw new Error('The script does not implement proxy');
                const query = {};
                for (const [name, value] of new URLSearchParams(params.proxy)) query[name] = value;
                return { result: JSON.stringify(proxyAnswer(await spider.proxy(query))) };
            }
            let method, args;
            if ('play' in params) { method = 'play'; args = [params.flag || '', params.play, []]; }
            // Yingxia extension: a source that takes a sign-in answers `account(request, input)` (SourceAccount.swift).
            else if ('account' in params) { method = 'account'; args = [params.account, params.input ? JSON.parse(params.input) : {}]; }
            // Yingxia extension: the recommended music script lists songs like a song, `similar(flag, id)` (MusicRadio.swift).
            else if ('similar' in params) { method = 'similar'; args = [params.flag || '', params.similar]; }
            else if ('ids' in params) { method = 'detail'; args = [params.ids]; }
            // Yingxia extension: the choices of the home answer's `searchFilters` follow as a fourth argument, once any is made.
            else if ('wd' in params) { method = 'search'; args = [params.wd, false, params.pg || '1', ...(params.filters ? [JSON.parse(params.filters)] : [])]; }
            else if ('t' in params) { method = 'category'; args = [params.t, params.pg || '1', true, params.filters ? JSON.parse(params.filters) : {}]; }
            else { method = 'home'; args = [true]; }
            if (typeof spider?.[method] !== 'function') {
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
                // Recommendations are optional: when only they fail, the home page keeps its categories.
                try {
                    const raw = await spider.homeVod();
                    const videos = typeof raw === 'string' && raw ? JSON.parse(raw) : raw;
                    if (videos?.list?.length) home.list = videos.list;
                } catch (error) {
                    if (!home?.class?.length && !home?.list?.length) throw error;
                    log('warn', `homeVod failed: ${error?.message ?? error}`);
                }
                result = home;
            }
            return { result: typeof result === 'string' ? result : JSON.stringify(result) };
        } catch (error) { return envelope(error); }
    }
};
