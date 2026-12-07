import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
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
