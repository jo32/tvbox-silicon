import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { startStatic } from '../src/static.mjs';

function fixture(t) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-static-'));
    t.after(() => fs.rmSync(root, { recursive: true, force: true }));
    fs.writeFileSync(path.join(root, 'tvbox.json'), '{"sites":[]}');
    return root;
}

test('malformed URL paths return 400 and leave the static server running', t => {
    const root = fixture(t);
    // Isolate the server so a regression's unhandled rejection cannot crash the test runner.
    const script = `
        import assert from 'node:assert/strict';
        import { get } from 'node:http';
        import { startStatic } from ${JSON.stringify(new URL('../src/static.mjs', import.meta.url).href)};
        const { server, port } = await startStatic(process.argv[1]);
        server.ref();
        try {
            for (const pathname of ['/%', '/%GG', '/%E0%A4%A', '/%FF', '//[']) {
                const status = await new Promise((resolve, reject) => {
                    get({ host: '127.0.0.1', port, path: pathname }, response => {
                        response.resume();
                        response.on('end', () => resolve(response.statusCode));
                    }).on('error', reject);
                });
                assert.equal(status, 400, pathname);
                const valid = await fetch('http://127.0.0.1:' + port + '/tvbox.json');
                assert.equal(valid.status, 200);
                assert.deepEqual(await valid.json(), { sites: [] });
            }
        } finally { await new Promise(resolve => server.close(resolve)); }
    `;
    const result = spawnSync(process.execPath, ['--input-type=module', '-e', script, root], { encoding: 'utf8', timeout: 10000 });
    assert.ifError(result.error);
    assert.equal(result.status, 0, result.stderr);
});

test('valid encoded file paths and missing files keep their existing responses', async t => {
    const root = fixture(t), filename = '测试 100%.json';
    fs.writeFileSync(path.join(root, filename), '{"encoded":true}');
    const { server, port } = await startStatic(root);
    t.after(() => new Promise(resolve => server.close(resolve)));
    const response = await fetch(`http://127.0.0.1:${port}/${encodeURIComponent(filename)}`);
    assert.equal(response.status, 200);
    assert.deepEqual(await response.json(), { encoded: true });
    const missing = await fetch(`http://127.0.0.1:${port}/missing.json`);
    assert.equal(missing.status, 404);
    assert.equal(await missing.text(), 'not found');
});

test('errors in a virtual file still return 500', async t => {
    const { server, port } = await startStatic(fixture(t), {
        virtual: { '/broken.json': () => { throw new Error('fixture failure'); } },
    });
    t.after(() => new Promise(resolve => server.close(resolve)));
    const response = await fetch(`http://127.0.0.1:${port}/broken.json`);
    assert.equal(response.status, 500);
    assert.equal(await response.text(), 'fixture failure');
});
