import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createServer } from 'node:http';
import { execFile, execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { DEV_PRIVATE_KEY, header, open, seal } from '../src/private-script.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const run = promisify(execFile);
const python = 'from base.spider import Spider\nNAME = "批量"\n';
const javascript = 'export default { home() { return "ok"; } };\n';

function write(folder, name, text) {
    fs.writeFileSync(path.join(folder, name), text);
    return text;
}

test('yingxia encrypt --subscription seals every spider and rewrites the subscription', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sub-encrypt-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const remoteJs = 'export default { home() { return "remote"; } };\n';
    const server = createServer((request, response) => {
        response.setHeader('Content-Type', 'application/javascript');
        response.end(request.url === '/plain.js' ? remoteJs : remoteJs);
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => server.close());
    const base = `http://127.0.0.1:${server.address().port}`;

    write(folder, 'one.py', python);
    write(folder, 'two.js', javascript);
    write(folder, 'three.py', python);
    write(folder, 'sealed.yxjs', seal(javascript, { language: 'js', keyId: 'dev' }));
    const config = {
        sites: [
            { key: 'py', name: 'Python', type: 3, api: './one.py' },
            { key: 'js', name: 'JavaScript', type: 3, api: './two.js' },
            { key: 'legacy', name: 'Legacy Python', type: 3, api: 'py_legacy', ext: './three.py' },
            { key: 'native', name: 'Native', type: 1, api: 'https://example.test/list.json' },
            { key: 'sealed', name: 'Already private', type: 3, api: './sealed.yxjs' },
            { key: 'remote', name: 'Remote', type: 3, api: `${base}/plain.js` },
            { key: 'suffixless', name: 'No suffix', type: 3, api: `${base}/spider` },
        ],
    };
    const sub = path.join(folder, 'sources.json');
    fs.writeFileSync(sub, JSON.stringify(config, null, 2) + '\n');
    const output = path.join(folder, 'private.json'), outDir = path.join(folder, 'sealed');
    // Async: the HTTP server below lives in this process, so a synchronous child would block its own answers.
    const { stdout: log, stderr } = await run(process.execPath, [cli, 'encrypt', '--subscription', sub, '-o', output, '--out-dir', outDir, '--key', 'dev']);

    const result = JSON.parse(fs.readFileSync(output, 'utf8')).sites;
    assert.equal(result.find(s => s.key === 'py').api, './sealed/one.yxpy');
    assert.equal(result.find(s => s.key === 'js').api, './sealed/two.yxjs');
    const legacy = result.find(s => s.key === 'legacy');
    assert.equal(legacy.api, './sealed/three.yxpy');
    assert.equal(legacy.ext, undefined, 'a py_ script no longer needs ext once api is a .yxpy');
    assert.equal(result.find(s => s.key === 'native').api, config.sites[3].api, 'native sources stay untouched');
    assert.equal(result.find(s => s.key === 'sealed').api, './sealed.yxjs', 'already-private sources stay untouched');
    assert.equal(result.find(s => s.key === 'remote').api, './sealed/plain.yxjs');
    assert.equal(result.find(s => s.key === 'suffixless').api, `${base}/spider`, 'an unknown suffix stays a JAR source');
    assert.match(log, /4 private scripts · key dev/);
    assert.match(stderr, /skipped 1 source\(s\).*suffixless/);

    const opened = name => open(fs.readFileSync(path.join(outDir, name), 'utf8'), DEV_PRIVATE_KEY);
    assert.deepEqual(header(fs.readFileSync(path.join(outDir, 'one.yxpy'), 'utf8')), { language: 'py', keyId: 'dev' });
    assert.deepEqual(header(fs.readFileSync(path.join(outDir, 'two.yxjs'), 'utf8')), { language: 'js', keyId: 'dev' });
    assert.equal(opened('one.yxpy'), python);
    assert.equal(opened('two.yxjs'), javascript);
    assert.equal(opened('three.yxpy'), python);
    assert.equal(opened('plain.yxjs'), remoteJs);
    assert.equal(fs.readFileSync(path.join(folder, 'one.py'), 'utf8'), python, 'the plain source stays');
});

test('same-named sources get different private files, and a subscription with no spiders is rejected', t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sub-collision-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.mkdirSync(path.join(folder, 'a'));
    fs.mkdirSync(path.join(folder, 'b'));
    fs.writeFileSync(path.join(folder, 'a', 'same.js'), javascript);
    fs.writeFileSync(path.join(folder, 'b', 'same.js'), javascript);
    const sub = path.join(folder, 'clash.json');
    fs.writeFileSync(sub, JSON.stringify({ sites: [
        { key: 'one', type: 3, api: './a/same.js' },
        { key: 'two', type: 3, api: './b/same.js' },
    ] }));
    const output = path.join(folder, 'clash.private.json');
    execFileSync(process.execPath, [cli, 'encrypt', '-s', sub, '-o', output], { stdio: 'pipe' });
    const sites = JSON.parse(fs.readFileSync(output, 'utf8')).sites;
    assert.deepEqual(sites.map(s => s.api), ['./same.yxjs', './same-2.yxjs']);
    assert.ok(fs.existsSync(path.join(folder, 'same.yxjs')));
    assert.ok(fs.existsSync(path.join(folder, 'same-2.yxjs')));

    const native = path.join(folder, 'native.json');
    fs.writeFileSync(native, JSON.stringify({ sites: [{ key: 'n', type: 1, api: 'https://example.test/x' }] }));
    const failed = spawnSync(process.execPath, [cli, 'encrypt', '--subscription', native], { encoding: 'utf8' });
    assert.notEqual(failed.status, 0);
    assert.match(failed.stderr, /no Python or JavaScript sources/);
    assert.equal(fs.existsSync(path.join(folder, 'native.private.json')), false, 'no misleading subscription is written');
});

test('yingxia encrypt --subscription leaves Venera comic sources unchanged', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sub-encrypt-comic-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    write(folder, 'comic.js', 'class Demo extends ComicSource { name = "demo"; }\n');
    write(folder, 'plain.js', javascript);
    const config = {
        sites: [
            { key: 'comic', name: 'Comic', type: 3, api: './comic.js' },
            { key: 'js', name: 'JavaScript', type: 3, api: './plain.js' },
        ],
    };
    const sub = path.join(folder, 'sources.json');
    fs.writeFileSync(sub, JSON.stringify(config, null, 2) + '\n');
    const output = path.join(folder, 'private.json'), outDir = path.join(folder, 'sealed');
    await run(process.execPath, [cli, 'encrypt', '--subscription', sub, '-o', output, '--out-dir', outDir, '--key', 'dev']);
    const result = JSON.parse(fs.readFileSync(output, 'utf8')).sites;
    assert.equal(result.find(s => s.key === 'comic').api, './comic.js');
    assert.equal(result.find(s => s.key === 'js').api, './sealed/plain.yxjs');
    assert.ok(!fs.existsSync(path.join(outDir, 'comic.yxjs')));
});

test('yingxia encrypt --subscription leaves bare class-name sources unchanged', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sub-encrypt-class-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    write(folder, 'plain.js', javascript);
    const config = {
        sites: [
            { key: 'jar', name: 'JAR class', type: 3, api: 'csp_Demo' },
            { key: 'js', name: 'JavaScript', type: 3, api: './plain.js' },
        ],
    };
    const sub = path.join(folder, 'sources.json');
    fs.writeFileSync(sub, JSON.stringify(config, null, 2) + '\n');
    const output = path.join(folder, 'private.json'), outDir = path.join(folder, 'sealed');
    await run(process.execPath, [cli, 'encrypt', '--subscription', sub, '-o', output, '--out-dir', outDir, '--key', 'dev']);
    const result = JSON.parse(fs.readFileSync(output, 'utf8')).sites;
    assert.equal(result.find(s => s.key === 'jar').api, 'csp_Demo');
    assert.equal(result.find(s => s.key === 'js').api, './sealed/plain.yxjs');
});

test('yingxia encrypt --subscription skips a malformed-percent address instead of aborting', async t => {
    // A bad percent escape (./bad%ZZ.js) survives URL parsing but decodeURIComponent throws on it.
    // It must be skipped like any other non-script source, not abort the whole run and leave no output.
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sub-encrypt-badpct-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    write(folder, 'plain.js', javascript);
    const badApi = './bad%ZZ.js';
    const sub = path.join(folder, 'sources.json');
    fs.writeFileSync(sub, JSON.stringify({ sites: [
        { key: 'bad', name: 'Bad escape', type: 3, api: badApi },
        { key: 'good', name: 'Good', type: 3, api: './plain.js' },
    ] }, null, 2));
    const output = path.join(folder, 'private.json');
    const { stdout } = await run(process.execPath, [cli, 'encrypt', '-s', sub, '-o', output, '--key', 'dev']);
    const result = JSON.parse(fs.readFileSync(output, 'utf8')).sites;
    assert.equal(result.find(s => s.key === 'bad').api, badApi, 'the malformed source stays untouched');
    assert.equal(result.find(s => s.key === 'good').api, './plain.yxjs', 'the healthy source is still sealed');
    assert.equal(header(fs.readFileSync(path.join(folder, 'plain.yxjs'), 'utf8')).keyId, 'dev');
    assert.match(stdout, /1 private script · key dev/);
});
