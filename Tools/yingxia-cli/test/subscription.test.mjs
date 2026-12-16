import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runtimeOf, kindOf, extString, scriptURL, pluginURL, stableJSON, sniffRuntime } from '../src/subscription.mjs';

const origin = new URL('https://example.com/sub/tvbox.json');

test('Site.runtime routing', () => {
    assert.equal(runtimeOf({ type: 1, api: 'https://x/api.php' }), 'api');
    assert.equal(runtimeOf({ type: 3, api: './a.js' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './a.js?x=1' }), 'javascript');
    assert.equal(runtimeOf({ type: 3, api: './a.py' }), 'python');
    assert.equal(runtimeOf({ type: 3, api: 'py_demo', ext: './demo.py' }), 'python');
    assert.equal(runtimeOf({ type: 3, api: 'csp_Demo' }), 'jar');
    assert.equal(kindOf({ type: 3, api: './b.js', catPawOpen: '/spider/a/3' }), 'catpaw');
    assert.equal(runtimeOf({ type: 2, api: 'x' }), 'unsupported');
    assert.equal(runtimeOf({ type: 3, api: ' ' }), 'unsupported');
});

test('addresses resolve against the subscription', () => {
    assert.equal(scriptURL({ type: 3, api: './a.js' }, origin).href, 'https://example.com/sub/a.js');
    assert.equal(scriptURL({ type: 3, api: 'py_x', ext: '../x.py' }, origin).href, 'https://example.com/x.py');
    assert.equal(pluginURL({ jar: './s.jar;md5;abc' }, origin).href, 'https://example.com/sub/s.jar');
});

test('ext: sorted JSON, relative rule paths, legacy py_', () => {
    assert.equal(stableJSON({ b: 1, a: { d: 2, c: [3] } }), '{"a":{"c":[3],"d":2},"b":1}');
    assert.equal(extString({ type: 3, api: './a.js', ext: './rule.js' }, origin), 'https://example.com/sub/rule.js');
    // A bare relative ext means the same as the "./" form, as in the app, wherever the script lives.
    assert.equal(extString({ type: 3, api: './js/a.js', ext: 'rule.js' }, origin), 'https://example.com/sub/rule.js');
    assert.equal(extString({ type: 3, api: 'https://cdn.example/lib/a.js', ext: 'rule.js' }, origin), 'https://example.com/sub/rule.js');
    assert.equal(extString({ type: 3, api: 'py_x', ext: './x.py' }, origin), '');
    assert.equal(extString({ type: 3, api: './a.py', ext: { z: 1, a: 2 } }, origin), '{"a":2,"z":1}');
});

test('Python sniffing', () => {
    assert.equal(sniffRuntime(Buffer.from('import json\nfrom base.spider import Spider\n')), 'python');
    assert.equal(sniffRuntime(Buffer.from('PK\x03\x04')), null);
});
