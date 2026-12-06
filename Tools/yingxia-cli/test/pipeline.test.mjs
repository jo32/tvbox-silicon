import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkSite } from '../src/pipeline.mjs';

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
    assert.equal(calls.length, 4);
    assert.ok(calls.some((params) => params.wd !== undefined));
    assert.equal(closed, true);
});
