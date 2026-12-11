// iPhone, iPad and Apple TV: Catalog.perform in the app sends JavaScript to QuickJS (ScriptRuntime), CatPaw bundles to
// nodejs-mobile (EmbeddedNodeHost, Runtime/NodeHost), Python to the embedded interpreter (EmbeddedPythonHost) and JARs
// to the in-process Apple JVM (EmbeddedJarHost). Each is reproduced here as closely as a desktop allows; `exact` runs
// JAR and Python sources in the SourceSweep app on an iOS simulator (macOS with Xcode only).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import http from 'node:http';
import { spawn, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { layout, dataDir, ensureDir } from '../paths.mjs';
import { fetchBytes } from '../fetch.mjs';
import { kindOf, scriptURL, pluginURL, pluginExtension, stableJSON } from '../subscription.mjs';
import { HostSession, Failure, decode, stageOf, track } from '../session.mjs';
import { QuickJSCaller } from './quickjs.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const sha = text => crypto.createHash('sha256').update(text).digest('hex');
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

export async function createAppleCaller(context) {
    const kind = kindOf(context.site);
    if (kind === 'comic') {
        const { VeneraCaller } = await import('./venera.mjs');
        return new VeneraCaller(context);
    }
    const exact = context.exact ?? process.env.YINGXIA_EXACT;
    if ((kind === 'jar' || kind === 'python') && exact) {
        const simulator = findSimulator(exact === true || exact === '1' ? undefined : exact);
        if (simulator) return new SimulatorCaller({ ...context, simulator });
        if (exact !== 'auto') throw new Failure('--exact needs macOS with Xcode, a booted iOS simulator and the SourceSweep app (yingxia doctor --device iphone)');
    }
    if (kind === 'javascript') return new QuickJSCaller(context);
    if (kind === 'catpaw') return new CatPawCaller(context);
    if (kind === 'python') return new PythonCaller(context);
    if (kind === 'jar') return new AppleJarSession(context);
    throw new Failure(`no runner for ${kind}`);
}

async function download(url) {
    try { return (await fetchBytes(url, { timeout: 60000 })).data; }
    catch (error) { throw new Failure(`download failed: ${url.href}: ${error.message}`); }
}

// Python: the app's interpreter imports host.py and calls handle(json); 140 s per request (EmbeddedPythonHost).
class PythonCaller {
    constructor({ site, origin, onLog }) {
        Object.assign(this, { site, origin, onLog });
        this.kind = 'python';
        this.note = 'host.py via handle() like the app; no cryptography/cffi, no subprocesses; 140 s per call';
        this.logs = ''; this.waiting = new Map();
    }
    async start() {
        const L = layout();
        if (!L.python) throw new Failure('the Python runtime is missing (run `yingxia doctor`)');
        const url = scriptURL(this.site, this.origin);
        const data = await download(url);
        if (/^\s*<(!doctype|html)/i.test(data.subarray(0, 512).toString())) throw new Failure(`${url.href} is a web page, not a Python spider`);
        const root = ensureDir(path.join(dataDir(), 'ios-python'));
        const identity = sha(`${url.href}\n${this.site.key}\n${this.site.api}\n${this.origin.href}\n${stableJSON(this.site)}`);
        const digest = sha(data);
        const script = path.join(ensureDir(path.join(root, 'Scripts')), digest + '.py');
        if (!fs.existsSync(script)) fs.writeFileSync(script, data);
        const value = pluginExtension(this.site, this.origin);
        let ext = value === undefined || value === null ? '' : typeof value === 'string' ? value : stableJSON(value);
        if (String(this.site.api).startsWith('py_')) ext = '';
        this.input = { session: identity + '-' + digest, script, cache: ensureDir(path.join(root, 'Sessions', identity + '-' + digest)),
            profile: path.join(root, 'Profiles', identity), api: url.href, key: this.site.key, ext, timeoutSeconds: 140 };
        this.child = track(spawn(L.python, ['-I', '-B', '-u', path.join(here, 'python', 'ios_driver.py'), L.pythonHost],
            { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true, env: { ...process.env, PYTHONIOENCODING: 'utf-8', PYTHONUTF8: '1' } }));
        let buffer = '';
        this.child.stdout.on('data', chunk => {
            buffer += chunk;
            let newline;
            while ((newline = buffer.indexOf('\n')) >= 0) {
                const line = buffer.slice(0, newline); buffer = buffer.slice(newline + 1);
                if (line.startsWith('\x02')) { const waiter = this.waiting.values().next().value; if (waiter) { this.waiting.delete(waiter.id); waiter.resolve(line.slice(1)); } }
                else this.log(line + '\n');
            }
        });
        this.child.stderr.on('data', chunk => this.log(String(chunk)));
        this.child.on('exit', code => { for (const w of this.waiting.values()) w.reject(new Failure(`the Python interpreter exited (${code})`)); this.waiting.clear(); this.exited = true; });
        this.child.stdin.on('error', () => { });
    }
    log(text) { this.logs += text; this.onLog?.(text); }
    async call(params, { timeout } = {}) {
        const started = Date.now(); this.logs = '';
        if (!this.child) await this.start();
        const id = crypto.randomUUID();
        const line = await new Promise((resolve, reject) => {
            this.waiting.set(id, { id, resolve, reject });
            this.child.stdin.write(JSON.stringify({ ...this.input, request: id, params }) + '\n');
            setTimeout(() => { if (this.waiting.delete(id)) reject(new Failure('timed out after 150s', { code: 'timeout' })); }, (timeout ?? 150) * 1000).unref();
        }).catch(error => { error.log = this.logs; throw error; });
        return decode(JSON.parse(line), this.logs, Date.now() - started);
    }
    close() { try { this.child?.stdin.end(); } catch { } setTimeout(() => this.child?.kill(), 1000).unref(); }
}

// CatPaw: Runtime/NodeHost/main.mjs as nodejs-mobile runs it on iPhone/Apple TV: one Node for all bundles, each in a
// worker with the app's heap clamp, no JIT (iOS forbids it), called over loopback with POST /call.
class CatPawCaller {
    constructor({ site, origin, onLog, device }) {
        Object.assign(this, { site, origin, onLog, device });
        this.kind = 'catpaw'; this.logs = '';
        this.note = 'Runtime/NodeHost (nodejs-mobile mode), --jitless, worker heap like the device';
    }
    log(text) { this.logs += text; this.onLog?.(text); }
    async start() {
        const L = layout();
        const url = scriptURL(this.site, this.origin);
        const data = await download(url);
        const root = ensureDir(path.join(dataDir(), 'ios-node'));
        if (!fs.existsSync(path.join(root, 'package.json'))) fs.writeFileSync(path.join(root, 'package.json'), '{}\n');
        this.bundle = path.join(ensureDir(path.join(root, 'Bundles')), sha(data).slice(0, 32) + '.js');
        if (!fs.existsSync(this.bundle)) fs.writeFileSync(this.bundle, data);
        this.api = url.href;
        this.profile = ensureDir(path.join(root, 'Profiles', sha(url.href + '\n' + this.origin.href).slice(0, 24)));
        const control = path.join(root, `control-${process.pid}-${Date.now()}.json`), relisten = control + '.relisten';
        fs.writeFileSync(relisten, '');
        // The device gives each bundle clamp(256 MB, RAM/8, 768 MB); an iPhone with 8 GB gets 768 MB, Apple TV 4K 3 GB gets 384 MB.
        const heap = this.device === 'tv' ? 384 : 768;
        this.child = track(spawn(L.node, ['--jitless', '--no-warnings', path.join(L.nodeHost, 'main.mjs'), control, relisten],
            { cwd: root, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true, env: { ...process.env, YINGXIA_NODE_HEAP_MB: String(heap), NODE_OPTIONS: '' } }));
        this.child.stdout.on('data', c => this.log(String(c)));
        this.child.stderr.on('data', c => this.log(String(c)));
        this.child.on('exit', code => { this.exited = code ?? 'signal'; });
        const deadline = Date.now() + 25000;
        while (!fs.existsSync(control)) {
            if (this.exited !== undefined) throw new Failure(`the CatPaw host exited (${this.exited})`);
            if (Date.now() > deadline) throw new Failure('the CatPaw host did not start in 25 s');
            await sleep(50);
        }
        this.control = JSON.parse(fs.readFileSync(control, 'utf8'));
        if (this.control.error) throw new Failure(this.control.error);
        this.files = [control, relisten];
    }
    async call(params) {
        const started = Date.now(); this.logs = '';
        try { if (!this.child) await this.start(); } catch (error) { error.log = this.logs; throw error; }
        const body = JSON.stringify({ bundle: this.bundle, api: this.api, profile: this.profile, params: { ...params, catPawOpen: String(this.site.catPawOpen) } });
        const answer = await new Promise((resolve, reject) => {
            const request = http.request({ host: '127.0.0.1', port: this.control.port, path: '/call', method: 'POST', timeout: 150000,
                headers: { 'content-type': 'application/json', 'x-yingxia-token': this.control.token, 'content-length': Buffer.byteLength(body) } }, response => {
                const chunks = []; response.on('data', c => chunks.push(c));
                response.on('end', () => { try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); } catch (e) { reject(new Failure('unreadable CatPaw answer')); } });
            });
            request.on('timeout', () => request.destroy(new Failure('timed out after 150s', { code: 'timeout' })));
            request.on('error', reject);
            request.end(body);
        }).catch(error => { error.log = this.logs; throw error instanceof Failure ? error : new Failure(error.message); });
        return decode(answer, this.logs, Date.now() - started);
    }
    close() { this.child?.kill(); for (const f of this.files ?? []) fs.rmSync(f, { force: true }); }
}

// JAR: the same host.jar the iPhone runs, on a desktop JVM made to behave like the iPhone's OpenJDK Zero: interpreter
// only (no JIT), the device's heap and stack, serial GC, and the app's per-call deadlines (EmbeddedJarHost.deadline).
class AppleJarSession extends HostSession {
    constructor(context) {
        super({ ...context, timeout: context.timeout ?? 150 });
        this.note = 'host.jar on an interpreter-only JVM (-Xint) like the iPhone\'s OpenJDK Zero; play 90 s, search 60 s, others 150 s';
        this.jvmOptions = ['-Xint', '-Xms32m', '-Xmx1024m', '-Xss2m', '-XX:+UseSerialGC', '-XX:CompressedClassSpaceSize=128m'];
    }
    async call(params, options = {}) {
        const stage = stageOf(params);
        const deadline = stage === 'play' ? 90 : stage === 'search' ? 60 : 150;
        return super.call(params, { timeout: options.timeout ?? Math.min(deadline, this.timeout ?? deadline) });
    }
}

// --- Exact: the SourceSweep app on an iOS simulator runs the app's own Apple runtimes (Scripts/test-sources.py). ---
const SWEEP = 'com.tvbox.yingxia.SourceSweep';
export function findSimulator(wanted) {
    if (process.platform !== 'darwin') return null;
    try {
        const list = JSON.parse(execFileSync('xcrun', ['simctl', 'list', 'devices', 'booted', '-j'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }));
        const booted = Object.values(list.devices).flat().filter(d => d.state === 'Booted' && (!wanted || d.udid === wanted || d.name === wanted));
        for (const device of booted) {
            try { execFileSync('xcrun', ['simctl', 'get_app_container', device.udid, SWEEP, 'data'], { stdio: 'ignore' }); return device; } catch { }
        }
    } catch { }
    return null;
}

class SimulatorCaller {
    constructor({ site, origin, jar, simulator, onLog }) {
        Object.assign(this, { site, origin, jar, simulator, onLog });
        this.kind = kindOf(site);
        this.note = `exact: the app's Apple runtime in SourceSweep on ${simulator.name}`;
    }
    async prepare() {
        this.container = execFileSync('xcrun', ['simctl', 'get_app_container', this.simulator.udid, SWEEP, 'data'], { encoding: 'utf8' }).trim() + '/Library/Caches';
        this.sweep = this.container + '/sweep';
        this.logPath = this.sweep + '/stdout.log';
        this.offset = fs.existsSync(this.logPath) ? fs.statSync(this.logPath).size : 0;
        const subscription = this.origin.href;
        if (this.kind === 'python') {
            const url = scriptURL(this.site, this.origin), data = await download(url), digest = sha(data);
            const root = this.container + '/com.tvbox.yingxia/EmbeddedPython';
            const script = ensureDir(root + '/Scripts') + '/' + digest + '.py';
            if (!fs.existsSync(script)) fs.writeFileSync(script, data);
            const value = pluginExtension(this.site, this.origin);
            let ext = value === undefined || value === null ? '' : typeof value === 'string' ? value : stableJSON(value);
            if (String(this.site.api).startsWith('py_')) ext = '';
            const key = sha(this.site.key + subscription);
            this.prefix = 'py-';
            this.input = { session: key + '-' + digest, script, cache: ensureDir(root + '/Sessions/' + key + '-' + digest), profile: root + '/Profiles/' + key,
                api: url.href, key: this.site.key, ext };
        } else {
            const url = pluginURL(this.site, this.origin, this.jar);
            if (!url) throw new Failure('this JAR source names no spider');
            const data = await download(url), digest = sha(data);
            const root = this.container + '/com.tvbox.yingxia/EmbeddedPlugins';
            const archive = ensureDir(root + '/Jars') + '/' + digest + '.jar';
            if (!fs.existsSync(archive)) fs.writeFileSync(archive, data);
            const value = pluginExtension(this.site, this.origin);
            const ext = value === undefined || value === null ? '' : typeof value === 'string' ? value : stableJSON(value);
            const key = sha(this.site.key + subscription) + '-' + digest;
            this.prefix = '';
            this.input = { session: key, runtime: digest, runtimeCache: root + '/Runtimes/' + digest, jar: archive, cache: ensureDir(root + '/' + key),
                conversionCache: root + '/Converted', profile: root + '/' + key + '/profile', api: this.site.api, key: this.site.key, ext };
        }
    }
    async call(params) {
        const started = Date.now();
        if (!this.input) await this.prepare();
        const id = this.prefix + crypto.randomUUID();
        const inbox = ensureDir(this.sweep + '/inbox') + '/' + id + '.json';
        fs.writeFileSync(inbox + '.tmp', JSON.stringify({ ...this.input, params })); fs.renameSync(inbox + '.tmp', inbox);
        const outbox = this.sweep + '/outbox/' + id + '.json';
        const deadline = Date.now() + 240000;
        while (!fs.existsSync(outbox)) { if (Date.now() > deadline) throw new Failure('timed out after 240s', { code: 'timeout' }); await sleep(100); }
        const envelope = JSON.parse(fs.readFileSync(outbox, 'utf8')); fs.rmSync(outbox, { force: true });
        let log = '';
        try { const fd = fs.openSync(this.logPath, 'r'); const size = fs.fstatSync(fd).size; const b = Buffer.alloc(Math.max(0, size - this.offset)); fs.readSync(fd, b, 0, b.length, this.offset); this.offset = size; fs.closeSync(fd); log = b.toString('utf8'); } catch { }
        this.onLog?.(log);
        return decode(envelope, log, Date.now() - started);
    }
    close() { }
}
