import { test } from 'node:test';
import assert from 'node:assert/strict';
import { lintScript } from '../src/commands/lint.mjs';

test('JavaScript that only the Mac runs', () => {
    const found = lintScript('javascript', "const fs = require('fs');\n// require('x') in a comment\nlet n = Buffer.from('a').readUInt8(0);\n");
    assert.deepEqual(found.map(f => f.line), [1, 3]);
});
test('Python that iOS cannot run', () => {
    const found = lintScript('python', 'import json\nfrom cryptography.fernet import Fernet\nsubprocess.run(["ls"])\n');
    assert.equal(found.length, 2);
});
test('clean spiders pass', () => {
    assert.deepEqual(lintScript('javascript', 'export default { home() { return req(HOST).content; } }'), []);
    assert.deepEqual(lintScript('python', 'from Crypto.Cipher import AES\n'), []);
});
