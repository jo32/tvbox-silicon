// One CatPawOpen bundle, in a worker thread of its own (main.mjs starts it). The worker has its own V8 heap with a
// limit: a bundle that runs out of memory ends only this thread, where in the host's own isolate it aborted the app.
import childProcess, { ChildProcess } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import { parentPort, workerData } from 'node:worker_threads';
import { Readable } from 'node:stream';
import { inspect } from 'node:util';
import { setProxy } from './agents.mjs';

const { bundle, configFile } = workerData;
let messagesPort = workerData.messagesPort;
setProxy(workerData.proxy);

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
// Node hands a worker's stdout and stderr to the main thread as messages, each with everything written since the last one,
// and the host's own heap has to hold them: V8 ended the app when that heap ran out on such a message (#9249), however
// small the worker's own heap was. So this thread writes its output itself, and nothing a bundle prints reaches the host's.
const writeOut = fs.writeSync;
for (const stream of [process.stdout, process.stderr]) {
    stream._writev = null;
    stream._write = (chunk, encoding, done) => {
        try { typeof chunk === 'string' ? writeOut(2, chunk, null, encoding) : writeOut(2, chunk); } catch { }
        done();
    };
}
process.env.NODE_ENV = 'development'; // Fastify then skips its per-request logger
Object.assign(console, { log, info: log, warn: log, error: log, debug: log });
// Some bundles' handlers answer a request twice; the CatVod apps keep serving, so this does too.
process.on('uncaughtException', error => log('CATPAW_UNCAUGHT', thrownText(error)));
process.on('unhandledRejection', error => log('CATPAW_UNHANDLED', thrownText(error)));
// Where bundles send their messages to the app: the host's `messages` server.
globalThis.catDartServerPort = () => messagesPort;
// Readable.from() defaults to objectMode: true, so bundles that pass a byte-sized highWaterMark
// (e.g. 64 * 1024 for a 64 KB media stream) inadvertently buffer tens of thousands of chunks
// (gigabytes of off-heap ArrayBuffers) whenever the player reads slower than upstream.
const originalReadableFrom = Readable.from;
Readable.from = function (iterable, options) {
    if (options && options.objectMode !== false && typeof options.highWaterMark === 'number' && options.highWaterMark >= 1024) {
        options = { ...options, highWaterMark: 16 };
    }
    return originalReadableFrom.call(this, iterable, options);
};
// An app can't start processes on iOS or tvOS (Node calls both 'ios'). On tvOS libuv refuses before it sets up the process
// handle, and Node then closes that handle, which aborts the whole app (uv_close, core.c:234) as soon as a bundle tries
// (#8220). So Node never gets that far: the bundle sees the error it would get from a refused start.
if (process.platform === 'ios') {
    ChildProcess.prototype.spawn = ({ file }) => {
        throw Object.assign(new Error(`spawn ${file} ENOSYS`), { errno: -78, code: 'ENOSYS', syscall: `spawn ${file}`, path: file });
    };
    // The synchronous starters never reach that prototype: they go straight to Node's internal binding, so a bundle
    // probing with one of them would still abort the app on tvOS. Replace those exports too; syncing the builtin ESM
    // exports makes a bundle's `import { spawnSync } from 'node:child_process'` see the replacement as well, where
    // it would otherwise keep the original function.
    for (const name of ['spawnSync', 'execSync', 'execFileSync']) {
        childProcess[name] = file => {
            throw Object.assign(new Error(`${name} ${file} ENOSYS`), { errno: -78, code: 'ENOSYS', syscall: `${name} ${file}`, path: file });
        };
    }
    syncBuiltinESMExports();
}

// drpy-node's `ENV`: the app's drive sign-ins by key (Sources/TVCore/DriveAccess.swift; keep these keys in step), only
// those the source's subscription may read, which each call brings in its `x-yingxia-drives` header. A key read without
// a value goes to main.mjs, which reports it with the answer, and the app asks the viewer whether this subscription may
// read that drive; `set` hands a renewed sign-in back. Any other key is the bundle's own value, kept in its profile.
// Mirrored in the app's prelude.js and ScriptHost/host.mjs.
const driveKeys = new Set(['quark_cookie', 'quark_service_ticket', 'uc_cookie', 'uc_token', 'ali_token', 'baidu_cookie',
    'pan115_cookie', 'tianyi_token', 'pan123_token', 'yun139_authorization',
    // The viewer's Yingxia account (read-only), under its own question.
    'yingxia_tier', 'yingxia_points', 'yingxia_telegram_id', 'yingxia_skus']);
let drives = {};
const envFile = path.join(process.env.NODE_PATH || '.', 'yingxia-env.json');
// Kept while the file is unchanged: a bundle asks ENV for its values on every call (a page listing every source asks
// hundreds of times), and each ask used to read and parse this file again. Looked at by its time and size, since a
// republished bundle's new worker can share the file with the old one.
let own = null, ownStamp = '';
function stamp() { try { const s = fs.statSync(envFile); return s.mtimeMs + ':' + s.size; } catch { return ''; } }
function ownValues() {
    const now = stamp();
    if (!own || now !== ownStamp) { try { own = JSON.parse(fs.readFileSync(envFile, 'utf8')); } catch { own = {}; } ownStamp = now; }
    return own;
}
function keepOwn(values) { own = values; try { fs.writeFileSync(envFile, JSON.stringify(values)); ownStamp = stamp(); } catch (error) { log('CATPAW_ENV', error.message); } }
globalThis.ENV = Object.freeze({
    get(key, fallback = '') {
        key = String(key);
        // What the call brought first: allowed sign-ins and the viewer's own values (Source Variables).
        if (typeof drives[key] === 'string' && drives[key]) return drives[key];
        if (!driveKeys.has(key)) return ownValues()[key] || fallback;
        parentPort.postMessage({ driveRequest: key });
        return fallback;
    },
    set(key, value) {
        key = String(key);
        value = value == null ? '' : String(value);
        if (driveKeys.has(key)) { parentPort.postMessage({ driveUpdate: [key, value] }); return; }
        const values = ownValues(); values[key] = value; keepOwn(values);
    },
    delete(key) {
        key = String(key);
        if (driveKeys.has(key)) return;
        const values = ownValues(); delete values[key]; keepOwn(values);
    }
});

// A bundle's `start(config)` builds a Fastify app on the server `catServerFactory` makes, then lists its
// sources at GET /config and serves each at POST /spider/<key>/<type>/{init,home,category,detail,play,search}.
let server, previousPort = 0;
// Servers a bundle opens itself beside that one, such as the one its drive lines' files play from
// (http://127.0.0.1:<port>/s/<file>.mkv, #8691), and where each listens. The bundle hands out that port for as long as
// it runs, so once iOS has taken the sockets they listen again on the same one.
const ownServers = new Map();
// Keep listener checks off the parent port, which the bundle itself can write to.
const { listeners } = workerData;
delete workerData.listeners;
const address = net.Server.prototype.address;
listeners?.on('message', ({ id, port }) => {
    for (const [own, at] of ownServers) {
        if (at?.port !== port || !own.listening) continue;
        const live = address.call(own);
        if (live?.address === '127.0.0.1' && live.port === port) return listeners.postMessage({ id, served: true });
    }
    listeners.postMessage({ id, served: false });
});
const listenOn = net.Server.prototype.listen;
net.Server.prototype.listen = function (...args) {
    if (!ownServers.has(this)) {
        ownServers.set(this, null);
        this.on('listening', () => { const at = this.address(); ownServers.set(this, at?.port ? { port: at.port, host: at.address } : null); });
        this.on('close', () => ownServers.delete(this));
    }
    return listenOn.apply(this, args);
};
function relistenOwn(own, at, attempt = 1) {
    const settled = () => { own.off('error', failed); own.off('listening', settled); };
    const failed = error => {
        settled();
        if (attempt < 5) setTimeout(() => relistenOwn(own, at, attempt + 1), 100 * attempt);
        else log('CATPAW_RELISTEN', at.port, error.message);
    };
    own.once('error', failed);
    own.once('listening', settled);
    try { own.close(); listenOn.call(own, at); } catch (error) { failed(error); }
}
const requests = new Map();
const finished = new Map();
function finishedRequest(id, cancelledBeforeStart = false) {
    if (!id) return;
    if (cancelledBeforeStart) finished.set(id, Date.now());
    const before = Date.now() - 600_000;
    for (const [key, at] of finished) {
        if (at >= before) break;
        finished.delete(key);
    }
    parentPort.postMessage({ requestFinished: id });
}
globalThis.catServerFactory = handler => {
    // Whether the server is answering anything, such as a video streaming through the bundle's proxy: main.mjs ends
    // only an idle worker to make room for another bundle. A closed response doesn't finish an async handler: its
    // returned thenable may still be in finally. Keep both its handler and transport lifetime before releasing it.
    let answering = 0;
    server = http.createServer(function (req, res) {
        const id = req.headers['x-yingxia-request'];
        delete req.headers['x-yingxia-request'];
        // The app's calls bring the sign-ins they may read; the player reading the bundle's proxy brings none and
        // leaves the last call's in place.
        const given = req.headers['x-yingxia-drives'];
        delete req.headers['x-yingxia-drives'];
        if (given) { try { const value = JSON.parse(Buffer.from(String(given), 'base64').toString('utf8')); drives = value && typeof value === 'object' ? value : {}; } catch { drives = {}; } }
        if (id && finished.has(id)) { res.destroy(); return; }
        const entry = { req, res, closed: false, settled: false };
        if (id) requests.set(id, entry);
        if (answering++ === 0) parentPort.postMessage({ busy: true });
        const complete = () => {
            if (!entry.closed || !entry.settled || entry.done) return;
            entry.done = true;
            if (id) requests.delete(id);
            if (--answering === 0) parentPort.postMessage({ busy: false });
            finishedRequest(id);
        };
        res.once('close', () => { entry.closed = true; complete(); });
        let result;
        try { result = handler.call(this, req, res); }
        catch (error) { entry.settled = true; complete(); throw error; }
        Promise.resolve(result).then(() => { entry.settled = true; complete(); }, error => {
            entry.settled = true;
            complete();
            log('CATPAW_UNHANDLED', thrownText(error));
        });
    });
    server.on('listening', () => { previousPort = server.address().port; });
    const listen = server.listen.bind(server);
    server.listen = (...args) => listen(0, '127.0.0.1', args.find(arg => typeof arg === 'function'));
    return server;
};

parentPort.on('message', message => {
    if ('proxy' in message) setProxy(message.proxy);
    if (message.messagesPort) messagesPort = message.messagesPort;
    if (message.cancelRequest) {
        const id = message.cancelRequest;
        const entry = requests.get(id);
        if (entry) {
            // Aborting a socket asks cooperative code to stop; it cannot end arbitrary handler work. Only the
            // handler's settlement above (or this worker exiting) acknowledges completion to the parent.
            entry.req.destroy();
            entry.res.destroy();
        } else {
            // A cancellation can reach this thread before its HTTP request. Remember it so a delayed request
            // cannot start work after we have acknowledged its cancellation.
            finishedRequest(id, true);
        }
    }
    // iOS took the app's listening sockets back while it was suspended: listen on a new port.
    if (message.relisten) {
        for (const [own, at] of ownServers) if (own !== server && at && own.listening) relistenOwn(own, at);
        const answer = reply => parentPort.postMessage({ relistened: message.relisten, ...reply });
        if (!server || !previousPort) { answer({ pending: true }); return; }
        const oldPort = previousPort;
        const failed = error => { server.off('listening', ready); answer({ error: error.message }); };
        const ready = () => { server.off('error', failed); answer({ port: server.address().port, previousPort: oldPort }); };
        server.close();
        server.once('error', failed);
        server.once('listening', ready);
        try { server.listen(); } catch (error) { server.off('error', failed); failed(error); }
    }
});

try {
    const require = createRequire(bundle);
    // The bundle's settings sit beside it (index.js -> index.config.js); without them it starts with none.
    let config = {};
    if (configFile) {
        try {
            const module = require(configFile);
            config = module?.default ?? module ?? {};
        } catch (error) { log('CATPAW_CONFIG', error.message); }
    }
    const exports = require(bundle);
    if (typeof exports.start !== 'function') throw new Error('The script is not a CatPawOpen bundle');
    await exports.start(config);
    const deadline = Date.now() + 20_000;
    while (!server?.listening) {
        if (Date.now() > deadline) throw new Error('The CatPawOpen server did not start');
        await new Promise(resolve => setTimeout(resolve, 50));
    }
    parentPort.postMessage({ ready: true, port: server.address().port });
} catch (error) {
    parentPort.postMessage({ ready: false, error: error?.message || String(error) });
}
