// JavaScript spiders as iPhone, iPad and Apple TV run them: the app's QuickJS bridge (native/yx-tvscript, built from
// Vendor/QuickJS) with the app's prelude (ScriptAssets/tvbox/prelude.js), memory and stack limits and time budgets
// (ScriptSession in Sources/TVCore/ScriptRuntime.swift), and __host answered by ScriptBridge (./bridge.mjs).
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { layout, dataDir } from '../paths.mjs';
import { ScriptBridge } from './bridge.mjs';
import { HostError } from './scripthttp.mjs';
import { Failure, decode, track } from '../session.mjs';
import { scriptURL, pluginExtension, stableJSON } from '../subscription.mjs';

export function helperPath() {
    const L = layout();
    const name = process.platform === 'win32' ? 'yx-tvscript.exe' : 'yx-tvscript';
    const candidates = [path.join(L.root, 'bin', name), path.join(L.root, 'build', 'yingxia-cli', name), process.env.YINGXIA_TVSCRIPT].filter(Boolean);
    return candidates.find(file => fs.existsSync(file));
}

// The app sizes the heap from the device's memory: 1/16 of it, between 128 MB (Apple TV HD, 2 GB) and 256 MB.
export const HEAP = { iphone: 256 << 20, tv: 128 << 20 };

export class Helper {
    constructor(file, memory, onLog) {
        this.child = track(spawn(file, [String(memory), String(12 << 20)], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true }));
        this.buffer = Buffer.alloc(0); this.waiters = []; this.stderr = '';
        this.child.stdout.on('data', chunk => { this.buffer = Buffer.concat([this.buffer, chunk]); this.pump(); });
        this.child.stderr.on('data', chunk => { this.stderr += chunk; onLog?.(String(chunk)); });
        this.child.on('exit', (code, signal) => { this.exited = { code, signal }; for (const w of this.waiters.splice(0)) w.reject(new Failure(`the QuickJS helper stopped (${signal ?? code})${this.stderr ? ': ' + this.stderr.trim().slice(-300) : ''}`)); });
        this.child.on('error', error => { this.exited = { error }; for (const w of this.waiters.splice(0)) w.reject(new Failure(`could not start the QuickJS helper: ${error.message}`)); });
        this.child.stdin.on('error', () => { });
    }
    // Next frame: {tag, payload (Buffer|null), extra (Buffer)}.
    pump() {
        while (this.waiters.length) {
            const newline = this.buffer.indexOf(10);
            if (newline < 0) return;
            const header = this.buffer.subarray(0, newline).toString('latin1').split(' ');
            const lengths = header.slice(1).map(Number);
            const total = lengths.reduce((sum, n) => sum + Math.max(0, n), 0);
            if (this.buffer.length < newline + 1 + total) return;
            let at = newline + 1;
            const parts = lengths.map(n => { if (n < 0) return null; const part = this.buffer.subarray(at, at + n); at += n; return part; });
            this.buffer = this.buffer.subarray(at);
            this.waiters.shift().resolve({ tag: header[0], parts });
        }
    }
    next() {
        if (this.exited) return Promise.reject(new Failure('the QuickJS helper is not running'));
        return new Promise((resolve, reject) => { this.waiters.push({ resolve, reject }); this.pump(); });
    }
    send(header, ...parts) { this.child.stdin.write(Buffer.concat([Buffer.from(header + '\n', 'latin1'), ...parts])); }
    close() { try { this.child.stdin.end('Q\n'); } catch { } setTimeout(() => { if (!this.exited) this.child.kill('SIGKILL'); }, 1500).unref(); }
}

/// The helper + host bridge, shared by TVBox spiders and Venera comic sources (both run on the app's QuickJS).
export class QuickJSRunner {
    constructor({ helper, bridge, onTrace }) {
        Object.assign(this, { helper, bridge, onTrace });
    }
    // One command; answers the helper's __host calls until its result frame arrives.
    async run(tag, seconds, ...parts) {
        this.bridge.deadline = Date.now() + seconds * 1000;
        if (tag === 'M') this.helper.send(`M ${seconds} ${parts[0].length} ${parts[1].length}`, ...parts);
        else this.helper.send(`C ${seconds} ${parts[0].length}`, parts[0]);
        for (; ;) {
            const frame = await this.helper.next();
            if (frame.tag === 'R') return frame.parts[0] === null ? null : frame.parts[0].toString('utf8');
            if (frame.tag !== 'H') throw new Failure(`unexpected frame ${frame.tag} from the QuickJS helper`);
            const operation = frame.parts[0].toString('utf8'), argument = frame.parts[1].toString('utf8');
            let answer;
            try { answer = await this.bridge.answer(operation, argument); }
            catch (error) { answer = '\x01' + (error instanceof HostError ? error.message : String(error?.message ?? error)); }
            if (operation === 'http' && this.onTrace) this.onTrace(argument, answer);
            if (answer === null || answer === undefined) this.helper.send('A -1');
            else { const bytes = Buffer.from(String(answer), 'utf8'); this.helper.send(`A ${bytes.length}`, bytes); }
        }
    }
    async evaluate(expression, seconds) {
        const text = await this.run('C', seconds, Buffer.from(expression, 'utf8'));
        if (text === null) return { error: 'The script runtime stopped' };
        try { return JSON.parse(text); } catch { return { error: 'unreadable script result: ' + text.slice(0, 300) }; }
    }
    close() { this.helper?.close(); }
}

export class QuickJSCaller {
    constructor({ site, origin, device, onLog }) {
        Object.assign(this, { site, origin, device, onLog });
        this.kind = 'javascript';
        this.logs = '';
        this.note = `QuickJS-ng 0.17 (the app's engine), ${HEAP[device] >> 20} MB heap, 12 MB stack, 60 s per call`;
    }

    async start() {
        const file = helperPath();
        if (!file) throw new Failure('the QuickJS helper (yx-tvscript) is missing; in a checkout run Tools/yingxia-cli/native/build.sh build/yingxia-cli/yx-tvscript');
        const L = layout();
        const script = scriptURL(this.site, this.origin);
        // The app hands init the ext as text (JSON with sorted keys); a non-JSON ext is resolved against the subscription.
        const value = pluginExtension(this.site, this.origin);
        let ext = value === undefined || value === null ? '' : typeof value === 'string' ? value : stableJSON(value);
        if (ext && !ext.startsWith('{')) { try { ext = new URL(ext, this.origin).href; } catch { } }
        const profile = path.join(dataDir(), 'profiles-ios', crypto.createHash('sha256').update(`${this.site.key}\n${this.origin.href}`).digest('hex').slice(0, 24));
        this.bridge = new ScriptBridge({ assets: L.quickjs, profile, label: this.site.key, onLog: text => this.log(`[log] ${text}\n`) });
        this.helper = new Helper(file, HEAP[this.device] ?? HEAP.iphone, text => this.log(text));
        this.runner = new QuickJSRunner({ helper: this.helper, bridge: this.bridge });
        const prelude = this.bridge.bundled('assets://tvbox/prelude.js');
        if (prelude === null) throw new Failure(`the app's prelude is missing from ${L.quickjs}`);
        const error = await this.runner.run('M', 60, Buffer.from('assets://tvbox/prelude.js'), Buffer.from(prelude));
        if (error) throw new Failure(`Plugin error: ${error.slice(0, 300)}`, { code: 'script_error' });
        const envelope = await this.runner.evaluate(`__tvbox.init(${JSON.stringify({ api: script.href, key: this.site.key, ext })})`, 60);
        if (envelope?.value?.ready === undefined) {
            const failure = envelope?.value?.error ?? envelope?.error ?? 'The script did not start';
            throw new Failure(`Plugin error: ${String(failure).slice(0, 300)}`, { code: 'script_error' });
        }
        this.started = true;
    }

    log(text) { this.logs += text; this.onLog?.(text); }

    async call(params) {
        const started = Date.now();
        this.logs = '';
        try { if (!this.started) await this.start(); }
        catch (failure) { failure.log = this.logs; failure.ms = Date.now() - started; throw failure; }
        const envelope = await this.runner.evaluate(`__tvbox.call(${JSON.stringify(params)})`, 60);
        const value = envelope.value && typeof envelope.value === 'object' ? envelope.value : { error: envelope.error ?? 'The script failed', errorCode: 'script_error' };
        return decode(value, this.logs, Date.now() - started);
    }

    close() { this.helper?.close(); }
}
