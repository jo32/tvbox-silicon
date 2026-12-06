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
        const data = fs.readFileSync(fileURLToPath(url));
        return { data: limit ? data.subarray(0, limit) : data, status: 200, headers: {}, url };
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(new Error(`timed out after ${timeout / 1000}s`)), timeout);
    try {
        const response = await fetch(url, { headers: { 'User-Agent': UA, ...headers }, signal: controller.signal, redirect: 'follow' });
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
        return { data, status: response.status, headers: Object.fromEntries(response.headers), url: new URL(response.url || url) };
    } catch (error) {
        if (error.name === 'AbortError' || error.name === 'TimeoutError') throw new Error(`${url.host}: timed out after ${timeout / 1000}s`);
        if (error.status) throw error;
        throw new Error(`${url.host || url.href}: ${error.cause?.code || error.cause?.message || error.message}`);
    } finally { clearTimeout(timer); }
}

export async function fetchText(url, options) { return (await fetchBytes(url, options)).data.toString('utf8'); }
