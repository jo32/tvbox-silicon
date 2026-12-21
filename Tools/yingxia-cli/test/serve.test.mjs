import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createServer } from 'node:net';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { printDeviceLine } from '../src/commands/serve.mjs';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const freePort = () => new Promise(resolve => { const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); }); });

// Starts `yingxia serve <file>` in a folder with these files; `until` waits for the output to say something.
async function serve(t, files, entry, ...args) {
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-serve-'));
    for (const [name, text] of Object.entries(files)) fs.writeFileSync(path.join(folder, name), text);
    const port = await freePort();
    const child = spawn(process.execPath, [cli, 'serve', path.join(folder, entry), '--host', '127.0.0.1', '--port', String(port), ...args]);
    let output = '', check = () => { };
    for (const stream of [child.stdout, child.stderr]) stream.on('data', chunk => { output += chunk; check(); });
    t.after(() => { child.kill('SIGKILL'); fs.rmSync(folder, { recursive: true, force: true }); });
    const until = pattern => new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`no ${pattern} in:\n${output}`)), 15000);
        check = () => { if (pattern.test(output)) { clearTimeout(timer); resolve(output); } };
        check();
    });
    return { folder, until, address: `http://127.0.0.1:${port}/`, clear: () => { output = ''; } };
}
const two = JSON.stringify({ sites: [{ key: 'a', name: 'A', type: 1, api: 'https://a.test/' }, { key: 'b', name: 'B', type: 1, api: 'https://b.test/' }] });

test('serve warns about a subscription the app cannot read, at the start and after a save', async t => {
    const { folder, until, clear } = await serve(t, { 'tvbox.json': '{"sites":[ broken' }, 'tvbox.json');
    await until(/warning: tvbox\.json: not a TVBox configuration/);
    // The folder is watched from a moment after the first lines are out, so save until it notices.
    const save = async (text, pattern) => {
        clear();
        const write = () => fs.writeFileSync(path.join(folder, 'tvbox.json'), text), again = setInterval(write, 1500);
        write();
        try { return await until(pattern); } finally { clearInterval(again); }
    };
    assert.doesNotMatch(await save(two, /changed: tvbox\.json/), /warning/);
    await save('{"sites":', /changed: tvbox\.json[^]*warning: tvbox\.json: not a TVBox configuration/);
});

test('serve counts the sources it serves, not those of a tvbox.json beside a single spider', async t => {
    const folder = await serve(t, { 'tvbox.json': two }, 'tvbox.json');
    await folder.until(/2 sources in tvbox\.json/);
    const single = await serve(t, { 'tvbox.json': two, 'my.js': 'export default {}' }, 'my.js');
    await single.until(/1 source in my\.js/);
    assert.equal((await (await fetch(single.address + 'tvbox.json')).json()).sites[0].api, './my.js');
});

for (const name of ['my.yxjs', 'my.yxpy']) test(`serve wraps a private script in a subscription: ${name}`, async t => {
    const { until, address } = await serve(t, { [name]: 'sealed' }, name);
    await until(new RegExp(`1 source in ${name}`));
    const config = await (await fetch(address + 'tvbox.json')).json();
    assert.deepEqual(config.sites.map(site => [site.key, site.type, site.api]), [['my', 3, `./${name}`]]);
    assert.equal(await (await fetch(address + name)).text(), 'sealed');
});

test('serve says that a JAR needs its class name', async t => {
    const { until } = await serve(t, { 'spider.jar': 'PK' }, 'spider.jar');
    await until(/warning: .*name the class with --api/);
});

// A device log line that is valid JSON but not an object must not abort the batch (and drop the lines after it).
test('serve prints a non-object device log line as-is instead of throwing', t => {
    const written = [];
    const real = process.stdout.write;
    process.stdout.write = chunk => { written.push(String(chunk)); return true; };
    try {
        for (const line of ['null', '"just a string"', '123', '[]', 'not json']) {
            assert.doesNotThrow(() => printDeviceLine(line), line);
        }
    } finally { process.stdout.write = real; }
    const text = written.join('');
    assert.match(text, /null/);
    assert.match(text, /just a string/);
    // Real device lines still parse into their kind, so the readable format survives.
    written.length = 0;
    process.stdout.write = chunk => { written.push(String(chunk)); return true; };
    try { printDeviceLine(JSON.stringify({ kind: 'call', device: 'iPhone', method: 'home', ok: true, ms: 12 })); }
    finally { process.stdout.write = real; }
    assert.match(written.join(''), /iPhone/);
    assert.match(written.join(''), /home/);
});
