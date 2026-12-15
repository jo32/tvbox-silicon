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
    assert.equal(extString({ type: 3, api: './a.js', ext: './rule.js' }, origin, new URL('https://cdn.example/lib/a.js')), 'https://example.com/sub/rule.js');
    assert.equal(extString({ type: 3, api: 'py_x', ext: './x.py' }, origin), '');
    assert.equal(extString({ type: 3, api: './a.py', ext: { z: 1, a: 2 } }, origin), '{"a":2,"z":1}');
});

test('Python sniffing', () => {
    assert.equal(sniffRuntime(Buffer.from('import json\nfrom base.spider import Spider\n')), 'python');
    assert.equal(sniffRuntime(Buffer.from('PK\x03\x04')), null);
});

test('a non-object ext reaches init unchanged, a rule path still resolves', () => {
    const script = new URL('https://example.com/sub/site.js');
    const site = ext => ({ type: 3, api: './site.js', ext });
    assert.equal(extString(site('abc123token'), origin, script), 'abc123token');
    assert.equal(extString(site(['a', 'b']), origin, script), '["a","b"]');
    assert.equal(extString(site(' {"token":"abc"}'), origin, script), ' {"token":"abc"}');
    assert.equal(extString(site(12345), origin, script), '12345');
    assert.equal(extString(site({ token: 'abc' }), origin, script), '{"token":"abc"}');
    assert.equal(extString(site('./rules/site.js'), origin, script), 'https://example.com/sub/rules/site.js');
    assert.equal(extString(site('rules.js'), origin, script), 'https://example.com/sub/rules.js');
});
