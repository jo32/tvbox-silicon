import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { findSite, spiderURL, runtimeOf, kindOf, sniffSites } from '../subscription.mjs';
import { createCaller } from '../callers.mjs';
import { callTimeout, device, sandboxMode, printFailure } from './common.mjs';
import { bold, dim, green, cyan, out, err } from '../log.mjs';
import { episodesOf } from '../pipeline.mjs';

export const help = `yingxia run <subscription|spider file> [site] <method> [arguments] [options]

Methods:
  home                         home page: categories, filters and recommended videos
  category <type_id> [page]    one category page (--filters '{"year":"2024"}')
  detail <vod_id>              a video's details and episode list
  search <keyword> [page]      search
  play <episode id> [flag]     resolve an episode to a playable address

A Venera comic source (class X extends ComicSource) answers init, explore [index] [page], category <name> [param],
search <keyword>, info <comic id>, ep <comic id> <ep id>, settings, or call <path> [json argument ...].

Options:
  --device mac|iphone|tv       which app's runtimes answer (default mac)
  --api <class>                the spider class when the file is a JAR (csp_Xxx)
  --ext <text>                 ext for a single spider file
  --raw                        print only the JSON answer
  --verbose                    print the spider's log as it runs
  --timeout <seconds>          per call (default 60; the iPhone's Apple runtime gets 240)
  --exact                      iPhone JAR/Python sources on the app's real Apple runtime in an iOS simulator (macOS + Xcode)
  --simulator <udid|name>      which booted simulator --exact uses
  --sandbox auto|on|off        run spiders in a sandbox (auto: when the OS has one)

Examples:
  yingxia run my-site.js home
  yingxia run tvbox.json 豆瓣 search 繁花
  yingxia run tvbox.json demo detail 12345 --device iphone`;

const METHODS = ['home', 'category', 'detail', 'search', 'play', 'init', 'explore', 'info', 'ep', 'settings', 'call'];

export default async function run(argv) {
    const { options, positional } = parse(argv, { boolean: ['raw', 'verbose', 'exact'], value: ['device', 'api', 'ext', 'timeout', 'simulator', 'sandbox', 'filters'], alias: { v: 'verbose' } });
    const timeout = callTimeout(options);
    const [input, ...rest] = positional;
    const { siteName, method, args } = splitRun(rest);
    const sub = await openSubscription(input, { api: options.api, ext: options.ext });
    const site = findSite(sub.config, siteName);
    if (!site) {
        err(siteName ? `no source named ${siteName}. Sources:` : 'name a source. Sources:');
        for (const s of sub.config.sites) err(`  ${s.key}  ${dim(s.name ?? '')}`);
        return 2;
    }
    await sniffSites([site], sub.origin);
    const comic = kindOf(site) === 'comic';
    if (!comic && ['init', 'explore', 'info', 'ep', 'settings', 'call'].includes(method)) throw new Error(`${method} is a Venera comic method; this source is a TVBox spider`);
    const params = comic ? comicParams(method, args, options) : paramsFor(method, args, options);
    const dev = device(options);
    if (!options.raw) err(dim(`${site.name ?? site.key} · ${kindOf(site)} · ${method} · device ${dev}`));
    const caller = await createCaller({ site, origin: sub.origin, jar: spiderURL(sub.config, sub.origin), device: dev, sandbox: sandboxMode(options), exact: options.simulator ?? (options.exact ? true : undefined),
        timeout, onLog: options.verbose && !options.raw ? text => process.stderr.write(dim(text)) : undefined });
    if (caller.note && !options.raw) err(dim(caller.note));
    try {
        const { result, log, ms } = await caller.call(params);
        if (options.raw) { out(JSON.stringify(result, null, 2)); return 0; }
        out(JSON.stringify(result, null, 2));
        err(green(`✓ ${method} answered in ${ms} ms`) + summary(method, result));
        return 0;
    } catch (failure) {
        printFailure(failure, options.verbose);
        if (options.verbose && failure.log) err(dim(failure.log));
        return 1;
    } finally { caller.close(); }
}

// The words after the subscription: an optional site, then a method and its arguments.
// No method word at all keeps the old shorthand (`run demo.js`, `run tvbox.json demo`
// both mean home), but a second word that is not a method is a mistyped method, not a
// home call: `run tvbox.json demo hom` used to run home and exit green.
export function splitRun(rest) {
    const at = rest.findIndex(word => METHODS.includes(word));
    if (at < 0) {
        if (rest.length > 1)
            throw new Error(`unknown method ${rest[1]}; methods: ${METHODS.join(', ')} (yingxia run --help)`);
        return { siteName: rest[0], method: 'home', args: [] };
    }
    return { siteName: rest.slice(0, at).join(' ') || undefined, method: rest[at], args: rest.slice(at + 1) };
}

// Extra arguments are never silently dropped: `run demo.js home extra` and
// `run tvbox.json demo detail 123 456` used to ignore the tail and exit green,
// so a mistyped command could look like a successful call.
function noExtra(method, args, max) {
    if (args.length > max)
        throw new Error(`${method} takes ${max === 0 ? 'no arguments' : `at most ${max} argument${max === 1 ? '' : 's'}`}: unexpected extra argument: ${args[max]} (yingxia run --help)`);
}

export function paramsFor(method, args, options = {}) {
    if (options.filters !== undefined && method !== 'category')
        throw new Error('--filters is only supported by TVBox category (yingxia run --help)');
    switch (method) {
        case 'home': noExtra(method, args, 0); return {};
        case 'category': {
            if (!args[0]) throw new Error('category needs a type_id (see `home`)');
            noExtra(method, args, 2);
            const params = { t: args[0], pg: args[1] ?? '1', ac: 'detail' };
            if (options.filters) params.filters = options.filters;
            return params;
        }
        case 'detail':
            if (!args[0]) throw new Error('detail needs a vod_id');
            noExtra(method, args, 1);
            return { ac: 'detail', ids: args[0] };
        case 'search':
            if (!args[0]) throw new Error('search needs a keyword');
            noExtra(method, args, 2);
            return { wd: args[0], pg: args[1] ?? '1', quick: 'false' };
        case 'play':
            if (!args[0]) throw new Error('play needs an episode id (from detail)');
            noExtra(method, args, 2);
            return { play: args[0], flag: args[1] ?? '' };
    }
    throw new Error(`unknown method ${method}`);
}

export function comicParams(method, args, options = {}) {
    if (options.filters !== undefined)
        throw new Error('--filters is not supported by Venera comic methods; category takes its param as an argument (yingxia run --help)');
    if (method === 'call') {
        if (!args[0]) throw new Error('call needs a Venera path, e.g. yingxia run my.js call comic.loadInfo c1');
        return { method: 'call', sourcePath: args[0], args: args.slice(1).map(value => { try { return JSON.parse(value); } catch { return value; } }) };
    }
    const arity = { init: [0, 0], explore: [0, 2], category: [1, 2], search: [1, 1], info: [1, 1], ep: [2, 2], settings: [0, 0] }[method];
    if (arity) {
        if (args.length < arity[0]) throw new Error(`${method} needs ${arity[0]} argument${arity[0] === 1 ? '' : 's'} (yingxia run --help)`);
        noExtra(method, args, arity[1]);
    }
    return { method, args };
}

function summary(method, result) {
    if (['init', 'settings'].includes(method)) return dim(result ? ` — ${result.name ?? ''} v${result.version ?? ''}, ${(result.explore ?? []).length} explore pages, ${(result.settings ?? []).length} settings` : '');
    if (method === 'info') return dim(` — ${result?.title ?? ''}: ${Object.keys(result?.chapters ?? {}).length} chapter groups`);
    if (method === 'ep') return dim(` — ${JSON.stringify(result)?.slice(0, 120) ?? ''}`);
    if (!result || typeof result !== 'object') return '';
    if (method === 'detail') {
        const item = result.list?.[0];
        if (!item) return dim(' — no list');
        const episodes = episodesOf(item);
        return dim(` — ${item.vod_name ?? ''}: ${episodes.length} episodes`) + (episodes[0] ? cyan(`\n  next: yingxia run … play ${JSON.stringify(episodes[0].id)} ${JSON.stringify(episodes[0].flag)}`) : '');
    }
    if (method === 'play') return dim(` — ${typeof result.url === 'string' ? result.url.slice(0, 100) : JSON.stringify(result.url)?.slice(0, 100)}${Number(result.parse) ? ' (parse=1: the app sniffs a web page)' : ''}`);
    const parts = [];
    if (Array.isArray(result.class)) parts.push(`${result.class.length} categories`);
    if (Array.isArray(result.list)) parts.push(`${result.list.length} videos`);
    if (result.filters) parts.push('filters');
    return parts.length ? dim(' — ' + parts.join(', ')) : '';
}
