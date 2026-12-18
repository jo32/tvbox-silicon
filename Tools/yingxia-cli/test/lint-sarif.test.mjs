import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../bin/yingxia.mjs', import.meta.url));

// A local subscription in a folder: a source with a duplicate key, one without a name, and a JavaScript spider that
// uses require() on its second line.
function project(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-sarif-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    fs.mkdirSync(path.join(dir, 'js'));
    fs.writeFileSync(path.join(dir, 'js', 'one.js'), "// one\nconst fs = require('fs');\nexport default {};\n");
    fs.writeFileSync(path.join(dir, 'tvbox.json'), JSON.stringify({ sites: [
        { key: 'one', name: 'One', type: 3, api: './js/one.js' },
        { key: 'two', type: 1, api: 'https://example.invalid/api' },
        { key: 'one', name: 'Again', type: 1, api: 'https://example.invalid/api' },
    ] }, null, 2));
    return dir;
}
const run = (dir, ...args) => spawnSync(process.execPath, [cli, 'lint', ...args], { cwd: dir, encoding: 'utf8', env: { ...process.env, NO_COLOR: '1' } });

test('lint --sarif: SARIF 2.1.0 at each file and line, with the same exit code', t => {
    const dir = project(t);
    const result = run(dir, 'tvbox.json', '--sarif');
    assert.equal(result.status, 1, result.stderr); // the repeated key is an error
    const log = JSON.parse(result.stdout);
    assert.equal(log.version, '2.1.0');
    const [runOne] = log.runs;
    assert.equal(runOne.tool.driver.name, 'yingxia lint');
    assert.deepEqual(runOne.tool.driver.rules.map(r => r.id), ['subscription', 'spider', 'iphone']);
    const at = r => r.locations?.[0]?.physicalLocation;
    const iphone = runOne.results.find(r => r.ruleId === 'iphone');
    assert.equal(iphone.level, 'warning');
    assert.deepEqual(at(iphone), { artifactLocation: { uri: 'js/one.js' }, region: { startLine: 2 } });
    assert.match(iphone.message.text, /^one: require\(\) does not exist on iPhone/);
    const repeated = runOne.results.find(r => /repeats/.test(r.message.text));
    assert.equal(repeated.level, 'error');
    assert.equal(repeated.ruleIndex, 0);
    assert.equal(at(repeated).artifactLocation.uri, 'tvbox.json');
    const lines = fs.readFileSync(path.join(dir, 'tvbox.json'), 'utf8').split('\n');
    const keyLines = value => lines.flatMap((line, i) => line.includes(`"key": "${value}"`) ? [i + 1] : []);
    assert.equal(at(repeated).region.startLine, keyLines('one')[1]); // the repeated one, not the first
    const unnamed = runOne.results.find(r => /missing "name"/.test(r.message.text));
    assert.equal(at(unnamed).region.startLine, keyLines('two')[0]);
});

test('lint: --json and text are as before, and --json with --sarif is refused', t => {
    const dir = project(t);
    const json = run(dir, 'tvbox.json', '--json');
    assert.equal(json.status, 1);
    for (const problem of JSON.parse(json.stdout)) {
        assert.deepEqual(Object.keys(problem).filter(k => !['level', 'where', 'message', 'line', 'code'].includes(k)), []);
    }
    const text = run(dir, 'tvbox.json');
    assert.match(text.stdout, /iphone\s+one:2 require\(\)/);
    const both = run(dir, 'tvbox.json', '--json', '--sarif');
    assert.notEqual(both.status, 0);
    assert.match(both.stderr, /choose one/);
});
