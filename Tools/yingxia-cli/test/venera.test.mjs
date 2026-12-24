// Venera comic sources on the app's QuickJS helper (#4703). Skipped when the helper is not built.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { CALLS, VeneraCaller } from '../src/device/venera.mjs';
import { openSubscription } from '../src/local.mjs';
import { chapterIds, checkComicSource, exploreComics } from '../src/comic.mjs';
import { lintScript } from '../src/commands/lint.mjs';
import { kindOf } from '../src/subscription.mjs';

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

test('chapter ids are the keys, flat or grouped, as the app reads them', () => {
    assert.deepEqual(chapterIds({ e1: 'Chapter 1', e2: 'Chapter 2' }), ['e1', 'e2']);
    assert.deepEqual(chapterIds({ Volumes: { v1: 'Vol 1' }, Extras: { x1: 'Extra' } }), ['v1', 'x1']);
    for (const none of [null, undefined, {}, [], 'text']) assert.deepEqual(chapterIds(none), []);
});

// A page server that, like many comic sites, only answers with the Referer the source's onImageLoad adds.
async function withPages(work) {
    const server = http.createServer((request, response) => {
        if (request.headers.referer !== 'https://comic.example/') { response.writeHead(403).end('forbidden'); return; }
        if (request.url === '/sealed') { response.writeHead(200, { 'content-type': 'application/octet-stream' }).end(Buffer.from(png.map(byte => byte ^ 0x55))); return; }
        if (request.url === '/page.png') { response.writeHead(200, { 'content-type': 'image/png' }).end(png); return; }
        response.writeHead(404).end('gone');
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try { return await work(`http://127.0.0.1:${server.address().port}`); } finally { server.close(); }
}
const comicSource = ({ chapters, episode, pages, config = '' }) => `class RealComic extends ComicSource {
    name = "Real"
    key = "realcomic"
    version = "1.0.0"
    minAppVersion = "1.0.0"
    url = ""
    explore = [{ title: "Latest", type: "multiPartPage", load: () => [{ title: "New", comics: [{ id: "c1", title: "Comic One", cover: "" }] }] }]
    comic = {
        loadInfo: id => ({ title: "Comic One", chapters: ${chapters} }),
        loadEp: (comicId, epId) => { if (epId !== ${JSON.stringify(episode)}) throw new Error("no chapter " + epId); return ${pages} },
        onImageLoad: (url, comicId, epId) => ({ headers: { Referer: "https://comic.example/" }, ${config} })
    }
}`;
const checked = code => withSource(code, (sub, site) => checkComicSource(site, { origin: sub.origin, device: 'iphone' }));

for (const [shape, chapters, episode] of [
    ['an object', '{ "e1": "Chapter 1" }', 'e1'],
    ['a Map', 'new Map([["e1", "Chapter 1"]])', 'e1'],
    ['groups', '{ "Volumes": { "e1": "Vol 1" } }', 'e1'],
    ['a one-shot comic without chapters', 'null', null],
]) {
    test(`check opens the first chapter by its id: ${shape}`, { skip }, async () => {
        await withPages(async base => {
            const record = await checked(comicSource({ chapters, episode, pages: `{ images: ["${base}/page.png"] }` }));
            assert.equal(record.ok, true, JSON.stringify(record));
            assert.match(record.media, /image\/png/);
        });
    });
}

// Every explore page the app opens, each strict about its argument as the real ones are ("page is null").
const comics = '[{ id: "c1", title: "Comic One", cover: "" }]';
const first = 'if (page !== 1) throw new Error("page is " + page);';
for (const [shape, page] of [
    ['a numbered list', `type: "multiPageComicList", load: async page => { ${first} return { comics: ${comics}, maxPage: 3 } }`],
    ['a list without a type', `load: async page => { ${first} return { comics: ${comics}, maxPage: 3 } }`],
    ['a list that goes on from `next`', `type: "multiPageComicList", loadNext: async next => { if (next !== null) throw new Error("next is " + next); return { comics: ${comics}, next: "2" } }`],
    ['shelves by title', `type: "singlePageWithMultiPart", load: async () => ({ "Hot": ${comics}, "New": [] })`],
    ['shelves and loose comics', `type: "mixed", load: async page => { ${first} return { data: [{ title: "Hot", comics: [] }, ${comics}], maxPage: 1 } }`],
]) {
    test(`check opens an explore page as the app does: ${shape}`, { skip }, async () => {
        await withPages(async base => {
            const code = comicSource({ chapters: 'null', episode: null, pages: `{ images: ["${base}/page.png"] }` })
                .replace(/explore = \[.*\]$/m, () => `explore = [{ title: "Page", ${page} }]`);
            const record = await checked(code);
            assert.equal(record.ok, true, JSON.stringify(record));
            assert.equal(record.stages.explore.pages, 1);
        });
    });
}

test('explore comics come only from where the app reads them', () => {
    const list = [{ id: 'c1', title: 'One' }];
    assert.equal(exploreComics('multiPageComicList', { comics: list }).length, 1);
    assert.equal(exploreComics('multiPageComicList', { data: list }).length, 0);
    assert.equal(exploreComics('mixed', { data: [list, { title: 'Shelf', comics: [{ id: 'c2' }] }] }).length, 2);
    assert.equal(exploreComics('multiPartPage', [{ title: 'Shelf', comics: list }]).length, 1);
    for (const type of ['multiPageComicList', 'mixed', 'multiPartPage', 'singlePageWithMultiPart']) assert.deepEqual(exploreComics(type, null), []);
});

test('run explore asks for the first page, or the one given', () => {
    const info = { explore: [{ type: 'multiPageComicList', paged: true }, { type: 'multiPageComicList', paged: false }, { type: 'multiPartPage', paged: true }] };
    assert.deepEqual(CALLS.explore(info), { path: 'explore.0.load', args: [1] });
    assert.deepEqual(CALLS.explore(info, '0', '3'), { path: 'explore.0.load', args: [3] });
    assert.deepEqual(CALLS.explore(info, '1'), { path: 'explore.1.loadNext', args: [null] });
    assert.deepEqual(CALLS.explore(info, '1', 'abc'), { path: 'explore.1.loadNext', args: ['abc'] });
    assert.deepEqual(CALLS.explore(info, '2', '3'), { path: 'explore.2.load', args: [null] });
});

test('search and category keep a multi-select in its slot, as the app passes it', () => {
    // `load` reads option values by position (MangaOptionRows.defaults): dropping the multi-select
    // would hand its neighbour's value to it and shift every later option one slot early.
    const optionList = [
        { type: 'select', label: 'Sort', options: ['new-Newest', 'hot-Most-read'] },
        { type: 'multi-select', label: 'Tags', options: ['a-A', 'b-B', 'c-C'], default: ['b', 'gone'] },
        { type: 'select', label: 'Status', options: ['0-All', '1-Ended'], default: '1' },
    ];
    const expected = ['new', '["b"]', '1'];
    assert.deepEqual(CALLS.search({ search: { paged: true, optionList } }, 'kw'),
        { path: 'search.load', args: ['kw', expected, 1] });
    assert.deepEqual(CALLS.search({ search: { paged: false, optionList } }, 'kw'),
        { path: 'search.loadNext', args: ['kw', expected, null] });
    assert.deepEqual(CALLS.category({ categoryComics: { optionList } }, 'Action', '7'),
        { path: 'categoryComics.load', args: ['Action', '7', expected, 1] });
    // The other shapes a script writes a multi-select default in, and none at all.
    const only = defaultValue => CALLS.search({ search: { paged: true, optionList: [
        { type: 'multi-select', label: 'Tags', options: ['a-A', 'b-B'], default: defaultValue },
    ] } }, 'kw').args[1];
    assert.deepEqual(only('["a","b"]'), ['["a","b"]']);
    assert.deepEqual(only('a'), ['["a"]']);
    assert.deepEqual(only(null), ['[]']);
    assert.deepEqual(only('[not json'), ['[]']);
    // Rows with no choices still drop out, as MangaSourceInfo.options drops them in the app.
    assert.deepEqual(CALLS.search({ search: { paged: true, optionList: [
        { type: 'multi-select', label: 'Empty', options: [] },
        { type: 'select', label: 'Sort', options: ['new-Newest'] },
    ] } }, 'kw').args[1], ['new']);
});

test('check opens categories with the options they start on, and search categories as a search', { skip }, async () => {
    await withPages(async base => {
        const code = comicSource({ chapters: 'null', episode: null, pages: `{ images: ["${base}/page.png"] }` }).replace(/\}$/, `
    category = { title: "C", parts: [
        { name: "Genre", type: "fixed", itemType: "category", categories: ["Action"], categoryParams: [7] },
        { name: "Author", type: "fixed", itemType: "search", categories: ["Someone"] }
    ] }
    categoryComics = {
        optionList: [{ options: ["new-Newest", "hot-Most-read"] }, { options: [] }, { options: ["0-All", "1-Ended"], default: "1" }],
        load: async (name, param, options, page) => {
            const got = JSON.stringify([name, param, options, page])
            if (got !== '["Action","7",["new","1"],1]') throw new Error("category got " + got)
            return { comics: ${comics}, maxPage: 1 }
        }
    }
    search = {
        optionList: [{ label: "Sort", options: ["a-A"] }],
        load: async (keyword, options, page) => {
            const got = JSON.stringify([keyword, options, page])
            if (got !== '["Someone",["a"],1]') throw new Error("search got " + got)
            return { comics: ${comics}, maxPage: 1 }
        }
    }
}`);
        const record = await checked(code);
        assert.equal(record.ok, true, JSON.stringify(record));
        assert.equal(record.stages.category.comics, 2);
        await withSource(code, async (sub, site) => {
            const caller = new VeneraCaller({ site, origin: sub.origin, device: 'iphone' });
            try {
                assert.equal((await caller.call({ method: 'category', args: ['Action', '7'] })).result.comics[0].id, 'c1');
                assert.equal((await caller.call({ method: 'search', args: ['Someone'] })).result.comics[0].id, 'c1');
            } finally { caller.close(); }
        });
    });
});

test('check accepts a setting with a callback, the app\'s button', { skip }, async () => {
    await withPages(async base => {
        const code = comicSource({ chapters: 'null', episode: null, pages: `{ images: ["${base}/page.png"] }` })
            .replace(/\}$/, '    settings = { clear: { title: "Clear", type: "callback", buttonText: "Clear", callback: () => {} } }\n}');
        const record = await checked(code);
        assert.equal(record.ok, true, JSON.stringify(record));
        assert.equal(record.stages.settings.settings, 1);
    });
});

test('check decrypts a page with the source\'s onResponse before judging its bytes', { skip }, async () => {
    await withPages(async base => {
        const config = 'onResponse: bytes => new Uint8Array(bytes).map(byte => byte ^ 0x55).buffer';
        const record = await checked(comicSource({ chapters: '{ "e1": "1" }', episode: 'e1', pages: `{ images: ["${base}/sealed"] }`, config }));
        assert.equal(record.ok, true, JSON.stringify(record));
        assert.match(record.media, /89504e47/);
    });
});

test('check fails a comic whose first page is gone, or whose loadEp has no images', { skip }, async () => {
    await withPages(async base => {
        const gone = await checked(comicSource({ chapters: '{ "e1": "1" }', episode: 'e1', pages: `{ images: ["${base}/gone.png"] }` }));
        assert.equal(gone.ok, false);
        assert.equal(gone.failed, 'ep');
        assert.match(gone.error, /HTTP 404/);
        for (const pages of ['{ images: [] }', `["${base}/page.png"]`]) {
            const record = await checked(comicSource({ chapters: '{ "e1": "1" }', episode: 'e1', pages }));
            assert.equal(record.failed, 'ep');
            assert.match(record.error, /loadEp returned no pages/);
        }
    });
});

test('a comic source can make requests and use base64, as in the app', { skip }, async () => {
    const server = http.createServer((request, response) => response.writeHead(200, { 'content-type': 'application/json' }).end('{"id":"c1"}'));
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try {
        const code = comicSource({ chapters: 'null', episode: null, pages: '{ images: [] }' }).replace(/load: \(\) => .*\}\]$/m,
            `load: async () => {
                const answer = await Network.get("http://127.0.0.1:${server.address().port}/")
                return [{ title: "New", comics: [{ id: JSON.parse(answer.body).id, title: Convert.encodeBase64(Convert.encodeUtf8("ok")), cover: "" }] }]
            } }]`);
        await withSource(code, async (sub, site) => {
            const caller = new VeneraCaller({ site, origin: sub.origin, device: 'iphone' });
            try {
                const { result } = await caller.callPath('explore.0.load', [null]);
                assert.equal(result[0].comics[0].id, 'c1');
                assert.equal(result[0].comics[0].title, 'b2s=');
            } finally { caller.close(); }
        });
    } finally { server.close(); }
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
