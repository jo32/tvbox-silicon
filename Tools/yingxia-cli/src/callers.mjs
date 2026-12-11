// A caller answers TVBox calls ({} home, {t,pg} category, {ids} detail, {wd} search, {play,flag} play) for one site.
// `device` picks which runtimes answer: "mac" = the Mac app's hosts (also used on Windows and Linux),
// "iphone"/"tv" = the iPhone/iPad/Apple TV engines (src/device/apple.mjs).
import { fetchBytes, toURL } from './fetch.mjs';
import { isNative, kindOf } from './subscription.mjs';
import { HostSession, Failure, decode } from './session.mjs';

export class HttpCaller {
    constructor({ site, origin }) { this.site = site; this.origin = origin; this.runtime = 'api'; this.kind = 'api'; }
    async call(params) {
        const started = Date.now();
        const url = new URL(toURL(this.site.api, this.origin));
        const query = new URLSearchParams(params);
        const ext = this.site.ext;
        if (ext !== undefined && ext !== null) query.set('extend', typeof ext === 'string' ? ext : JSON.stringify(ext));
        for (const [key, value] of query) url.searchParams.set(key, value);
        const headers = this.site.header && typeof this.site.header === 'object' ? this.site.header : {};
        let data;
        try { ({ data } = await fetchBytes(url, { headers, timeout: 30000 })); }
        catch (error) { throw new Failure(error.message, { code: error.status ? 'source_http' : 'network' }); }
        try { return { result: JSON.parse(data.toString('utf8')), log: `GET ${url}\n`, ms: Date.now() - started }; }
        catch { throw new Failure('non-JSON response: ' + data.subarray(0, 100).toString('utf8'), { code: 'non_json' }); }
    }
    close() { }
}

export async function createCaller(context) {
    const { site, device = 'mac' } = context;
    if (isNative(site)) return new HttpCaller(context);
    if (kindOf(site) === 'comic') {
        const { VeneraCaller } = await import('./device/venera.mjs');
        return new VeneraCaller(context);
    }
    if (device !== 'mac') {
        const { createAppleCaller } = await import('./device/apple.mjs');
        return createAppleCaller(context);
    }
    return new HostSession(context);
}

export { Failure, decode };
