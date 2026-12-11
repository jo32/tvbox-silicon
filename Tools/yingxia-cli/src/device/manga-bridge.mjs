// MangaHost.swift's answers to `__host('manga.*', json)` in the Venera prelude. The CLI only needs what a
// source can touch while browsing: HTTP, its own storage, cookies, hashes and the codecs used by Convert.
// Image drawing (MangaBitmaps) has no meaning on a terminal, so `image` returns null.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { ScriptBridge } from './bridge.mjs';
import { perform, HostError } from './scripthttp.mjs';

const json = value => value == null ? null : JSON.stringify(value);
const bytes = (request, name) => Buffer.from(typeof request[name] === 'string' ? request[name].replace(/[^A-Za-z0-9+/=]/g, '') : '', 'base64');

export class MangaBridge extends ScriptBridge {
    constructor(options) {
        super(options);
        this.pending = new Map();
        this.nextId = 0;
    }

    async answer(operation, argument) {
        if (operation.startsWith('manga.')) return this.manga(operation.slice(6), argument);
        return super.answer(operation, argument);
    }

    async manga(operation, argument) {
        const request = parse(argument);
        switch (operation) {
            case 'httpStart': {
                const id = ++this.nextId;
                const entry = { answer: null };
                this.pending.set(id, entry);
                perform(JSON.stringify({ url: request.url, method: request.method ?? 'GET', headers: request.headers ?? {},
                    bodyBase64: request.body, binary: !!request.bytes, jar: request.jar, timeout: 20000 }), { deadline: this.deadline })
                    .then(text => {
                        const answer = parse(text);
                        entry.answer = json({ status: answer.code, headers: answer.headers ?? {}, text: answer.content ?? null,
                            base64: answer.base64 ?? null, error: answer.failed ?? null });
                    }, error => { entry.answer = json({ status: null, headers: {}, text: null, base64: null, error: error.message }); });
                return String(id);
            }
            case 'httpPoll': {
                const entry = this.pending.get(Number(argument));
                if (!entry || entry.answer === null) return null;
                this.pending.delete(Number(argument));
                return entry.answer;
            }
            case 'data': {
                const slot = JSON.stringify([this.label, String(request.key ?? this.label), String(request.get ?? request.set ?? request.delete ?? '')]);
                if ('get' in request) return json(this.preferences[slot] ?? null);
                if ('set' in request) this.preferences[slot] = request.value ?? null;
                else delete this.preferences[slot];
                this.save();
                return null;
            }
            case 'cookie': {
                const slot = JSON.stringify([this.label, 'cookies', String(request.url ?? '')]);
                if (request.function === 'set' || request.cookies) { this.preferences[slot] = request.cookies ?? null; this.save(); }
                return json(this.preferences[slot] ?? null);
            }
            case 'uuid': return json(crypto.randomUUID().toLowerCase());
            case 'locale': return json(process.env.YINGXIA_LOCALE ?? 'zh_CN');
            case 'platform': return json('ios');
            case 'notice': this.onLog?.(String(request.text ?? request.url ?? '')); return null;
            case 'encode': return json(gbkEncode(String(request.text ?? '')).toString('base64'));
            case 'cipher': return json(aesCipher(request).toString('base64'));
            case 'rsaDecrypt': return json(rsaDecrypt(request).toString('base64'));
            case 'image': return null;
            default: throw new HostError(`unsupported manga host operation ${operation}`);
        }
    }

    save() {
        try {
            fs.mkdirSync(path.dirname(this.preferencesFile), { recursive: true });
            const tmp = this.preferencesFile + '.tmp';
            fs.writeFileSync(tmp, JSON.stringify(this.preferences));
            fs.renameSync(tmp, this.preferencesFile);
        } catch { }
    }
}

function parse(text) {
    try { return JSON.parse(text) ?? {}; } catch { return {}; }
}

// TextDecoder('gbk') is in Node's ICU; build the reverse table once for sources that encode a keyword before
// asking a Chinese site. The table is ~24k entries and is only made when a source actually needs GBK.
let gbkTable;
function gbkEncode(text) {
    if (!gbkTable) {
        gbkTable = new Map();
        const decoder = new TextDecoder('gbk');
        const bytes = Buffer.alloc(2);
        for (let high = 0x81; high <= 0xfe; high++) {
            bytes[0] = high;
            for (let low = 0x40; low <= 0xfe; low++) {
                bytes[1] = low;
                const char = decoder.decode(bytes);
                if (char.length === 1 && !gbkTable.has(char)) gbkTable.set(char, Buffer.from([high, low]));
            }
        }
    }
    const out = [];
    for (const char of text) {
        if (char.codePointAt(0) < 0x80) out.push(Buffer.from(char, 'utf8'));
        else out.push(gbkTable.get(char) ?? Buffer.from([0x3f]));
    }
    return Buffer.concat(out);
}

// Venera's Convert encryptAesCfb/Ofb: no padding, CFB8 when blockSize is 1, IV defaulting to 16 zero bytes.
function aesCipher(request) {
    const key = bytes(request, 'key'), data = bytes(request, 'data');
    let iv = bytes(request, 'iv');
    if (iv.length !== 16) iv = Buffer.alloc(16);
    if (![16, 24, 32].includes(key.length)) throw new HostError('AES key must be 16, 24 or 32 bytes');
    const mode = String(request.mode ?? '').toLowerCase() === 'ofb' ? 'ofb' : Number(request.blockSize) === 1 ? 'cfb8' : 'cfb';
    const algorithm = `aes-${key.length * 8}-${mode}`;
    try {
        const cipher = request.encrypt ? crypto.createCipheriv(algorithm, key, iv) : crypto.createDecipheriv(algorithm, key, iv);
        cipher.setAutoPadding(false);
        return Buffer.concat([cipher.update(data), cipher.final()]);
    } catch { throw new HostError('AES cipher failed'); }
}

// PKCS#1 v1.5 decryption with a base64 PKCS#8 or PKCS#1 private key, block by block (MangaHost.rsaDecrypt).
function rsaDecrypt(request) {
    const der = Buffer.from(String(request.key ?? '').replace(/-----[^-]+-----|\s/g, ''), 'base64');
    let key;
    for (const type of ['pkcs8', 'pkcs1']) {
        try { key = crypto.createPrivateKey({ key: der, format: 'der', type }); break; } catch { }
    }
    if (!key) throw new HostError('invalid RSA private key');
    const size = key.asymmetricKeyDetails?.modulusLength / 8 ?? 256;
    const data = bytes(request, 'data');
    const out = [];
    for (let at = 0; at < data.length; at += size) {
        try {
            out.push(crypto.privateDecrypt({ key, padding: crypto.constants.RSA_PKCS1_PADDING }, data.subarray(at, at + size)));
        } catch { throw new HostError('RSA decryption failed'); }
    }
    return Buffer.concat(out);
}
