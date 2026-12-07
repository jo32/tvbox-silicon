import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkSite } from '../src/pipeline.mjs';
import { Failure, decode } from '../src/session.mjs';

const networkLog = 'PY_HTTP_FAILED example.test:18004 Read timed out. (read timeout=20)';
const video = id => ({ vod_id: id, vod_name: `Movie ${id}` });
const playable = { list: [{ vod_play_from: 'Line A', vod_play_url: 'Episode 1$episode-1' }] };

async function check({ details, homeLog = '' }) {
    let closed = false, detailCalls = 0;
    const result = await checkSite(
        { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.py' },
        { origin: new URL('https://example.test/tvbox.json'), device: 'iphone' },
        { callerFactory: async () => ({
            async call(params) {
                if (params.ids !== undefined) {
                    const detail = details[detailCalls++];
                    if (detail.failure) throw detail.failure;
                    // Real callers decode the host envelope before the pipeline validates list/episodes.
                    return decode({ result: JSON.stringify(detail.result) }, detail.log ?? '', 1);
                }
                if (params.play !== undefined) {
                    return decode({ result: { url: 'https://example.test/watch?id=1', parse: 1 } }, '', 1);
                }
                return decode({ result: { list: details.map((_, i) => video(String(i))) } }, homeLog, 1);
            },
            close() { closed = true; },
        }) },
    );
    assert.equal(closed, true);
    return { result, detailCalls };
}

for (const [name, detail] of [
    ['empty list', { list: [] }],
    ['missing list', {}],
    ['no episodes', { list: [{ vod_id: '0' }] }],
]) {
    test(`a swallowed upstream network failure with ${name} is classified and explained`, async () => {
        const { result } = await check({ details: [{ result: detail, log: networkLog }] });
        assert.equal(result.ok, false);
        assert.equal(result.failed, 'detail');
        assert.equal(result.code, 'source_network');
        assert.match(result.error, /detail (returned no list|has no playable episodes)/);
        assert.match(result.error, /Read timed out/);
        assert.deepEqual(result.diag, [networkLog]);
        assert.equal(result.calls.at(-1).log, networkLog);
    });
}

test('plain empty details and arbitrary timeout text are not labelled as network failures', async () => {
    for (const log of ['', 'plugin: timed out waiting for an optional item', 'PY_HTTP example.test 200']) {
        const { result } = await check({ details: [{ result: { list: [] }, log }] });
        assert.equal(result.ok, false);
        assert.equal(result.error, 'detail returned no list');
        assert.equal(result.code, undefined);
        assert.deepEqual(result.diag, []);
    }
});

test('an earlier home network failure is not attributed to empty detail', async () => {
    const { result } = await check({ homeLog: networkLog, details: [{ result: { list: [] } }] });
    assert.equal(result.error, 'detail returned no list');
    assert.equal(result.code, undefined);
});

test('a later plain empty detail is not attributed to an earlier detail network failure', async () => {
    const { result, detailCalls } = await check({ details: [
        { result: { list: [] }, log: networkLog },
        { result: { list: [] } },
    ] });
    assert.equal(detailCalls, 2);
    assert.equal(result.error, 'detail returned no list');
    assert.equal(result.code, undefined);
});

test('a later playable detail still recovers, even when it logs an optional network failure', async () => {
    const { result, detailCalls } = await check({ details: [
        { result: { list: [] }, log: networkLog },
        { result: playable, log: networkLog },
    ] });
    assert.equal(detailCalls, 2);
    assert.equal(result.ok, true);
    assert.equal(result.partial, true);
    assert.equal(result.code, undefined);
    assert.equal(result.failed, undefined);
});

test('structured caller failures keep their existing code and diagnostics', async () => {
    const { result } = await check({ details: [{ failure: new Failure('HTTP 403', {
        code: 'source_http', diag: ['upstream refused the request'],
    }) }] });
    assert.equal(result.code, 'source_http');
    assert.equal(result.error, 'HTTP 403');
    assert.deepEqual(result.diag, ['upstream refused the request']);
});

test('network evidence is deduplicated and bounded', async () => {
    const logs = [networkLog, networkLog, `PY_HTTP_FAILED second.test ${'x'.repeat(1000)}`,
        'PY_HTTP_FAILED third.test Connection refused', 'PY_HTTP_FAILED fourth.test Connection refused'];
    const { result } = await check({ details: [{ result: { list: [] }, log: logs.join('\r\n') }] });
    assert.equal(result.code, 'source_network');
    assert.equal(result.diag.length, 3);
    assert.equal(result.diag[0], networkLog);
    assert.equal(result.diag[1].length, 300);
    assert.match(result.diag[2], /third.test/);
});

// A source whose home page has categories but no videos. Home and category
// answer from the given script; `search` must be supplied by tests that
// expect search to run, and defaults to throwing so a missed pre-search
// check fails loudly instead of silently passing.
async function checkEmptyHome({ classes = ['Cat A'], homeLog = '', homeThrows, categoryLog = '', categoryThrows, search }) {
    const calls = [];
    let closed = false;
    const result = await checkSite(
        { key: 'test', name: 'Test', type: 3, api: 'https://example.test/source.py', searchable: 1 },
        { origin: new URL('https://example.test/tvbox.json'), device: 'iphone' },
        { callerFactory: async () => ({
            async call(params) {
                calls.push(params);
                if (params.wd !== undefined) {
                    if (!search) throw new Error('search must not run');
                    return search(params);
                }
                if (params.t !== undefined) {
                    if (categoryThrows) throw categoryThrows;
                    return decode({ result: { list: [] } }, categoryLog, 1);
                }
                if (params.ac === 'detail') return decode({ result: { list: [{ vod_play_from: 'A', vod_play_url: 'Ep 1$ep-1' }] } }, '', 1);
                if (params.play !== undefined) return decode({ result: { url: 'https://example.test/watch?id=1', parse: 1 } }, '', 1);
                if (homeThrows) throw homeThrows;
                return decode({ result: { class: classes.map((name, i) => ({ type_id: String(i + 1), type_name: name })), list: [] } }, homeLog, 1);
            },
            close() { closed = true; },
        }) },
    );
    assert.equal(closed, true);
    return { result, calls };
}

test('a swallowed network failure in home is a network failure, not a search failure', async () => {
    const { result, calls } = await checkEmptyHome({ homeLog: networkLog });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'home');
    assert.equal(result.code, 'source_network');
    assert.match(result.error, /home\/category empty; upstream network request failed: PY_HTTP_FAILED/);
    assert.match(result.error, /Read timed out/);
    assert.deepEqual(result.diag, [networkLog]);
    assert.equal(calls.filter(params => params.wd !== undefined).length, 0);
});

test('a swallowed network failure in a category call is a network failure', async () => {
    const { result, calls } = await checkEmptyHome({ categoryLog: networkLog });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'home');
    assert.equal(result.code, 'source_network');
    assert.deepEqual(result.diag, [networkLog]);
    assert.equal(calls.filter(params => params.wd !== undefined).length, 0);
});

test('a category call that throws a network code is a network failure', async () => {
    const { result, calls } = await checkEmptyHome({
        categoryThrows: new Failure('timed out after 60s', { code: 'timeout' }),
    });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'home');
    assert.equal(result.code, 'source_network');
    assert.match(result.error, /timed out after 60s/);
    assert.deepEqual(result.diag, ['timed out after 60s']);
    assert.equal(calls.filter(params => params.wd !== undefined).length, 0);
});

test('a genuinely empty home and category fail as all-empty (#5213)', async () => {
    const { result, calls } = await checkEmptyHome({
        search: () => decode({ result: { list: [] } }, '', 1),
    });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'all-empty');
    assert.equal(result.code, undefined);
    assert.equal(result.error, 'home/category empty and search found nothing (searchable=1)');
    assert.ok(calls.some(params => params.wd !== undefined), 'search runs as the fallback');
});

test('a search-only source that finds videos is unaffected by the pre-search check', async () => {
    const { result, calls } = await checkEmptyHome({
        classes: [],
        search: () => decode({ result: { list: [video('show-1')] } }, '', 1),
    });
    assert.equal(result.ok, true);
    assert.equal(result.failed, undefined);
    assert.ok(calls.some(params => params.wd !== undefined));
});

test('an ambiguous log with no network marker falls through to search', async () => {
    const { result } = await checkEmptyHome({
        homeLog: 'plugin: timed out waiting for an optional item',
        search: () => decode({ result: { list: [] } }, '', 1),
    });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'all-empty');
    assert.equal(result.code, undefined);
});

test('a home call that throws empty with a network marker in its log is a network failure', async () => {
    const thrown = new Failure('plugin returned empty result', { code: 'empty' });
    thrown.log = networkLog;
    const { result, calls } = await checkEmptyHome({ homeThrows: thrown });
    assert.equal(result.ok, false);
    assert.equal(result.failed, 'home');
    assert.equal(result.code, 'source_network');
    assert.deepEqual(result.diag, [networkLog]);
    assert.equal(calls.filter(params => params.wd !== undefined).length, 0);
});
