import { test } from 'node:test';
import assert from 'node:assert/strict';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { ScriptBridge, resolveModule } from '../src/device/bridge.mjs';
import { CookieJar } from '../src/cookies.mjs';

const bridge = new ScriptBridge({ assets: os.tmpdir(), profile: path.join(os.tmpdir(), 'yx-bridge-test-' + process.pid), label: 't' });

test('module resolution like ScriptAssets.resolve', () => {
    assert.equal(resolveModule('lib/cat.js', 'https://a/b.js'), 'assets://js/lib/cat.js');
    assert.equal(resolveModule('./x.js', 'assets://js/lib/y.js'), 'assets://js/lib/x.js');
    assert.equal(resolveModule('https://qu.ax/ucoN.js', 'https://a/b.js'), 'assets://js/lib/pako.min.js');
    assert.equal(resolveModule('../c.js', 'https://h/a/b.js'), 'https://h/c.js');
});

test('crypto: AES-CBC round trip, hashes, HMAC, inflate', async () => {
    const key = crypto.randomBytes(16).toString('base64'), iv = crypto.randomBytes(16).toString('base64');
    const sealed = JSON.parse(await bridge.answer('crypto', JSON.stringify({ op: 'aes', encrypt: true, key, iv, dataText: 'hello' })));
    const opened = JSON.parse(await bridge.answer('crypto', JSON.stringify({ op: 'aes', key, iv, data: sealed.data, output: 'text' })));
    assert.equal(opened.text, 'hello');
    assert.equal(JSON.parse(await bridge.answer('crypto', '{"op":"hash","alg":"sha256","dataText":"a"}')).hex, crypto.createHash('sha256').update('a').digest('hex'));
    assert.equal(JSON.parse(await bridge.answer('crypto', '{"op":"hmac","alg":"md5","keyText":"k","dataText":"d"}')).hex, crypto.createHmac('md5', 'k').update('d').digest('hex'));
    const zipped = (await import('node:zlib')).deflateSync(Buffer.from('zz')).toString('base64');
    assert.equal(JSON.parse(await bridge.answer('crypto', JSON.stringify({ op: 'inflate', data: zipped }))).text, 'zz');
    await assert.rejects(bridge.answer('crypto', '{"op":"aes","keyText":"short","dataText":"x"}'), /AES key must be 16, 24 or 32 bytes/);
});

test('url parts', async () => {
    const parts = JSON.parse(await bridge.answer('url', JSON.stringify({ href: '/p?q=1#h', base: 'https://u:p@h.example:8080/a/b' })));
    assert.equal(parts.href, 'https://u:p@h.example:8080/p?q=1#h');
    assert.equal(parts.origin, 'https://h.example:8080');
    assert.equal(parts.search, '?q=1');
    await assert.rejects(bridge.answer('url', '{"href":"not a url"}'), /Invalid URL/);
});

test('local storage persists per profile', async () => {
    await bridge.answer('local', '["set","g","k","v"]');
    assert.equal(await bridge.answer('local', '["get","g","k"]'), 'v');
    await bridge.answer('local', '["delete","g","k"]');
    assert.equal(await bridge.answer('local', '["get","g","k"]'), '');
});

test('decode GBK text', async () => {
    const gbk = Buffer.from([0xc4, 0xe3, 0xba, 0xc3]).toString('base64');
    assert.equal(await bridge.answer('decode', JSON.stringify({ base64: gbk, encoding: 'gbk' })), '你好');
});

test('cookie jar: domain, path, expiry', () => {
    const jar = new CookieJar(), url = new URL('https://www.example.com/a/b');
    jar.store(url, ['sid=1; Path=/; Domain=example.com', 'local=2', 'gone=3; Max-Age=0']);
    assert.equal(jar.header(new URL('https://api.example.com/x')), 'sid=1');
    assert.equal(jar.header(new URL('https://www.example.com/a/c')), 'local=2; sid=1');
});
