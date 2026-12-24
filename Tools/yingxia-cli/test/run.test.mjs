import test from 'node:test';
import assert from 'node:assert/strict';
import { splitRun, paramsFor, comicParams } from '../src/commands/run.mjs';

test('run: no method word still means home for a single spider or one site', () => {
    assert.deepEqual(splitRun([]), { siteName: undefined, method: 'home', args: [] });
    assert.deepEqual(splitRun(['demo']), { siteName: 'demo', method: 'home', args: [] });
    assert.deepEqual(splitRun(['demo', 'search', '繁花']),
        { siteName: 'demo', method: 'search', args: ['繁花'] });
});

test('run: a mistyped method is an error, not a silent home call', () => {
    assert.throws(() => splitRun(['demo', 'hom']), /unknown method hom/);
    assert.throws(() => splitRun(['demo', 'serach', '繁花']), /unknown method serach/);
});

test('run: extra method arguments are an error, not silently dropped', () => {
    assert.throws(() => paramsFor('home', ['extra']), /unexpected extra argument: extra/);
    assert.throws(() => paramsFor('detail', ['123', '456']), /unexpected extra argument: 456/);
    assert.throws(() => paramsFor('category', ['1', '2', '3']), /unexpected extra argument: 3/);
    assert.throws(() => paramsFor('search', ['繁花', '1', 'x']), /unexpected extra argument: x/);
    assert.throws(() => paramsFor('play', ['ep1', 'flag', 'x']), /unexpected extra argument: x/);
    assert.deepEqual(paramsFor('home', []), {});
    assert.deepEqual(paramsFor('detail', ['123']), { ac: 'detail', ids: '123' });
});

test('run: comic methods check their argument count too', () => {
    assert.throws(() => comicParams('info', []), /info needs 1 argument/);
    assert.throws(() => comicParams('ep', ['c1']), /ep needs 2 arguments/);
    assert.throws(() => comicParams('settings', ['x']), /unexpected extra argument: x/);
    assert.throws(() => comicParams('search', []), /search needs 1 argument/);
    assert.throws(() => comicParams('search', ['繁花', '2']), /unexpected extra argument: 2/);
    assert.deepEqual(comicParams('search', ['繁花']), { method: 'search', args: ['繁花'] });
    assert.deepEqual(comicParams('call', ['comic.loadInfo', 'c1']),
        { method: 'call', sourcePath: 'comic.loadInfo', args: ['c1'] });
});
