import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { rebaseSubscription } from '../src/rebase.mjs';
import { extString, pluginURL, scriptURL, spiderURL } from '../src/subscription.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const run = (...args) => {
    const result = spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });
    assert.equal(result.status, 0, result.stderr);
    return result;
};
const sum = '0123456789abcdef0123456789abcdef';
const config = () => ({
    spider: `./libs/spider.jar;md5;${sum}`,
    sites: [
        { key: 'jar', type: 3, api: 'csp_Demo', ext: 'user=alice;pass=a.b' },
        { key: 'own', type: 3, api: 'csp_Own', jar: `own.jar;md5;${sum}`, ext: { site: './rules/own.json', list: ['./a.txt', { deep: './b.txt' }], note: 'plain' } },
        { key: 'js', type: 3, api: 'one.js', ext: 'rule.js' },
        { key: 'query', type: 3, api: './one.js?v=2', ext: './rule.js?type=1#top' },
        { key: 'py', type: 3, api: 'py_old', ext: 'old.py' },
        { key: 'cms', type: 1, api: 'https://example.test/api.php/provide/vod' },
    ],
    lives: [{ name: 'Live', url: './live.txt' }, { name: 'Web', url: 'https://example.test/live.m3u' }, { group: 'redirect', channels: [] }],
});

function fixture(t) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-rebase-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'one.js'), 'export default {};\n');
    const sub = path.join(folder, 'tvbox.json');
    fs.writeFileSync(sub, JSON.stringify(config(), null, 2) + '\n');
    return { folder, sub };
}

// What each source loads, as the app resolves it against the subscription's own address.
function targets(config, origin) {
    const site = key => config.sites.find(s => s.key === key);
    return {
        spider: spiderURL(config, origin).href, jar: pluginURL(site('own'), origin).href, api: scriptURL(site('js'), origin).href, rule: extString(site('js'), origin),
        query: [scriptURL(site('query'), origin).href, extString(site('query'), origin)], py: scriptURL(site('py'), origin).href,
        nested: JSON.parse(extString(site('own'), origin)), live: new URL(config.lives[0].url, origin).href,
    };
}

test('a copy in another folder still loads the same files', t => {
    const { folder } = fixture(t);
    const origin = pathToFileURL(path.join(folder, 'tvbox.json')), directory = path.join(folder, 'share', 'out');
    const copy = rebaseSubscription(config(), origin, directory);
    assert.deepEqual(targets(copy, pathToFileURL(path.join(directory, 'copy.json'))), targets(config(), origin));
    assert.equal(copy.spider, `../../libs/spider.jar;md5;${sum}`, 'the checksum stays apart from the address');
    assert.equal(copy.sites[1].jar, `../../own.jar;md5;${sum}`);
    assert.equal(copy.sites[3].api, '../../one.js?v=2');
});

test('settings, class names and absolute addresses are not touched', t => {
    const { folder } = fixture(t);
    const copy = rebaseSubscription(config(), pathToFileURL(path.join(folder, 'tvbox.json')), path.join(folder, 'out'));
    assert.equal(copy.sites[0].api, 'csp_Demo');
    assert.equal(copy.sites[0].ext, 'user=alice;pass=a.b');
    assert.equal(copy.sites[1].ext.note, 'plain');
    assert.equal(copy.sites[4].api, 'py_old');
    assert.equal(copy.sites[5].api, 'https://example.test/api.php/provide/vod');
    assert.equal(copy.lives[1].url, 'https://example.test/live.m3u');
    // A value that can't be read as an address must not stop the command.
    const odd = rebaseSubscription({ sites: [{ key: 'odd', type: 3, api: './%ZZ.js' }, { key: 'none', type: 3 }] }, pathToFileURL(path.join(folder, 'tvbox.json')), path.join(folder, 'out'));
    assert.equal(odd.sites[0].api, './%ZZ.js');
});

test('a copy of a subscription from the web points back at its server', () => {
    const origin = new URL('https://example.test/box/tvbox.json');
    const copy = rebaseSubscription(config(), origin, os.tmpdir());
    assert.deepEqual(targets(copy, pathToFileURL(path.join(os.tmpdir(), 'copy.json'))), targets(config(), origin));
    assert.equal(copy.spider, `https://example.test/box/libs/spider.jar;md5;${sum}`);
    assert.equal(copy.sites[0].ext, 'user=alice;pass=a.b');
});

test('yingxia ext beside the original changes only the ext it was asked to', t => {
    const { folder, sub } = fixture(t);
    run('ext', sub, '--set', 'jar=new');
    const expected = config();
    expected.sites[0].ext = 'new';
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(folder, 'tvbox.ext.json'), 'utf8')), expected);
});

test('yingxia encrypt --subscription keeps the addresses it leaves alone working from another folder', t => {
    const { folder, sub } = fixture(t);
    fs.writeFileSync(path.join(folder, 'old.py'), 'from base.spider import Spider\n');
    const output = path.join(folder, 'share', 'private.json');
    run('encrypt', '--subscription', sub, '-o', output, '--out-dir', path.join(folder, 'share', 'scripts'), '--key', 'dev');
    const copy = JSON.parse(fs.readFileSync(output, 'utf8')), origin = pathToFileURL(output);
    const before = targets(config(), pathToFileURL(sub));
    assert.equal(spiderURL(copy, origin).href, before.spider);
    assert.equal(pluginURL(copy.sites[1], origin).href, before.jar);
    assert.equal(extString(copy.sites[2], origin), before.rule);
    assert.equal(new URL(copy.lives[0].url, origin).href, before.live);
    assert.equal(copy.sites[2].api, './scripts/one.yxjs', 'a sealed script is already relative to the copy');
    assert.equal(copy.sites[4].api, './scripts/old.yxpy');
    assert.equal(copy.sites[4].ext, undefined);
});
