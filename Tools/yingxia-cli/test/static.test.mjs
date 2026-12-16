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

test('encoded traversal cannot serve a sibling directory with the same root prefix', async t => {
    const parent = fixture(t), root = path.join(parent, 'site'), sibling = path.join(parent, 'site-other');
    fs.mkdirSync(root);
    fs.mkdirSync(sibling);
    fs.writeFileSync(path.join(sibling, 'outside.json'), '{"outside":true}');
    fs.mkdirSync(path.join(root, 'nested'));
    fs.writeFileSync(path.join(root, 'nested', '..notes.json'), '{"inside":true}');
    fs.writeFileSync(path.join(root, '..notes.json'), '{"inside":true}');
    const { server, port } = await startStatic(root);
    t.after(() => new Promise(resolve => server.close(resolve)));
    const base = `http://127.0.0.1:${port}`;
    for (const method of ['GET', 'HEAD']) {
        for (const pathname of ['/..%2fsite-other/outside.json', '/%2e%2e%2fsite-other/outside.json']) {
            const response = await fetch(base + pathname, { method });
            const body = await response.text();
            assert.equal(response.status, 404, `${method} ${pathname}: ${body}`);
            assert.equal(body, method === 'HEAD' ? '' : 'not found');
        }
    }
    for (const pathname of ['/nested/..notes.json', '/..notes.json']) {
        const valid = await fetch(base + pathname);
        assert.equal(valid.status, 200);
        assert.deepEqual(await valid.json(), { inside: true });
    }
});

test('a symlink inside the root pointing outside it is not served', async t => {
    const root = fixture(t);
    const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-static-outside-'));
    t.after(() => fs.rmSync(outside, { recursive: true, force: true }));
    fs.writeFileSync(path.join(outside, 'secret.txt'), 'outside the served folder');
    fs.symlinkSync(path.join(outside, 'secret.txt'), path.join(root, 'link.txt'));
    const { server, port } = await startStatic(root);
    t.after(() => server.close());
    const linked = await fetch(`http://127.0.0.1:${port}/link.txt`);
    assert.equal(linked.status, 404);
    const inside = await fetch(`http://127.0.0.1:${port}/tvbox.json`);
    assert.equal(inside.status, 200);
});

test('virtual files use a case-insensitive content type, like real files', async t => {
    // The on-disk branch lowercases the extension before the MIME lookup, but the virtual branch
    // did not. A virtual resource named e.g. SUB.JS was served as application/octet-stream,
    // so spiders loaded from an uppercase-named virtual file were not recognised as scripts.
    const { server, port } = await startStatic(fixture(t), {
        virtual: {
            '/spider.JS': '// spider',
            '/config.JSON': '{}',
            '/normal.js': '// spider',
        },
    });
    t.after(() => new Promise(resolve => server.close(resolve)));
    const base = `http://127.0.0.1:${port}`;
    const expected = { '/spider.JS': 'text/javascript', '/config.JSON': 'application/json', '/normal.js': 'text/javascript' };
    for (const [pathname, type] of Object.entries(expected)) {
        const response = await fetch(base + pathname);
        assert.equal(response.status, 200, pathname);
        assert.match(response.headers.get('content-type'), new RegExp('^' + type), pathname);
    }
});
