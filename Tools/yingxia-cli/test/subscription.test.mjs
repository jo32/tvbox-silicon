import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { createServer } from 'node:http';
import { runtimeOf, kindOf, extString, scriptURL, pluginURL, stableJSON, sniffRuntime, sniffSites, possibleKinds, SNIFF_BYTES, loadSubscription, selectSites, findSite } from '../src/subscription.mjs';

const origin = new URL('https://example.com/sub/tvbox.json');

test('Site.runtime routing', () => {
    assert.equal(runtimeOf({ type: 1, api: 'https://x/api.php' }), 'api');
    assert.equal(runtimeOf({ type: 3, api: './a.js' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './a.js?x=1' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './a.mjs' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './A.MJS?x=1' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './a.py' }), 'python');
    assert.equal(runtimeOf({ type: 3, api: 'py_demo', ext: './demo.py' }), 'python');
    assert.equal(runtimeOf({ type: 3, api: 'csp_Demo' }), 'jar');
    assert.equal(kindOf({ type: 3, api: './b.js', catPawOpen: '/spider/a/3' }), 'catpaw');
    assert.equal(runtimeOf({ type: 2, api: 'x' }), 'unsupported');
    assert.equal(runtimeOf({ type: 3, api: ' ' }), 'unsupported');
});

test('addresses resolve against the subscription', () => {
    assert.equal(scriptURL({ type: 3, api: './a.js' }, origin).href, 'https://example.com/sub/a.js');
    assert.equal(scriptURL({ type: 3, api: 'py_x', ext: '../x.py' }, origin).href, 'https://example.com/x.py');
    assert.equal(pluginURL({ jar: './s.jar;md5;abc' }, origin).href, 'https://example.com/sub/s.jar');
});

test('ext: sorted JSON, relative rule paths, legacy py_', () => {
    assert.equal(stableJSON({ b: 1, a: { d: 2, c: [3] } }), '{"a":{"c":[3],"d":2},"b":1}');
    assert.equal(extString({ type: 3, api: './a.js', ext: './rule.js' }, origin), 'https://example.com/sub/rule.js');
    // A bare relative ext means the same as the "./" form, as in the app, wherever the script lives.
    assert.equal(extString({ type: 3, api: './js/a.js', ext: 'rule.js' }, origin), 'https://example.com/sub/rule.js');
    assert.equal(extString({ type: 3, api: 'https://cdn.example/lib/a.js', ext: 'rule.js' }, origin), 'https://example.com/sub/rule.js');
    assert.equal(extString({ type: 3, api: 'py_x', ext: './x.py' }, origin), '');
    assert.equal(extString({ type: 3, api: './a.py', ext: { z: 1, a: 2 } }, origin), '{"a":2,"z":1}');
});

test('Python sniffing', () => {
    assert.equal(sniffRuntime(Buffer.from('import json\nfrom base.spider import Spider\n')), 'python');
    assert.equal(sniffRuntime(Buffer.from('PK\x03\x04')), null);
});

// The app reads subscription JSON tolerantly (Models.swift): a string type parses, bad sites
// entries drop one by one, and a lives-only subscription imports. The CLI reads it the same way.
test('subscription JSON tolerance matches the app', async () => {
    assert.equal(runtimeOf({ type: '3', api: './a.py' }), 'python');
    assert.equal(runtimeOf({ type: '1', api: 'https://x/api.php' }), 'api');
    const mixed = { sites: [null, 'junk', { key: 'a', type: 3, api: './a.py' }, { key: 'b', type: 1, api: 'https://x/api.php' }] };
    assert.deepEqual(selectSites(mixed, { runtimes: ['python'] }).map(site => site.key), ['a']);
    assert.equal(findSite(mixed, 'b').key, 'b');

    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-sub-'));
    const write = (name, config) => {
        const file = path.join(dir, name);
        fs.writeFileSync(file, JSON.stringify(config));
        return pathToFileURL(file).href;
    };
    const loaded = await loadSubscription(write('mixed.json', {
        sites: [null, { key: 123, name: 'A', type: '3', api: './a.py' }],
    }));
    assert.deepEqual(loaded.config.sites.map(site => [site.key, site.type]), [['123', 3]]);
    const livesOnly = await loadSubscription(write('lives.json', {
        lives: [{ name: 'Live', url: 'https://example.com/live.m3u' }],
        urls: [{ name: 'other', url: 'https://example.com/other.json' }],
    }));
    assert.deepEqual(livesOnly.config.sites, []);
    await assert.rejects(
        loadSubscription(write('directory.json', { urls: [{ name: 'other', url: 'https://example.com/other.json' }] })),
        /lists subscriptions/);
});

test('an omitted source selects only a one-site subscription', () => {
    const keyless = { name: 'Keyless', type: 3, api: './other.js' };
    const nameless = { key: 'nameless', type: 3, api: './nameless.js' };
    const named = { key: 'demo', name: 'Demo Source', type: 3, api: './demo.js' };
    // Entries missing fields stay in a subscription for lint to report. Neither a missing key
    // nor a missing name is a match for an omitted argument, even when only one source is valid.
    for (const sites of [[keyless, named], [nameless, named], [named, keyless], [named, nameless]]) {
        assert.equal(findSite({ sites }, undefined), undefined);
        assert.equal(findSite({ sites }, null), undefined);
        assert.equal(findSite({ sites }, ''), undefined);
    }
    assert.equal(findSite({ sites: [] }), undefined);
    assert.equal(findSite({ sites: [null, named] }), named);
    const config = { sites: [keyless, nameless, named] };
    assert.equal(findSite(config, 'demo'), named);
    assert.equal(findSite(config, 'Demo Source'), named);
    assert.equal(findSite(config, 'DEMO'), named);
    assert.equal(findSite(config, 'Keyless'), keyless);
    assert.equal(findSite(config, 'does-not-exist'), undefined);
});

test('a single spider at its own address wraps as a one-site subscription', async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-single-'));
    const file = path.join(dir, 'comicbox.js');
    fs.writeFileSync(file, 'class ComicBox extends ComicSource {}');
    const loaded = await loadSubscription(pathToFileURL(file).href);
    assert.equal(loaded.config.sites.length, 1);
    assert.equal(loaded.config.sites[0].key, 'comicbox');
    assert.equal(loaded.config.sites[0].api, pathToFileURL(file).href);
    // A subscription document at a .js address still loads as a subscription.
    const doc = path.join(dir, 'sub.js');
    fs.writeFileSync(doc, JSON.stringify({ sites: [{ key: 'a', type: 1, api: 'https://x/api' }] }));
    const asSub = await loadSubscription(pathToFileURL(doc).href);
    assert.deepEqual(asSub.config.sites.map(site => site.key), ['a']);
});

test('a single spider with a malformed percent in its name still wraps, keeping the raw id', async t => {
    // `/a%ZZ.js` survives `new URL` but makes decodeURIComponent throw. The fallback must not
    // replace the useful error with a bare "URI malformed": keep the raw segment as the key.
    const server = createServer((request, response) => {
        response.setHeader('Content-Type', 'application/javascript');
        response.end('class X extends Spider {}');
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => server.closeAllConnections?.() ?? server.close());
    const base = `http://127.0.0.1:${server.address().port}`;
    const loaded = await loadSubscription(`${base}/a%ZZ.js`);
    assert.equal(loaded.config.sites.length, 1);
    assert.equal(loaded.config.sites[0].key, 'a%ZZ');
    assert.equal(loaded.config.sites[0].api, `${base}/a%ZZ.js`);
});

test('sniffing fetches only a head, a few at a time, and a runtime filter can drop sites first', async t => {
    let inFlight = 0, widest = 0, served = 0;
    const server = createServer((request, response) => {
        inFlight++; widest = Math.max(widest, inFlight); served++;
        // A spider far bigger than the sniff head, its kind stated in the first line.
        const body = 'from base.spider import Spider\n' + '#'.repeat(SNIFF_BYTES * 4);
        setTimeout(() => { inFlight--; response.end(body); }, 20);
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    t.after(() => server.close());
    const base = `http://127.0.0.1:${server.address().port}`;
    const sites = Array.from({ length: 9 }, (_, i) => ({ key: `s${i}`, name: `s${i}`, type: 3, api: `${base}/spider${i}` }));
    await sniffSites(sites, new URL(base), { concurrency: 3 });
    assert.equal(served, 9);
    assert.ok(widest <= 3, `sniffed ${widest} at once`);
    assert.ok(sites.every(site => site.detectedRuntime === 'python'));
    // What --runtime python keeps before sniffing: jar/JavaScript-looking type 3s may be Python
    // inside; an api source never can, so nothing is fetched for it.
    assert.deepEqual(possibleKinds({ type: 3, api: 'https://x/spider' }), ['jar', 'python', 'comic', 'javascript']);
    assert.deepEqual(possibleKinds({ type: 1, api: 'https://x/api' }), ['api']);
    assert.deepEqual(possibleKinds({ type: 3, api: 'https://x/a.py' }), ['python']);
});
