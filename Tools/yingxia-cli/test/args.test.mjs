import test from 'node:test';
import assert from 'node:assert/strict';
import { parse } from '../src/args.mjs';

const spec = { boolean: ['json', 'verbose', 'check'], repeat: ['site'], value: ['host', 'port'], alias: { v: 'verbose' } };

test('known options parse as before', () => {
    const { options, positional } = parse(['sub.json', '--json', '--host', '127.0.0.1', '--port=8686', '--site', 'a', '--site=b'], spec);
    assert.deepEqual(options, { json: true, host: '127.0.0.1', port: '8686', site: ['a', 'b'] });
    assert.deepEqual(positional, ['sub.json']);
});

test('aliases and --no- boolean negation still work', () => {
    assert.deepEqual(parse(['-v'], spec).options, { verbose: true });
    assert.deepEqual(parse(['--no-json'], spec).options, { json: false });
    assert.deepEqual(parse(['--json=false'], spec).options, { json: false });
});

test('a mistyped option is rejected instead of silently ignored', () => {
    // update --chek must not fall through to actually installing
    assert.throws(() => parse(['--chek'], spec), /unknown option --chek/);
    // serve --hhost must not swallow the address and bind every network
    assert.throws(() => parse(['--hhost', '127.0.0.1'], spec), /unknown option --hhost/);
    assert.throws(() => parse(['--no-jsn'], spec), /unknown option --no-jsn/);
});

test('everything after -- stays positional, even option-like words', () => {
    const { options, positional } = parse(['--json', '--', '--chek', '-x'], spec);
    assert.deepEqual(options, { json: true });
    assert.deepEqual(positional, ['--chek', '-x']);
});

test('a value option without a value still errors', () => {
    assert.throws(() => parse(['--host'], spec), /--host needs a value/);
});
