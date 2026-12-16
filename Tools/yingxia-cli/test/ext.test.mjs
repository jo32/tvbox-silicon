import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const run = (...args) => {
    const result = spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
    if (result.status !== 0) throw new Error(result.stderr || result.stdout || `exit ${result.status}`);
    return { stdout: result.stdout, stderr: result.stderr };
};
const config = () => ({
    spider: './one.js',
    sites: [
        { key: 'avdb', name: 'AVDB', type: 3, api: './one.js', ext: 'user=alice;pass=secret123' },
        { key: 'cfg', name: 'Config', type: 3, api: './one.js', ext: { user: 'bob', token: 's3cr3t' } },
        { key: 'plain', name: 'Plain', type: 3, api: './one.js' },
    ],
});

function fixture(t) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-ext-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'one.js'), 'export default {};\n');
    const sub = path.join(folder, 'tvbox.json');
    fs.writeFileSync(sub, JSON.stringify(config(), null, 2) + '\n');
    return { folder, sub };
}

test('yingxia ext lists ext with values masked unless --show', t => {
    const { sub } = fixture(t);
    const listed = run('ext', sub);
    assert.match(listed.stdout, /3 sources .* 2 with ext/);
    assert.match(listed.stdout, /avdb\s+string\s+25\s+string · 25 chars/);
    assert.match(listed.stdout, /cfg\s+object\s+2\s+object · 2 keys/);
    assert.match(listed.stdout, /plain\s+no ext/);
    assert.doesNotMatch(listed.stdout, /secret123|s3cr3t|alice/);
    assert.match(listed.stderr, /Values are masked/);

    const shown = run('ext', sub, '--show');
    assert.match(shown.stdout, /user=alice;pass=secret123/);
    assert.match(shown.stdout, /\{"user":"bob","token":"s3cr3t"\}/);
    assert.doesNotMatch(shown.stderr, /Values are masked/);

    const rows = JSON.parse(run('ext', sub, '--json').stdout);
    assert.equal(rows.length, 3);
    assert.equal(rows[0].type, 'string');
    assert.equal(rows[0].size, 25);
    assert.match(rows[0].ext, /25 chars/);
    assert.equal(rows[2].ext, null);

    const one = run('ext', sub, '--site', 'cfg', '--json');
    const filtered = JSON.parse(one.stdout);
    assert.equal(filtered.length, 1);
    assert.equal(filtered[0].key, 'cfg');
});

test('yingxia ext --set/--unset writes a new subscription and keeps the original', t => {
    const { folder, sub } = fixture(t);
    const before = fs.readFileSync(sub, 'utf8');
    const output = path.join(folder, 'edited.json');
    const log = run('ext', sub, '--set', 'avdb=user=carol;pass=pw', '--set', 'cfg={"user":"dave","token":"t"}', '-o', output).stdout;
    assert.match(log, /2 ext changes/);
    assert.equal(fs.readFileSync(sub, 'utf8'), before, 'the source file is untouched');

    const edited = JSON.parse(fs.readFileSync(output, 'utf8'));
    assert.equal(edited.sites[0].ext, 'user=carol;pass=pw');
    assert.deepEqual(edited.sites[1].ext, { user: 'dave', token: 't' });
    assert.equal(edited.sites[2].ext, undefined);
    assert.match(run('ext', output, '--show').stdout, /user=carol;pass=pw/);

    const unset = path.join(folder, 'unset.json');
    run('ext', sub, '--unset', 'avdb', '-o', unset);
    assert.equal('ext' in JSON.parse(fs.readFileSync(unset, 'utf8')).sites[0], false);
});

test('yingxia ext rebases relative addresses when the copy is in another folder', t => {
    const { folder, sub } = fixture(t);
    const nested = path.join(folder, 'out', 'nested.json');
    run('ext', sub, '--set', 'plain=./creds.json', '-o', nested);
    const copy = JSON.parse(fs.readFileSync(nested, 'utf8'));
    assert.equal(copy.spider, '../one.js');
    assert.deepEqual(copy.sites.map(s => s.api), ['../one.js', '../one.js', '../one.js']);
    assert.equal(copy.sites[2].ext, '../creds.json');
    // The rewritten addresses still resolve to the original scripts.
    assert.ok(fs.existsSync(path.join(path.dirname(nested), copy.sites[0].api)));
});

test('yingxia ext rejects bad edits and never overwrites', t => {
    const { folder, sub } = fixture(t);
    const bad = (...args) => spawnSync(process.execPath, [cli, 'ext', sub, ...args], { encoding: 'utf8' });
    assert.match(bad('--set', 'nope=x').stderr, /no source with key nope/);
    assert.match(bad('--set', 'cfg={oops').stderr, /looks like JSON but is not/);
    assert.match(bad('--set', 'avdb=x', '--unset', 'avdb').stderr, /cannot be used together/);
    assert.match(bad('--set', 'avdb=x', '-o', sub).stderr, /would replace/);
    const output = path.join(folder, 'taken.json');
    fs.writeFileSync(output, '{}');
    assert.match(bad('--set', 'avdb=x', '-o', output).stderr, /already exists/);
    assert.equal(fs.readFileSync(output, 'utf8'), '{}');
    assert.match(bad('--unset', 'plain').stderr, /has no ext to remove/);
    assert.match(bad('--json', '--set', 'avdb=x').stderr, /cannot be combined/);
});
