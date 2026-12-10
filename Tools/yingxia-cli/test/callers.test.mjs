import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { HttpCaller } from '../src/callers.mjs';

async function fixture(t, api, ext) {
    const server = createServer((request, response) => {
        const url = new URL(request.url, 'http://fixture');
        response.setHeader('Content-Type', 'application/json');
        response.end(JSON.stringify({ path: url.pathname, query: [...url.searchParams], marker: request.headers['x-source'],
            page: url.searchParams.get('pg'), action: url.searchParams.get('ac') }));
    });
    t.after(async () => {
        server.closeAllConnections();
        await new Promise(resolve => server.close(resolve));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const origin = new URL(`http://127.0.0.1:${server.address().port}/sub/tvbox.json`);
    return new HttpCaller({ site: { type: 4, api, ext, header: { 'X-Source': 'fixture' } }, origin });
}

test('HTTP API calls replace every stale value for the requested page and action', async t => {
    const caller = await fixture(t, './api?token=keep&pg=1&pg=3&ac=list');
    const { result } = await caller.call({ pg: '2', ac: 'detail', t: '电影' });
    assert.equal(result.page, '2');
    assert.equal(result.action, 'detail');
    assert.deepEqual(result.query, [['token', 'keep'], ['pg', '2'], ['ac', 'detail'], ['t', '电影']]);
    assert.equal(result.marker, 'fixture');
});

test('HTTP API call parameters are sent before an endpoint fragment', async t => {
    const caller = await fixture(t, './api?token=keep#section?ignored');
    const { result } = await caller.call({ ids: 'video/中文+1', ac: 'detail' });
    assert.equal(result.path, '/sub/api');
    assert.deepEqual(result.query, [['token', 'keep'], ['ids', 'video/中文+1'], ['ac', 'detail']]);
});

for (const ext of ['a+b&中文', { token: 'a+b', nested: { key: '值' } }]) {
    test(`HTTP API calls replace a stale extend with ${typeof ext} site ext`, async t => {
        const caller = await fixture(t, './api?extend=old&token=keep', ext);
        const { result } = await caller.call({ extend: 'parameter', wd: '太阳 & 月亮+' });
        assert.deepEqual(result.query, [['extend', typeof ext === 'string' ? ext : JSON.stringify(ext)],
            ['token', 'keep'], ['wd', '太阳 & 月亮+']]);
    });
}

test('HTTP API home calls preserve repeated unrelated query values', async t => {
    const caller = await fixture(t, './api?token=a%2Bb&tag=one&tag=two');
    const home = await caller.call({});
    assert.deepEqual(home.result.query, [['token', 'a+b'], ['tag', 'one'], ['tag', 'two']]);
    const search = await caller.call({ wd: 'a+b & c' });
    assert.deepEqual(search.result.query, [['token', 'a+b'], ['tag', 'one'], ['tag', 'two'], ['wd', 'a+b & c']]);
});
