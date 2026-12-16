import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { fetchBytes, takeCredentials, redact } from '../src/fetch.mjs';
import { perform } from '../src/device/scripthttp.mjs';
import { download } from '../src/download.mjs';

// Obviously fake login, as a Xiaoya subscription address carries it (#1180).
const USER = 'xiaoya-user', PASS = 'fake-pass-123';
const BASIC = 'Basic ' + Buffer.from(`${USER}:${PASS}`).toString('base64');

async function server(t, handler) {
    const seen = [];
    const srv = http.createServer(async (req, res) => {
        seen.push({ path: req.url, authorization: req.headers.authorization ?? null });
        handler(req, res);
    });
    srv.listen(0, '127.0.0.1');
    await once(srv, 'listening');
    t.after(() => { srv.closeAllConnections(); srv.close(); });
    return { seen, base: `http://127.0.0.1:${srv.address().port}` };
}

test('takeCredentials lifts the login out of the address; redact hides it', () => {
    const { url, authorization } = takeCredentials(new URL(`https://${USER}:${PASS}@example.test/sub.json`));
    assert.equal(url.href, 'https://example.test/sub.json');
    assert.equal(authorization, BASIC);
    assert.equal(redact(`https://${USER}:${PASS}@example.test/sub.json`), 'https://example.test/sub.json');
    assert.equal(takeCredentials(new URL('https://example.test/')).authorization, null);
});

test('a password with a stray percent still fetches, stays out of errors, and is redacted', async t => {
    // A password may contain a '%' that isn't a valid percent escape. new URL accepts it but
    // decodeURIComponent throws; one such address must not abort the subscription (#fetch).
    const BAD_PASS = 'pa%ss', user = 'xiaoya-user';
    const expected = 'Basic ' + Buffer.from(`${user}:${BAD_PASS}`).toString('base64');
    const { url, authorization } = takeCredentials(new URL(`https://${user}:${BAD_PASS}@example.test/sub.json`));
    assert.equal(url.href, 'https://example.test/sub.json');
    assert.equal(authorization, expected);
    assert.equal(redact(`https://${user}:${BAD_PASS}@example.test/sub.json`), 'https://example.test/sub.json');

    const { base } = await server(t, (req, res) => {
        if (req.headers.authorization !== expected) res.writeHead(401).end('login required');
        else res.end('{"sites":[]}');
    });
    const { data } = await fetchBytes(`${base.replace('http://', `http://${user}:${BAD_PASS}@`)}/sub.json`);
    assert.equal(data.toString(), '{"sites":[]}');
});

test('fetchBytes sends the address login as Basic auth and keeps it for relative entries', async t => {
    const { seen, base } = await server(t, (req, res) => {
        if (req.headers.authorization !== BASIC) res.writeHead(401).end('login required');
        else res.end('{"sites":[]}');
    });
    const { data, url } = await fetchBytes(`${base.replace('http://', `http://${USER}:${PASS}@`)}/sub.json`);
    assert.equal(data.toString(), '{"sites":[]}');
    assert.deepEqual(seen, [{ path: '/sub.json', authorization: BASIC }]);
    // Relative api/ext/jar entries resolve against the handed-back address and inherit the login.
    assert.equal(new URL('ext.js', url).username, USER);
    const again = await fetchBytes(new URL('ext.js', url));
    assert.equal(again.status, 200);
});

test('fetchBytes drops the login on a cross-origin redirect', async t => {
    const other = await server(t, (req, res) => res.end('elsewhere'));
    const { seen, base } = await server(t, (req, res) => res.writeHead(302, { Location: `${other.base}/landed` }).end());
    const { data, url } = await fetchBytes(`${base.replace('http://', `http://${USER}:${PASS}@`)}/sub.json`);
    assert.equal(data.toString(), 'elsewhere');
    assert.equal(seen[0].authorization, BASIC);
    assert.deepEqual(other.seen, [{ path: '/landed', authorization: null }]);
    assert.equal(url.username, '');
});

test('fetchBytes errors never repeat the password', async t => {
    const { base } = await server(t, (req, res) => { req.socket.destroy(); });
    const failure = await fetchBytes(`${base.replace('http://', `http://${USER}:${PASS}@`)}/sub.json`).catch(e => e);
    assert.ok(failure instanceof Error);
    assert.ok(!failure.message.includes(PASS), failure.message);
});

test('script http sends the address login, drops it cross-origin, and never echoes it', async t => {
    const other = await server(t, (req, res) => res.end('elsewhere'));
    const { seen, base } = await server(t, (req, res) => {
        if (req.url === '/away') res.writeHead(302, { Location: `${other.base}/landed` }).end();
        else if (req.headers.authorization !== BASIC) res.writeHead(401).end('login required');
        else res.end('{"ok":true}');
    });
    const login = base.replace('http://', `http://${USER}:${PASS}@`);
    const answer = JSON.parse(await perform(JSON.stringify({ url: `${login}/api` })));
    assert.equal(answer.code, 200);
    assert.equal(answer.content, '{"ok":true}');
    assert.ok(!answer.url.includes(PASS), answer.url);
    const away = JSON.parse(await perform(JSON.stringify({ url: `${login}/away` })));
    assert.equal(away.content, 'elsewhere');
    assert.deepEqual(other.seen, [{ path: '/landed', authorization: null }]);
    assert.equal(seen.filter(r => r.authorization === BASIC).length, 2);
});

test('a failed spider download never repeats the password', async t => {
    const { base } = await server(t, (req, res) => { res.writeHead(404).end('not found'); });
    const failure = await download(new URL(`${base.replace('http://', `http://${USER}:${PASS}@`)}/missing.js`)).catch(e => e);
    assert.ok(failure instanceof Error);
    assert.ok(!failure.message.includes(PASS), failure.message);
    assert.ok(failure.message.includes('/missing.js'), failure.message);
});

test('a site header in any case replaces the default user agent, not joins it', async t => {
    const agents = [];
    const srv = http.createServer((req, res) => {
        agents.push(req.rawHeaders.filter((_, i) => i % 2 === 0 && _.toLowerCase() === 'user-agent').length);
        agents.push(req.headers['user-agent']);
        res.end('ok');
    });
    srv.listen(0, '127.0.0.1');
    await once(srv, 'listening');
    t.after(() => { srv.closeAllConnections(); srv.close(); });
    const base = `http://127.0.0.1:${srv.address().port}`;
    await fetchBytes(base + '/a', { headers: { 'user-agent': 'SiteAgent/1.0' } });
    await fetchBytes(base + '/b', { headers: { 'USER-AGENT': 'SiteAgent/2.0' } });
    await fetchBytes(base + '/c');
    assert.deepEqual(agents.slice(0, 4), [1, 'SiteAgent/1.0', 1, 'SiteAgent/2.0']);
    assert.match(agents[5], /Mozilla/);
});
