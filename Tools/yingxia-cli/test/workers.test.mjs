import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import { createServer } from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

async function run(args) {
    const child = spawn(process.execPath, [cli, 'check', ...args], { timeout: 10000 });
    let stdout = '', stderr = '';
    child.stdout.on('data', data => { stdout += data; });
    child.stderr.on('data', data => { stderr += data; });
    const code = await new Promise((resolve, reject) => {
        child.once('error', reject);
        child.once('close', resolve);
    });
    return { code, stdout, stderr };
}

test('check rejects invalid worker counts without writing incomplete results', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-workers-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const input = path.join(folder, 'tvbox.json'), output = path.join(folder, 'output');
    fs.writeFileSync(input, JSON.stringify({ sites: [{ key: 'fixture', type: 1, api: 'http://127.0.0.1:1/api' }] }));
    for (const value of ['oops', 'NaN', 'Infinity', '', '0', '-1', '1.5', '9007199254740992']) {
        await t.test(JSON.stringify(value), async () => {
            const result = await run([input, `--workers=${value}`, '--json', '--output', output]);
            assert.equal(result.code, 1);
            assert.match(result.stderr, /--workers must be a positive safe integer/);
            assert.equal(result.stdout, '');
            assert.equal(fs.existsSync(output), false);
        });
    }
});

async function subscription(t, keys) {
    let base;
    const server = createServer((request, response) => {
        const url = new URL(request.url, base);
        response.setHeader('Content-Type', 'application/json');
        if (url.pathname === '/tvbox.json') response.end(JSON.stringify({ sites: keys.map(key => ({
            key, name: key, type: 1, api: `${base}/api/${key}`, searchable: 0,
        })) }));
        else if (url.pathname.startsWith('/api/')) {
            const video = { vod_id: url.pathname, vod_name: url.pathname };
            if (url.searchParams.has('ids')) Object.assign(video, { vod_play_from: 'line', vod_play_url: `Episode 1$${base}/media.m3u8` });
            response.end(JSON.stringify({ list: [video] }));
        } else if (url.pathname === '/media.m3u8') response.end('#EXTM3U\n#EXT-X-ENDLIST\n');
        else response.writeHead(404).end();
    });
    t.after(async () => {
        server.closeAllConnections();
        await new Promise(resolve => server.close(resolve));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    base = `http://127.0.0.1:${server.address().port}`;
    return `${base}/tvbox.json`;
}

test('check rejects an unknown --site even when another key matches', async t => {
    const input = await subscription(t, ['first', 'second']);
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sites-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const output = path.join(folder, 'output');
    const result = await run([input, '--site', 'first', '--site', 'seocnd', '--json', '--output', output]);
    assert.equal(result.code, 1);
    assert.match(result.stderr, /--site.*seocnd/);
    assert.equal(result.stdout, '');
    assert.equal(fs.existsSync(output), false);
});

test('check allows other filters to narrow known --site keys', async t => {
    const input = await subscription(t, ['first', 'second']);
    const result = await run([input, '--site', 'first', '--site', 'second', '--only', 'second', '--runtime', 'api', '--json']);
    assert.equal(result.code, 0, result.stderr);
    assert.deepEqual(JSON.parse(result.stdout).map(record => record.key), ['second']);
});

test('check completes every source with default, serial and larger worker counts', async t => {
    const keys = ['first', 'second', 'third'];
    const input = await subscription(t, keys);
    for (const value of [undefined, '1', '2', '1000']) {
        await t.test(value ?? 'default', async () => {
            const result = await run([input, '--json', ...(value ? ['--workers', value] : [])]);
            assert.equal(result.code, 0, result.stderr);
            const records = JSON.parse(result.stdout);
            assert.deepEqual(records.map(record => record.key), keys);
            assert.ok(records.every(record => record.ok === true));
        });
    }
});

test('check accepts --jobs as an alias for --workers', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-jobs-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const input = path.join(folder, 'tvbox.json');
    fs.writeFileSync(input, JSON.stringify({ sites: [{ key: 'fixture', type: 1, api: 'http://127.0.0.1:1/api' }] }));
    const invalid = await run([input, '--jobs=0', '--json']);
    assert.equal(invalid.code, 1);
    assert.match(invalid.stderr, /--workers must be a positive safe integer/);
    const valid = await run([input, '--jobs', '2', '--json']);
    assert.doesNotMatch(valid.stderr, /unknown option/);
    assert.equal(JSON.parse(valid.stdout).length, 1);
});
