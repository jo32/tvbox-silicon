// ScriptBridge.answer from Sources/TVCore/ScriptRuntime.swift (and ScriptCrypto.swift, ScriptURL, ScriptAssets):
// the native side of `__host(operation, argument)` on iPhone, iPad and Apple TV.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { perform, HostError, decodeText } from './scripthttp.mjs';
import { dataDir, ensureDir } from '../paths.mjs';

const RETIRED = { 'cLFE.js': 'jsencrypt.js', 'kOUW.js': 'node-rsa.js', 'ucoN.js': 'pako.min.js', 'XUKQ.js': '模板.js', 'wYCz.js': 'gbk.js' };
function retired(address) {
    const match = /\/qu\.ax\/(\w+\.js)$/.exec(address);
    return match && RETIRED[match[1]] ? 'assets://js/lib/' + RETIRED[match[1]] : null;
}
export function resolveModule(specifier, base) {
    if (specifier.startsWith('lib/')) return 'assets://js/' + specifier;
    if (/^(assets|https?):\/\//.test(specifier)) return retired(specifier) ?? specifier;
    let resolved;
    try { resolved = new URL(specifier, base).href; } catch { try { resolved = new URL(encodeURI(specifier), base).href; } catch { return null; } }
    return retired(resolved) ?? resolved;
}

export class ScriptBridge {
    // assets: the ScriptAssets folder; profile: the source's storage folder; supplied: {address: source}.
    constructor({ assets, profile, supplied = {}, label, onLog }) {
        Object.assign(this, { assets: path.resolve(assets), profile, supplied, label, onLog });
        ensureDir(profile);
        this.preferencesFile = path.join(profile, 'preferences.json');
        try { this.preferences = JSON.parse(fs.readFileSync(this.preferencesFile, 'utf8')); } catch { this.preferences = {}; }
        this.pending = new Map(); this.nextId = 0;
        this.deadline = 0;
    }

    bundled(address) {
        if (!address.startsWith('assets://')) return null;
        let relative; try { relative = decodeURIComponent(address.slice('assets://'.length)); } catch { return null; }
        const file = path.resolve(this.assets, relative);
        if (!file.startsWith(this.assets + path.sep)) return null;
        try { return fs.readFileSync(file, 'utf8'); } catch { return null; }
    }

    // Returns a string, null (JavaScript null) or throws HostError (a JavaScript InternalError).
    async answer(operation, argument) {
        switch (operation) {
            case 'log': this.onLog?.(argument.slice(0, 500)); return null;
            case 'resolve': {
                const at = argument.indexOf('\n');
                const resolved = at < 0 ? null : resolveModule(argument.slice(at + 1), argument.slice(0, at));
                if (!resolved) throw new HostError('invalid module specifier');
                return resolved;
            }
            case 'module': return this.module(argument);
            case 'http': return perform(argument, { deadline: this.deadline });
            case 'httpStart': {
                const id = ++this.nextId;
                const entry = { answer: null };
                this.pending.set(id, entry);
                perform(argument, { deadline: this.deadline }).then(a => { entry.answer = a; },
                    () => { entry.answer = '{"code":0,"content":"","failed":"Network request failed"}'; });
                return String(id);
            }
            case 'httpPoll': {
                const entry = this.pending.get(Number(argument));
                if (!entry || entry.answer === null) return null;
                this.pending.delete(Number(argument));
                return entry.answer;
            }
            case 'httpCancel': this.pending.delete(Number(argument)); return null;
            case 'encode': return Buffer.from(argument, 'utf8').toString('base64');
            case 'decode': {
                const request = JSON.parse(argument);
                return decodeText(Buffer.from(request.base64 ?? '', 'base64'), request.encoding ?? 'utf-8');
            }
            case 'md5': return crypto.createHash('md5').update(argument, 'utf8').digest('hex');
            case 'crypto': return cryptoOp(argument);
            case 'url': return urlParts(argument);
            case 'local': {
                const parts = JSON.parse(argument);
                if (!Array.isArray(parts) || parts.length < 3) throw new HostError('invalid storage request');
                const key = JSON.stringify([parts[1], parts[2]]);
                if (parts[0] === 'get') return this.preferences[key] ?? '';
                if (parts[0] === 'set') this.preferences[key] = parts.length > 3 ? String(parts[3]) : '';
                else delete this.preferences[key];
                try { fs.writeFileSync(this.preferencesFile + '.tmp', JSON.stringify(this.preferences)); fs.renameSync(this.preferencesFile + '.tmp', this.preferencesFile); } catch { }
                return null;
            }
        }
        throw new HostError(`unsupported host operation ${operation}`);
    }

    // Bundled assets, else a download kept for five minutes and reused when the host is out of reach.
    async module(address) {
        if (this.supplied[address] !== undefined) return this.supplied[address];
        if (address.startsWith('assets://')) {
            const source = this.bundled(address);
            if (source === null) throw new HostError(`no bundled module ${address}`);
            return source;
        }
        const folder = ensureDir(path.join(dataDir(), 'modules'));
        const file = path.join(folder, crypto.createHash('sha256').update(address).digest('hex') + '.js');
        try { if (Date.now() - fs.statSync(file).mtimeMs < 300000) return fs.readFileSync(file, 'utf8'); } catch { }
        let answer = {};
        try { answer = JSON.parse(await perform(JSON.stringify({ url: address, timeout: 20000 }), { deadline: this.deadline })); }
        catch (error) { if (!(error instanceof HostError)) throw error; throw error; }
        if (answer.code >= 200 && answer.code < 300 && answer.content) { fs.writeFileSync(file, answer.content); return answer.content; }
        try { const cached = fs.readFileSync(file, 'utf8'); fs.utimesSync(file, new Date(), new Date()); return cached; } catch { }
        throw new HostError(`cannot download module ${address} (HTTP ${answer.code ?? 0})`);
    }
}

function cryptoOp(json) {
    const request = JSON.parse(json);
    const bytes = name => {
        if (typeof request[name + 'Text'] === 'string') return Buffer.from(request[name + 'Text'], 'utf8');
        if (typeof request[name + 'Hex'] === 'string') {
            if (!/^([0-9a-f]{2})*$/i.test(request[name + 'Hex'])) throw new HostError(`crypto field ${name}Hex is not hex`);
            return Buffer.from(request[name + 'Hex'], 'hex');
        }
        if (typeof request[name] !== 'string') return Buffer.alloc(0);
        return Buffer.from(request[name].replace(/[^A-Za-z0-9+/=]/g, ''), 'base64');
    };
    const flag = (name, fallback) => typeof request[name] === 'boolean' ? request[name] : fallback;
    let answer;
    switch (request.op) {
        case 'random': {
            const count = request.count;
            if (!Number.isInteger(count) || count < 1 || count > 1024) throw new HostError('invalid random byte count');
            answer = { data: crypto.randomBytes(count).toString('base64') }; break;
        }
        case 'aes': {
            const key = bytes('key'), iv = bytes('iv'), data = bytes('data');
            const ecb = String(request.mode ?? '').toUpperCase() === 'ECB', encrypt = flag('encrypt', false);
            if (![16, 24, 32].includes(key.length)) throw new HostError('AES key must be 16, 24 or 32 bytes');
            if (!ecb && iv.length !== 16) throw new HostError('AES IV must be 16 bytes');
            let result;
            try {
                const algorithm = `aes-${key.length * 8}-${ecb ? 'ecb' : 'cbc'}`;
                const cipher = encrypt ? crypto.createCipheriv(algorithm, key, ecb ? null : iv) : crypto.createDecipheriv(algorithm, key, ecb ? null : iv);
                cipher.setAutoPadding(flag('padding', true));
                result = Buffer.concat([cipher.update(data), cipher.final()]);
            } catch { throw new HostError(`AES ${encrypt ? 'encryption' : 'decryption'} failed (-4304)`); }
            answer = request.output === 'hex' ? { hex: result.toString('hex') } : request.output === 'text' ? { text: result.toString('utf8') } : { data: result.toString('base64') };
            break;
        }
        case 'hash': {
            const alg = String(request.alg ?? '').toLowerCase();
            if (!['md5', 'sha1', 'sha256', 'sha512'].includes(alg)) throw new HostError('unsupported hash');
            answer = { hex: crypto.createHash(alg).update(bytes('data')).digest('hex') }; break;
        }
        case 'hmac': {
            const alg = String(request.alg ?? '').toLowerCase();
            if (!['md5', 'sha1', 'sha256', 'sha512'].includes(alg)) throw new HostError('unsupported hmac');
            answer = { hex: crypto.createHmac(alg, bytes('key')).update(bytes('data')).digest('hex') }; break;
        }
        case 'pow': answer = { nonce: proofOfWork(request) }; break;
        case 'inflate': {
            let result;
            try { result = flag('raw', false) ? zlib.inflateRawSync(bytes('data')) : zlib.inflateRawSync(bytes('data').subarray(2)); }
            catch { throw new HostError('inflate failed'); }
            answer = request.output === 'hex' ? { hex: result.toString('hex') } : request.output === 'base64' ? { data: result.toString('base64') } : { text: result.toString('utf8') };
            break;
        }
        case 'rsaRaw': {
            const pem = String(request.key ?? ''), data = bytes('data');
            let key;
            try { key = crypto.createPublicKey({ key: pem, format: 'pem' }); } catch { throw new HostError('invalid RSA public key'); }
            const size = key.asymmetricKeyDetails.modulusLength / 8;
            if (data.length > size) throw new HostError('RSA input is longer than the key');
            const padded = Buffer.concat([Buffer.alloc(size - data.length), data]);
            answer = { data: crypto.publicEncrypt({ key, padding: crypto.constants.RSA_NO_PADDING }, padded).toString('base64') };
            break;
        }
        default: throw new HostError('unsupported crypto operation');
    }
    return JSON.stringify(answer);
}

function proofOfWork(request) {
    const prefix = String(request.prefix ?? ''), target = String(request.target ?? '').toLowerCase();
    const equal = request.match === 'equal', alg = String(request.alg ?? '').toLowerCase() === 'md5' ? 'md5' : 'sha256';
    const start = Number.isInteger(request.start) ? request.start : 0, end = Number.isInteger(request.end) ? request.end : 2100000;
    const deadline = Date.now() + (Number.isInteger(request.limitMs) ? request.limitMs : 20000);
    if (!target || start > end) return '';
    for (let nonce = start; nonce <= end; nonce++) {
        const digest = crypto.createHash(alg).update(prefix + nonce).digest('hex');
        if (equal ? digest === target : digest.startsWith(target)) return String(nonce);
        if ((nonce & 1023) === 0 && Date.now() > deadline) return '';
    }
    return '';
}

function urlParts(json) {
    const request = JSON.parse(json);
    const href = String(request.href ?? ''), base = request.base;
    let url;
    try { url = base ? new URL(href, base) : new URL(href); }
    catch { try { url = base ? new URL(encodeURI(href), base) : new URL(encodeURI(href)); } catch { } }
    if (!url || (!base && !url.host && !['data:', 'assets:'].includes(url.protocol))) throw new HostError(`Invalid URL: ${href}`);
    const scheme = url.protocol.slice(0, -1), hostname = url.hostname, port = url.port;
    const host = port ? `${hostname}:${port}` : hostname;
    const special = scheme === 'http' || scheme === 'https';
    const pathname = url.pathname || (special ? '/' : '');
    const credentials = url.username ? url.username + (url.password ? ':' + url.password : '') + '@' : '';
    const normalized = !hostname && !special ? url.href : `${scheme}://${credentials}${host}${pathname}${url.search}${url.hash}`;
    return JSON.stringify({ href: normalized, protocol: url.protocol, username: url.username, password: url.password, host, hostname, port,
        pathname, search: url.search, hash: url.hash, origin: hostname ? `${scheme}://${host}` : 'null' });
}
