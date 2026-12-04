// One running spider, driven with the app's persistent host protocol (LocalJarHost / PluginProcess on the Mac):
// write request.json, start `<host> --serve request.json`, wait for ready.json, then send one JSON command per
// stdin line ({id, params}) and read responses/<id>.json ({result} or {error, errorCode, ...}).
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { layout, dataDir, ensureDir } from './paths.mjs';
import { fetchBytes } from './fetch.mjs';
import { runtimeOf, kindOf, scriptURL, extString, pluginURL } from './subscription.mjs';
import { wrap } from './sandbox.mjs';

export class Failure extends Error {
    constructor(message, { code, diag, envelope } = {}) { super(message); this.code = code; this.diag = diag ?? []; this.envelope = envelope; }
}

const NOISE = ['Stub!', '127.0.0.1/shutdown', 'at java.base', 'at com.github.unidbg', 'at tvbox.runtime'];
export function interesting(stderr) {
    const seen = new Set(), keep = [];
    for (const raw of stderr.split(/\r?\n/)) {
        const line = raw.trim();
        if (!/Exception|Error|HTTP|failed|Unsupported|not found|denied|timed out/.test(line) || NOISE.some(n => line.includes(n)) || seen.has(line)) continue;
        seen.add(line); keep.push(line.slice(0, 300));
    }
    return keep.slice(0, 8);
}

export function stageOf(params) {
    return 'play' in params ? 'play' : 'ids' in params ? 'detail' : 'wd' in params ? 'search' : 't' in params ? 'category' : 'home';
}

// Hosts and job folders still alive when the CLI exits: stopped and removed then.
const children = new Set(), jobs = new Set();
export function track(child) { children.add(child); child.on('exit', () => children.delete(child)); return child; }
export function cleanup() {
    for (const child of children) { try { child.kill('SIGKILL'); } catch { } }
    if (!process.env.YINGXIA_KEEP_JOBS) for (const job of jobs) { try { fs.rmSync(job, { recursive: true, force: true }); } catch { } }
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const hash = text => crypto.createHash('sha256').update(text).digest('hex');

// Spider code fetched once per run; JARs are shared by every site of a subscription.
const downloads = new Map();
async function download(url) {
    const key = url.href;
    if (!downloads.has(key)) downloads.set(key, fetchBytes(url, { timeout: 60000 }).then(r => r.data));
    try { return await downloads.get(key); } catch (error) { downloads.delete(key); throw new Failure(`download failed: ${url.href}: ${error.message}`); }
}

export class HostSession {
    // site: subscription entry; origin: subscription URL; jar: subscription-level spider URL or null.
    constructor({ site, origin, jar, sandbox = 'auto', timeout = 60, onLog, subscription }) {
        Object.assign(this, { site, origin, jar, sandbox, timeout, onLog, subscription: subscription ?? origin.href });
        this.runtime = runtimeOf(site);
        this.kind = kindOf(site);
        this.offset = 0;
    }

    async start() {
        const L = layout();
        const root = ensureDir(path.join(dataDir(), 'jobs'));
        // Node walks up from a script looking for package.json; stop it here (as the app does) so the
        // developer's own package.json never changes how a bundle loads.
        if (!fs.existsSync(path.join(root, 'package.json'))) fs.writeFileSync(path.join(root, 'package.json'), '{}\n');
        this.job = fs.mkdtempSync(path.join(root, `${String(this.site.key).replace(/[^\w.-]/g, '_').slice(0, 40)}-`));
        const site = this.site;
        const identity = hash([this.subscription, site.key, site.api].join('\n'));
        const profile = ensureDir(path.join(dataDir(), 'profiles', identity.slice(0, 24)));
        let command, args, resources, request;
        if (this.runtime === 'jar') {
            const url = pluginURL(site, this.origin, this.jar);
            if (!url) throw new Failure('this JAR source names no spider: add "spider" to the subscription or "jar" to the site');
            const data = await download(url);
            const jar = path.join(this.job, 'plugin.jar');
            fs.writeFileSync(jar, data);
            request = { jar, script: jar, cache: this.job, conversionCache: ensureDir(path.join(dataDir(), 'converted')), profile,
                api: site.api, key: site.key, ext: extString(site, this.origin), subscription: this.subscription, catPawOpen: false };
            if (!L.java) throw new Failure('the Java runtime is missing (run `yingxia doctor`)');
            resources = L.resources;
            command = L.java;
            // As PluginProcess.swift starts the Mac's JVM: lazy DEX conversion, temp files inside the job.
            args = [...(this.jvmOptions ?? []), '--add-opens', 'java.base/java.lang=ALL-UNNAMED', '--add-opens', 'java.base/sun.net.www.protocol.jar=ALL-UNNAMED',
                '-Dtvbox.lazyDex=true', `-Djava.io.tmpdir=${this.job}`, '-Dorg.slf4j.simpleLogger.defaultLogLevel=error', '-Dfile.encoding=UTF-8', '-Dstdout.encoding=UTF-8', '-Dstderr.encoding=UTF-8',
                '-cp', [path.join(L.javaHost, 'host.jar'), path.join(L.javaHost, 'lib', '*')].join(path.delimiter),
                'tvbox.runtime.NativeProbe', '--serve'];
            this.hostDir = L.javaHost;
        } else if (this.runtime === 'javascript' || this.runtime === 'python') {
            const url = scriptURL(site, this.origin);
            const data = await download(url);
            const python = this.runtime === 'python';
            if (python && /^\s*<(!doctype|html)/i.test(data.subarray(0, 512).toString())) throw new Failure(`${url.href} is a web page, not a Python spider`);
            const script = path.join(this.job, python ? 'plugin.py' : 'plugin.js');
            fs.writeFileSync(script, data);
            request = { script, cache: this.job, profile, api: url.href, key: site.key, ext: extString(site, this.origin, url),
                subscription: this.subscription, catPawOpen: this.kind === 'catpaw' };
            if (python) {
                if (!L.python) throw new Failure('the Python runtime is missing (run `yingxia doctor`)');
                command = L.python; args = ['-I', '-B', '-u', path.join(L.pythonHost, 'host.py'), '--serve'];
                resources = L.resources; this.hostDir = L.pythonHost;
            } else {
                command = L.node; args = ['--no-warnings', '--experimental-vm-modules', path.join(L.scriptHost, 'host.mjs'), '--serve'];
                resources = L.resources; this.hostDir = L.scriptHost;
            }
        } else throw new Failure(`the app has no runner for type ${site.type} api ${String(site.api).slice(0, 60)}`, { code: 'unsupported' });
        const requestFile = path.join(this.job, 'request.json');
        fs.writeFileSync(requestFile, JSON.stringify(request));
        args.push(requestFile);
        [command, args] = wrap(command, args, { mode: this.sandbox, resources, profileFile: path.join(this.hostDir, 'spider.sb'),
            cacheRoot: dataDir(), job: this.job, profile });
        this.logFile = path.join(this.job, 'session.log');
        const log = fs.openSync(this.logFile, 'w+');
        jobs.add(this.job);
        this.process = track(spawn(command, args, { cwd: this.job, stdio: ['pipe', log, log], windowsHide: true,
            env: { ...process.env, PYTHONIOENCODING: 'utf-8', PYTHONUTF8: '1', NODE_OPTIONS: '' } }));
        fs.closeSync(log);
        this.exited = null;
        this.process.on('exit', (code, signal) => { this.exited = { code, signal }; });
        this.process.on('error', error => { this.exited = { error }; });
        this.process.stdin.on('error', () => { });
        if (this.onLog) this.tail = setInterval(() => this.flushLog(), 200);
        return this;
    }

    readLog() {
        if (!this.logFile) return '';
        let text = '';
        try {
            const fd = fs.openSync(this.logFile, 'r'); const size = fs.fstatSync(fd).size;
            if (size > this.offset) { const buffer = Buffer.alloc(size - this.offset); fs.readSync(fd, buffer, 0, buffer.length, this.offset); this.offset = size; text = buffer.toString('utf8'); }
            fs.closeSync(fd);
        } catch { }
        return text;
    }
    flushLog() { const text = this.readLog(); if (text) { this.pending = (this.pending ?? '') + text; this.onLog(text); } }
    takeLog() { if (this.onLog) { this.flushLog(); const t = this.pending ?? ''; this.pending = ''; return t; } return this.readLog(); }

    async waitFor(file, deadline) {
        while (Date.now() < deadline) {
            if (fs.existsSync(file)) {
                try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { /* still being renamed into place */ }
            }
            if (this.exited) throw new Failure(this.exited.error ? `could not start the host: ${this.exited.error.message}` : `the host exited (code ${this.exited.code ?? this.exited.signal}) before answering`);
            await sleep(40);
        }
        throw new Failure(`timed out after ${this.timeout}s`, { code: 'timeout' });
    }

    async call(params, { timeout } = {}) {
        if (!this.process) await this.start();
        const started = Date.now(), deadline = started + (timeout ?? this.timeout) * 1000;
        let envelope;
        try {
            if (!this.ready) {
                const ready = await this.waitFor(path.join(this.job, 'ready.json'), deadline);
                if (ready.error) envelope = ready; else this.ready = true;
            }
            if (!envelope) {
                const id = crypto.randomUUID();
                const sent = { ...params };
                if (this.kind === 'catpaw') sent.catPawOpen = String(this.site.catPawOpen);
                this.process.stdin.write(JSON.stringify({ id, params: sent }) + '\n');
                const file = path.join(this.job, 'responses', id + '.json');
                envelope = await this.waitFor(file, deadline);
                fs.rmSync(file, { force: true });
            }
        } catch (error) {
            const log = this.takeLog();
            if (error instanceof Failure) { error.diag = [...interesting(log), ...tail(log)]; error.log = log; error.ms = Date.now() - started; }
            throw error;
        }
        const log = this.takeLog();
        return decode(envelope, log, Date.now() - started);
    }

    close() {
        clearInterval(this.tail);
        if (this.process && !this.exited) {
            try { this.process.stdin.end(); } catch { }
            const child = this.process;
            setTimeout(() => { if (!this.exited) child.kill('SIGKILL'); }, 2000).unref();
        }
        if (this.job && !process.env.YINGXIA_KEEP_JOBS) setTimeout(() => fs.rmSync(this.job, { recursive: true, force: true }), 2500).unref();
    }
}

function tail(log) {
    return log.split(/\r?\n/).map(l => l.trim()).filter(l => l && !NOISE.some(n => l.includes(n))).slice(-14).map(l => 'TAIL| ' + l.slice(0, 200));
}

// The host envelope → parsed result, or a Failure carrying the app's error code.
export function decode(envelope, log, ms) {
    if (envelope?.error) {
        const suffix = envelope.errorCode === 'source_http' ? ` [${envelope.host} HTTP ${envelope.status}]` : '';
        const failure = new Failure(String(envelope.error) + suffix, { code: envelope.errorCode, diag: [...interesting(log), ...tail(log)], envelope });
        failure.log = log; failure.ms = ms;
        throw failure;
    }
    const value = envelope?.result;
    if (value === undefined || value === null || value === '') { const f = new Failure('plugin returned empty result', { code: 'empty', diag: interesting(log) }); f.log = log; f.ms = ms; throw f; }
    let result = value;
    if (typeof value === 'string') {
        try { result = JSON.parse(value); } catch { const f = new Failure('plugin returned non-JSON: ' + value.slice(0, 120), { code: 'non_json' }); f.log = log; f.ms = ms; throw f; }
    }
    return { result, log, ms, envelope };
}
