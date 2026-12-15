import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { promisify } from 'node:util';
import fs from 'node:fs';
import { createServer } from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

test('check replaces a previous error and clears it when the same call succeeds', async t => {
    const output = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-check-retry-'));
    t.after(() => fs.rmSync(output, { recursive: true, force: true }));
    let status = 500;
    const server = createServer((request, response) => {
        if (status !== 200) return response.writeHead(status).end();
        if (request.url === '/media.m3u8') return response.end('#EXTM3U\n#EXT-X-ENDLIST\n');
        response.end(JSON.stringify({ list: [{ vod_id: '1', vod_name: 'Video', vod_play_from: 'line', vod_play_url: `Episode$${base}/media.m3u8` }] }));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => server.close());
    const base = `http://127.0.0.1:${server.address().port}`;
    const input = path.join(output, 'input.json');
    fs.writeFileSync(input, JSON.stringify({ sites: [{ key: 'demo', name: 'Demo', type: 1, api: `${base}/api`, searchable: 0 }] }));
    const run = () => promisify(execFile)(process.execPath, [cli, 'check', input, '--json', '--output', output], { timeout: 15000 });
    const folder = path.join(output, 'evidence', '1-demo');
    const error = path.join(folder, '1-home.error.txt');
    for (status of [500, 503]) {
        await assert.rejects(run(), { code: 1 });
        assert.match(fs.readFileSync(error, 'utf8'), new RegExp(`HTTP ${status}`));
    }
    const note = path.join(folder, 'notes.txt');
    fs.writeFileSync(note, 'keep');
    status = 200;
    const { stdout } = await run();
    assert.equal(JSON.parse(stdout)[0].ok, true);
    assert.equal(fs.existsSync(error), false);
    assert.equal(fs.readFileSync(note, 'utf8'), 'keep');
});

for (const [name, keys] of [
    ['Unicode keys with the same sanitized name', ['玩偶', '木偶']],
    ['punctuation keys with the same sanitized name', ['site/a', 'site?a']],
    ['dot directory names', ['.', '..']],
    ['ordinary distinct keys', ['first', 'second']],
    ['long keys', ['a'.repeat(255), 'b'.repeat(255)]],
    ['long keys with the same prefix', ['a'.repeat(254) + '1', 'a'.repeat(254) + '2']],
]) {
    test(`check keeps separate call evidence for ${name}`, { timeout: 20000 }, async t => {
        const output = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-check-evidence-'));
        t.after(() => fs.rmSync(output, { recursive: true, force: true }));
        let base;
        const server = createServer((request, response) => {
            const url = new URL(request.url, base);
            if (url.pathname === '/subscription.json') {
                response.setHeader('Content-Type', 'application/json');
                response.end(JSON.stringify({ sites: keys.map((key, index) => ({
                    key, name: key, type: 1, api: `${base}/api/${index}`, searchable: 0,
                })) }));
            } else if (url.pathname.startsWith('/api/')) {
                const id = url.pathname.split('/').at(-1);
                const video = { vod_id: `video-${id}`, vod_name: `Video ${id}` };
                if (url.searchParams.has('ids')) Object.assign(video, {
                    vod_play_from: 'line', vod_play_url: `Episode 1$${base}/media.m3u8`,
                });
                response.setHeader('Content-Type', 'application/json');
                response.end(JSON.stringify({ list: [video] }));
            } else if (url.pathname === '/media.m3u8') {
                response.setHeader('Content-Type', 'application/vnd.apple.mpegurl');
                response.end('#EXTM3U\n#EXT-X-ENDLIST\n');
            } else response.writeHead(404).end();
        });
        t.after(async () => {
            server.closeAllConnections();
            await new Promise(resolve => server.close(resolve));
        });
        await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
        base = `http://127.0.0.1:${server.address().port}`;

        const child = spawn(process.execPath, [cli, 'check', `${base}/subscription.json`, '--json', '--output', output], { timeout: 15000 });
        let stdout = '', stderr = '';
        child.stdout.on('data', data => { stdout += data; });
        child.stderr.on('data', data => { stderr += data; });
        const code = await new Promise((resolve, reject) => {
            child.once('error', reject);
            child.once('close', resolve);
        });
        assert.equal(code, 0, stderr);
        const results = JSON.parse(stdout);
        assert.deepEqual(results.map(result => result.key), keys);
        assert.ok(results.every(result => result.ok === true));
        assert.deepEqual(JSON.parse(fs.readFileSync(path.join(output, 'results.json'), 'utf8')), results);

        const evidence = path.join(output, 'evidence');
        const folders = fs.readdirSync(evidence, { withFileTypes: true }).filter(entry => entry.isDirectory());
        assert.equal(folders.length, keys.length, 'each checked source needs its own evidence directory');
        const ids = folders.map(folder => {
            const directory = path.join(evidence, folder.name);
            assert.deepEqual(fs.readdirSync(directory).sort(), [
                '1-home.log', '1-home.params.json', '2-detail.log', '2-detail.params.json',
            ]);
            return JSON.parse(fs.readFileSync(path.join(directory, '2-detail.params.json'), 'utf8')).ids;
        });
        assert.deepEqual(ids.sort(), ['video-0', 'video-1']);
    });
}
