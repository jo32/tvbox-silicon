// Yingxia private scripts (.yxpy, .yxjs): a Python or JavaScript source sealed to a key that only Yingxia builds hold,
// so that it runs in the app but can't be read or run elsewhere. Docs/PRIVATE_SCRIPTS.md has the format;
// Sources/TVCore/PrivateScript.swift opens it in the app. Sealing needs only a public key, so this file can be public.
//
//     YXS1.<py|js>.<key id>.<base64url(ephemeral X25519 public key (32) | nonce (12) | ciphertext | tag (16))>
//
// ChaCha20-Poly1305 over the zlib-compressed UTF-8 source, with `YXS1.<py|js>.<key id>` as associated data, under
// HKDF-SHA256(X25519(ephemeral, key), salt: ephemeral public key | the key's public half, info: "yingxia-script-v1").
import crypto from 'node:crypto';
import zlib from 'node:zlib';

// The public halves of the keys the app opens. Releases open `k1`; `dev` opens only in debug builds, and its
// private half is below so that anyone can test the format.
export const PUBLIC_KEYS = {
    k1: 'H7TNnYRRXL16DbUgifM7N8lKE/kDZd4sGMuZljdMhnw=',
    dev: 'faWU5dd+mmOvd8Rs7AvL8pAJeNO8OCojGvZR6XW7UGY=',
};
export const DEFAULT_KEY = 'k1';
export const DEV_PRIVATE_KEY = 'uMtYJqOdl1Csrau3GJ+Gtb19UTvqhLwDIKEMmFMT2FI=';

const INFO = Buffer.from('yingxia-script-v1');
const PKCS8 = Buffer.from('302e020100300506032b656e04220420', 'hex');
const SPKI = Buffer.from('302a300506032b656e032100', 'hex');
const HEADER = /^﻿?\s*YXS1\.(py|js)\.([A-Za-z0-9_-]{1,16})\./;

const privateKey = raw => crypto.createPrivateKey({ key: Buffer.concat([PKCS8, raw]), format: 'der', type: 'pkcs8' });
const publicKey = raw => crypto.createPublicKey({ key: Buffer.concat([SPKI, raw]), format: 'der', type: 'spki' });
const rawPublic = key => key.export({ format: 'der', type: 'spki' }).subarray(-32);
const derive = (secret, ephemeral, recipient) => Buffer.from(crypto.hkdfSync('sha256', secret, Buffer.concat([ephemeral, recipient]), INFO, 32));

/** `py` or `js` for a file name, or null. */
export function languageOf(file) {
    const name = String(file).toLowerCase();
    if (name.endsWith('.py') || name.endsWith('.yxpy')) return 'py';
    if (name.endsWith('.js') || name.endsWith('.mjs') || name.endsWith('.yxjs')) return 'js';
    return null;
}

/** The language and key of a private script, or null for anything else. */
export function header(text) {
    const match = HEADER.exec(String(text).slice(0, 96));
    return match ? { language: match[1], keyId: match[2] } : null;
}

/** Seals `source` (`language` py or js) to the public key `keyId`, or to `publicKey` (base64) when given. */
export function seal(source, { language, keyId = DEFAULT_KEY, publicKey: given } = {}) {
    if (language !== 'py' && language !== 'js') throw new Error('the language must be py or js');
    if (!/^[A-Za-z0-9_-]{1,16}$/.test(keyId)) throw new Error(`invalid key id: ${keyId}`);
    const recipient = Buffer.from(given ?? PUBLIC_KEYS[keyId] ?? '', 'base64');
    if (recipient.length !== 32) throw new Error(`unknown key: ${keyId} (known: ${Object.keys(PUBLIC_KEYS).join(', ')})`);
    const pair = crypto.generateKeyPairSync('x25519');
    const ephemeral = rawPublic(pair.publicKey);
    const secret = crypto.diffieHellman({ privateKey: pair.privateKey, publicKey: publicKey(recipient) });
    const label = `YXS1.${language}.${keyId}`;
    const nonce = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv('chacha20-poly1305', derive(secret, ephemeral, recipient), nonce, { authTagLength: 16 });
    cipher.setAAD(Buffer.from(label));
    const body = Buffer.concat([cipher.update(zlib.deflateSync(Buffer.from(String(source), 'utf8'), { level: 9 })), cipher.final()]);
    return `${label}.${Buffer.concat([ephemeral, nonce, body, cipher.getAuthTag()]).toString('base64url')}\n`;
}

/** Opens a private script with a private key (base64): the development key unless one is given. */
export function open(text, privateBase64 = DEV_PRIVATE_KEY) {
    const found = header(text);
    if (!found) throw new Error('not a Yingxia private script');
    const body = Buffer.from(String(text).replace(HEADER, '').replace(/\s+/g, ''), 'base64');
    if (body.length <= 32 + 12 + 16) throw new Error('the private script is damaged');
    const key = privateKey(Buffer.from(privateBase64, 'base64'));
    const ephemeral = body.subarray(0, 32);
    const secret = crypto.diffieHellman({ privateKey: key, publicKey: publicKey(ephemeral) });
    const decipher = crypto.createDecipheriv('chacha20-poly1305', derive(secret, ephemeral, rawPublic(crypto.createPublicKey(key))),
        body.subarray(32, 44), { authTagLength: 16 });
    decipher.setAAD(Buffer.from(`YXS1.${found.language}.${found.keyId}`));
    decipher.setAuthTag(body.subarray(body.length - 16));
    try {
        return zlib.inflateSync(Buffer.concat([decipher.update(body.subarray(44, body.length - 16)), decipher.final()])).toString('utf8');
    } catch { throw new Error('the private script is damaged, was changed, or is for another key'); }
}
