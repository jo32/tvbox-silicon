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

test('a value option does not swallow the next option', () => {
    // update --version --check took "--check" as the version and dropped the flag,
    // so a forgotten value could turn a check into an install; encrypt --output
    // --check likewise wrote the file it was only asked to check.
    assert.throws(() => parse(['--host', '--check'], spec), /--host needs a value/);
    assert.throws(() => parse(['--host', '--port', '8686'], spec), /--host needs a value/);
    assert.throws(() => parse(['--host', '--'], spec), /--host needs a value/);
    assert.throws(() => parse(['--site', '--json'], spec), /--site needs a value/);
});

test('dash values still work in the = form, and negative numbers stay values', () => {
    assert.deepEqual(parse(['--host=--check'], spec).options, { host: '--check' });
    assert.deepEqual(parse(['--port', '-1'], spec).options, { port: '-1' });
    assert.deepEqual(parse(['--host', '-'], spec).options, { host: '-' });
});

test('a boolean flag rejects a value that is neither true nor false', () => {
    assert.deepEqual(parse(['--json=yes'], spec).options, { json: true });
    assert.deepEqual(parse(['--json=off'], spec).options, { json: false });
    // --json=banana used to read as true, and --no-json=false still read as false
    assert.throws(() => parse(['--json=banana'], spec), /--json must be true or false/);
    assert.throws(() => parse(['--no-json=false'], spec), /--no-json does not take a value/);
});

test('extra positional arguments are rejected, not silently ignored', () => {
    // check good.json does-not-exist.json checked only the first file and exited
    // green; update chek (no dashes) fell through to a real install.
    const one = { ...spec, maxPositional: 1 }, none = { ...spec, maxPositional: 0 };
    assert.deepEqual(parse(['sub.json', '--json'], one).positional, ['sub.json']);
    assert.throws(() => parse(['good.json', 'missing.json'], one), /unexpected extra argument: missing\.json/);
    assert.throws(() => parse(['--', 'a', 'b'], one), /unexpected extra argument: b/);
    assert.deepEqual(parse(['--check'], none).options, { check: true });
    assert.throws(() => parse(['chek'], none), /unexpected argument: chek/);
    // commands without a limit (encrypt, run) keep every positional
    assert.deepEqual(parse(['a', 'b', 'c'], spec).positional, ['a', 'b', 'c']);
});
