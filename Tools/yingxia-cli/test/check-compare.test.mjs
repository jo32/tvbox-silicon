import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { compareReports, readReport } from '../src/check-compare.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

const row = (key, verdict, stage = null, device = 'mac') => ({ key, name: key.toUpperCase(), device, verdict, stage, ok: verdict !== 'FAIL' });

function folder(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-compare-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    return dir;
}

test('compare: added, gone, now failing, now passing, another stage and unchanged', () => {
    const before = [row('same', 'PASS'), row('breaks', 'PASS'), row('mends', 'FAIL', 'home'), row('moves', 'FAIL', 'home'), row('old', 'PASS'), row('sniff', 'PASS')];
    const after = [row('same', 'PASS'), row('breaks', 'FAIL', 'play'), row('mends', 'PASS'), row('moves', 'FAIL', 'detail'), row('new', 'FAIL', 'search'), row('sniff', 'SNIF')];
    const { summary, changes } = compareReports(before, after);
    assert.deepEqual(summary, { before: 6, after: 6, unchanged: 1, failing: 1, passing: 1, stage: 1, verdict: 1, added: 1, gone: 1 });
    const kinds = Object.fromEntries(changes.map(c => [c.key, c.kind]));
    assert.deepEqual(kinds, { breaks: 'failing', mends: 'passing', moves: 'stage', new: 'added', sniff: 'verdict', old: 'gone' });
    assert.deepEqual(changes.find(c => c.key === 'breaks').after, { verdict: 'FAIL', stage: 'play' });
});

test('compare: the same key on two devices is two sources', () => {
    const { summary, changes } = compareReports([row('a', 'PASS', null, 'mac')], [row('a', 'PASS', null, 'mac'), row('a', 'FAIL', 'home', 'iphone')]);
    assert.equal(summary.unchanged, 1);
    assert.deepEqual(changes.map(c => [c.kind, c.device]), [['added', 'iphone']]);
});

test('compare: rows written before they named a device match on the key, from ok/failed', () => {
    const old = [{ key: 'a', name: 'A', ok: true }, { key: 'b', name: 'B', ok: false, failed: 'home' }];
    const { summary, changes } = compareReports(old, [row('a', 'PASS'), row('b', 'FAIL', 'detail')]);
    assert.equal(summary.unchanged, 1);
    assert.deepEqual(changes.map(c => [c.key, c.kind]), [['b', 'stage']]);
});

test('compare: reads results.json, an --output folder and --summary --json output; refuses a summary alone', t => {
    const dir = folder(t);
    fs.writeFileSync(path.join(dir, 'results.json'), JSON.stringify([row('a', 'PASS')]));
    fs.writeFileSync(path.join(dir, 'summary.json'), JSON.stringify({ summary: { total: 1 }, results: [row('a', 'PASS')] }));
    fs.writeFileSync(path.join(dir, 'only-summary.json'), JSON.stringify({ summary: { total: 1 } }));
    assert.equal(readReport(dir).length, 1);
    assert.equal(readReport(path.join(dir, 'results.json')).length, 1);
    assert.equal(readReport(path.join(dir, 'summary.json')).length, 1);
    assert.throws(() => readReport(path.join(dir, 'only-summary.json')), /not a check report/);
    assert.throws(() => readReport(path.join(dir, 'missing')), /no report/);
});

test('check --compare: text, --json and the exit code, without a subscription or the network', t => {
    const dir = folder(t);
    const before = path.join(dir, 'before.json'), after = path.join(dir, 'after.json'), fixed = path.join(dir, 'fixed.json');
    fs.writeFileSync(before, JSON.stringify([row('a', 'PASS'), row('b', 'FAIL', 'home')]));
    fs.writeFileSync(after, JSON.stringify([row('a', 'FAIL', 'play'), row('b', 'FAIL', 'home')]));
    fs.writeFileSync(fixed, JSON.stringify([row('a', 'PASS'), row('b', 'PASS')]));
    const run = (...args) => spawnSync(process.execPath, [cli, 'check', ...args], { encoding: 'utf8', env: { ...process.env, NO_COLOR: '1' } });

    const text = run('--compare', before, after);
    assert.equal(text.status, 1, text.stderr);
    assert.match(text.stdout, /FAIL\s+A\s.*PASS → FAIL at play/);
    assert.match(text.stdout, /1 now failing · 0 now passing · 0 failing at another stage · 0 new · 0 gone · 1 unchanged/);

    const json = run('--compare', before, fixed, '--json');
    assert.equal(json.status, 0, json.stderr);
    const parsed = JSON.parse(json.stdout);
    assert.equal(parsed.summary.passing, 1);
    assert.equal(parsed.exitCode, 0);

    const wrong = run('--compare', before, after, '--device', 'tv');
    assert.notEqual(wrong.status, 0);
    assert.match(wrong.stderr, /doesn't take --device/);
    assert.notEqual(run('--compare', before).status, 0);
});
