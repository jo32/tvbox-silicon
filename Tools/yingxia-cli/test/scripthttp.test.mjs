import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { perform } from '../src/device/scripthttp.mjs';

for (const method of ['HEAD', 'HEADER', 'GET', 'POST']) {
    test(`HTTP 303 redirects ${method} with the correct method and body`, async t => {
        const requests = [];
        const server = http.createServer(async (req, res) => {
            let body = '';
            for await (const chunk of req) body += chunk;
            requests.push({ path: req.url, method: req.method, body });
            if (req.url === '/redirect') res.writeHead(303, { Location: '/target' }).end();
            else res.end('target');
        });
        server.listen(0, '127.0.0.1');
        await once(server, 'listening');
        t.after(() => { server.closeAllConnections(); server.close(); });
        const base = `http://127.0.0.1:${server.address().port}`;
        const head = method === 'HEAD' || method === 'HEADER';
        const answer = JSON.parse(await perform(JSON.stringify({
            url: `${base}/redirect`, method, ...(method === 'POST' ? { body: 'payload' } : {}),
        })));
        assert.deepEqual(requests, [
            { path: '/redirect', method: head ? 'HEAD' : method, body: method === 'POST' ? 'payload' : '' },
            { path: '/target', method: head ? 'HEAD' : 'GET', body: '' },
        ]);
        assert.equal(answer.code, 200);
        assert.equal(answer.url, `${base}/target`);
        assert.equal(answer.content, head ? '' : 'target');
    });
}

for (const [status, method] of [[301, 'POST'], [302, 'POST'], [303, 'POST'], [303, 'PUT'], [307, 'POST'], [308, 'POST']]) {
    test(`HTTP ${status} redirects ${method} with headers matching its body`, async t => {
        const requests = [];
        const server = http.createServer(async (req, res) => {
            let body = '';
            for await (const chunk of req) body += chunk;
            requests.push({ path: req.url, method: req.method, body, headers: Object.fromEntries(
                Object.entries(req.headers).filter(([name]) => name.startsWith('content-') || name === 'x-source')) });
            if (req.url === '/redirect') res.writeHead(status, { Location: '/middle' }).end();
            else if (req.url === '/middle') res.writeHead(307, { Location: '/target' }).end();
            else res.end('target');
        });
        server.listen(0, '127.0.0.1');
        await once(server, 'listening');
        t.after(() => { server.closeAllConnections(); server.close(); });
        const url = `http://127.0.0.1:${server.address().port}/redirect`;
        const headers = { 'cOnTeNt-TyPe': 'text/plain', 'Content-Length': '7', 'CONTENT-Encoding': 'identity',
            'content-language': 'en', 'Content-Location': '/payload', 'X-Source': 'fixture' };
        const init = { method, headers, body: 'payload' };
        const native = await fetch(url, init);
        assert.equal(await native.text(), 'target');
        const expected = requests.splice(0);
        const dropsBody = status !== 307 && status !== 308;
        assert.equal(expected[1].method, dropsBody ? 'GET' : method);
        assert.equal(expected[1].body, dropsBody ? '' : 'payload');
        assert.equal(expected[1].headers['content-type'], dropsBody ? undefined : 'text/plain');
        const answer = JSON.parse(await perform(JSON.stringify({ url, ...init })));
        assert.equal(answer.code, 200);
        assert.equal(answer.content, 'target');
        assert.equal(answer.url, url.replace('/redirect', '/target'));
        assert.deepEqual(requests, expected);
    });
}

test('HTTP racers cancel a pending loser after another request wins', async t => {
    let requests = 0, closed;
    const loserClosed = new Promise(resolve => { closed = resolve; });
    const server = http.createServer((req, res) => {
        requests++;
        if (requests === 1) {
            // Send headers but leave the body pending: cancellation must cover body reads too.
            res.writeHead(200); res.write('pending');
            res.on('close', closed);
        } else res.end('winner');
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => { server.closeAllConnections(); server.close(); });
    const answer = JSON.parse(await perform(JSON.stringify({
        url: `http://127.0.0.1:${server.address().port}/`, racers: 2, hedge: 30, timeout: 5000,
    })));
    assert.equal(answer.code, 200);
    assert.equal(answer.content, 'winner');
    assert.equal(requests, 2);
    let timer;
    const cancelled = await Promise.race([
        loserClosed.then(() => true),
        new Promise(resolve => { timer = setTimeout(() => resolve(false), 1000); }),
    ]);
    clearTimeout(timer);
    assert.equal(cancelled, true, 'losing response must be cancelled instead of waiting for its timeout');
});

for (const first of [503, 'disconnect']) {
    test(`HTTP racers still recover after ${first}`, async t => {
        let requests = 0;
        const server = http.createServer((req, res) => {
            if (++requests === 1) {
                if (first === 'disconnect') req.socket.destroy();
                else { res.writeHead(first); res.end('unavailable'); }
            } else res.end('recovered');
        });
        server.listen(0, '127.0.0.1');
        await once(server, 'listening');
        t.after(() => { server.closeAllConnections(); server.close(); });
        const answer = JSON.parse(await perform(JSON.stringify({
            url: `http://127.0.0.1:${server.address().port}/`, racers: 2, hedge: 30000,
        })));
        assert.equal(answer.code, 200);
        assert.equal(answer.content, 'recovered');
        assert.equal(requests, 2);
    });
}

test('HTTP racers return the last HTTP failure when all attempts fail', async t => {
    let requests = 0;
    const server = http.createServer((req, res) => { res.writeHead(503); res.end(`failure ${++requests}`); });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => { server.closeAllConnections(); server.close(); });
    const answer = JSON.parse(await perform(JSON.stringify({
        url: `http://127.0.0.1:${server.address().port}/`, racers: 3, hedge: 30000,
    })));
    assert.equal(answer.code, 503);
    assert.equal(answer.content, 'failure 3');
    assert.equal(requests, 3);
});

test('a fast winning racer leaves no hedge timer keeping the process alive', async () => {
    const { execFile } = await import('node:child_process');
    const { promisify } = await import('node:util');
    const module = new URL('../src/device/scripthttp.mjs', import.meta.url).href;
    const script = `
        import { perform } from ${JSON.stringify(module)};
        globalThis.fetch = async () => new Response('winner');
        const answer = JSON.parse(await perform(JSON.stringify({ url: 'http://example.test/', racers: 2, hedge: 30000 })));
        if (answer.content !== 'winner') throw new Error(JSON.stringify(answer));
    `;
    await promisify(execFile)(process.execPath, ['--input-type=module', '-e', script], { timeout: 3000 });
});
