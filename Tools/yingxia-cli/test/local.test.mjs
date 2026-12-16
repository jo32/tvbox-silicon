import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { openSubscription } from '../src/local.mjs';
import { fetchBytes } from '../src/fetch.mjs';
import { scriptURL, spiderURL } from '../src/subscription.mjs';

for (const extension of ['json', 'js', 'mjs', 'py', 'jar']) {
    test(`local ${extension} files keep literal filename characters in their URLs`, async t => {
        const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'yx-local-'));
        t.after(() => fs.rmSync(folder, { recursive: true, force: true }));
        const names = ['demo', 'demo#draft', 'demo%20copy', '中文 demo'];
        if (process.platform !== 'win32') names.push('demo?draft');
        const config = { sites: [{ key: 'demo', type: 1, api: 'https://example.test/api' }] };
        for (const name of names) {
            const file = path.join(folder, `${name}.${extension}`);
            const content = extension === 'json' ? JSON.stringify(config) : `fixture: ${name}.${extension}`;
            fs.writeFileSync(file, content);
            const sub = await openSubscription(file, { api: 'csp_Demo' });
            try {
                let url = sub.origin;
                if (extension === 'json') assert.deepEqual(sub.config, config);
                else {
                    const site = sub.config.sites[0];
                    assert.equal(site.key, name);
                    assert.equal(site.name, name);
                    if (extension === 'jar') {
                        assert.equal(site.api, 'csp_Demo');
                        url = spiderURL(sub.config, sub.origin);
                    } else url = scriptURL(site, sub.origin);
                }
                assert.equal(url.hash, '');
                assert.equal(url.search, '');
                assert.equal((await fetchBytes(url)).data.toString(), content, file);
            } finally {
                sub.local.server.closeAllConnections();
                await new Promise(resolve => sub.local.server.close(resolve));
            }
        }
    });
}
