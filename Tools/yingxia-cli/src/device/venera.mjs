// Venera comic sources, as MangaRuntime.swift starts them: the app's QuickJS, the TVBox and Venera preludes as modules,
// init.js as a global script, then `__venera.load(code)`. The source is eval'd, not imported, so ESM `export`
// fails exactly as it does on iPhone (#4703).
import crypto from 'node:crypto';
import path from 'node:path';
import { download } from '../download.mjs';
import { layout, dataDir } from '../paths.mjs';
import { scriptURL } from '../subscription.mjs';
import { Failure } from '../session.mjs';
import { Helper, QuickJSRunner, HEAP, helperPath } from './quickjs.mjs';
import { MangaBridge } from './manga-bridge.mjs';

const METHODS = {
    init: () => ['__venera.describe()', []],
    explore: (index, page) => [`__venera.call(${JSON.stringify('explore.' + (index ?? 0) + '.load')}, ${JSON.stringify([page ?? null])})`, []],
    category: (name, param, options) => [`__venera.call("categoryComics.load", ${JSON.stringify([name, param ?? null, options ?? [], 1])})`, []],
    info: id => [`__venera.call("comic.loadInfo", ${JSON.stringify([id])})`, []],
    ep: (comicId, epId) => [`__venera.call("comic.loadEp", ${JSON.stringify([comicId, epId])})`, []],
    settings: () => ['__venera.describe()', []],
};

export class VeneraCaller {
    constructor({ site, origin, device = 'iphone', onLog }) {
        Object.assign(this, { site, origin, device, onLog });
        this.kind = 'comic';
        this.runtime = 'comic';
        this.logs = '';
        this.note = `QuickJS-ng 0.17 + Venera prelude (the app's comic runtime), ${(HEAP[device] ?? HEAP.iphone) >> 20} MB heap, 60 s per call`;
    }

    log(text) { this.logs += text; this.onLog?.(text); }

    async start() {
        const file = helperPath();
        if (!file) throw new Failure('the QuickJS helper (yx-tvscript) is missing; in a checkout run Tools/yingxia-cli/native/build.sh build/yingxia-cli/yx-tvscript');
        const L = layout();
        const url = scriptURL(this.site, this.origin);
        let code;
        code = (await download(url)).toString('utf8');
        const profile = path.join(dataDir(), 'profiles-comics', crypto.createHash('sha256').update(`${this.site.key}\n${url.href}`).digest('hex').slice(0, 24));
        this.bridge = new MangaBridge({ assets: L.quickjs, profile, label: this.site.key, onLog: text => this.log(`[log] ${text}\n`) });
        this.runner = new QuickJSRunner({ helper: new Helper(file, HEAP[this.device] ?? HEAP.iphone, text => this.log(text)), bridge: this.bridge });
        const init = this.bridge.bundled('assets://venera/init.js');
        if (init === null) throw new Failure(`the app's Venera runtime is missing from ${L.quickjs}`);
        // ScriptSession.start runs the TVBox prelude before any other module. Venera's takes its timers, Buffer and URL from
        // it: without them no source can make a request (Network polls on a timer) or use base64.
        for (const name of ['assets://tvbox/prelude.js', 'assets://venera/prelude.js']) {
            const prelude = this.bridge.bundled(name);
            if (prelude === null) throw new Failure(`the app's Venera runtime is missing from ${L.quickjs}`);
            const error = await this.runner.run('M', 60, Buffer.from(name), Buffer.from(prelude));
            if (error) throw new Failure(`Comic source error: ${error.slice(0, 300)}`, { code: 'script_error' });
        }
        // init.js declares classes and `let`s; it must be a global script, like MangaRuntime.start does.
        const booted = await this.runner.evaluate(init + '\n;true', 30);
        if (booted.error) throw new Failure(`Comic source error: ${String(booted.error).slice(0, 300)}`, { code: 'script_error' });
        this.info = await this.unwrap(await this.runner.evaluate(`__venera.load(${JSON.stringify(code)})`, 60));
        this.started = true;
    }

    // `__venera.*` wraps its answer in {value}|{error}; the helper wraps that again in {value}.
    async unwrap(envelope) {
        const raw = envelope?.value ?? {};
        if (envelope?.error) throw new Failure(String(envelope.error).slice(0, 400), { code: 'script_error' });
        if (raw.error) throw new Failure(String(raw.error).slice(0, 400), { code: 'script_error' });
        return readable(raw.value);
    }

    async invoke(pathExpression, seconds = 60) {
        return this.unwrap(await this.runner.evaluate(pathExpression, seconds));
    }

    /// Venera path call, e.g. `comic.loadInfo` with ["id"]. Never swallows the source's own error.
    async callPath(sourcePath, args = []) {
        const started = Date.now();
        this.logs = '';
        try { if (!this.started) await this.start(); }
        catch (failure) { failure.log = this.logs; failure.ms = Date.now() - started; throw failure; }
        const result = await this.invoke(`__venera.call(${JSON.stringify(sourcePath)}, ${JSON.stringify(args)})`);
        return { result, log: this.logs, ms: Date.now() - started };
    }

    async call(params) {
        const method = params.method ?? params.path ?? 'init';
        // `run` already split the path off (`sourcePath` + the call's own arguments); slicing again here
        // dropped the first argument. Only a caller that still packs the path into `args[0]` gets it split.
        if (method === 'call') return params.sourcePath != null
            ? this.callPath(params.sourcePath, params.args ?? [])
            : this.callPath(String(params.args?.[0] ?? ''), params.args?.slice(1) ?? []);
        const entry = METHODS[method];
        if (!entry) throw new Failure(`unknown comic method ${method}; use one of ${Object.keys(METHODS).join(', ')}, or call <path> [args...]`, { code: 'unsupported' });
        const started = Date.now();
        this.logs = '';
        try { if (!this.started) await this.start(); }
        catch (failure) { failure.log = this.logs; failure.ms = Date.now() - started; throw failure; }
        const [expression] = entry(...(params.args ?? []));
        const result = await this.invoke(expression);
        return { result, log: this.logs, ms: Date.now() - started };
    }

    describe() { return this.info; }

    close() { this.runner?.close(); }
}

// The prelude marks maps and key order for Swift (`__map`, `__keys`); a terminal wants plain JSON.
function readable(value) {
    if (Array.isArray(value)) return value.map(readable);
    if (!value || typeof value !== 'object') return value;
    if (Array.isArray(value.__map)) return Object.fromEntries(value.__map.map(([key, item]) => [String(key), readable(item)]));
    const out = {};
    for (const [key, item] of Object.entries(value)) if (key !== '__keys') out[key] = readable(item);
    return out;
}
