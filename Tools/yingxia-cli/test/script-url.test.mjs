// The prelude's URL against Node's: what a script reads after it sets one part of an address.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { createCaller } from '../src/callers.mjs';

const START = 'https://user:pw@a.example:8080/list/1?y=1&z=2#top';
const CHANGES = [
    {}, { search: '?page=2' }, { search: 'page=2' }, { search: '' }, { search: '?wd=繁花 a#b' },
    { pathname: '/detail/9' }, { pathname: 'detail/9' }, { pathname: '' }, { pathname: '/搜索/a?b#c' }, { pathname: '/a/../b' },
    { hash: 'end' }, { hash: '#end' }, { hash: '' }, { protocol: 'http' }, { protocol: 'http:' },
    { host: 'b.example' }, { host: 'b.example:81' }, { hostname: 'b.example' }, { hostname: 'bad/host' }, { port: '443' }, { port: 9000 }, { port: '' }, { port: 'x' },
    { username: 'me@x' }, { password: '' }, { href: 'https://c.example/new?q=1' },
    { pathname: '/p', search: '?q=1', hash: 'h' },
];
const PARTS = ['href', 'protocol', 'username', 'password', 'host', 'hostname', 'port', 'pathname', 'search', 'hash', 'origin'];
const apply = `(start, change, parts) => {
    const url = new URL(start), params = url.searchParams;
    Object.assign(url, change);
    const read = () => [...parts.map(part => url[part]), [...params].join('|'), String(url), JSON.stringify(url)];
    const before = read();
    params.set('more', '1');
    return [before, read(), params === url.searchParams];
}`;

test('setting a part of an address rewrites the rest, as a real URL does', { skip: !helperPath() && 'yx-tvscript not built' }, async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-url-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    fs.writeFileSync(path.join(folder, 'url.js'), `const apply = ${apply};
export default { init() {}, home() { return JSON.stringify({ class: [], got: ${JSON.stringify(CHANGES)}.map(change => apply(${JSON.stringify(START)}, change, ${JSON.stringify(PARTS)})),
    invalid: (() => { const url = new URL(${JSON.stringify(START)}); try { url.href = 'nope'; } catch { return url.href; } })(),
    data: (() => { const url = new URL('data:text/plain,hi'); url.hash = 'x'; return url.href; })() }); } };`);
    const sub = await openSubscription(path.join(folder, 'url.js'));
    const caller = await createCaller({ site: sub.config.sites[0], origin: sub.origin, device: 'iphone', sandbox: 'off' });
    try {
        const { result } = await caller.call({});
        const real = eval(apply);
        for (const [index, change] of CHANGES.entries()) assert.deepEqual(result.got[index], real(START, change, PARTS), JSON.stringify(change));
        assert.equal(result.invalid, START);
        assert.equal(result.data, 'data:text/plain,hi#x');
    } finally { caller.close(); }
});
