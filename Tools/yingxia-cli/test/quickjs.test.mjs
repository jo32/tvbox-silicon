// Runs a spider on the real QuickJS helper (the app's engine): skipped when yx-tvscript is not built.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { helperPath } from '../src/device/quickjs.mjs';
import { openSubscription } from '../src/local.mjs';
import { createCaller } from '../src/callers.mjs';

const spider = `
let saved = '';
export default {
  async init(ext) { saved = ext; },
  async home() { return JSON.stringify({ class: [{ type_id: '1', type_name: 'A' }], ext: saved, local: (local.set('g','k','v'), local.get('g','k')), md5: md5X('a') }); },
  async category() { const r = req(HOST + '/data.json'); return JSON.stringify({ list: JSON.parse(r.content).list }); },
  async detail(id) { return JSON.stringify({ list: [{ vod_id: id, vod_play_from: 'A', vod_play_url: 'E1$' + HOST + '/v.m3u8' }] }); },
  async play(flag, id) { return JSON.stringify({ parse: 0, url: id }); },
  async search() { const b = Buffer.from('AB'); return JSON.stringify({ list: [], n: b.readUInt16BE(0) }); },
};
`;

test('a spider runs on the iPhone engine', { skip: !helperPath() && 'yx-tvscript not built' }, async () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-qjs-'));
    fs.writeFileSync(path.join(dir, 'tvbox.json'), JSON.stringify({ sites: [{ key: 'q', name: 'q', type: 3, api: './q.js', ext: 'hello' }] }));
    const sub = await openSubscription(path.join(dir, 'tvbox.json'));
    const host = `${sub.origin.protocol}//${sub.origin.host}`;
    fs.writeFileSync(path.join(dir, 'q.js'), `const HOST = ${JSON.stringify(host)};\n` + spider);
    fs.writeFileSync(path.join(dir, 'data.json'), JSON.stringify({ list: [{ vod_id: '7', vod_name: 'x' }] }));
    const caller = await createCaller({ site: sub.config.sites[0], origin: sub.origin, device: 'iphone' });
    try {
        const home = (await caller.call({})).result;
        assert.equal(home.class[0].type_id, '1');
        assert.equal(home.ext, 'hello', 'a non-JSON ext that is not a rule-file path reaches init unchanged, not as a made-up URL');
        assert.equal(home.local, 'v');
        assert.equal(home.md5, '0cc175b9c0f1b6a831c399e269772661');
        assert.equal((await caller.call({ t: '1', pg: '1' })).result.list[0].vod_id, '7');
        await assert.rejects(caller.call({ wd: 'x' }), /not a function/, 'Node-only Buffer methods fail like on iPhone');
    } finally { caller.close(); }
});
