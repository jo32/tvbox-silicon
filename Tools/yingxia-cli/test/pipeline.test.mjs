import { test } from 'node:test';
import assert from 'node:assert/strict';
import { checkSite } from '../src/pipeline.mjs';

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
    assert.equal(calls.length, 3);
    assert.equal(closed, true);
});
