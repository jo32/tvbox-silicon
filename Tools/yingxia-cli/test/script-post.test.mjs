// What req(url, { method: 'post', data }) sends, on both script hosts: the Mac's Node and the app's QuickJS prelude.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { createCaller } from '../src/callers.mjs';

const spider = `export default {
    init() {},
    home() { return JSON.stringify({ class: [] }); },
    search(options) { return JSON.stringify({ list: [], sent: JSON.parse(req(SERVER, { method: 'post', ...JSON.parse(options) }).content) }); },
};`;

async function posting(t, device) {
    const server = http.createServer((request, response) => {
        let body = '';
        request.setEncoding('utf8').on('data', chunk => { body += chunk; }).on('end', () => response.end(JSON.stringify({ type: request.headers['content-type'] ?? null, body })));
    });
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-post-'));
    fs.writeFileSync(path.join(folder, 'post.js'), `const SERVER = 'http://127.0.0.1:${server.address().port}/';\n${spider}`);
    const sub = await openSubscription(path.join(folder, 'post.js'));
    const caller = await createCaller({ site: sub.config.sites[0], origin: sub.origin, device, sandbox: 'off' });
    t.after(() => { caller.close(); server.close(); fs.rmSync(folder, { recursive: true, force: true }); });
    return async options => (await caller.call({ wd: JSON.stringify(options), pg: '1' })).result.sent;
}

for (const device of ['mac', 'iphone']) {
    const skip = device === 'iphone' && !helperPath() && 'yx-tvscript not built';
    test(`post data goes in the format the request names (${device})`, { skip }, async t => {
        const post = await posting(t, device);
        const data = { a: 1, b: [2], c: '中 文' };

        // The Content-Type decides when no postType does, in any case, and is sent once.
        for (const name of ['Content-Type', 'content-type']) {
            const sent = await post({ headers: { [name]: 'application/json' }, data });
            assert.equal(sent.type, 'application/json');
            assert.deepEqual(JSON.parse(sent.body), data);
        }
        assert.deepEqual(await post({ headers: { 'content-type': 'application/json' }, data: '{"a":1}' }), { type: 'application/json', body: '{"a":1}' });
        assert.deepEqual(await post({ postType: 'json', headers: { 'content-type': 'application/json; charset=utf-8' }, data: { a: 1 } }), { type: 'application/json; charset=utf-8', body: '{"a":1}' });
        assert.deepEqual(await post({ headers: { 'content-type': 'application/x-www-form-urlencoded; charset=UTF-8' }, data: { a: 1 } }), { type: 'application/x-www-form-urlencoded; charset=UTF-8', body: 'a=1' });

        // As before: JSON by postType, a form when nothing says.
        assert.deepEqual(await post({ postType: 'json', data: { a: 1 } }), { type: 'application/json', body: '{"a":1}' });
        for (const postType of [undefined, 'form']) assert.deepEqual(await post({ postType, data: { a: 1, c: 'x y' } }), { type: 'application/x-www-form-urlencoded', body: 'a=1&c=x+y' });
    });

    test(`form-data goes as multipart (${device})`, { skip }, async t => {
        const post = await posting(t, device);
        for (const options of [{ postType: 'form-data' }, { headers: { 'content-type': 'multipart/form-data' } }]) {
            const sent = await post({ ...options, data: { a: 1, 'q"': '中 文' } });
            const form = await new Response(sent.body, { headers: { 'Content-Type': sent.type } }).formData();
            assert.deepEqual([...form], [['a', '1'], ['q"', '中 文']]);
        }
        // A body the script wrote itself, with its own boundary.
        const type = 'multipart/form-data; boundary=own', body = '--own\r\nContent-Disposition: form-data; name="a"\r\n\r\n1\r\n--own--\r\n';
        assert.deepEqual(await post({ headers: { 'Content-Type': type }, data: body }), { type, body });
    });
}
