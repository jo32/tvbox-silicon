// A TVBox subscription as the app reads it (Sources/TVCore/Models.swift: Site.runtime, pluginURL,
// pluginExtension, scriptURL; ScriptSniffing.swift). Keep these rules in step with the app.
import { fetchBytes, toURL, SUBSCRIPTION_UA } from './fetch.mjs';
import { decodeDocument } from './document.mjs';
import { header as privateHeader } from './private-script.mjs';

export function parseConfig(text) { return decodeDocument(Buffer.from(text, 'utf8')); }

export async function loadSubscription(input) {
    // Relative entries resolve against the address the subscription finally came from (after redirects).
    const { data, url: origin } = await fetchBytes(toURL(input), { timeout: 30000, headers: { 'User-Agent': SUBSCRIPTION_UA } });
    const bundle = catPawBundle(data, origin);
    if (bundle) return { origin, config: await catPawConfig(bundle, origin), raw: data, bundle };
    let config;
    try { config = decodeDocument(data); }
    catch (error) {
        // A single spider at its own address (the form comic sources are shared in, and
        // the app imports directly) is not a subscription document: wrap it the way a
        // local spider file is wrapped, instead of failing with a JSON parse error.
        const file = origin.pathname.toLowerCase();
        if (!/\.(m?js|py|yxjs|yxpy)$/.test(file)) throw error;
        // A name like `a%ZZ.js` survives `new URL` but makes decodeURIComponent throw. That would
        // replace the useful "not a subscription" error with a bare "URI malformed"; keep the raw
        // segment as the id instead (the app uses it as a source key, where a literal '%' is fine).
        let base = origin.pathname.split('/').pop();
        try { base = decodeURIComponent(base); } catch { }
        const id = base.replace(/\.[^.]+$/, '');
        return { origin, config: { sites: [{ key: id, name: id, type: 3, api: origin.href, searchable: 1, quickSearch: 1, filterable: 1 }] }, raw: data };
    }
    if (!Array.isArray(config.sites)) {
        // A lives-only subscription imports in the app (Models.swift: the directory error needs
        // sites and lives both absent); it simply has no sources to run.
        if (Array.isArray(config.lives) && config.lives.length) {
            config.sites = [];
            return { origin, config, raw: data };
        }
        // A multi-repository index ("urls"/"storeHouse"): name one of its subscriptions instead.
        const list = config.urls ?? config.storeHouse;
        if (Array.isArray(list)) throw new Error('this address lists subscriptions; use one of them:\n' + list.map(u => `  ${u.name ?? u.sourceName ?? ''}  ${u.url ?? u.sourceUrl ?? ''}`).join('\n'));
        throw new Error('the subscription has no "sites" list');
    }
    config.sites = normalizeSites(config.sites);
    return { origin, config, raw: data };
}

// CatPawOpen.bundle: an address naming a CatPawOpen bundle (`index.js`) or its checksum file (`index.js.md5`).
export function catPawBundle(data, url) {
    const file = url.pathname.toLowerCase();
    if (file.endsWith('.js.md5')) {
        const sum = data.subarray(0, 64).toString('utf8').trim();
        return /^[0-9a-f]{32}$/i.test(sum) ? new URL(url.href.replace(/\.md5(?=$|[?#])/i, '')) : null;
    }
    return file.endsWith('.js') && data.includes('catServerFactory') ? url : null;
}

// CatPawOpen.subscription: the bundle's /config lists its sources; each becomes a type 3 source on the bundle.
async function catPawConfig(bundle, origin) {
    const { HostSession } = await import('./session.mjs');
    const host = new HostSession({ site: { key: 'catpaw_config', name: 'CatPawOpen', type: 3, api: bundle.href, catPawOpen: '' }, origin, timeout: 90 });
    let config;
    try { config = (await host.call({ catConfig: '1' })).result; } finally { host.close(); }
    const sites = (config?.video?.sites ?? []).filter(entry => entry?.type === 3 && String(entry.api ?? '').startsWith('/spider/'))
        .map(entry => ({ ...entry, api: bundle.href, catPawOpen: entry.api }));
    if (!sites.length) throw new Error('this CatPawOpen bundle lists no video sources');
    return { sites };
}

// A sites entry the app would keep: an object. Null and other non-object entries are dropped
// one by one there (Models.swift compactMap), so they are dropped here instead of crashing
// the commands that walk the list.
export function isSiteEntry(site) {
    return site !== null && typeof site === 'object' && !Array.isArray(site);
}

// The app reads `type` through JSONValue.int, which accepts "3" as well as 3.
export function typeOf(site) {
    const type = site?.type;
    if (typeof type === 'number') return Number.isInteger(type) ? type : undefined;
    if (typeof type === 'string' && /^[+-]?\d+$/.test(type)) return Number(type);
    return undefined;
}

// Sites as the app reads them: bad entries dropped, `type` a number, and a numeric
// key/name/api a string (JSONValue.string). Entries missing fields and duplicate keys
// stay, so `yingxia lint` can still report them.
export function normalizeSites(sites) {
    return sites.filter(isSiteEntry).map(site => {
        const normalized = { ...site };
        const type = typeOf(site);
        if (type !== undefined) normalized.type = type;
        for (const field of ['key', 'name', 'api']) {
            if (typeof normalized[field] === 'number') normalized[field] = String(normalized[field]);
        }
        return normalized;
    });
}

export function isNative(site) {
    const type = typeOf(site);
    return (type === 1 || type === 4) && !missingAPI(site);
}
function missingAPI(site) { return !String(site?.api ?? '').trim(); }

// SourceRuntime: api | javascript | python | jar | unsupported. `device` changes the CatPaw answer like the app.
export function runtimeOf(site, device = 'mac') {
    if (isNative(site)) return 'api';
    if (typeOf(site) !== 3 || missingAPI(site)) return 'unsupported';
    if (site.catPawOpen != null) return 'javascript';
    if (site.detectedRuntime) return site.detectedRuntime;
    const api = String(site.api).toLowerCase();
    if (api.endsWith('.js') || api.includes('.js?') || api.endsWith('.mjs') || api.includes('.mjs?')) return 'javascript';
    // Yingxia private scripts (src/private-script.mjs): the app opens them; the CLI can't.
    if (api.endsWith('.yxjs') || api.includes('.yxjs?')) return 'javascript';
    if (api.endsWith('.yxpy') || api.includes('.yxpy?')) return 'python';
    if (api.includes('.py') || (String(site.api).startsWith('py_') && typeof site.ext === 'string' && site.ext.toLowerCase().includes('.py'))) return 'python';
    return 'jar';
}

export function kindOf(site) {
    const runtime = runtimeOf(site);
    if (runtime === 'javascript' && site?.catPawOpen != null) return 'catpaw';
    return runtime;
}

// A Yingxia private script (.yxjs/.yxpy, or a YXS1 head sniffing found under another name): sealed to a key
// only Yingxia builds hold, so the CLI can neither read nor run it. Commands say so instead of linting the
// sealed text as clean, or handing it to a host that dies on it with a bare SyntaxError.
export function isPrivateScript(site) {
    if (site?.privateScript) return true;
    const api = String(site?.api ?? '').toLowerCase();
    return api.endsWith('.yxjs') || api.includes('.yxjs?') || api.endsWith('.yxpy') || api.includes('.yxpy?');
}
export const PRIVATE_SCRIPT_MESSAGE = 'a Yingxia private script: only the Yingxia app can open it, so the CLI cannot lint, run or check it; check the plain source before sealing it';

export function spiderURL(config, origin) {
    const spider = String(config.spider ?? '').split(';md5;')[0].trim();
    return spider ? toURL(spider, origin) : null;
}

export function pluginURL(site, origin, fallback) {
    const address = typeof site.jar === 'string' ? site.jar.trim() : '';
    if (!address) return fallback;
    return toURL(address.split(';md5;')[0], origin);
}

export function scriptURL(site, origin) {
    if (runtimeOf(site) === 'python' && String(site.api).startsWith('py_') && typeof site.ext === 'string') return toURL(site.ext, origin);
    return toURL(site.api, origin);
}

export function pluginExtension(site, origin) {
    const resolve = value => {
        if (typeof value === 'string' && (value.startsWith('./') || value.startsWith('../') || value.startsWith('//'))) return toURL(value, origin).href;
        if (Array.isArray(value)) return value.map(resolve);
        if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, resolve(v)]));
        return value;
    };
    return site.ext === undefined ? undefined : resolve(site.ext);
}

// Ext as the hosts receive it: a string. A JavaScript rule path resolves against the
// subscription, as in the app (ScriptRuntime/LocalJarHost resolve the ext pluginExtension
// leaves against the subscription origin), so a bare "rule.js" means the same as "./rule.js"
// wherever the script itself lives; a legacy py_ source gets none.
export function extString(site, origin) {
    const runtime = runtimeOf(site);
    let ext = pluginExtension(site, origin);
    if (ext === undefined || ext === null) ext = '';
    if (typeof ext !== 'string') ext = stableJSON(ext);
    if (runtime === 'python' && String(site.api).startsWith('py_')) ext = '';
    if (runtime === 'javascript' && ext && !ext.startsWith('{')) { try { ext = toURL(ext, origin).href; } catch { } }
    return ext;
}

const PYTHON = /^[ \t]*(from[ \t]+base(\.spider)?[ \t]+import|import[ \t]+base\.spider)\b/m;
// Venera loads a comic source with eval, so its class declaration must be in the source text (#4703).
export const COMIC_SOURCE = /class\s+\w+\s+extends\s+ComicSource\b/;

export function sniffRuntime(data) {
    if (data.subarray(0, 2).toString() === 'PK') return null;
    const text = data.subarray(0, 256 * 1024).toString('utf8');
    const sealed = privateHeader(text);
    if (sealed) return sealed.language === 'py' ? 'python' : 'javascript';
    if (PYTHON.test(text)) return 'python';
    return COMIC_SOURCE.test(text) ? 'comic' : null;
}

// Type 3 sites whose api is a web address get looked at once to see what they are: a Python spider, or a Venera
// comic source (which looks like a JavaScript TVBox source but runs on `class X extends ComicSource`).
// Only the head sniffRuntime reads is fetched — a subscription can name hundreds of spiders, and a
// check of a few of them shouldn't pull every one whole, all at once — and the fetch stays out of the
// shared download cache, so the host that later runs a chosen source still gets it entire.
export const SNIFF_BYTES = 256 * 1024;
export async function sniffSites(sites, origin, { concurrency = 16 } = {}) {
    const queue = sites.filter(site => {
        if (!isSiteEntry(site) || typeOf(site) !== 3 || site.detectedRuntime) return false;
        const runtime = runtimeOf(site);
        return runtime === 'jar' || runtime === 'javascript';
    });
    let next = 0;
    await Promise.all(Array.from({ length: Math.max(1, Math.min(concurrency, queue.length)) }, async () => {
        while (next < queue.length) {
            const site = queue[next++];
            let url; try { url = toURL(scriptURL(site, origin), origin); } catch { continue; }
            if (!/^(https?|file):$/.test(url.protocol) || !/^(https?:|\.|\/)/.test(String(site.api).trim())) continue;
            try {
                const data = (await fetchBytes(url, { timeout: 20000, limit: SNIFF_BYTES })).data;
                if (privateHeader(data.subarray(0, 256).toString('utf8'))) site.privateScript = true;
                const found = sniffRuntime(data);
                if (found) site.detectedRuntime = found;
            } catch { }
        }
    }));
}

// The kinds a site could still turn out to be once sniffed: its own, and for a jar/JavaScript-looking
// type 3 the Python or comic source sniffing may find inside it. A --runtime filter can drop a site
// whose every possibility is unwanted before anything is fetched for it.
export function possibleKinds(site) {
    const kind = kindOf(site), runtime = runtimeOf(site);
    const kinds = [kind, runtime];
    if (typeOf(site) === 3 && (runtime === 'jar' || runtime === 'javascript')) kinds.push('python', 'comic', 'javascript');
    return [...new Set(kinds)];
}


export function selectSites(config, { only = [], runtimes = [], keys = [] } = {}) {
    return config.sites.filter(isSiteEntry).filter(site => {
        if (keys.length && !keys.includes(site.key)) return false;
        if (only.length && !only.some(text => JSON.stringify(site).includes(text))) return false;
        if (runtimes.length && !runtimes.includes(kindOf(site)) && !runtimes.includes(runtimeOf(site))) return false;
        return true;
    });
}

export function findSite(config, name) {
    const sites = config.sites.filter(isSiteEntry);
    return sites.find(s => s.key === name) ?? sites.find(s => s.name === name)
        ?? sites.find(s => String(s.key).toLowerCase() === String(name).toLowerCase())
        ?? (sites.length === 1 && !name ? sites[0] : undefined);
}

// JSON with sorted keys, as the app's JSONEncoder(.sortedKeys) writes a structured ext.
export function stableJSON(value) {
    if (Array.isArray(value)) return '[' + value.map(stableJSON).join(',') + ']';
    if (value && typeof value === 'object') return '{' + Object.keys(value).sort().map(k => JSON.stringify(k) + ':' + stableJSON(value[k])).join(',') + '}';
    return JSON.stringify(value) ?? 'null';
}
