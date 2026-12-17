// A home page whose recommendations (homeVod) fail, on both script hosts: the Mac's Node and the app's QuickJS prelude.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { createCaller } from '../src/callers.mjs';

async function homeOf(home, homeVod, device) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-home-'));
    fs.writeFileSync(path.join(folder, 'home.js'), `export default { init() {}, home() { return JSON.stringify(${JSON.stringify(home)}); }, homeVod() { ${homeVod} } };`);
    const sub = await openSubscription(path.join(folder, 'home.js'));
    const caller = await createCaller({ site: sub.config.sites[0], origin: sub.origin, device, sandbox: 'off' });
    try { return (await caller.call({})).result; } finally { caller.close(); fs.rmSync(folder, { recursive: true, force: true }); }
}

for (const device of ['mac', 'iphone']) {
    const skip = device === 'iphone' && !helperPath() && 'yx-tvscript not built';
    test(`failing recommendations leave the categories (${device})`, { skip }, async () => {
        const classes = [{ type_id: '1', type_name: 'Films' }], videos = [{ vod_id: '7', vod_name: 'A' }];
        for (const broken of ['throw new Error("page is down");', 'return "<html>";']) {
            assert.deepEqual((await homeOf({ class: classes }, broken, device)).class, classes);
            assert.deepEqual((await homeOf({ class: classes, list: videos }, broken, device)).list, videos);
        }
        assert.deepEqual(await homeOf({ class: classes }, `return ${JSON.stringify(JSON.stringify({ list: videos }))};`, device), { class: classes, list: videos });
        // With nothing else to show, the reason still reaches the viewer.
        await assert.rejects(homeOf({ class: [] }, 'throw new Error("page is down");', device), /page is down/);
    });
}
