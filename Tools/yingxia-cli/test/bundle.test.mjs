import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const run = (...args) => execFileSync(process.execPath, [cli, ...args], { encoding: 'utf8' });

test('bundle makes one subscription from a folder of local spiders', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-bundle-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.mkdirSync(path.join(folder, 'sub'));
    fs.writeFileSync(path.join(folder, 'alpha.js'), 'export default {};\n');
    fs.writeFileSync(path.join(folder, 'alpha.py'), 'from base.spider import Spider\n');
    fs.writeFileSync(path.join(folder, 'beta.js'), 'export default {};\n');
    fs.writeFileSync(path.join(folder, 'my source.js'), 'export default {};\n');
    fs.writeFileSync(path.join(folder, 'sealed.yxjs'), 'YXS1.js.k1.AAAA\n');
    fs.writeFileSync(path.join(folder, 'plugin.jar'), 'jar');
    fs.writeFileSync(path.join(folder, 'notes.txt'), 'not a spider');
    fs.writeFileSync(path.join(folder, 'sub', 'gamma.js'), 'export default {};\n');

    const log = run('bundle', folder, '--name', 'Local pack', '--recursive');
    const config = JSON.parse(fs.readFileSync(path.join(folder, 'tvbox.json'), 'utf8'));
    assert.equal(config.name, 'Local pack');
    assert.deepEqual(config.sites.map(s => s.api), [
        './alpha.js', './alpha.py', './beta.js', './my%20source.js', './sealed.yxjs', './sub/gamma.js',
    ]);
    assert.deepEqual(config.sites.map(s => s.key), ['alpha', 'alpha-py-2', 'beta', 'my source', 'sealed', 'gamma']);
    assert.ok(config.sites.every(s => s.type === 3 && s.searchable === 1 && s.quickSearch === 1 && s.filterable === 1));
    assert.match(log, /6 sources/);
    assert.match(log, /alpha-py-2: \.\/alpha\.py/);
    assert.equal(fs.existsSync(path.join(folder, 'alpha.js')), true, 'the scripts stay where they are');

    const rows = JSON.parse(run('sites', path.join(folder, 'tvbox.json'), '--json'));
    assert.equal(rows.length, 6);
    assert.equal(rows.find(r => r.key === 'alpha-py-2').runtime, 'python');
    assert.equal(rows.find(r => r.key === 'sealed').runtime, 'javascript');
});

test('bundle stays on the top level by default and never overwrites a subscription', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-bundle-flat-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.mkdirSync(path.join(folder, 'sub'));
    fs.writeFileSync(path.join(folder, 'one.js'), 'export default {};\n');
    fs.writeFileSync(path.join(folder, 'sub', 'two.py'), 'from base.spider import Spider\n');
    const output = path.join(folder, 'sources.json');
    run('bundle', folder, '-o', output);
    const config = JSON.parse(fs.readFileSync(output, 'utf8'));
    assert.deepEqual(config.sites.map(s => s.api), ['./one.js'], 'subfolders need --recursive');
    assert.equal(config.name, undefined);

    // -o elsewhere: each api is relative to the subscription file, where the app resolves it from.
    const nested = path.join(folder, 'out', 'nested.json');
    run('bundle', folder, '-o', nested);
    assert.deepEqual(JSON.parse(fs.readFileSync(nested, 'utf8')).sites.map(s => s.api), ['../one.js']);

    const again = spawnSync(process.execPath, [cli, 'bundle', folder, '-o', output], { encoding: 'utf8' });
    assert.notEqual(again.status, 0);
    assert.match(again.stderr, /already exists; use -o/);
    assert.equal(JSON.parse(fs.readFileSync(output, 'utf8')).sites.length, 1, 'the old file is intact');

    const missing = spawnSync(process.execPath, [cli, 'bundle', path.join(folder, 'nope')], { encoding: 'utf8' });
    assert.notEqual(missing.status, 0);
    assert.match(missing.stderr, /not a folder/);

    const empty = path.join(folder, 'empty');
    fs.mkdirSync(empty);
    const nothing = spawnSync(process.execPath, [cli, 'bundle', empty], { encoding: 'utf8' });
    assert.notEqual(nothing.status, 0);
    assert.match(nothing.stderr, /no \.js\/\.mjs\/\.py\/\.yxjs\/\.yxpy files/);
});

test('bundle never repeats a source key, even when a generated key meets a real file', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-bundle-keys-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    // a.py would be renamed a-py-2, but a-py-2.js already owns that key.
    fs.writeFileSync(path.join(folder, 'a.js'), 'export default {};\n');
    fs.writeFileSync(path.join(folder, 'a.py'), 'from base.spider import Spider\n');
    fs.writeFileSync(path.join(folder, 'a-py-2.js'), 'export default {};\n');
    run('bundle', folder);
    const config = JSON.parse(fs.readFileSync(path.join(folder, 'tvbox.json'), 'utf8'));
    assert.deepEqual(config.sites.map(s => s.key), ['a-py-2', 'a', 'a-py-3']);
    assert.equal(new Set(config.sites.map(s => s.key)).size, config.sites.length);
    assert.equal(config.sites.find(s => s.api === './a.py').name, 'a (py 3)');
    assert.match(run('lint', path.join(folder, 'tvbox.json')), /no problems/);

    // The other order: the generated key comes first and the real file must move instead.
    const other = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-bundle-keys-other-'));
    t.after(() => fs.rmSync(other, { recursive: true, force: true }));
    fs.mkdirSync(path.join(other, 'aaa'));
    fs.mkdirSync(path.join(other, 'zzz'));
    fs.writeFileSync(path.join(other, 'aaa', 'a.js'), 'export default {};\n');
    fs.writeFileSync(path.join(other, 'aaa', 'a.py'), 'from base.spider import Spider\n');
    fs.writeFileSync(path.join(other, 'zzz', 'a-py-2.js'), 'export default {};\n');
    run('bundle', other, '--recursive');
    const recursive = JSON.parse(fs.readFileSync(path.join(other, 'tvbox.json'), 'utf8'));
    assert.deepEqual(recursive.sites.map(s => s.key), ['a', 'a-py-2', 'a-py-2-js-2']);
    assert.equal(new Set(recursive.sites.map(s => s.key)).size, recursive.sites.length);
});

test('a bundled .mjs spider runs as JavaScript, not as a JAR', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-bundle-mjs-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'one.mjs'), 'export default { home: () => JSON.stringify({ class: [{ type_id: "1", type_name: "Films" }], list: [] }) };\n');
    run('bundle', folder);
    const subscription = path.join(folder, 'tvbox.json');
    assert.equal(JSON.parse(run('sites', subscription, '--json'))[0].runtime, 'javascript');
    assert.match(run('lint', subscription), /no problems/);
    // From the subscription, and as a file on its own.
    for (const input of [[subscription, 'one'], [path.join(folder, 'one.mjs')]]) {
        assert.equal(JSON.parse(run('run', ...input, 'home', '--raw', '--sandbox', 'off')).class[0].type_name, 'Films');
    }
});
