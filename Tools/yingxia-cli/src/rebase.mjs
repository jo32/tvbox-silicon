// A copy of a subscription written to another folder (`yingxia ext -o`, `yingxia encrypt --subscription -o`): its
// relative addresses are rewritten so that the app, which resolves them against the copy, still finds the same files.
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { isSiteEntry, runtimeOf } from './subscription.mjs';
import { toURL } from './fetch.mjs';

const DOTTED = /^\.{1,2}\//, SCHEME = /^[a-z][a-z0-9+.-]*:/i;
// A JavaScript rule named without "./" (extString resolves it too); anything else bare in `ext` is a setting.
const RULE_FILE = /^[^\s;=&|$]+\.(m?js|json|txt|py)$/i;

// `origin` is where the subscription was read from (a file: or http(s) address), `directory` the copy's folder.
export function rebaseSubscription(config, origin, directory) {
    origin = toURL(origin);
    const local = origin.protocol === 'file:';
    // Beside the original every address still resolves as written.
    if (local && path.dirname(fileURLToPath(origin)) === path.resolve(directory)) return config;

    // `bare`: the field always holds an address, so "a.js" means "./a.js".
    const rebase = (value, bare = false) => {
        const text = typeof value === 'string' ? value.trim() : '';
        if (!text || SCHEME.test(text)) return value;
        // "/x" and "//host/x" name a place on the subscription's server, which a local file doesn't have.
        if (!DOTTED.test(text) && (local ? !bare || text.startsWith('/') : !bare && !text.startsWith('//'))) return value;
        try {
            const url = toURL(text, origin);
            if (!local) return url.href;
            const relative = path.relative(directory, fileURLToPath(url)).split(path.sep)
                .map(part => part === '..' ? part : encodeURIComponent(part)).join('/');
            return (relative.startsWith('../') ? relative : './' + relative) + url.search + url.hash;
        } catch { return value; } // a malformed address stays as it is
    };
    // "<address>;md5;<checksum>": the checksum is not part of the address (spiderURL, pluginURL).
    const archive = value => {
        if (typeof value !== 'string') return value;
        const [address, ...checksum] = value.split(';md5;');
        return [rebase(address, true), ...checksum].join(';md5;');
    };
    // The same values pluginExtension resolves: at any depth, only what starts like a path.
    const nested = value => Array.isArray(value) ? value.map(nested)
        : value && typeof value === 'object' ? Object.fromEntries(Object.entries(value).map(([key, item]) => [key, nested(item)]))
        : rebase(value);

    if (config.spider !== undefined) config.spider = archive(config.spider);
    for (const site of config.sites ?? []) {
        if (!isSiteEntry(site)) continue;
        const runtime = runtimeOf(site), legacy = runtime === 'python' && String(site.api).startsWith('py_');
        const script = !legacy && (runtime === 'javascript' || runtime === 'python');
        if (typeof site.ext === 'string') site.ext = rebase(site.ext, legacy || (runtime === 'javascript' && RULE_FILE.test(site.ext.trim())));
        else if (site.ext !== undefined) site.ext = nested(site.ext);
        site.api = rebase(site.api, script);
        if (site.jar !== undefined) site.jar = archive(site.jar);
    }
    for (const live of Array.isArray(config.lives) ? config.lives : []) if (isSiteEntry(live) && live.url !== undefined) live.url = rebase(live.url, true);
    return config;
}
