// Turns what the developer typed into a subscription address the hosts can use:
//  - http(s) address: as is
//  - a .json file: served from its folder on 127.0.0.1
//  - a single spider (.js, .mjs, .py, .jar, .yxjs, .yxpy): wrapped in a one-site subscription, also served locally
import fs from 'node:fs';
import path from 'node:path';
import { startStatic } from './static.mjs';
import { loadSubscription } from './subscription.mjs';

export function singleSiteConfig(file, { api, key, name, ext } = {}) {
    const base = path.basename(file), lower = base.toLowerCase();
    const id = key ?? base.replace(/\.[^.]+$/, '');
    if (lower.endsWith('.jar')) {
        if (!api) throw new Error('a JAR holds many spiders: name the class with --api, e.g. --api csp_Demo');
        return { spider: './' + encodeURIComponent(base), sites: [{ key: id, name: name ?? id, type: 3, api, searchable: 1, quickSearch: 1, filterable: 1, ...(ext !== undefined ? { ext } : {}) }] };
    }
    return { sites: [{ key: id, name: name ?? id, type: 3, api: './' + encodeURIComponent(base), searchable: 1, quickSearch: 1, filterable: 1, ...(ext !== undefined ? { ext } : {}) }] };
}

export async function openSubscription(input, options = {}) {
    if (!input) {
        for (const candidate of ['tvbox.json', 'config.json', 'index.json']) if (fs.existsSync(candidate)) { input = candidate; break; }
        if (!input) throw new Error('name a subscription (file or address) or a spider file; no tvbox.json here');
    }
    if (/^https?:\/\//i.test(input)) return { ...(await loadSubscription(input)), local: null };
    const file = path.resolve(input);
    if (!fs.existsSync(file)) throw new Error(`no such file: ${input}`);
    const folder = fs.statSync(file).isDirectory() ? file : path.dirname(file);
    let entry = fs.statSync(file).isDirectory() ? 'tvbox.json' : path.basename(file);
    const virtual = {};
    if (/\.(m?js|py|jar|yxjs|yxpy)$/i.test(entry)) {
        virtual['/__single.json'] = JSON.stringify(singleSiteConfig(file, options));
        entry = '__single.json';
    }
    const local = await startStatic(folder, { virtual });
    const subscription = await loadSubscription(`http://127.0.0.1:${local.port}/${encodeURIComponent(entry)}`);
    return { ...subscription, local };
}
