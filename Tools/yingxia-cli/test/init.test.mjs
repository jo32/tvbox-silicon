import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));
const names = ['Movies', '影源 "HD"', "Alice's movies", 'C:\\new\\test', 'First\nSecond\rThird\u2028Fourth\u2029Last', '$& $$ $` $\' {{key}} {{name}} {{nameJSON}}'];

for (const type of ['js', 'py', 'api']) {
    test(`init ${type} preserves names in valid generated files`, t => {
        const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-init-'));
        t.after(() => fs.rmSync(root, { recursive: true, force: true }));
        for (const [index, name] of names.entries()) {
            const folder = path.join(root, String(index));
            execFileSync(process.execPath, [cli, 'init', folder, '--type', type, '--key', 'demo', '--name', name]);
            const site = JSON.parse(fs.readFileSync(path.join(folder, 'tvbox.json'), 'utf8')).sites[0];
            assert.equal(site.name, name);
            assert.equal(site.key, 'demo');
            if (type === 'js') execFileSync(process.execPath, ['--check', '--input-type=module'], { input: fs.readFileSync(path.join(folder, 'demo.js')) });
        }
    });
}

test('init Python names compile and getName returns the original text', t => {
    const python = 'python3';
    try { execFileSync(python, ['--version']); }
    catch (error) { if (error.code === 'ENOENT') return t.skip('python3 is not installed'); throw error; }
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-init-python-'));
    t.after(() => fs.rmSync(root, { recursive: true, force: true }));
    for (const [index, name] of names.entries()) {
        const folder = path.join(root, String(index));
        execFileSync(process.execPath, [cli, 'init', folder, '--type', 'py', '--key', 'demo', '--name', name]);
        const result = execFileSync(python, ['-c', `
import ast, json, pathlib, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding='utf-8')
compile(source, sys.argv[1], 'exec')
tree = ast.parse(source)
method = next(node for node in ast.walk(tree) if isinstance(node, ast.FunctionDef) and node.name == 'getName')
print(json.dumps(ast.literal_eval(method.body[0].value)))
`, path.join(folder, 'demo.py')], { encoding: 'utf8' });
        assert.equal(JSON.parse(result), name);
    }
});

test('init writes nothing when any target already exists', t => {
    for (const existing of ['tvbox.json', 'demo.js']) {
        const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-init-collision-'));
        t.after(() => fs.rmSync(root, { recursive: true, force: true }));
        const folder = path.join(root, 'site');
        fs.mkdirSync(folder);
        fs.writeFileSync(path.join(folder, existing), 'keep me');
        const result = spawnSync(process.execPath, [cli, 'init', folder, '--type', 'js', '--key', 'demo'], { encoding: 'utf8' });
        assert.notEqual(result.status, 0);
        assert.match(result.stderr, /already exists/);
        assert.deepEqual(fs.readdirSync(folder), [existing]);
        assert.equal(fs.readFileSync(path.join(folder, existing), 'utf8'), 'keep me');
        // Removing the collision lets the same command succeed on retry.
        fs.rmSync(path.join(folder, existing));
        execFileSync(process.execPath, [cli, 'init', folder, '--type', 'js', '--key', 'demo']);
        assert.deepEqual(fs.readdirSync(folder).sort(), ['demo.js', 'tvbox.json']);
    }
});

test('init keeps names that are not in Latin letters', t => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-init-names-'));
    t.after(() => fs.rmSync(root, { recursive: true, force: true }));
    // Folder: the key (and file name), the name shown.
    for (const [folder, key, name] of [['豆瓣电影', '豆瓣电影', '豆瓣电影'], ['影视 2', '影视_2', '影视 2'], ['my-site', 'my-site', 'my-site'], ['🎬', 'my_site', 'my_site']]) {
        const output = execFileSync(process.execPath, [cli, 'init', folder, '--type', 'js'], { cwd: root, encoding: 'utf8' });
        const site = JSON.parse(fs.readFileSync(path.join(root, folder, 'tvbox.json'), 'utf8')).sites[0];
        assert.deepEqual([site.key, site.name], [key, name]);
        assert.equal(decodeURIComponent(site.api), `./${key}.js`);
        assert.ok(fs.existsSync(path.join(root, folder, `${key}.js`)));
        assert.match(output, new RegExp(` ${key} home`));
        const sites = JSON.parse(execFileSync(process.execPath, [cli, 'lint', path.join(folder, 'tvbox.json'), '--json'], { cwd: root, encoding: 'utf8' }));
        assert.deepEqual(sites, [], 'the script is found and has no problems');
    }
});

test('init prints commands that work for a folder with a space', { skip: process.platform === 'win32' }, t => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-init-space-'));
    t.after(() => fs.rmSync(root, { recursive: true, force: true }));
    const output = execFileSync(process.execPath, [cli, 'init', "Alice's 源"], { cwd: root, encoding: 'utf8' }).replace(/\x1b\[[\d;]*m/g, '');
    const typed = /yingxia check (.*?tvbox\.json'?) {2,}/.exec(output)[1];
    assert.equal(execFileSync('sh', ['-c', `cat ${typed}`], { cwd: root, encoding: 'utf8' }), fs.readFileSync(path.join(root, "Alice's 源", 'tvbox.json'), 'utf8'));
});
