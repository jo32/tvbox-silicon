// Venera comic sources on the app's QuickJS helper (#4703). Skipped when the helper is not built.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { checkComicSource } from '../src/comic.mjs';
import { lintScript } from '../src/commands/lint.mjs';
import { kindOf } from '../src/subscription.mjs';
import { VeneraCaller } from '../src/device/venera.mjs';

const fixture = path.join(import.meta.dirname, 'fixtures', 'demo-comic.js');
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==', 'base64');
const skip = !helperPath() && 'yx-tvscript not built';

async function withSource(code, work) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-comic-'));
    try {
        fs.writeFileSync(path.join(dir, 'tvbox.json'), JSON.stringify({ sites: [{ key: 'comic', name: 'comic', type: 3, api: './comic.js' }] }));
        fs.writeFileSync(path.join(dir, 'comic.js'), code);
        const sub = await openSubscription(path.join(dir, 'tvbox.json'));
        return await work(sub, sub.config.sites[0]);
    } finally { fs.rmSync(dir, { recursive: true, force: true }); }
}

test('a Venera source is detected before it is run as a TVBox spider', async () => {
    await withSource(fs.readFileSync(fixture, 'utf8'), async (sub, site) => {
        // check() calls sniffSites; import it here to avoid the helper dependency.
        const { sniffSites } = await import('../src/subscription.mjs');
        await sniffSites([site], sub.origin);
        assert.equal(kindOf(site), 'comic');
    });
});

test('lint rejects ESM in a Venera source, which the app evals', () => {
    const findings = lintScript('comic', 'export default class X extends ComicSource {}');
    assert.ok(findings.some(f => /export is not allowed/.test(f.message)));
});

test('check walks a comic source through its first image', { skip }, async () => {
    const image = http.createServer((request, response) => {
        response.writeHead(200, { 'content-type': 'image/png', 'content-length': png.length });
        response.end(png);
    });
    await new Promise(resolve => image.listen(0, '127.0.0.1', resolve));
    const url = `http://127.0.0.1:${image.address().port}/page.png`;
    try {
        const code = fs.readFileSync(fixture, 'utf8').replace('__IMAGE_URL__', url);
        await withSource(code, async (sub, site) => {
            const record = await checkComicSource(site, { origin: sub.origin, device: 'iphone' });
            assert.equal(record.ok, true, JSON.stringify(record));
            assert.equal(record.kind, 'comic');
            for (const stage of ['load', 'explore', 'category', 'info', 'ep', 'settings']) assert.equal(record.stages[stage].ok, true, stage);
            assert.match(record.media, /image\/png/);
        });
    } finally { image.close(); }
});

test('check reports a clear load failure when the source uses ESM export', { skip }, async () => {
    await withSource(fs.readFileSync(fixture, 'utf8') + '\nexport default 1;', async (sub, site) => {
        const record = await checkComicSource(site, { origin: sub.origin, device: 'iphone' });
        assert.equal(record.ok, false);
        assert.equal(record.failed, 'load');
        assert.match(record.error, /\[load\]/);
    });
});

test('run call keeps its first argument', async () => {
    const caller = new VeneraCaller({ site: { key: 'comic' }, origin: new URL('file:///') });
    caller.started = true;
    const seen = [];
    caller.invoke = async expression => { seen.push(expression); return null; };
    // As `run.mjs` hands it over: the path split off, the arguments the call's own.
    await caller.call({ method: 'call', sourcePath: 'comic.loadInfo', args: ['c1', 2] });
    assert.match(seen[0], /comic\.loadInfo/);
    assert.match(seen[0], /\["c1",2\]/);
    // A caller that still packs the path into args[0] keeps working.
    await caller.call({ method: 'call', args: ['comic.loadInfo', 'c1'] });
    assert.match(seen[1], /\["c1"\]/);
});
