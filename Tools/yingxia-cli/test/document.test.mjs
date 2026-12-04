import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { decodeDocument } from '../src/document.mjs';

test('plain JSON', () => assert.deepEqual(decodeDocument(Buffer.from('{"sites":[]}')), { sites: [] }));

test('comments, trailing commas and raw tabs inside strings', () => {
    const text = '// header\n{\n  # hash comment\n  "sites": [ {"key": "a\tb", "type": 3}, ], /* block */\n}';
    assert.deepEqual(decodeDocument(Buffer.from(text)), { sites: [{ key: 'a\tb', type: 3 }] });
});

test('image envelope: binary prefix, 8 alphanumerics, ** and base64', () => {
    const json = Buffer.from('{"sites":[{"key":"x"}]}').toString('base64');
    const data = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0, 1, 2]), Buffer.from('Abc12345**' + json)]);
    assert.deepEqual(decodeDocument(data), { sites: [{ key: 'x' }] });
});

test('CatVod 2423 encrypted configuration', () => {
    const key = 'mykey', iv = '1234567890abc';
    const pad = text => Buffer.concat([Buffer.from(text.toLowerCase()), Buffer.alloc(16 - text.length, 48)]);
    const cipher = crypto.createCipheriv('aes-128-cbc', pad(key), pad(iv));
    const body = Buffer.concat([cipher.update('{"sites":[{"key":"enc"}]}'), cipher.final()]);
    const hex = Buffer.concat([Buffer.from('$#' + key + '#$'), body, Buffer.from(iv)]).toString('hex');
    assert.ok(hex.startsWith('2423'));
    assert.deepEqual(decodeDocument(Buffer.from(hex)), { sites: [{ key: 'enc' }] });
});

test('a web page is refused like the app does', () => {
    assert.throws(() => decodeDocument(Buffer.from('<!DOCTYPE html><html></html>')), /web page/);
});
