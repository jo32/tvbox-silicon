import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { missingHostAssets } from '../src/commands/doctor.mjs';

test('doctor names a missing Venera entry file, not just an empty folder (#9026)', () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-doctor-'));
    const quickjs = path.join(root, 'quickjs');
    fs.mkdirSync(path.join(quickjs, 'venera'), { recursive: true });
    fs.mkdirSync(path.join(quickjs, 'tvbox'), { recursive: true });
    fs.mkdirSync(path.join(quickjs, 'js'), { recursive: true });
    fs.writeFileSync(path.join(quickjs, 'tvbox', 'prelude.js'), 'x');
    fs.writeFileSync(path.join(quickjs, 'js', 'a.js'), 'x');
    fs.writeFileSync(path.join(quickjs, 'venera', 'other.js'), 'x');
    const missing = missingHostAssets({ scriptHost: root, pythonHost: root, javaHost: root, nodeHost: null, quickjs }, 'linux');
    assert.ok(missing.includes('quickjs/venera/init.js'));
    assert.ok(missing.includes('quickjs/venera/prelude.js'));
    assert.ok(!missing.includes('quickjs/venera/'));
});
