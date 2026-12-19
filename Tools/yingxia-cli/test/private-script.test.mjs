import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DEFAULT_KEY, header, open, seal } from '../src/private-script.mjs';
import { runtimeOf, sniffRuntime } from '../src/subscription.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const source = 'from base.spider import Spider\nNAME = "影匣 ✓"\n' + 'x = 1\n'.repeat(2000);

test('a sealed script opens with its key, and only unchanged', () => {
    const sealed = seal(source, { language: 'py', keyId: 'dev' });
    assert.match(sealed, /^YXS1\.py\.dev\.[A-Za-z0-9_-]+\n$/);
    assert.ok(sealed.length < source.length, 'the source is compressed');
    assert.equal(open(sealed), source);
    assert.equal(open('﻿\n' + sealed.slice(0, 50) + '\n' + sealed.slice(50)), source);
    assert.throws(() => open(sealed.replace('YXS1.py', 'YXS1.js')), /damaged/);
    const flipped = sealed.slice(0, 80) + (sealed[80] === 'A' ? 'B' : 'A') + sealed.slice(81);
    assert.throws(() => open(flipped), /damaged/);
    // Each sealing differs: the ephemeral key and nonce are new.
    assert.notEqual(seal(source, { language: 'py', keyId: 'dev' }), sealed);
});

test('headers, runtimes and sniffing name private scripts', () => {
    const sealed = seal('export default {};\n', { language: 'js', keyId: 'dev' });
    assert.deepEqual(header(sealed), { language: 'js', keyId: 'dev' });
    assert.equal(header('print("YXS1.py.dev.")'), null);
    assert.equal(sniffRuntime(Buffer.from(sealed)), 'javascript');
    assert.equal(sniffRuntime(Buffer.from(seal('x = 1', { language: 'py', keyId: 'dev' }))), 'python');
    const site = api => ({ key: 'k', name: 'k', type: 3, api });
    assert.equal(runtimeOf(site('https://a.example/s.yxpy')), 'python');
    assert.equal(runtimeOf(site('./s.yxjs?v=1')), 'javascript');
});

test('yingxia encrypt writes .yxpy and .yxjs next to the sources and checks them', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-encrypt-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'one.py'), source);
    fs.writeFileSync(path.join(folder, 'two.js'), 'export default {};\n');
    execFileSync(process.execPath, [cli, 'encrypt', path.join(folder, 'one.py'), path.join(folder, 'two.js')], { stdio: 'pipe' });
    const one = fs.readFileSync(path.join(folder, 'one.yxpy'), 'utf8');
    assert.deepEqual(header(one), { language: 'py', keyId: DEFAULT_KEY });
    assert.deepEqual(header(fs.readFileSync(path.join(folder, 'two.yxjs'), 'utf8')), { language: 'js', keyId: DEFAULT_KEY });
    assert.equal(fs.readFileSync(path.join(folder, 'one.py'), 'utf8'), source, 'the original stays');
    const checked = execFileSync(process.execPath, [cli, 'encrypt', '--check', path.join(folder, 'one.yxpy')], { encoding: 'utf8' });
    assert.match(checked, /private Python script, key k1/);
    const again = spawnSync(process.execPath, [cli, 'encrypt', path.join(folder, 'one.yxpy')], { encoding: 'utf8' });
    assert.notEqual(again.status, 0);
    assert.match(again.stderr, /already a private script/);
    execFileSync(process.execPath, [cli, 'encrypt', path.join(folder, 'one.py'), '--key', 'dev', '-o', path.join(folder, 'dev.yxpy')], { stdio: 'pipe' });
    assert.equal(open(fs.readFileSync(path.join(folder, 'dev.yxpy'), 'utf8')), source);
});

test('encrypt refuses to seal over a plain file, but re-sealing a private script works', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-encrypt-overwrite-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'a.py'), source);
    fs.writeFileSync(path.join(folder, 'b.py'), 'name = "precious"\n');
    const refused = spawnSync(process.execPath, [cli, 'encrypt', path.join(folder, 'a.py'), '-o', path.join(folder, 'b.py')], { encoding: 'utf8' });
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /already exists and is not a private script/);
    assert.equal(fs.readFileSync(path.join(folder, 'b.py'), 'utf8'), 'name = "precious"\n', 'the plain file is untouched');
    // The edit-and-seal-again flow: the default target is the earlier private script.
    execFileSync(process.execPath, [cli, 'encrypt', path.join(folder, 'a.py'), '--key', 'dev'], { stdio: 'pipe' });
    execFileSync(process.execPath, [cli, 'encrypt', path.join(folder, 'a.py'), '--key', 'dev'], { stdio: 'pipe' });
    assert.equal(open(fs.readFileSync(path.join(folder, 'a.yxpy'), 'utf8')), source);
});

test('the standalone Python tool makes the same format', t => {
    const tool = fileURLToPath(new URL('../../private-scripts/yingxia-encrypt.py', import.meta.url));
    const python = ['python3', 'python'].find(name => spawnSync(name, ['-c', 'import cryptography'], { stdio: 'ignore' }).status === 0);
    if (!python) { t.skip('no Python with the cryptography package'); return; }
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-encrypt-py-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'one.py'), source);
    execFileSync(python, [tool, path.join(folder, 'one.py'), '--key', 'dev'], { stdio: 'pipe' });
    assert.equal(open(fs.readFileSync(path.join(folder, 'one.yxpy'), 'utf8')), source);
});

test('yingxia encrypt refuses a source that is not UTF-8 instead of sealing it corrupted', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-encrypt-gbk-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    // GBK-encoded Chinese, as older spiders are often saved: lossy UTF-8 decoding would
    // turn the strings into U+FFFD and still exit 0 with a sealed, broken script.
    const gbk = Buffer.from([0x6e, 0x61, 0x6d, 0x65, 0x20, 0x3d, 0x20, 0x22, 0xb5, 0xe7, 0xd3, 0xb0, 0x22, 0x0a]);
    fs.writeFileSync(path.join(folder, 'gbk.py'), gbk);
    const failed = spawnSync(process.execPath, [cli, 'encrypt', path.join(folder, 'gbk.py')], { encoding: 'utf8' });
    assert.notEqual(failed.status, 0);
    assert.match(failed.stderr, /not UTF-8/);
    assert.equal(fs.existsSync(path.join(folder, 'gbk.yxpy')), false, 'nothing is sealed');
});
