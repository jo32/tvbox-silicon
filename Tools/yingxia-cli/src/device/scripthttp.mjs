// ScriptHTTP from Sources/TVCore/ScriptRuntime.swift: the `http` host operation of the iPhone's QuickJS bridge.
// URLSession behaviour it relies on: cookies shared by every script (ephemeral session), named jars, redirects
// followed unless `redirect:false`, lower-cased answer headers, timeouts clamped to 1–30 s and the call's deadline.
import { CookieJar } from '../cookies.mjs';
import { takeCredentials, redact } from '../fetch.mjs';

export const shared = new CookieJar();
const jars = new Map();
function jar(name) {
    if (!jars.has(name)) { jars.set(name, new CookieJar()); while (jars.size > 8) jars.delete(jars.keys().next().value); }
    return jars.get(name);
}

export class HostError extends Error { }

export function decodeText(data, encoding = 'utf-8') {
    const label = String(encoding || 'utf-8').toLowerCase();
    if (label !== 'utf-8' && label !== 'utf8') {
        try { return new TextDecoder(label).decode(data); } catch { }
    }
    return new TextDecoder('utf-8').decode(data);
}

async function attempt(url, init, { store, cookies, follow, timeoutMs, signal }) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    let method = init.method, body = init.body, current = new URL(url);
    const requestHeaders = { ...init.headers };
    try {
        for (let hop = 0; hop < 16; hop++) {
            const headers = { ...requestHeaders };
            // A login in the address (`user:pass@host`, #1180) becomes the Basic header URLSession would send;
            // Node's fetch refuses the address itself. A script's own Authorization wins over the address's.
            const { url: bare, authorization } = takeCredentials(current);
            if (authorization && !Object.keys(headers).some(h => h.toLowerCase() === 'authorization')) headers.Authorization = authorization;
            if (cookies) {
                const line = store.header(bare);
                if (line && !Object.keys(headers).some(h => h.toLowerCase() === 'cookie')) headers.Cookie = line;
            }
            const response = await fetch(bare, { method, headers, body, redirect: 'manual', signal: signal ? AbortSignal.any([controller.signal, signal]) : controller.signal });
            if (cookies) store.store(bare, response.headers.getSetCookie?.() ?? []);
            const location = response.headers.get('location');
            if (follow && location && [301, 302, 303, 307, 308].includes(response.status)) {
                await response.arrayBuffer().catch(() => { });
                if ((response.status === 303 && method !== 'GET' && method !== 'HEAD') || ((response.status === 301 || response.status === 302) && method === 'POST')) {
                    method = 'GET'; body = undefined;
                    for (const name of Object.keys(requestHeaders)) if (/^content-(encoding|language|location|type|length)$/i.test(name)) delete requestHeaders[name];
                }
                const next = new URL(location, current);
                // The login doesn't travel to another origin, as fetch's own redirect rule has it.
                if (next.origin !== current.origin) {
                    for (const name of Object.keys(requestHeaders)) if (name.toLowerCase() === 'authorization') delete requestHeaders[name];
                }
                current = next;
                continue;
            }
            const data = method === 'HEAD' ? Buffer.alloc(0) : Buffer.from(await response.arrayBuffer());
            return { response, data, url: bare };
        }
        throw new Error('too many redirects');
    } finally { clearTimeout(timer); }
}

export async function perform(json, { deadline } = {}) {
    const o = JSON.parse(json);
    let url;
    try { url = new URL(String(o.url)); } catch { }
    if (!url || !/^https?:$/.test(url.protocol)) throw new HostError('Only HTTP and HTTPS script requests are supported');
    let timeout = Math.min(30, Math.max(1, Number(o.timeout ?? 20000) / 1000));
    if (deadline) timeout = Math.min(timeout, Math.max(0.05, (deadline - Date.now()) / 1000));
    const upper = String(o.method || 'GET').toUpperCase();
    const method = upper === 'HEADER' ? 'HEAD' : upper;
    const headers = {};
    for (const [k, v] of Object.entries(o.headers && typeof o.headers === 'object' ? o.headers : {})) {
        if (typeof v === 'string' && !/[\r\n]/.test(k + v)) headers[k] = v;
    }
    if (!Object.keys(headers).some(h => h.toLowerCase() === 'user-agent')) headers['User-Agent'] = 'Mozilla/5.0';
    let body;
    if (method !== 'GET' && method !== 'HEAD') {
        if (typeof o.bodyBase64 === 'string') body = Buffer.from(o.bodyBase64, 'base64');
        else if (typeof o.body === 'string') body = o.body;
    }
    const named = typeof o.jar === 'string' && o.jar && o.jar.length <= 80 ? jar(o.jar) : null;
    const options = { store: named ?? shared, cookies: o.cookies !== false, follow: o.redirect !== false, timeoutMs: timeout * 1000 };
    const racers = named ? 1 : Math.min(4, Math.max(1, Number(o.racers) || 1));
    // The answer never echoes a login back to the script or its logs (#1180).
    const answer = { url: redact(url), host: url.hostname };
    let result, failure;
    try {
        if (racers > 1) result = await race(racers, (Number(o.hedge) || 2500) / 1000, signal => attempt(url, { method, headers, body }, { ...options, signal }));
        else result = await attempt(url, { method, headers, body }, options);
    } catch (error) { failure = error; }
    if (named) {
        let about = result?.url ?? url;
        if (typeof o.cookiesFor === 'string') { try { about = new URL(o.cookiesFor); } catch { } }
        answer.cookies = Object.fromEntries(named.matching(about).filter(c => c.value).map(c => [c.name, c.value]));
    }
    if (failure) {
        const reason = failure.name === 'AbortError' ? 'The request timed out.' : (failure.cause?.message ?? failure.message);
        Object.assign(answer, { code: 0, content: '', failed: `Network request to ${url.hostname} failed: ${reason}` });
    } else {
        answer.url = redact(result.url);
        answer.code = result.response.status;
        const fields = {};
        for (const [k, v] of result.response.headers) fields[k.toLowerCase()] = fields[k.toLowerCase()] ? `${fields[k.toLowerCase()]}, ${v}` : v;
        answer.headers = fields;
        if (o.binary === true) answer.base64 = result.data.toString('base64');
        else answer.content = decodeText(result.data, o.encoding);
    }
    return JSON.stringify(answer);
}

// The first answer below HTTP 500 wins; a new try starts each `hedge` seconds or when one fails.
function race(racers, hedge, start) {
    const controller = new AbortController();
    let timer;
    return new Promise((resolve, reject) => {
        let launched = 0, running = 0, done = false, last;
        const launch = () => {
            launched++; running++;
            start(controller.signal).then(result => {
                running--;
                if (!done && result.response.status < 500) { done = true; resolve(result); } else { last = result; next(); }
            }, error => { running--; last = error; next(); });
        };
        const next = () => {
            if (done) return;
            if (launched < racers) launch();
            else if (running === 0) { done = true; last instanceof Error ? reject(last) : resolve(last); }
        };
        launch();
        timer = setInterval(() => { if (done || launched >= racers) clearInterval(timer); else launch(); }, hedge * 1000);
    }).finally(() => { clearInterval(timer); controller.abort(); });
}
