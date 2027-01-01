// CatPawOpen (猫源) bundles on iPhone and iPad. EmbeddedNodeHost starts this once in the app's nodejs-mobile
// and calls it over loopback: POST /call {bundle, api, profile, cloudAccounts, proxy, params} with the token it writes beside
// its port. It mirrors the CatPawOpen mode of Runtime/ScriptHost/host.mjs (the Mac's sandboxed host); keep them in step.
// Each bundle runs in a worker thread of its own (worker.mjs); this thread answers the app and passes calls on.
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { MessageChannel, Worker } from 'node:worker_threads';
import { inspect } from 'node:util';
import { request, setProxy } from './agents.mjs';
import { openPanel, closePanel } from './panel.mjs';
import { Operations } from './operations.mjs';

const [controlFile, relistenFile] = process.argv.slice(2);
const token = crypto.randomBytes(16).toString('hex');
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
process.env.NODE_ENV = 'development';
Object.assign(console, { log, info: log, warn: log, error: log, debug: log });
process.on('uncaughtException', error => log('CATPAW_UNCAUGHT', thrownText(error)));
process.on('unhandledRejection', error => log('CATPAW_UNHANDLED', thrownText(error)));

// Bundles ask the app for things by POSTing {action, opt} to http://127.0.0.1:<catDartServerPort()>/msg, as the CatVod
// Open apps take them. The host's `messages` server answers that address (`answerMessage`). The one request kept is a
// page to open: a config center entry asks for its page that way ("openInternalWebview") and may say nothing else
// about it (#315). Keep in step with host.mjs.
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
// fetches the comments itself. A bundle that never asks gets no answer it didn't get before. Keep in step with host.mjs.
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
function startedPlaying(threadId, flag, id) {
    const known = catTitles.get(id);
    catPlaying = { threadId, title: known?.title || '', episodeName: known?.episodeName || '', flag: flag || known?.flag || '', at: Date.now(), asked: 0 };
}
// A bundle can serve comments beside its main server (#10999). Ask its worker at the time of use: a closed
// listener's port may already belong to someone else. Fall back if the worker is stuck.
function servesComments(instance, url) {
    const match = /^http:\/\/127\.0\.0\.1:([1-9]\d{0,4})\//.exec(url);
    if (!match || instance.exited) return false;
    return new Promise(resolve => {
        const id = ++asked;
        const finish = served => {
            clearTimeout(timer);
            instance.listeners.off('message', answer);
            resolve(served && !instance.exited);
        };
        const answer = reply => { if (reply.id === id) finish(reply.served); };
        const timer = setTimeout(() => finish(false), 500);
        instance.listeners.on('message', answer);
        instance.listeners.postMessage({ id, port: Number(match[1]) });
    });
}
// The comments' address for an episode: the one the bundle sent for this play, or else its /danmu/auto for the name
// the app asks with (a bundle without it answers 404). `pending` while the bundle may still send one: it asks what
// plays 800 ms after the play and sends the address straight after the answer.
async function danmakuAddress(instance, params) {
    const name = String(params.name || ''), episode = String(params.episode || '');
    const play = catPlaying, push = catPushed;
    const matches = play.threadId === instance.worker.threadId && play.title === name && play.episodeName === episode;
    const served = matches && push.at >= play.at && await servesComments(instance, push.url);
    const now = Date.now(), current = matches && play === catPlaying;
    const pushed = current && served && push === catPushed ? push.url : '';
    const pending = current && !pushed && now - catPlaying.at < 3000 && !(catPlaying.asked && now - catPlaying.asked > 500);
    const query = new URLSearchParams({ name });
    if (episode) query.set('episode', episode);
    return { result: JSON.stringify({ url: pushed || `http://127.0.0.1:${instance.port}/danmu/auto?${query}`, pushed: !!pushed, pending }) };
}
// Messages go to a server of the host's own: a bundle that finds its own port behind catDartServerPort() skips the call
// as a call to itself (BRIDGE_SELF_CALL in the 豆儿 and Lmentor bundles), so pages they ask for never arrived (#385).
const messages = http.createServer((req, res) => {
    if (isMessage(req)) return answerMessage(req, res);
    res.writeHead(404); res.end();
});
messages.on('error', error => log('CATPAW_MESSAGES', error?.stack || String(error)));
messages.listen(0, '127.0.0.1');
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

// Each bundle runs in a worker thread with a heap of its own (worker.mjs). V8 aborts the whole process when an isolate
// runs out of memory, and Node runs inside the app, so a bundle that kept growing in the host's own isolate took the app
// with it (NodeMobile V8 OOM, the top crash). A worker that runs out ends alone: its calls fail with a message, and the
// bundle starts again on its next call. Each worker's heap gets an eighth of the device's memory, 256-768 MB.
const heapLimit = Number(process.env.YINGXIA_NODE_HEAP_MB) || Math.round(Math.min(768, Math.max(256, os.totalmem() / 2 ** 20 / 8)));
const bundles = new Map(); // bundle file -> Promise<{worker, port, ports, started, ended, exited, failure}>
const operations = new Operations();
let starting = Promise.resolve();
const wanted = slot => [...slot.owners].some(operation => !operation.controller.signal.aborted);
// Every isolate, each worker's too, reserves 256 MB of address space for V8's JS dispatch table when it starts, and
// V8 aborts the whole process when it can't (FatalProcessOutOfMemory in ExternalEntityTable::Initialize). iOS and tvOS
// give an app far less address space than a Mac, and workers ran until the app quit, so a subscription update that
// loaded several bundles' configs at once, or browsing many bundles, took the app down on the third or fourth worker
// (#2956). On devices under 5 GB (every Apple TV, 2-4 GB iPhones and iPads) only 2 workers run at a time: a new one
// first ends the one used least recently that has nothing under way. When both are busy it waits for one, and after
// 20 seconds starts anyway. Bigger devices have no limit, because with more bundles than the limit every repeat Global
// Search restarts them all (9 s instead of 0.7 s for 8 bundles). They can still hit the crash with many bundles
// (crash group 4c019c9e05a2 has 8-12 GB iPhones ending at 4+ workers, an iPad at 8+); the extended-virtual-addressing
// entitlement could give them the address space for that. YINGXIA_NODE_WORKERS sets a limit on any device.
const underFiveGB = os.totalmem() < 5 * 2 ** 30;
const workerLimit = Math.max(1, Number(process.env.YINGXIA_NODE_WORKERS) || (underFiveGB ? 2 : Infinity));
const running = new Set(); // instances whose worker is up and not being ended
const workers = new Set(); // also includes workers whose bundle has not finished starting
async function makeRoom(slot) {
    const giveUp = Date.now() + 20_000;
    while (running.size >= workerLimit) {
        if (!wanted(slot)) throw new Error('The source operation was cancelled');
        const idle = [...running].filter(instance => !instance.calls && !instance.busy).sort((a, b) => a.usedAt - b.usedAt)[0];
        if (idle) {
            running.delete(idle);
            if (bundles.get(idle.bundle) === idle.slot.pending) bundles.delete(idle.bundle);
            log('CATPAW_IDLE_END', idle.bundle);
            await idle.worker.terminate();
            continue;
        }
        if (Date.now() > giveUp) { log('CATPAW_WORKERS', `all ${running.size} busy; starting one more`); return; }
        await new Promise(resolve => setTimeout(resolve, 250));
    }
}
// A bundle writes its settings database in place, so an app ended in the middle of a write leaves half a file, or an
// empty one, and every later start failed with "Can't Load Database" (#11090). Before a start, a database that reads is
// copied beside itself, and one that doesn't gives way to that copy, or to a new one without it. Mirrored in ScriptHost/host.mjs.
async function mendDatabases(profile) {
    const reads = file => { try { JSON.parse(fs.readFileSync(file, 'utf8')); return true; } catch { return false; } };
    let names = [];
    try { names = fs.readdirSync(profile).filter(name => /(^|\.)db\.json$/.test(name)); } catch { }
    for (const name of names) try {
        const file = path.join(profile, name), copy = file + '.good';
        // Read again after a moment: another worker of this bundle may be writing it now.
        if (!reads(file)) await new Promise(resolve => setTimeout(resolve, 200));
        if (reads(file)) { fs.copyFileSync(file, copy + '.new'); fs.renameSync(copy + '.new', copy); continue; }
        const kept = reads(copy);
        if (kept) fs.copyFileSync(copy, file); else fs.rmSync(file, { force: true });
        log('CATPAW_DATABASE', name, kept ? 'was cut short: its last copy is back' : 'was cut short: started again');
    } catch (error) { log('CATPAW_DATABASE', name, error.message); }
}
async function start({ bundle, api, profile, settings }, slot) {
    if (!wanted(slot)) throw new Error('The source operation was cancelled');
    fs.mkdirSync(profile, { recursive: true });
    // The bundle's settings sit beside it (index.js -> index.config.js); without them it starts with none.
    // The app downloads them as it does the bundle (PluginDownloads.settings); without its copy they are asked for here.
    let configFile = settings || undefined, settingsFailed = false;
    if (!configFile) try {
        const response = await request(api.replace(/\.js(?=$|[?#])/, '.config.js'), { timeout: 20_000 });
        const text = response.status === 200 ? response.text : '';
        settingsFailed = !text && response.status !== 404;
        if (text) {
            configFile = bundle.replace(/\.js$/, '.config.js');
            fs.writeFileSync(configFile, text);
        }
    } catch (error) { settingsFailed = true; log('CATPAW_CONFIG', error.message); }
    if (!wanted(slot)) throw new Error('The source operation was cancelled');
    await makeRoom(slot);
    await mendDatabases(profile);
    if (!wanted(slot)) throw new Error('The source operation was cancelled');
    const { port1: listeners, port2 } = new MessageChannel();
    const worker = new Worker(new URL('./worker.mjs', import.meta.url), {
        workerData: { bundle, configFile, messagesPort: messages.address()?.port || 0, proxy, listeners: port2 },
        transferList: [port2],
        // Where the bundle keeps its settings database. Each worker has its own copy of the environment.
        env: { ...process.env, NODE_PATH: profile },
        resourceLimits: { maxOldGenerationSizeMb: heapLimit },
    });
    // `calls`: the app's calls under way; `busy`: requests the bundle's server is answering, such as a video playing
    // through its proxy (worker.mjs).
    const instance = {
        worker, bundle, profile, slot, settingsFailed, port: 0, ports: [], started: new Set(), exited: false, failure: null, startedAt: Date.now(),
        listeners, calls: 0, busy: false, usedAt: Date.now(), requests: new Map(),
        // What the bundle read through `ENV` without a value, and the sign-ins it renewed: reported with the next answer.
        driveRequests: new Set(), driveUpdates: {},
    };
    worker.on('message', reply => {
        if (reply.driveRequest) instance.driveRequests.add(String(reply.driveRequest));
        if (Array.isArray(reply.driveUpdate)) instance.driveUpdates[String(reply.driveUpdate[0])] = String(reply.driveUpdate[1] ?? '');
        if (reply.requestFinished) {
            instance.requests.get(reply.requestFinished)?.();
            instance.requests.delete(reply.requestFinished);
        }
        if (!('busy' in reply)) return;
        instance.busy = reply.busy;
        instance.usedAt = Date.now();
    });
    worker.on('error', error => { instance.failure = error; log('CATPAW_WORKER', bundle, error?.code || '', error?.stack || String(error)); });
    instance.ended = new Promise(resolve => worker.once('exit', code => {
        instance.exited = true;
        // A dead worker cannot keep running a handler. Resolve its leases even when no finally message arrived.
        for (const finish of instance.requests.values()) finish();
        instance.requests.clear();
        running.delete(instance);
        workers.delete(instance);
        log('CATPAW_WORKER_EXIT', bundle, code);
        resolve();
    }));
    workers.add(instance);
    try {
        instance.port = await alive(instance, new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('The CatPawOpen server did not start')), 25_000);
            timer.unref();
            worker.on('message', function ready(reply) {
                if (!('ready' in reply)) return;
                clearTimeout(timer);
                worker.off('message', ready);
                reply.ready ? resolve(reply.port) : reject(new Error(reply.error));
            });
        }));
    } catch (error) {
        await worker.terminate();
        throw error;
    }
    instance.ports.push(instance.port);
    if (!instance.exited) running.add(instance);
    return instance;
}
// A call to a bundle, or the bundle's worker ending first: then the call fails at once instead of waiting. A worker that
// runs out of memory drops its connections a moment before it ends, so a failed call waits briefly to tell which it was.
function alive(instance, promise) {
    const ended = instance.ended.then(() => { throw stopped(instance); });
    ended.catch(() => { });
    const answered = promise.catch(async error => {
        await Promise.race([instance.ended, new Promise(resolve => setTimeout(resolve, 500).unref())]);
        throw instance.exited ? stopped(instance) : error;
    });
    answered.catch(() => { });
    return Promise.race([answered, ended]);
}
function stopped(instance) {
    const reason = instance.failure?.code === 'ERR_WORKER_OUT_OF_MEMORY' ? 'ran out of memory' : 'stopped';
    return new Error(`The source ${reason} and was closed. Try again to start it again.`);
}
// HTTP may answer or fail while the handler's returned promise is still running. A per-dispatch worker message,
// never the HTTP response/abort, releases this lease. On cancellation the worker closes the request and acknowledges
// only after its handler settles; a worker exit also completes all of its leases.
async function workerRequest(instance, route, init, operation) {
    const { signal } = operation.controller;
    signal.throwIfAborted();
    if (instance.exited) throw stopped(instance);
    const cancels = new Set();
    const headersForRequest = (target, headers) => {
        signal.throwIfAborted();
        // Follow remote redirects as before, but only this worker's loopback server can acknowledge its handlers.
        if (target.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(target.hostname) || Number(target.port || 80) !== instance.port) return headers;
        if (instance.exited) throw stopped(instance);
        const id = crypto.randomUUID();
        let finish;
        const completed = new Promise(resolve => { finish = resolve; });
        instance.requests.set(id, finish);
        operation.handlers.add(completed);
        const cancel = () => { if (!instance.exited) instance.worker.postMessage({ cancelRequest: id }); };
        cancels.add(cancel);
        signal.addEventListener('abort', cancel, { once: true });
        completed.then(() => {
            signal.removeEventListener('abort', cancel);
            operation.handlers.delete(completed);
            cancels.delete(cancel);
        });
        return { ...headers, 'x-yingxia-request': id };
    };
    try {
        return await alive(instance, request(`http://127.0.0.1:${instance.port}${route}`, {
            ...init, signal, headersForRequest,
        }));
    } catch (error) {
        // Also covers a connection failure before the worker received the HTTP request. The worker retains a
        // tombstone before acknowledging, so a delayed request with this ID cannot start after cancellation.
        for (const cancel of cancels) cancel();
        throw error;
    }
}
// Sends something every running bundle needs to know: a changed proxy, the messages server's new port.
function tell(message) {
    for (const instance of workers) if (!instance.exited) instance.worker.postMessage(message);
}
let proxy = null, proxyKey = 'null';
function useProxy(value) {
    const next = value?.host ? { host: value.host, port: Number(value.port), exceptions: value.exceptions || [] } : null;
    const key = JSON.stringify(next);
    if (key === proxyKey) return;
    proxy = next;
    proxyKey = key;
    setProxy(next);
    tell({ proxy: next });
}
// The app's cloud-drive sign-ins, for bundles that keep their own and sign in through a config center the app can't
// show. Bundles of the wexfnw family take a drive's cookie at PUT /website/api/credential/<drive>/cookie as {value}, and
// the Xunlei sign-in (its device and tokens) as their whole Xunlei config. The catpaw.douer.me bundle (豆儿) takes the
// cookie at PUT /website/<drive>/cookie as {cookie} (#651). 115's address is its own in each (#1075). Each sign-in
// passes on once per change in the app, so the bundle's own refreshes of it stay. Keep in step with host.mjs.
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
async function shareAccounts(instance, accountsFile, profile, operation) {
    if (!accountsFile || instance.takesAccounts === false) return;
    let stamp;
    try { stamp = fs.statSync(accountsFile).mtimeMs; } catch { return; }
    if (stamp === instance.accountsStamp) return;
    instance.accountsStamp = stamp;
    const accounts = JSON.parse(fs.readFileSync(accountsFile, 'utf8'));
    const givenFile = `${profile}/yingxia-accounts.json`;
    let given = {};
    try { given = JSON.parse(fs.readFileSync(givenFile, 'utf8')); } catch { }
    const digest = text => crypto.createHash('sha256').update(text).digest('hex');
    let changed = false;
    // The bundle's layout is the first that takes a cookie; until then each is tried in turn.
    for (const layout of instance.cookieLayout ? [instance.cookieLayout] : cookieRoutes) {
        let missing = false, unsure = false;
        for (const { drive, route, value, body, optional, later } of sharedSignIns(accounts, layout)) {
            if (!value || given[drive] === digest(value)) continue;
            const { status, text } = await workerRequest(instance, route,
                { method: 'PUT', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body(value)) }, operation);
            // The config center answers {code: 0}. Its refusal ({code: -1, message}) leaves the other drives to pass; any
            // other answer is a bundle without a config center at this address.
            let answer;
            try { answer = JSON.parse(text); } catch { }
            if (!(status >= 200 && status < 300 && answer?.code === 0)) {
                if (optional || (status !== 404 && answer?.code !== undefined)) continue;
                // A later drive missing from a bundle whose layout is known is skipped; before that, it may be the
                // other layout's, or a bundle without that drive, so the next layout is tried but the bundle keeps
                // its accounts.
                if (later) { if (!instance.cookieLayout) unsure = true; continue; }
                missing = true; break;
            }
            instance.cookieLayout = layout;
            given[drive] = digest(value); changed = true; log('CATPAW_ACCOUNT', drive);
        }
        if (!missing && !(unsure && !instance.cookieLayout)) break;
        if (instance.cookieLayout || layout === cookieRoutes.at(-1)) { if (missing) instance.takesAccounts = false; break; }
    }
    if (changed) fs.writeFileSync(givenFile, JSON.stringify(given));
}
// Bundles keep their sites' connections open in their own keep-alive agents (the 9280.kstore.vip bundle's shared axios,
// used by its 秒播 sites), and reuse one the far end has since dropped: a server's idle timeout, or a proxy or NAT
// between. That request fails at once with "socket hang up" and the bundle answers HTTP 500. One more try opens a
// fresh connection. A slow hang-up is a server that drops every request, so it isn't asked twice. Keep in step with
// host.mjs.
async function sendFresh(send, route, body) {
    const started = Date.now();
    try { return await send(route, body); } catch (error) {
        if (error.status !== 500 || !/socket hang up|ECONNRESET|EPIPE/.test(error.message) || Date.now() - started > 2500) throw error;
        log('CATPAW_RETRY', route, error.message);
        return send(route, body);
    }
}
// `drives`: the sign-ins this call may read through the bundle's `ENV` (worker.mjs), in a header the worker takes off.
async function call(instance, params, operation, drives = {}) {
    operation.controller.signal.throwIfAborted();
    const given = { 'x-yingxia-drives': Buffer.from(JSON.stringify(drives && typeof drives === 'object' ? drives : {})).toString('base64') };
    const send = async (route, body) => {
        const init = body === undefined ? { headers: given } : { method: 'POST', headers: { ...given, 'content-type': 'application/json' }, body: JSON.stringify(body) };
        // The control port is published before each worker has rebound: a call that arrives meanwhile waits for
        // its own worker's rebind (at most its 2 s reply deadline), never for another bundle's.
        const ask = async () => { await waitForRebind(instance); return workerRequest(instance, route, init, operation); };
        // A refused connection means iOS took the bundle's socket back while the app was suspended, unless its worker ended.
        const { status, text } = await ask().catch(async error => {
            if (error.code !== 'ECONNREFUSED') throw error;
            if (instance.exited) throw stopped(instance);
            await relisten();
            await waitForRebind(instance);
            return ask();
        });
        if (status < 200 || status >= 300) {
            let message = text;
            try { message = JSON.parse(text).message || text; } catch { }
            throw Object.assign(new Error(`The source failed (HTTP ${status}): ${String(message).slice(0, 300)}`), { status });
        }
        return text;
    };
    if (params.catConfig) return { result: await send('/config') };
    // A sign-in the bundle's config center runs with its own QR code (UC's TV token), for accounts the app has no
    // sign-in page for. Keep in step with host.mjs.
    if (params.catLogin) {
        if (!['start', 'poll', 'cancel'].includes(params.catLogin)) throw new Error('Invalid CatPawOpen sign-in');
        return { result: await send(`/website/api/login/${params.catLogin}`, { provider: params.provider || '', taskId: params.taskId || '' }) };
    }
    if (params.catDanmaku) return danmakuAddress(instance, params);
    const api = String(params.catPawOpen || '');
    if (!/^\/spider\/[^?#]+$/.test(api)) throw new Error('Invalid CatPawOpen source');
    // A site without an init route is ready as it is: the xiaosage.361123.xyz bundle's drive sites (玩偶, 花卷, 原盘…)
    // answer its POST with HTTP 404 "站点或接口不存在" and serve everything else (#446). Keep in step with host.mjs.
    if (!instance.started.has(api)) {
        await send(api + '/init', {}).catch(error => { if (error.status !== 404) throw error; });
        instance.started.add(api);
    }
    let route, body;
    if ('play' in params) { route = '/play'; body = { flag: params.flag || '', id: params.play }; startedPlaying(instance.worker.threadId, body.flag, body.id); }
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
    // Sources address the bundle's own proxy by the device's network address, or by a port from before a relisten,
    // but the server is on loopback.
    const ports = instance.ports.join('|');
    const local = address => address.replace(new RegExp(`http://\\d+\\.\\d+\\.\\d+\\.\\d+:(?:${ports})/`, 'g'), `http://127.0.0.1:${instance.port}/`);
    const result = local(text), shown = loopbackPage(page && local(page));
    return { result: shown ? withPage(result, shown) : result };
}

// A bundle's media proxy address from before a relisten, at the port that bundle listens on now: a stream that was
// playing when iOS suspended the app asks again there (#485). The address as it is when no bundle had its port.
async function relocate(address) {
    const url = new URL(address);
    for (const instance of workers) {
        if (instance.exited || !instance.port || !instance.ports.includes(Number(url.port))) continue;
        await waitForRebind(instance);
        if (instance.exited || !instance.port) return address;
        url.port = String(instance.port);
        return url.toString();
    }
    return address;
}

// Bundles keep the drive link of each file they played for as long as they run (the 9280.kstore.vip bundle's Baidu,
// Quark and UC lines cache them without an expiry), and the drives' links expire: Baidu's after about 8 hours. Every
// later play of that file then answers the expired link and the drive refuses it, until the app quits (#2135). The app
// asks for the bundle behind a refused media proxy address to start again; one that has run at least `olderThan` ms
// is ended, and its next call starts it afresh, without those links. True when it was ended.
async function restartBehind(address, olderThan) {
    const port = Number(new URL(address).port);
    for (const instance of workers) {
        if (!instance.port || !instance.ports.includes(port)) continue;
        if (instance.exited || Date.now() - instance.startedAt < olderThan) return false;
        const bundle = instance.bundle;
        if (bundles.get(bundle) === instance.slot.pending) bundles.delete(bundle);
        running.delete(instance);
        log('CATPAW_RESTART', bundle);
        await instance.worker.terminate();
        return true;
    }
    return false;
}

// The app has left the screen (BackgroundMemory): every bundle with no call under way and nothing playing through its
// server is ended, and its next call starts it again. Each worker is an isolate with a heap of its own, up to an eighth of
// the device's memory, and on devices of 5 GB or more any number of them stay up after a Global Search; a suspended app
// hears no memory warning, and iOS ends the largest suspended apps first (d86271715134). Answers how many were ended.
async function trimIdle() {
    const idle = [...running].filter(instance => !instance.calls && !instance.busy);
    for (const instance of idle) {
        running.delete(instance);
        if (bundles.get(instance.bundle) === instance.slot.pending) bundles.delete(instance.bundle);
        log('CATPAW_IDLE_END', instance.bundle);
    }
    await Promise.all(idle.map(instance => instance.worker.terminate()));
    return idle.length;
}

async function end(instance) {
    running.delete(instance);
    if (bundles.get(instance.bundle) === instance.slot.pending) bundles.delete(instance.bundle);
    log('CATPAW_IDLE_END', instance.bundle);
    await instance.worker.terminate();
}

const control = http.createServer(async (req, res) => {
    const reply = body => {
        if (res.destroyed || res.writableEnded) return;
        res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(body));
    };
    if (req.method !== 'POST' || req.url !== '/call' || req.headers['x-yingxia-token'] !== token) { res.writeHead(403); res.end(); return; }
    let input, operation;
    res.once('close', () => { if (!res.writableEnded) operation?.controller.abort(); });
    try {
        const chunks = [];
        for await (const chunk of req) chunks.push(chunk);
        input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        // Control commands bypass bundle startup and all data work, including worker-capacity waits.
        if (input.sourceOperation) {
            if (!['status', 'cancel'].includes(input.sourceOperation)) throw new Error('Invalid source operation command');
            reply(operations.status(input.operationId, input.sourceOperation === 'cancel'));
            return;
        }
        if (input.openPanel) {
            const result = await openPanel(input, running);
            if (res.destroyed) closePanel(input.openPanel);
            reply({ result });
            return;
        }
        if (input.closePanel) { closePanel(input.closePanel); reply({ result: true }); return; }
        if (input.relocate) { reply({ result: await relocate(String(input.relocate)) }); return; }
        if (input.restartBehind) { reply({ result: await restartBehind(String(input.restartBehind), Number(input.olderThan) || 0) }); return; }
        if (input.trim) { reply({ result: await trimIdle() }); return; }
        operation = operations.begin(input.operationId);
        if (res.destroyed) operation.controller.abort();
        operation.controller.signal.throwIfAborted();
        useProxy(input.proxy);
        let instance;
        for (let tries = 0; ; tries++) {
            let pending = bundles.get(input.bundle);
            if (!pending) {
                // Starts take turns, so a phone short of memory never loads two bundles at once.
                const slot = { owners: new Set() };
                pending = slot.pending = starting = starting.catch(() => { }).then(() => start(input, slot));
                pending.slot = slot;
                bundles.set(input.bundle, pending);
                const forget = () => { if (bundles.get(input.bundle) === pending) bundles.delete(input.bundle); };
                pending.then(started => started.ended.then(forget), forget);
            }
            pending.slot.owners.add(operation);
            try { instance = await pending; }
            finally { pending.slot.owners.delete(operation); }
            operation.controller.signal.throwIfAborted();
            // Ended meanwhile to make room for another bundle: this call starts it again.
            if (running.has(instance) || tries >= 2) break;
            if (bundles.get(input.bundle) === pending) bundles.delete(input.bundle);
        }
        instance.calls++;
        instance.usedAt = Date.now();
        let failed = false;
        try {
            await waitForRebind(instance);
            await shareAccounts(instance, input.cloudAccounts, input.profile, operation).catch(error => log('CATPAW_ACCOUNT', error?.stack || String(error)));
            const answer = await call(instance, input.params || {}, operation, input.drives);
            // The worker's reports are messages: let those sent before its answer arrive.
            await new Promise(resolve => setImmediate(resolve));
            if (instance.driveRequests.size) answer.driveRequests = [...instance.driveRequests].sort();
            if (Object.keys(instance.driveUpdates).length) answer.driveUpdates = { ...instance.driveUpdates };
            instance.driveRequests = new Set(); instance.driveUpdates = {};
            reply(answer);
        } catch (error) {
            // The bundle runs without the settings that couldn't be had when it started: its next call starts it again,
            // or its sources would keep failing until the app quit.
            failed = error.status === 500;
            throw error;
        } finally {
            await Promise.all(operation.handlers);
            instance.calls--;
            instance.usedAt = Date.now();
            if (failed && instance.settingsFailed && !instance.calls && !instance.busy) await end(instance);
        }
    } catch (error) {
        log(error?.stack || String(error));
        reply({ error: String(error), errorCode: 'script_error' });
    } finally {
        if (operation) operations.finish(input.operationId, operation);
    }
});
function announce() {
    fs.writeFileSync(controlFile + '.tmp', JSON.stringify({ port: control.address().port, token }));
    fs.renameSync(controlFile + '.tmp', controlFile);
}

// iOS takes back the listening sockets of a suspended app, and they then refuse connections. EmbeddedNodeHost
// appends a line to `relistenFile` when the control port refuses it; every server then listens on a new port.
let relistening = null;
let relistenRequested = false;
function relisten() {
    relistenRequested = true;
    relistening ??= (async () => {
        do {
            relistenRequested = false;
            // A pending bundle or a worker stuck in source code must not delay the host's new control port,
            // or a healthy source's recovery. Each instance owns its recovery and its bounded worker reply.
            for (const instance of workers) if (!instance.exited) relistenInstance(instance);
            const listen = server => new Promise((resolve, reject) => {
                const ready = () => { server.off('error', failed); resolve(); };
                const failed = error => { server.off('listening', ready); reject(error); };
                server.once('error', failed);
                server.once('listening', ready);
                server.close();
                server.listen(0, '127.0.0.1');
            });
            await listen(messages);
            tell({ messagesPort: messages.address().port });
            await listen(control);
            announce();
            log('CATPAW_RELISTEN', control.address().port);
            // A later wake gets its own published generation even while an old worker is still timing out.
        } while (relistenRequested);
    })().finally(() => { relistening = null; });
    return relistening;
}
function relistenInstance(instance) {
    const previous = instance.relistening;
    const recovery = (async () => {
        try {
            if (previous) await previous;
            if (instance.exited) return;
            const reply = await relistenWorker(instance);
            if (reply.pending || instance.exited) return; // No socket yet: it will start on a fresh one.
            instance.port = reply.port;
            for (const port of [reply.previousPort, reply.port]) {
                if (port && !instance.ports.includes(port)) instance.ports.push(port);
            }
        } catch (error) {
            log('CATPAW_RELISTEN', instance.bundle, error.message);
            // This instance cannot recover. Stop routing old addresses to it, and let the next call start it afresh.
            instance.port = 0;
            instance.ports = [];
            if (bundles.get(instance.bundle) === instance.slot.pending) bundles.delete(instance.bundle);
            await instance.worker.terminate();
        }
    })().finally(() => { if (instance.relistening === recovery) instance.relistening = null; });
    instance.relistening = recovery;
    return recovery;
}
async function waitForRebind(instance) {
    while (instance.relistening) await instance.relistening;
}
let asked = 0;
function relistenWorker(instance) {
    const id = ++asked;
    return new Promise((resolve, reject) => {
        const worker = instance.worker;
        const finish = (error, reply) => {
            clearTimeout(timer);
            worker.off('message', answer);
            worker.off('exit', ended);
            error ? reject(error) : resolve(reply);
        };
        const answer = reply => {
            if (reply.relistened !== id) return;
            const valid = reply.pending || Number.isInteger(reply.port) && reply.port > 0 && reply.port <= 65535;
            finish(reply.error || !valid ? new Error(reply.error || 'Invalid source listener port') : null, reply);
        };
        const ended = () => finish(stopped(instance));
        const timer = setTimeout(() => finish(new Error('The source did not rebind its listener')), 2000);
        timer.unref();
        worker.on('message', answer);
        worker.once('exit', ended);
        if (instance.exited) return ended();
        try { worker.postMessage({ relisten: id }); } catch (error) { finish(error); }
    });
}
fs.watch(relistenFile, () => relisten().catch(error => log('CATPAW_RELISTEN', error?.stack || String(error))));
control.on('error', error => log('CATPAW_CONTROL', error?.stack || String(error)));
control.listen(0, '127.0.0.1', announce);
