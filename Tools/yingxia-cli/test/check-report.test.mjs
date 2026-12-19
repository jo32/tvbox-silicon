import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import { createServer } from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

// One source plays through to media; the other fails at home. Both are plain type 1 CMS APIs so no runtimes
// are needed, keeping this a fast test of the report shape rather than of spider execution.
async function fixture(t) {
    let base;
    const server = createServer((request, response) => {
        const url = new URL(request.url, base);
        if (url.pathname === '/sub.json') {
            response.setHeader('Content-Type', 'application/json');
            response.end(JSON.stringify({ sites: [
                { key: 'good', name: 'Good', type: 1, api: `${base}/api/good`, searchable: 0 },
                { key: 'bad', name: 'Bad', type: 1, api: `${base}/api/bad`, searchable: 0 },
            ] }));
        } else if (url.pathname === '/api/bad') {
            response.setHeader('Content-Type', 'application/json');
            response.end(JSON.stringify({ list: [] }));
        } else if (url.pathname.startsWith('/api/')) {
            const video = { vod_id: 'video-1', vod_name: 'Video' };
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
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    base = `http://127.0.0.1:${server.address().port}`;
    t.after(async () => { server.closeAllConnections(); await new Promise(resolve => server.close(resolve)); });
    return `${base}/sub.json`;
}

function check(sub, ...args) {
    return new Promise((resolve, reject) => {
        const child = spawn(process.execPath, [cli, 'check', sub, ...args]);
        let stdout = '', stderr = '';
        child.stdout.on('data', d => stdout += d);
        child.stderr.on('data', d => stderr += d);
        child.once('error', reject);
        child.once('close', code => resolve({ code, stdout, stderr }));
    });
}

test('check --json adds an explicit verdict and stage to each row', async t => {
    const sub = await fixture(t);
    const { code, stdout } = await check(sub, '--json');
    assert.equal(code, 1, 'one source fails');
    const rows = JSON.parse(stdout);
    assert.equal(rows.length, 2);
    const good = rows.find(r => r.key === 'good'), bad = rows.find(r => r.key === 'bad');
    assert.equal(good.verdict, 'PASS');
    assert.equal(good.stage, null);
    assert.equal(good.ok, true, 'the original fields stay');
    assert.equal(bad.verdict, 'FAIL');
    assert.ok(bad.stage, 'a failed row names the stage it stopped at');
    assert.equal(bad.ok, false);
    assert.ok(typeof bad.seconds === 'number');
});

test('check --summary reports counts, failed stages and exit code', async t => {
    const sub = await fixture(t);
    const { code, stdout } = await check(sub, '--summary');
    assert.equal(code, 1);
    const { summary } = JSON.parse(stdout);
    assert.equal(summary.total, 2);
    assert.equal(summary.passed, 1);
    assert.equal(summary.failed, 1);
    assert.equal(summary.partial, 0);
    assert.equal(summary.exitCode, 1);
    assert.equal(summary.searchFailed, 0);
    assert.ok(summary.failedStages && Object.keys(summary.failedStages).length >= 1);
    assert.ok(typeof summary.seconds === 'number');
    assert.equal(JSON.parse(stdout).results, undefined, '--summary alone prints no per-source rows');
});

test('check --summary --json wraps summary and rows together', async t => {
    const sub = await fixture(t);
    const { stdout } = await check(sub, '--summary', '--json');
    const report = JSON.parse(stdout);
    assert.ok(report.summary);
    assert.equal(report.results.length, 2);
    assert.ok(report.results.every(r => ['PASS', 'FAIL', 'SNIF'].includes(r.verdict)));
});

test('check --output results.json matches --json rows', async t => {
    const sub = await fixture(t);
    const output = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-check-report-'));
    t.after(() => fs.rmSync(output, { recursive: true, force: true }));
    const { stdout } = await check(sub, '--json', '--output', output);
    const rows = JSON.parse(stdout);
    const saved = JSON.parse(fs.readFileSync(path.join(output, 'results.json'), 'utf8'));
    assert.deepEqual(saved, rows, 'the saved report carries the same verdict/stage fields');
});

test('check --output refuses to replace a different subscription.json', async t => {
    const sub = await fixture(t);
    const output = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-check-report-'));
    t.after(() => fs.rmSync(output, { recursive: true, force: true }));
    const precious = '{"sites":[],"note":"precious original"}';
    fs.writeFileSync(path.join(output, 'subscription.json'), precious);
    const refused = await check(sub, '--output', output);
    assert.notEqual(refused.code, 0);
    assert.match(refused.stderr + refused.stdout, /already exists and is not this subscription/);
    assert.equal(fs.readFileSync(path.join(output, 'subscription.json'), 'utf8'), precious, 'the original file is untouched');
    // An earlier evidence folder (results.json present) can be rerun into.
    fs.writeFileSync(path.join(output, 'results.json'), '[]');
    const rerun = await check(sub, '--json', '--output', output);
    assert.equal(JSON.parse(rerun.stdout).length, 2);
});
