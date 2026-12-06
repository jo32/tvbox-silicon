// One CatPawOpen bundle, in a worker thread of its own (main.mjs starts it). The worker has its own V8 heap with a
// limit: a bundle that runs out of memory ends only this thread, where in the host's own isolate it aborted the app.
import http from 'node:http';
import { createRequire } from 'node:module';
import { parentPort, workerData } from 'node:worker_threads';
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
process.env.NODE_ENV = 'development'; // Fastify then skips its per-request logger
Object.assign(console, { log, info: log, warn: log, error: log, debug: log });
// Some bundles' handlers answer a request twice; the CatVod apps keep serving, so this does too.
process.on('uncaughtException', error => log('CATPAW_UNCAUGHT', thrownText(error)));
process.on('unhandledRejection', error => log('CATPAW_UNHANDLED', thrownText(error)));
// Where bundles send their messages to the app: the host's `messages` server.
globalThis.catDartServerPort = () => messagesPort;

// A bundle's `start(config)` builds a Fastify app on the server `catServerFactory` makes, then lists its
// sources at GET /config and serves each at POST /spider/<key>/<type>/{init,home,category,detail,play,search}.
let server, previousPort = 0;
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
