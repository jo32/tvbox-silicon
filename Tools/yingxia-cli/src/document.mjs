// SubscriptionDocument.decode from Sources/TVCore/SubscriptionDocument.swift: plain JSON, JSON with comments and
// trailing commas, image envelopes (<8 alphanumerics>**base64), and CatVod's encrypted "2423…" configurations.
import crypto from 'node:crypto';

const white = b => b === 9 || b === 10 || b === 13 || b === 32;
const alnum = b => (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122);
const stripBOM = bytes => bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf ? bytes.subarray(3) : bytes;

export class DocumentError extends Error { }

export function decodeDocument(data) {
    try { const value = JSON.parse(data.toString('utf8')); if (value && typeof value === 'object' && !Array.isArray(value)) return value; } catch { }
    let bytes = stripBOM(Buffer.from(data));
    const first = bytes.find(b => !white(b));
    if (first !== 123 && first !== 91 && first !== 47 && first !== 35) {
        const start = envelopeStart(bytes);
        if (start !== null) {
            const payload = Buffer.from(bytes.subarray(start).filter(b => !white(b))).toString('latin1');
            if (!/^[A-Za-z0-9+/]*={0,2}$/.test(payload)) throw new DocumentError('the image envelope does not hold base64');
            bytes = stripBOM(Buffer.from(payload, 'base64'));
        }
    }
    const prefix = bytes.subarray(0, 256).toString('utf8').trim().toLowerCase();
    if (prefix.startsWith('<!doctype html') || prefix.startsWith('<html')) throw new DocumentError('The subscription server returned a web page instead of a configuration.');
    if (prefix.startsWith('2423')) bytes = decrypt(bytes);
    const text = escapeControl(normalize(Buffer.from(bytes))).toString('utf8');
    let value;
    try { value = JSON.parse(text); } catch (error) { throw new DocumentError(`not a TVBox configuration: ${error.message}`); }
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw new DocumentError('not a TVBox configuration (expected a JSON object)');
    return value;
}

function envelopeStart(bytes) {
    if (bytes.length < 10) return null;
    for (let i = 8; i < bytes.length - 1; i++) {
        if (bytes[i] === 42 && bytes[i + 1] === 42) {
            let ok = true;
            for (let j = i - 8; j < i; j++) if (!alnum(bytes[j])) { ok = false; break; }
            if (ok) return i + 2;
        }
    }
    return null;
}

// FongMi Decoder.cbc: hex of `$#key#$` + AES-CBC ciphertext + a 13-character IV; key and IV lowercased, "0"-padded to 16.
function decrypt(input) {
    const unsupported = new DocumentError('This subscription uses an encrypted configuration that is not supported yet.');
    const hex = Buffer.from(input.filter(b => !white(b))).toString('latin1');
    if (!/^([0-9a-fA-F]{2})+$/.test(hex)) throw unsupported;
    const bytes = Buffer.from(hex, 'hex'), ivStart = bytes.length - 13;
    let keyEnd = -1;
    for (let i = 2; i < ivStart - 1; i++) if (bytes[i] === 35 && bytes[i + 1] === 36) { keyEnd = i; break; }
    if (ivStart <= 2 || keyEnd < 0) throw unsupported;
    const padded = slice => slice.length > 16 ? null : Buffer.concat([Buffer.from(slice.map(b => b >= 65 && b <= 90 ? b + 32 : b)), Buffer.alloc(16 - slice.length, 48)]);
    const key = padded(bytes.subarray(2, keyEnd)), iv = padded(bytes.subarray(ivStart));
    if (!key || !iv) throw unsupported;
    try {
        const decipher = crypto.createDecipheriv('aes-128-cbc', key, iv);
        return stripBOM(Buffer.concat([decipher.update(bytes.subarray(keyEnd + 2, ivStart)), decipher.final()]));
    } catch { throw unsupported; }
}

// Comments (#, //, /* */) become spaces outside strings; then trailing commas go.
function normalize(bytes) {
    let i = 0, quoted = false;
    while (i < bytes.length) {
        if (quoted) { if (bytes[i] === 92) { i += 2; continue; } if (bytes[i] === 34) quoted = false; i++; continue; }
        if (bytes[i] === 34) { quoted = true; i++; continue; }
        const next = i + 1 < bytes.length ? bytes[i + 1] : 0;
        if (bytes[i] === 35 || (bytes[i] === 47 && next === 47)) { while (i < bytes.length && bytes[i] !== 10 && bytes[i] !== 13) bytes[i++] = 32; }
        else if (bytes[i] === 47 && next === 42) {
            bytes[i] = 32; bytes[i + 1] = 32; i += 2;
            let closed = false;
            while (i < bytes.length) {
                if (bytes[i] === 42 && i + 1 < bytes.length && bytes[i + 1] === 47) { bytes[i] = 32; bytes[i + 1] = 32; i += 2; closed = true; break; }
                if (bytes[i] !== 10 && bytes[i] !== 13) bytes[i] = 32;
                i++;
            }
            if (!closed) throw new DocumentError('an unclosed /* comment');
        } else i++;
    }
    i = 0; quoted = false;
    while (i < bytes.length) {
        if (quoted) { if (bytes[i] === 92) { i += 2; continue; } if (bytes[i] === 34) quoted = false; }
        else if (bytes[i] === 34) quoted = true;
        else if (bytes[i] === 44) { let end = i + 1; while (end < bytes.length && white(bytes[end])) end++; if (end < bytes.length && (bytes[end] === 93 || bytes[end] === 125)) bytes[i] = 32; }
        i++;
    }
    return bytes;
}

// Raw tabs and line breaks inside strings: Gson-based TVBox apps read them as themselves.
function escapeControl(input) {
    const out = []; let quoted = false;
    for (let i = 0; i < input.length; i++) {
        const b = input[i];
        if (quoted && b === 92 && i + 1 < input.length) { out.push(b, input[++i]); continue; }
        if (b === 34) quoted = !quoted;
        if (quoted && b < 32) out.push(...Buffer.from('\\u' + b.toString(16).padStart(4, '0'))); else out.push(b);
    }
    return Buffer.from(out);
}
