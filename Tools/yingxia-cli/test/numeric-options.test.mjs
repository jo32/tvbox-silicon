import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { callTimeout, servePort } from '../src/commands/common.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

function run(args) {
    const child = spawn(process.execPath, [cli, ...args], { timeout: 10000 });
    let stdout = '', stderr = '';
    child.stdout.on('data', data => { stdout += data; });
    child.stderr.on('data', data => { stderr += data; });
    return new Promise((resolve, reject) => {
        child.once('error', reject);
        child.once('close', code => resolve({ code, stdout, stderr }));
    });
}

test('valid numeric options keep their values and defaults', () => {
    assert.equal(callTimeout({}), undefined);
    assert.equal(callTimeout({ timeout: '60' }), 60);
    assert.equal(callTimeout({ timeout: '0.5' }), 0.5);
    assert.equal(servePort({}), 8686);
    assert.equal(servePort({ port: '8686' }), 8686);
    assert.equal(servePort({ port: '65535' }), 65535);
});

test('invalid numeric options are rejected by name', () => {
    for (const value of ['oops', 'NaN', 'Infinity', '', '0', '-1']) {
        assert.throws(() => callTimeout({ timeout: value }), /--timeout must be a positive number of seconds/, value);
    }
    for (const value of ['oops', 'NaN', 'Infinity', '', '0', '-1', '1.5', '65536']) {
        assert.throws(() => servePort({ port: value }), /--port must be an integer between 1 and 65535/, value);
    }
});

test('serve, run and check fail fast on invalid numeric options', async t => {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-numeric-'));
    t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
    const input = path.join(folder, 'tvbox.json');
    fs.writeFileSync(input, JSON.stringify({ sites: [{ key: 'fixture', type: 1, api: 'http://127.0.0.1:1/api', searchable: 0 }] }));

    // --port=0 and --port= used to bind an ephemeral port and print an unusable :0 address;
    // other bad values surfaced as a raw Node socket error that never named --port.
    for (const value of ['oops', '', '0', '65536']) {
        const result = await run(['serve', folder, '--host', '127.0.0.1', `--port=${value}`]);
        assert.equal(result.code, 1, value);
        assert.match(result.stderr, /--port must be an integer between 1 and 65535/);
        assert.equal(result.stdout, '');
    }

    // --timeout=oops/0/'' used to silently fall back to the default; a negative value
    // put the deadline in the past. Both run and check must reject them up front.
    for (const command of [['run', input, 'fixture', 'home'], ['check', input, '--json']]) {
        for (const value of ['oops', '', '0', '-1']) {
            const result = await run([...command, `--timeout=${value}`]);
            assert.equal(result.code, 1, `${command[0]} ${value}`);
            assert.match(result.stderr, /--timeout must be a positive number of seconds/);
            assert.equal(result.stdout, '');
        }
    }
});
