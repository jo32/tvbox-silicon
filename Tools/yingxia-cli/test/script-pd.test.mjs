// pd(html, rule, base) on both script hosts: the Mac's Node and the app's QuickJS prelude.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { createCaller } from '../src/callers.mjs';

const spider = `export default {
    init() {},
    home() { return JSON.stringify({ class: [] }); },
    search(input) { const [html, rule] = JSON.parse(input); return JSON.stringify({ list: [], address: pd(html, rule, 'https://site.example/list/') }); },
};`;

for (const device of ['mac', 'iphone']) {
    const skip = device === 'iphone' && !helperPath() && 'yx-tvscript not built';
    test(`pd gives an address or nothing (${device})`, { skip }, async t => {
        const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-pd-'));
        fs.writeFileSync(path.join(folder, 'pd.js'), spider);
        const sub = await openSubscription(path.join(folder, 'pd.js'));
        const caller = await createCaller({ site: sub.config.sites[0], origin: sub.origin, device, sandbox: 'off' });
        t.after(() => { caller.close(); fs.rmSync(folder, { recursive: true, force: true }); });
        const pd = async (html, rule) => (await caller.call({ wd: JSON.stringify([html, rule]), pg: '1' })).result.address;

        assert.equal(await pd('<img src="../p.jpg">', 'img&&src'), 'https://site.example/p.jpg');
        assert.equal(await pd('<a href="magnet:?xt=urn:btih:1">', 'a&&href'), 'magnet:?xt=urn:btih:1');
        // Nothing there: no attribute, an empty one, no element.
        for (const [html, rule] of [['<img src="/p.jpg">', 'img&&data-original'], ['<img src="">', 'img&&src'], ['<p></p>', 'img&&src']]) assert.equal(await pd(html, rule), '', rule);
        // A background picture, quoted or not.
        for (const url of [`'/bg.jpg'`, '&quot;/bg.jpg&quot;', '/bg.jpg', ' /bg.jpg ']) {
            assert.equal(await pd(`<i class="pic" style="width: 10px; background-image: url(${url}); color: red"></i>`, '.pic&&style'), 'https://site.example/bg.jpg', url);
        }
        assert.equal(await pd('<i style="color: red"></i>', 'i&&style'), '');
        assert.equal(await pd('<i data-style="/plain.jpg"></i>', 'i&&data-style'), 'https://site.example/plain.jpg');
    });
}
