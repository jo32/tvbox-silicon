import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkSite } from '../src/pipeline.mjs';

test('sniff-type checks probe the target page for a media link (#4922)', async () => {
    const { createServer } = await import('node:http');
    const server = createServer((req, res) => {
        res.writeHead(200, { 'Content-Type': 'text/html' });
        res.end(req.url === '/with' ? '<html><body><video src="/stream.m3u8"></video></body></html>' : '<html><body>just a page</body></html>');
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const base = `http://127.0.0.1:${server.address().port}`;
    try {
        const run = async path => {
            const callerFactory = async () => ({
                async call(params) {
                    const result = params.ac === 'detail'
                        ? { list: [{ vod_play_from: 'Line A', vod_play_url: 'Episode 1$episode-1' }] }
                        : params.play !== undefined
                            ? { url: `${base}${path}`, parse: 1 }
                            : { list: [{ vod_id: 'movie-1', vod_name: 'Test Movie' }] };
                    return { result, ms: 1, log: '' };
                },
                close() { },
            });
            return checkSite(
                { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js' },
                { origin: new URL('https://example.test/tvbox.json'), probeSniffPage: true },
                { callerFactory },
            );
        };
        const withMedia = await run('/with');
        assert.equal(withMedia.ok, true);
        assert.equal(withMedia.partial, true);
        assert.equal(withMedia.sniffProbe, 'target page contains .m3u8');
        const plain = await run('/plain');
        assert.equal(plain.ok, true);
        assert.equal(plain.partial, true);
        assert.equal(plain.sniffProbe, 'no .m3u8/.mp4 found in the first 64 KB of the target page');
    } finally { server.close(); }
});

test('check plays the first episode of every line, not only the first line (#4735)', async () => {
    const callerFactory = async () => ({
        async call(params) {
            if (params.ac === 'detail') return { result: { list: [{ vod_play_from: 'Line A$$$Line B', vod_play_url: 'Ep 1$ep-a$$$Ep 1$ep-b' }] }, ms: 1, log: '' };
            if (params.play !== undefined) {
                return params.flag === 'Line A'
                    ? { result: { url: 'not-a-url' }, ms: 1, log: '' }
                    : { result: { url: 'https://example.test/watch?id=1', parse: 1 }, ms: 1, log: '' };
            }
            return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
        },
        close() { },
    });

    const result = await checkSite(
        { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js' },
        { origin: new URL('https://example.test/tvbox.json') },
        { callerFactory },
    );

    // The first line is dead, the second plays through the sniffer: the source passes, and
    // the dead line is reported instead of failing the whole source.
    assert.equal(result.ok, true);
    assert.equal(result.partial, true);
    assert.equal(result.lines.length, 2);
    assert.equal(result.lines[0].flag, 'Line A');
    assert.equal(result.lines[0].ok, false);
    assert.match(result.lines[0].error, /no single http url/);
    assert.equal(result.lines[1].flag, 'Line B');
    assert.equal(result.lines[1].ok, true);
    assert.equal(result.lines[1].partial, true);
});

test('check still passes when a later line is dead, and fails when every line is dead (#4735)', async () => {
    const makeFactory = failing => async () => ({
        async call(params) {
            if (params.ac === 'detail') return { result: { list: [{ vod_play_from: 'Line A$$$Line B', vod_play_url: 'Ep 1$ep-a$$$Ep 1$ep-b' }] }, ms: 1, log: '' };
            if (params.play !== undefined) {
                if (failing === 'both' || (failing === 'second' && params.flag === 'Line B')) return { result: { url: 'not-a-url' }, ms: 1, log: '' };
                return { result: { url: 'https://example.test/watch?id=1', parse: 1 }, ms: 1, log: '' };
            }
            return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
        },
        close() { },
    });
    const site = { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js' };
    const context = { origin: new URL('https://example.test/tvbox.json') };

    const oneDead = await checkSite(site, context, { callerFactory: makeFactory('second') });
    assert.equal(oneDead.ok, true);
    assert.equal(oneDead.lines[1].ok, false);

    const allDead = await checkSite(site, context, { callerFactory: makeFactory('both') });
    assert.equal(allDead.ok, false);
    assert.equal(allDead.failed, 'play');
    assert.match(allDead.error, /all 2 lines failed/);
});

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
    assert.equal(result.sniffProbe, undefined); // only check asks for the target page probe
    assert.equal(calls.length, 4); // home, the search probe, detail, play
    assert.ok(calls.some((params) => params.wd !== undefined));
    assert.equal(closed, true);
});

// A local server for media probes: a playlist, empty responses, and a missing file.
async function mediaServer() {
    const { createServer } = await import('node:http');
    const server = createServer((req, res) => {
        if (req.url.startsWith('/hls')) { res.writeHead(200, { 'Content-Type': 'application/vnd.apple.mpegurl' }); res.end('#EXTM3U\n#EXT-X-VERSION:3\n'); }
        else if (req.url === '/empty.mp4') { res.writeHead(200, { 'Content-Type': 'video/mp4' }); res.end(); }
        else if (req.url === '/no-content.mp4') { res.writeHead(204); res.end(); }
        else { res.writeHead(404); res.end('not found'); }
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    return { base: `http://127.0.0.1:${server.address().port}`, close: () => server.close() };
}

function linesCaller(flags, playFor) {
    const plays = [];
    const factory = async () => ({
        async call(params) {
            if (params.ac === 'detail') return { result: { list: [{ vod_play_from: flags.join('$$$'), vod_play_url: flags.map(f => `Ep 1$${f}-1#Ep 2$${f}-2`).join('$$$') }] }, ms: 1, log: '' };
            if (params.play !== undefined) { plays.push(params.play); return { result: playFor(params.flag), ms: 1, log: '' }; }
            return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
        },
        close() { },
    });
    return { factory, plays };
}

const multiSite = { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js' };
const multiContext = { origin: new URL('https://example.test/tvbox.json') };

for (const [status, path] of [[200, '/empty.mp4'], [204, '/no-content.mp4']]) {
    test(`a media response with HTTP ${status} but no bytes fails the check`, async () => {
        const server = await mediaServer();
        try {
            const { factory } = linesCaller(['A'], () => ({ url: `${server.base}${path}` }));
            const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
            assert.equal(result.ok, false);
            assert.equal(result.failed, 'media');
            assert.equal(result.error, 'media URL returned no bytes');
            assert.equal(result.lines[0].ok, false);
            assert.equal(result.lines[0].stage, 'media');
            assert.equal(result.lines[0].error, result.error);
        } finally { server.close(); }
    });
}

test('an empty first line fails while a second line with media still passes', async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A', 'B'], flag => ({ url: `${server.base}${flag === 'A' ? '/empty.mp4' : '/hls/index.m3u8'}` }));
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        assert.equal(result.partial, undefined);
        assert.equal(result.media, 'HLS playlist');
        assert.match(result.playUrlFull, /\/hls\//);
        assert.deepEqual(result.lines.map(l => [l.flag, l.ok, l.stage]), [['A', false, 'media'], ['B', true, undefined]]);
        assert.equal(result.lines[0].error, 'media URL returned no bytes');
    } finally { server.close(); }
});

test('a dead first line does not fail a source whose second line plays media (#4735)', async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A', 'B'], flag => ({ url: `${server.base}/${flag === 'A' ? 'dead' : 'hls'}/index.m3u8` }));
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        assert.equal(result.partial, undefined);
        assert.equal(result.media, 'HLS playlist');
        assert.match(result.playUrlFull, /\/hls\//);
        assert.deepEqual(result.lines.map(l => [l.flag, l.ok, l.stage]), [['A', false, 'media'], ['B', true, undefined]]);
        assert.match(result.lines[0].error, /HTTP 404/);
    } finally { server.close(); }
});

test('a one-line source fails exactly as before (#4735)', async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A'], () => ({ url: `${server.base}/dead/index.m3u8` }));
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, false);
        assert.equal(result.failed, 'media');
        assert.equal(result.error, 'media URL returned HTTP 404');
        assert.equal(result.lines.length, 1);
    } finally { server.close(); }
});

test('a failed media probe records the failure minute and marks it unverified', async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A'], () => ({ url: `${server.base}/dead/index.m3u8` }));
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, false);
        assert.equal(result.failed, 'media');
        assert.equal(result.error, 'media URL returned HTTP 404');
        assert.match(result.lines[0].mediaFailedMinute, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}Z$/);
        assert.equal(result.lines[0].mediaUnverified, true);
        // The stamp is the minute the probe failed, not a stale value.
        const minutes = [0, 1].map(back => new Date(Date.now() - back * 60000).toISOString().slice(0, 16) + 'Z');
        assert.ok(minutes.includes(result.lines[0].mediaFailedMinute));
    } finally { server.close(); }
});

test('a line that plays media beats an earlier web-sniffer line (#4735)', async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A', 'B'], flag => flag === 'A' ? { url: 'https://example.test/watch?id=1', parse: 1 } : { url: `${server.base}/hls/index.m3u8` });
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        assert.equal(result.partial, undefined);
        assert.equal(result.sniff, undefined);
        assert.equal(result.media, 'HLS playlist');
        assert.deepEqual(result.lines.map(l => [l.flag, l.ok, l.partial]), [['A', true, true], ['B', true, undefined]]);
    } finally { server.close(); }
});

test("an array play URL with parse '2' plays directly instead of going to the sniffer", async () => {
    const server = await mediaServer();
    try {
        const { factory } = linesCaller(['A'], () => ({ url: ['720p', `${server.base}/hls/index.m3u8`], parse: '2' }));
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        assert.equal(result.partial, undefined);
        assert.equal(result.media, 'HLS playlist');
        assert.match(result.playUrlFull, /\/hls\//);
        assert.deepEqual(result.qualities, ['720p']);
        assert.equal(result.lines[0].ok, true);
        assert.equal(result.lines[0].partial, undefined);
    } finally { server.close(); }
});

test('check plays the first episode of at most 3 lines (#4735)', async () => {
    const { factory, plays } = linesCaller(['A', 'B', 'C', 'D', 'E', 'F'], () => ({ url: 'https://example.test/watch?id=1', parse: 1 }));
    const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, true);
    assert.equal(result.partial, true);
    assert.deepEqual(plays, ['A-1', 'B-1', 'C-1']);
    assert.equal(result.lines.length, 3);
});

// A source whose home page has videos; `search` decides what its search call does.
function searchCaller(search) {
    const calls = [];
    let created = 0;
    const factory = async () => {
        created += 1;
        return {
            async call(params) {
                calls.push(params);
                if (params.wd !== undefined) return search(params);
                if (params.ac === 'detail') return { result: { list: [{ vod_play_from: 'A', vod_play_url: 'Ep 1$ep-1' }] }, ms: 1, log: '' };
                if (params.play !== undefined) return { result: { url: 'https://example.test/watch?id=1', parse: 1 }, ms: 1, log: '' };
                return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
            },
            close() { },
        };
    };
    return { factory, calls, created: () => created };
}

test('a source whose home page works still searches once, and a failed search is only a warning (#4980)', async () => {
    const { Failure } = await import('../src/callers.mjs');
    const { factory, calls } = searchCaller(() => { throw new Failure('searchContent raised'); });
    const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, true);
    assert.equal(result.failed, undefined);
    assert.deepEqual(result.search, { ok: false, keyword: '爱', error: 'searchContent raised' });
    assert.deepEqual(result.warnings, ['search for 爱 failed: searchContent raised']);
    assert.equal(calls.filter(params => params.wd !== undefined).length, 1);
    assert.ok(calls.some(params => params.play !== undefined), 'play is still checked');
});

test('a search that times out gets a fresh host, so detail and play are not stuck behind it (#4980)', async () => {
    const { Failure } = await import('../src/callers.mjs');
    const { factory, calls, created } = searchCaller(() => { throw new Failure('timed out after 60s', { code: 'timeout' }); });
    const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, true);
    assert.equal(result.search.ok, false);
    assert.equal(created(), 2);
    assert.ok(calls.some(params => params.play !== undefined));
});

test('a search with results, or with none, adds no warning; searchable 0 skips it (#4980)', async () => {
    const found = searchCaller(() => ({ result: { list: [{ vod_id: 'a' }, { vod_id: 'b' }] }, ms: 1, log: '' }));
    const withResults = await checkSite(multiSite, { ...multiContext, keywords: ['test'] }, { callerFactory: found.factory });
    assert.deepEqual(withResults.search, { ok: true, keyword: 'test', results: 2 });
    assert.equal(withResults.warnings, undefined);

    const { Failure } = await import('../src/callers.mjs');
    const none = searchCaller(() => { throw new Failure('plugin returned empty result', { code: 'empty' }); });
    const empty = await checkSite(multiSite, multiContext, { callerFactory: none.factory });
    assert.equal(empty.ok, true);
    assert.deepEqual(empty.search, { ok: true, keyword: '爱', results: 0 });
    assert.equal(empty.warnings, undefined);

    const skipped = searchCaller(() => { throw new Error('must not search'); });
    const unsearchable = await checkSite({ ...multiSite, searchable: 0 }, multiContext, { callerFactory: skipped.factory });
    assert.equal(unsearchable.ok, true);
    assert.equal(unsearchable.search, undefined);
    assert.equal(skipped.calls.filter(params => params.wd !== undefined).length, 0);
});

// A source whose home page has categories but no videos. Each stage answers
// from the given script; `search` decides what search calls do.
function emptyHomeCaller({ classes = ['Cat A'], search }) {
    const calls = [];
    const factory = async () => ({
        async call(params) {
            calls.push(params);
            if (params.wd !== undefined) return search(params);
            if (params.t !== undefined) return { result: { list: [] }, ms: 1, log: '' };
            if (params.ac === 'detail') return { result: { list: [{ vod_play_from: 'A', vod_play_url: 'Ep 1$ep-1' }] }, ms: 1, log: '' };
            if (params.play !== undefined) return { result: { url: 'https://example.test/watch?id=1', parse: 1 }, ms: 1, log: '' };
            return { result: { class: classes.map((name, i) => ({ type_id: String(i + 1), type_name: name })), list: [] }, ms: 1, log: '' };
        },
        close() { },
    });
    return { factory, calls };
}

const emptySite = { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.js', searchable: 1 };

test('an empty home and category label the failure all-empty, not search (#R2)', async () => {
    const { factory, calls } = emptyHomeCaller({
        classes: ['日韩有码', '国产'],
        search: () => ({ result: { list: [] }, ms: 1, log: '' }),
    });
    const result = await checkSite(emptySite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'all-empty');
    assert.equal(result.error, 'home/category empty and search found nothing (searchable=1)');
    assert.equal(result.stages.home, '2 categories, 0 videos');
    assert.equal(result.stages.category, '0 videos in category 国产');
    assert.ok(calls.some(params => params.wd !== undefined), 'search still runs as the fallback');
});

test('a source with no categories at all is all-empty, not home (#R2)', async () => {
    const { factory } = emptyHomeCaller({
        classes: [],
        search: () => ({ result: { list: [] }, ms: 1, log: '' }),
    });
    const result = await checkSite(emptySite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'all-empty');
    assert.equal(result.error, 'no categories and search found nothing (searchable=1)');
});

test('when search errors instead of returning empty, the failure is home (#R2)', async () => {
    const { Failure } = await import('../src/callers.mjs');
    const { factory, calls } = emptyHomeCaller({
        search: () => { throw new Failure('timed out after 60s', { code: 'timeout' }); },
    });
    const result = await checkSite(emptySite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'home');
    assert.equal(result.error, 'home/category empty and search found nothing (search error: timed out after 60s)');
    assert.ok(calls.some(params => params.wd !== undefined), 'search still runs as the fallback');
});

test('a search-only source that finds videos is unaffected (#R2)', async () => {
    const { factory } = emptyHomeCaller({
        classes: [],
        search: () => ({ result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' }),
    });
    const result = await checkSite(emptySite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, true);
    assert.equal(result.failed, undefined);
    assert.equal(result.stages.search, '1 results for 爱 (no home page: search-only source)');
});

test('lines without a vod_play_from are still checked one by one', async () => {
    // Some sources give several "$$$" play groups but no vod_play_from, so every episode's
    // flag is "". Keying by flag alone collapsed them into one line and hid the rest: a dead
    // first line wrongly failed a source whose other line plays. Each group must be its own line.
    const server = await mediaServer();
    try {
        const plays = [];
        const factory = async () => ({
            async call(params) {
                if (params.ac === 'detail') return { result: { list: [{
                    vod_play_url: 'Ep 1$dead$$$Ep 1$hls/index.m3u8$$$Ep 1$hls/index.m3u8',
                }] }, ms: 1, log: '' };
                if (params.play !== undefined) {
                    plays.push(params.play);
                    return { result: { url: `${server.base}/${params.play}` }, ms: 1, log: '' };
                }
                return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
            },
            close() { },
        });
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        assert.equal(result.partial, undefined);
        // All three unnamed groups were played, not just the first one.
        assert.deepEqual(plays, ['dead', 'hls/index.m3u8', 'hls/index.m3u8']);
        assert.equal(result.lines.length, 3);
        assert.deepEqual(result.lines.map(l => l.flag), ['#1', '#2', '#3']);
        assert.deepEqual(result.lines.map(l => l.ok), [false, true, true]);
    } finally { server.close(); }
});

test('a single unnamed line still fails and reports #1', async () => {
    const { factory } = linesCaller([''], () => ({ url: 'not-a-url' }));
    const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, false);
    assert.equal(result.lines.length, 1);
    assert.equal(result.lines[0].flag, '#1');
});

test('two groups sharing the same flag are still checked one by one', async () => {
    // Some sources repeat a name in vod_play_from (A$$$A) while the "$$$" groups hold different
    // play lines. Keying by flag collapsed them into one and checked only the first: a dead first
    // line then failed a source whose second line plays. Each group must be its own line.
    const server = await mediaServer();
    try {
        const plays = [], flags = [];
        const factory = async () => ({
            async call(params) {
                if (params.ac === 'detail') return { result: { list: [{
                    vod_play_from: 'A$$$A',
                    vod_play_url: 'Ep 1$dead$$$Ep 1$hls/index.m3u8',
                }] }, ms: 1, log: '' };
                if (params.play !== undefined) {
                    plays.push(params.play); flags.push(params.flag);
                    return { result: { url: `${server.base}/${params.play}` }, ms: 1, log: '' };
                }
                return { result: { list: [{ vod_id: 'show-1', vod_name: 'Test Show' }] }, ms: 1, log: '' };
            },
            close() { },
        });
        const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
        assert.equal(result.ok, true);
        // Both groups were played, even though their flag was identical.
        assert.deepEqual(plays, ['dead', 'hls/index.m3u8']);
        // The flag handed to the spider stays the source's original value.
        assert.deepEqual(flags, ['A', 'A']);
        assert.equal(result.lines.length, 2);
        // The verdicts are told apart by group number.
        assert.deepEqual(result.lines.map(l => l.flag), ['A#1', 'A#2']);
        assert.deepEqual(result.lines.map(l => l.ok), [false, true]);
    } finally { server.close(); }
});

test('all dead lines sharing a flag are reported separately', async () => {
    const { factory } = linesCaller(['A', 'A'], () => ({ url: 'not-a-url' }));
    const result = await checkSite(multiSite, multiContext, { callerFactory: factory });
    assert.equal(result.ok, false);
    assert.equal(result.lines.length, 2);
    assert.deepEqual(result.lines.map(l => l.flag), ['A#1', 'A#2']);
    assert.match(result.error, /all 2 lines failed/);
});
