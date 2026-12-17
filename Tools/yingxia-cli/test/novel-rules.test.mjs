// The app's book source engine (ScriptAssets/legado/engine.js) on the app's QuickJS: rules must read a page as Legado's
// Jsoup does. The CLI doesn't run book sources; its tests are where the app's script assets run without a Mac.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { ScriptBridge } from '../src/device/bridge.mjs';
import { HEAP, Helper, QuickJSRunner, helperPath } from '../src/device/quickjs.mjs';

const assets = path.join(import.meta.dirname, '../../../Sources/TVCore/ScriptAssets');
const skip = !helperPath() && 'yx-tvscript not built';

// What NovelHost answers, as far as a rule on a given page needs it.
class NovelBridge extends ScriptBridge {
    async answer(operation, argument) {
        if (!operation.startsWith('novel.')) return super.answer(operation, argument);
        return ['novel.store', 'novel.flag'].includes(operation) ? '' : null;
    }
}

async function engine(t) {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-novel-'));
    const bridge = new NovelBridge({ assets, profile, label: 'novel', onLog() {} });
    const runner = new QuickJSRunner({ helper: new Helper(helperPath(), HEAP.iphone, () => {}), bridge });
    t.after(() => { runner.close(); fs.rmSync(profile, { recursive: true, force: true }); });
    for (const name of ['assets://tvbox/prelude.js', 'assets://legado/engine.js']) assert.ok(!await runner.run('M', 60, Buffer.from(name), Buffer.from(bridge.bundled(name))));
    const call = async (name, ...args) => {
        const { value, error } = await runner.evaluate(`Promise.resolve(__legado.${name}(${args.map(item => JSON.stringify(item)).join(', ')}))`, 30);
        assert.ok(!error && !value.error, error ?? value.error);
        return value.value;
    };
    await call('load', JSON.stringify({ bookSourceUrl: 'https://books.example', bookSourceName: 'Books' }));
    return (rule, page) => call('rule', rule, page, 'https://books.example/');
}

const PAGE = `<html><head>
<meta property="og:novel:author" content="甲"><meta property="og:novel:category" content="仙侠"><meta property="og:novel:status" content="连载">
</head><body>
<div class="info"><h1>Title</h1><p>作者：甲</p><p>字数：9万</p><span>x</span><p>最近更新 第9章</p></div>
<table><tr><td>a1</td><td>a2</td><td>a3</td></tr><tr><td>b1</td><td>b2</td><td>b3</td></tr></table>
<a href="/bookDir/1">Book</a> <a href="/x_2.html" class="next page">下一页</a> <a href="/y.html">下一页</a>
<div>外<b>目录</b></div><div data-id="7">目录 (1)</div><p>Chapter ABC</p>
</body></html>`;

for (const [what, rules] of Object.entries({
    'an attribute that matches a regex': [
        ['[property~=category|status]@content', ['仙侠', '连载']],
        ['@css:a[href~=(-|_)\\d+]:contains(下一页)@href', ['/x_2.html']],
        ['a[href~=/bookDir/]@text', ['Book']],
        ['a[href~=^/[a-z]\\.html$]@href', ['/y.html']],
        ['[property~="author"]@content', ['甲']],
        ['a[class~=^page]@href', []],
    ],
    'an attribute by the start of its name': [['[^data-]@text', ['目录 (1)']]],
    'a place among the siblings': [
        ['@css:td:eq(1)@text', ['a2', 'b2']],
        ['@css:.info p:eq(1)@text', ['作者：甲']],
        ['@css:td:lt(1)@text', ['a1', 'b1']],
        ['@css:td:gt(1)@text', ['a3', 'b3']],
    ],
    'text': [
        ['@css:p:matches(最近更新|字数)@text', ['字数：9万', '最近更新 第9章']],
        ['a:matches(^下一页$)@href', ['/x_2.html', '/y.html']],
        ['div:containsOwn(目录)@text', ['目录 (1)']],
        ['div:matchesOwn(\\(\\d\\))@text', ['目录 (1)']],
        ['p:contains(chapter abc)@text', ['Chapter ABC']],
        ['div:contains(\\(1\\))@text', ['目录 (1)']],
        ['p:not(:matches(作者|字数|更新))@text', ['Chapter ABC']],
        ['div:has(>b:contains(目录))@ownText', ['外']],
    ],
    'plain CSS as before': [
        ['[property$=author]@content', ['甲']],
        ['a[class=next page]@href', ['/x_2.html']],
        ['td:first-child@text', ['a1', 'b1']],
        ['td:nth-child(2)@text', ['a2', 'b2']],
        ['class.info@tag.p.0@text', ['作者：甲']],
    ],
})) {
    test(`book source rules select ${what}`, { skip }, async t => {
        const read = await engine(t);
        for (const [rule, want] of rules) assert.deepEqual(await read(rule, PAGE), want, rule);
    });
}
