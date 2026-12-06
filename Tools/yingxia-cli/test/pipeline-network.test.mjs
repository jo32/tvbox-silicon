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
