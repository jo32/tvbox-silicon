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
test('one rule with several hits reports every hit, in line order', () => {
    const found = lintScript('python', 'import json\nfrom cryptography.hazmat.primitives.ciphers import Cipher\nfrom cryptography.hazmat.primitives import hashes\nimport cryptography\n');
    assert.deepEqual(found.map(f => f.line), [2, 3, 4]);
    assert.ok(found.every(f => f.message.startsWith('cryptography and cffi are not in the iOS Python')));
    assert.equal(found[0].code, 'from cryptography.hazmat.primitives.ciphers import Cipher');
    assert.equal(found[2].code, 'import cryptography');
});
test('one JavaScript rule with several hits reports every hit', () => {
    const found = lintScript('javascript', "const a = require('a');\nconst b = require('b');\n");
    assert.deepEqual(found.map(f => f.line), [1, 2]);
});
test('comment lines that mention a rule do not count as hits', () => {
    const found = lintScript('python', '# from cryptography.fernet import Fernet\nfrom cryptography.fernet import Fernet\n# import cryptography\n');
    assert.deepEqual(found.map(f => f.line), [2]);
    const jsFound = lintScript('javascript', "// const x = require('x');\nconst y = require('y');\n");
    assert.deepEqual(jsFound.map(f => f.line), [2]);
});
