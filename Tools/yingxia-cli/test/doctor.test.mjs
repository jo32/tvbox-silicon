import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { missingHostAssets } from '../src/commands/doctor.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

test('doctor --json exits nonzero when a check fails, like plain doctor', () => {
    const json = spawnSync(process.execPath, [cli, 'doctor', '--json'], { encoding: 'utf8' });
    const report = JSON.parse(json.stdout);
    const ok = Object.values(report.checks).every(check => check.ok);
    assert.equal(json.status, ok ? 0 : 1);
    const plain = spawnSync(process.execPath, [cli, 'doctor'], { encoding: 'utf8' });
    assert.equal(plain.status, json.status);
});

test('doctor names the host assets a bundle is missing, not just its three entry files', t => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-doctor-assets-'));
    t.after(() => fs.rmSync(root, { recursive: true, force: true }));
    const L = {
        scriptHost: path.join(root, 'script'), pythonHost: path.join(root, 'python'),
        javaHost: path.join(root, 'java'), nodeHost: path.join(root, 'node'), quickjs: path.join(root, 'quickjs'),
    };
    const put = (file, text = 'x') => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
    // Only the three entry files doctor used to look at.
    put(path.join(L.scriptHost, 'host.mjs'));
    put(path.join(L.pythonHost, 'host.py'));
    put(path.join(L.javaHost, 'host.jar'));
    const missing = missingHostAssets(L, 'linux');
    assert.ok(missing.includes('python/cancellation.py'));
    assert.ok(missing.includes('python/base/__init__.py'));
    assert.ok(missing.includes('python/base/spider.py'));
    assert.ok(missing.includes('python/site-packages/'));
    assert.ok(missing.includes('script/assets/js/'));
    assert.ok(missing.includes('java/lib/'));
    assert.ok(missing.includes('node/main.mjs'));
    assert.ok(missing.includes('quickjs/tvbox/prelude.js'));
    // The sandbox profile is a macOS need only.
    assert.ok(!missing.some(name => name.endsWith('spider.sb')));
    assert.ok(missingHostAssets(L, 'darwin').includes('script/spider.sb'));
    // An empty file is as missing as an absent one, except the package marker, empty by design:
    // a real bundle stages a zero-byte __init__.py, and doctor must not call that bundle broken.
    put(path.join(L.pythonHost, 'cancellation.py'), '');
    assert.ok(missingHostAssets(L, 'linux').includes('python/cancellation.py'));
    put(path.join(L.pythonHost, 'base', '__init__.py'), '');
    assert.ok(!missingHostAssets(L, 'linux').includes('python/base/__init__.py'));
});

test('doctor names a missing Venera entry file, not just an empty folder (#9026)', () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-doctor-'));
    const quickjs = path.join(root, 'quickjs');
    fs.mkdirSync(path.join(quickjs, 'venera'), { recursive: true });
    fs.mkdirSync(path.join(quickjs, 'tvbox'), { recursive: true });
    fs.mkdirSync(path.join(quickjs, 'js'), { recursive: true });
    fs.writeFileSync(path.join(quickjs, 'tvbox', 'prelude.js'), 'x');
    fs.writeFileSync(path.join(quickjs, 'js', 'a.js'), 'x');
    fs.writeFileSync(path.join(quickjs, 'venera', 'other.js'), 'x');
    const missing = missingHostAssets({ scriptHost: root, pythonHost: root, javaHost: root, nodeHost: null, quickjs }, 'linux');
    assert.ok(missing.includes('quickjs/venera/init.js'));
    assert.ok(missing.includes('quickjs/venera/prelude.js'));
    assert.ok(!missing.includes('quickjs/venera/'));
});
