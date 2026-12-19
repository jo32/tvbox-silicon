import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

test('doctor --json exits nonzero when a check fails, like plain doctor', () => {
    const json = spawnSync(process.execPath, [cli, 'doctor', '--json'], { encoding: 'utf8' });
    const report = JSON.parse(json.stdout);
    const ok = Object.values(report.checks).every(check => check.ok);
    assert.equal(json.status, ok ? 0 : 1);
    const plain = spawnSync(process.execPath, [cli, 'doctor'], { encoding: 'utf8' });
    assert.equal(plain.status, json.status);
});
