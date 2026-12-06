import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkSite, lineSamples, episodesOf } from '../src/pipeline.mjs';

test('web-sniffer checks expose partial as a separate Boolean field', async () => {
    const calls = [];
    let closed = false;
    const callerFactory = async () => ({
        async call(params) {
            calls.push(params);
            const result = params.ac === 'detail'
                ? { list: [{ vod_play_from: 'Line A', vod_play_url: 'Episode 1$episode-1' }] }
                : params.play !== undefined
                    ? { url: 'https://example.test/watch?id=1', parse: 1 }
                    : { list: [{ vod_id: 'movie-1', vod_name: 'Test Movie' }] };
            return { result, ms: 1, log: '' };
        },
        close() { closed = true; },
    });

    const result = await checkSite(
        { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js' },
        { origin: new URL('https://example.test/tvbox.json') },
        { callerFactory },
    );

    assert.equal(typeof result.ok, 'boolean');
    assert.equal(result.ok, true);
    assert.equal(result.partial, true);
    assert.equal(result.failed, undefined);
    assert.equal(result.media, undefined);
    assert.equal(calls.length, 3);
    assert.equal(closed, true);
});


const site = { key: 'k', name: '测试源', type: 3, api: 'http://x/site.js', detectedRuntime: 'javascript' };
const ctx = { origin: 'http://x/', device: 'mac', keywords: [] };

// caller that serves a home list, one detail item with two lines, and a play URL chosen by flag.
function callerFactory(playReply) {
    return async () => ({
        note: 'stub',
        async call(params) {
            if ('play' in params) return playReply(params);
            if ('ids' in params) return { result: { list: [{
                vod_name: '测试片',
                vod_play_from: '线路A$$$线路B',
                vod_play_url: '上集$http://m/$$$上集$http://m/',
            }] }, log: '', ms: 1 };
            return { result: { list: [{ vod_id: '1', vod_name: '测试片' }] }, log: '', ms: 1 };
        },
        close() {},
    });
}

// A fetcher that fails for URLs containing 'dead', serves an HLS playlist otherwise.
const hls = Buffer.from('#EXTM3U\n#EXT-X-VERSION:3\n');
const fetcher = async (url) => {
    if (url.includes('dead')) throw Object.assign(new Error('HTTP 403'), { status: 403 });
    return { data: hls, status: 200 };
};

test('lineSamples: one sample per flag, in order, capped at 4', () => {
    const eps = [
        { flag: 'A', id: 'a1' }, { flag: 'A', id: 'a2' },
        { flag: 'B', id: 'b1' },
        { flag: 'C', id: 'c1' }, { flag: 'D', id: 'd1' },
        { flag: 'E', id: 'e1' },
    ];
    assert.deepEqual(lineSamples(eps).map(e => e.id), ['a1', 'b1', 'c1', 'd1']);
    assert.deepEqual(lineSamples([]), []);
});

test('episodesOf expands each line into its own flag sample', () => {
    const eps = episodesOf({ vod_play_from: 'A$$$B', vod_play_url: 'e1$u1#e2$u2$$$e1$v1' });
    assert.deepEqual(eps.map(e => `${e.flag}:${e.id}`), ['A:u1', 'A:u2', 'B:v1']);
});

test('first line dead, second line live: source PASSES with per-line verdicts (#4735)', async () => {
    const play = ({ flag }) => {
        if (flag === '线路A') return { result: { url: 'http://m/dead-a.m3u8' }, log: '', ms: 1 };
        return { result: { url: 'http://m/live-b.m3u8' }, log: '', ms: 1 };
    };
    const r = await checkSite(site, ctx, { callerFactory: callerFactory(play), fetcher });
    assert.equal(r.ok, true);
    assert.equal(r.failed, undefined);
    assert.match(r.media, /HLS/);
    assert.equal(r.lines.length, 2);
    assert.deepEqual(r.lines.map(l => `${l.flag}:${l.ok}`), ['线路A:false', '线路B:true']);
});

test('all lines dead: source FAILS but still reports every line', async () => {
    const play = () => ({ result: { url: 'http://m/dead-x.m3u8' }, log: '', ms: 1 });
    const r = await checkSite(site, ctx, { callerFactory: callerFactory(play), fetcher });
    assert.equal(r.ok, false);
    assert.equal(r.lines.length, 2);
    assert.ok(r.lines.every(l => l.ok === false));
});

test('first line live: still passes (single-line behavior unchanged)', async () => {
    const play = () => ({ result: { url: 'http://m/live.m3u8' }, log: '', ms: 1 });
    const r = await checkSite(site, ctx, { callerFactory: callerFactory(play), fetcher });
    assert.equal(r.ok, true);
    assert.ok(r.lines.every(l => l.ok === true));
});

test('a sniffer line does not block a later line that yields media', async () => {
    const play = ({ flag }) => flag === '线路A'
        ? { result: { url: 'http://m/needparse', parse: 1 }, log: '', ms: 1 }
        : { result: { url: 'http://m/live-b.m3u8' }, log: '', ms: 1 };
    const r = await checkSite(site, ctx, { callerFactory: callerFactory(play), fetcher });
    assert.equal(r.ok, true);
    assert.equal(r.partial, undefined);      // a real media line wins over sniffing
    assert.match(r.media, /HLS/);
    assert.deepEqual(r.lines.map(l => `${l.flag}:${l.ok}${l.partial ? 'p' : ''}`), ['线路A:truep', '线路B:true']);
});

test('all lines need the sniffer: source is partial, not failed', async () => {
    const play = () => ({ result: { url: 'http://m/needparse', parse: 1 }, log: '', ms: 1 });
    const r = await checkSite(site, ctx, { callerFactory: callerFactory(play), fetcher });
    assert.equal(r.ok, true);
    assert.equal(r.partial, true);
    assert.match(r.sniff, /parse=1/);
});
