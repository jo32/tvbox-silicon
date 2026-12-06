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
                { origin: new URL('https://example.test/tvbox.json') },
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
