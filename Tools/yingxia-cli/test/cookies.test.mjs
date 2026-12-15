import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CookieJar } from '../src/cookies.mjs';

test('a Domain that is a public suffix or part of an IP is rejected', () => {
    const jar = new CookieJar();
    jar.store(new URL('https://example.com/'), ['session=abc; Domain=com; Path=/']);
    assert.equal(jar.header(new URL('https://bank.com/')), '');
    jar.store(new URL('http://192.168.1.10/'), ['lan=xyz; Domain=1.10; Path=/']);
    assert.equal(jar.header(new URL('http://10.0.1.10/')), '');
});

test('ordinary Domain cookies still work', () => {
    const jar = new CookieJar();
    jar.store(new URL('https://example.com/'), ['ok=1; Domain=example.com; Path=/']);
    assert.equal(jar.header(new URL('https://api.example.com/')), 'ok=1');
    jar.store(new URL('http://192.168.1.10/'), ['self=1; Domain=192.168.1.10; Path=/']);
    assert.equal(jar.header(new URL('http://192.168.1.10/')), 'self=1');
});
