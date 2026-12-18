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
const hits = (kind, text) => lintScript(kind, text).map(f => f.line);
test('Python process calls are found behind an alias or a parenthesised import', () => {
    assert.deepEqual(hits('python', 'import json, subprocess as sp\nsp.run(["ls"])\n'), [2]);
    assert.deepEqual(hits('python', 'import os as o\no.path.join("a")\no.system("ls")\n'), [3]);
    assert.deepEqual(hits('python', 'from os import (\n    path,\n    popen,\n)\n'), [1]);
    assert.deepEqual(hits('python', 'from os import (path)\npopen = 1\n'), []);
});
test('a missing Python module is found anywhere in an import list, on its own line', () => {
    assert.deepEqual(hits('python', 'import json, cffi\nimport re as r, execjs as js\n'), [1, 2]);
    assert.deepEqual(hits('python', 'import json\n\n\nfrom cryptography.fernet import Fernet\n'), [4]);
});
test('comments and docstrings that mention a rule are not hits', () => {
    assert.deepEqual(hits('javascript', "/*\n * Ported from Node: used require('crypto') and process.env.HOME.\n */\nlet a = 1; // was require('x')\n"), []);
    assert.deepEqual(hits('python', '"""Used subprocess.run and\nimport cffi\n"""\nx = 1  # subprocess.run\nlog("subprocess.run failed")\n'), []);
});
test('code after something that only looks like a comment is still checked', () => {
    for (const before of ["const u = 'https://a/';", 'const t = `a // b /*`;', 'const r = /[\'"]\\/\\//;', 'const d = b / c / e;', '/* note */']) {
        assert.deepEqual(hits('javascript', `${before} require('x');\n`), [1], before);
    }
    assert.deepEqual(hits('python', "s = 'it # is'; subprocess.run([])\nt = f\"{os.popen('ls').read()}\"\n"), [1, 2]);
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
test('JavaScript strings, template text and regular expressions that mention a rule are not hits', () => {
    assert.deepEqual(hits('javascript', 'log("require(x) is not available");\n'), []);
    assert.deepEqual(hits('javascript', "const help = 'process.env is Node only';\n"), []);
    assert.deepEqual(hits('javascript', 'const help = `module.exports and setImmediate(`;\n'), []);
    assert.deepEqual(hits('javascript', 'const pattern = /require\\(|process\\.env/;\n'), []);
    assert.deepEqual(hits('javascript', 'log("it\'s require(x)"); require("y");\n'), [1]);
});
test('code inside a template expression is still checked, and node: imports still count', () => {
    assert.deepEqual(hits('javascript', 'const s = `value: ${require("x")}`;\n'), [1]);
    assert.deepEqual(hits('javascript', 'const s = `value: ${"require(x)"}`;\n'), []);
    assert.deepEqual(hits('javascript', 'const s = `${/}/.test(t) ? process.env : ""}`;\n'), [1]);
    assert.deepEqual(hits('javascript', 'import fs from "node:fs";\n'), [1]);
    assert.deepEqual(hits('javascript', 'const fs = await import("node:fs");\n'), [1]);
    assert.deepEqual(hits('javascript', 'const name = "node:fs";\n'), []);
});
