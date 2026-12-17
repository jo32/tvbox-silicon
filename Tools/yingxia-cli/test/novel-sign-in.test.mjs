// Signing in to a book source with the app's engine (ScriptAssets/legado/engine.js) on the app's QuickJS: a script that
// opens the website and waits for the viewer, as Legado's startBrowserAwait does.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { ScriptBridge } from '../src/device/bridge.mjs';
import { HEAP, Helper, QuickJSRunner, helperPath } from '../src/device/quickjs.mjs';

const assets = path.join(import.meta.dirname, '../../../Sources/TVCore/ScriptAssets');
const skip = !helperPath() && 'yx-tvscript not built';
const HOST = 'https://books.example', PAGE = `${HOST}/login`;

// What NovelHost answers: the source's store and a website that counts what it is asked.
class NovelBridge extends ScriptBridge {
    store = new Map();
    requests = [];
    async answer(operation, argument) {
        if (!operation.startsWith('novel.')) return super.answer(operation, argument);
        const request = operation === 'novel.flag' || operation === 'novel.log' ? {} : JSON.parse(argument);
        switch (operation) {
            case 'novel.store':
                if (request.op === 'get') return this.store.get(request.key) ?? '';
                if (request.op === 'set') this.store.set(request.key, request.value); else this.store.delete(request.key);
                return '';
            case 'novel.http': {
                this.requests.push(request);
                const cookie = Object.entries(request.headers).find(([name]) => name.toLowerCase() === 'cookie')?.[1] ?? '';
                const text = JSON.stringify({ path: new URL(request.url).pathname, number: this.requests.length, cookie });
                return JSON.stringify({ code: 200, url: request.url, headers: {}, base64: Buffer.from(text).toString('base64') });
            }
            case 'novel.webview': return JSON.stringify({ failed: 'shown in the background' });
            case 'novel.decode': return Buffer.from(request.base64, 'base64').toString('utf8');
        }
        return '';
    }
}

async function signIn(t, loginUrl) {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-novel-'));
    const bridge = new NovelBridge({ assets, profile, label: 'novel', onLog() {} });
    const runner = new QuickJSRunner({ helper: new Helper(helperPath(), HEAP.iphone, () => {}), bridge });
    t.after(() => { runner.close(); fs.rmSync(profile, { recursive: true, force: true }); });
    for (const name of ['assets://tvbox/prelude.js', 'assets://legado/engine.js']) assert.ok(!await runner.run('M', 60, Buffer.from(name), Buffer.from(bridge.bundled(name))));
    const call = async (name, ...args) => {
        const { value, error } = await runner.evaluate(`Promise.resolve(__legado.${name}(${args.map(item => JSON.stringify(item)).join(', ')}))`, 30);
        if (error ?? value.error) throw new Error(error ?? value.error);
        return value.value;
    };
    await call('load', JSON.stringify({ bookSourceUrl: HOST, bookSourceName: 'Books', loginUrl, loginUi: '[{"name":"Sign in","type":"button","action":"go()"}]' }));
    return { bridge, press: (action = 'go()', values = {}) => call('loginAction', values, action), done: (page = PAGE, cookies = 'sid=1') => call('keepCookies', page, cookies),
        submit: values => call('login', values), form: () => call('loginForm') };
}

test('a sign-in script goes on after the viewer is done on its page', { skip }, async t => {
    const { bridge, press, done } = await signIn(t, `function go() {
        java.toast('opening');
        source.put('taps', String(Number(source.get('taps') || 0) + 1));
        var key = JSON.parse(java.ajax('/key')).number;
        var page = java.startBrowserAwait('${PAGE},{"headers":{"X-From":"app"}}', 'Sign in', false);
        if (page.code() !== 200) throw 'not signed in';
        source.putLoginHeader(JSON.stringify({ Cookie: cookie.getCookie('${HOST}') }));
        java.toast('signed in ' + JSON.parse(page.body()).cookie + ', key ' + key + ', taps ' + source.get('taps'));
    }`);
    const opened = await press();
    assert.equal(opened.browser, PAGE);
    assert.deepEqual(opened.said, ['opening']);
    assert.deepEqual(bridge.requests.map(request => new URL(request.url).pathname), ['/key']);

    const after = await done();
    assert.equal(after.browser, undefined);
    assert.deepEqual(after.said, ['signed in sid=1, key 1, taps 1']);
    // The request before the page wasn't made again.
    assert.deepEqual(bridge.requests.map(request => new URL(request.url).pathname), ['/key', '/login']);
    assert.equal(bridge.requests[1].headers['X-From'], 'app');
    assert.equal(bridge.store.get('login:header'), '{"Cookie":"sid=1"}');
    // Done once more has nothing left to run.
    assert.deepEqual((await done()).said, []);
});

test('a script\'s own catch does not swallow the page, or change anything before it', { skip }, async t => {
    const { bridge, press, done } = await signIn(t, `function go() {
        try { java.startBrowserAwait('${PAGE}', 'Sign in'); java.toast('signed in'); }
        catch (error) { java.toast('failed'); source.put('failed', '1'); java.ajax('/failed'); }
    }`);
    const opened = await press();
    assert.equal(opened.browser, PAGE);
    assert.deepEqual(opened.said, []);
    assert.equal(bridge.store.has('v:failed'), false);
    assert.equal(bridge.requests.length, 0);
    assert.deepEqual((await done()).said, ['signed in']);
});

test('a script may open several pages, one after another', { skip }, async t => {
    const { press, done } = await signIn(t, `function go() {
        for (var step = 1; step <= 3; step++) { java.startBrowserAwait('${PAGE}/' + step, 'Step'); java.toast('step ' + step); }
    }`);
    assert.equal((await press()).browser, `${PAGE}/1`);
    for (const step of [1, 2]) {
        const next = await done(`${PAGE}/${step}`);
        assert.equal(next.browser, `${PAGE}/${step + 1}`);
        assert.deepEqual(next.said, [`step ${step}`]);
    }
    assert.deepEqual(await done(`${PAGE}/3`), { said: ['step 3'], values: {} });
});

test('startBrowser shows its page without stopping the script', { skip }, async t => {
    const { press, done } = await signIn(t, `function go() { java.startBrowser('${HOST}/help', 'Help'); java.toast('see the page'); }`);
    const opened = await press();
    assert.equal(opened.browser, `${HOST}/help`);
    assert.deepEqual(opened.said, ['see the page']);
    assert.deepEqual((await done(`${HOST}/help`)).said, []);
    const broken = await press(`java.startBrowser('${HOST}/help', 'Help'); throw 'no account'`);
    assert.equal(broken.browser, `${HOST}/help`);
    assert.deepEqual(broken.said, ['no account']);
    // Opened before a page the script waits for, it isn't shown again after that.
    assert.equal((await press(`java.startBrowser('${HOST}/help', 'Help'); java.startBrowserAwait('${PAGE}', 'Sign in')`)).browser, PAGE);
    assert.equal((await done()).browser, undefined);
});

test('the rest of a script can fail with its own message, and login() may open a page too', { skip }, async t => {
    const { press, done, submit, form } = await signIn(t, `function login() { java.startBrowserAwait('${PAGE}', 'Sign in'); java.toast('hello ' + source.getLoginInfoMap().get('name')); }
        function go() { java.startBrowserAwait('${PAGE}', 'Sign in'); throw 'wrong account'; }`);
    assert.equal((await press()).browser, PAGE);
    await assert.rejects(done(), /wrong account/);
    assert.equal((await submit({ name: 'me' })).browser, PAGE);
    assert.deepEqual((await done()).said, ['hello me']);
    assert.equal((await form()).signedIn, true);
});

test('a press that was left at its page does not run on with the next one', { skip }, async t => {
    const { press, done } = await signIn(t, `function go() { java.startBrowserAwait('${PAGE}', 'Sign in'); java.toast('signed in'); } function other() { java.toast('other'); }`);
    await press();
    assert.deepEqual((await press('other()')).said, ['other']);
    assert.deepEqual((await done()).said, []);
});
