#!/usr/bin/env python3
"""Run the embedded host with a local CatPawOpen fixture and a phone HTTP client."""
import http.client
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
from urllib.parse import urlsplit

root = Path(__file__).resolve().parents[1]
host = subprocess.check_output(['node', '--input-type=module', '-e', """
import os from 'node:os';
import { privateAddress } from './Runtime/NodeHost/panel.mjs';
import assert from 'node:assert/strict';
for (const ip of ['127.0.0.1','172.32.0.1','100.64.0.1','8.8.8.8','::1']) assert(!privateAddress(ip));
console.log(Object.values(os.networkInterfaces()).flat().find(i => privateAddress(i.address))?.address || '');
"""], cwd=root, text=True).strip()
if not host:
    raise SystemExit('A private IPv4 interface is needed for the phone test')

with tempfile.TemporaryDirectory() as folder:
    job = Path(folder)
    (job / 'signal').touch()
    bundle = job / 'index.js'
    bundle.write_text("""
const fs = require('fs'), http = require('http');
exports.start = async () => {
    const file = __dirname + '/enabled';
    const sites = fs.existsSync(file) ? ['config', 'enabled'] : ['config'];
    const server = catServerFactory(async (req, res) => {
        let body = '';
        for await (const chunk of req) body += chunk;
        const page = 'http://127.0.0.1:' + server.address().port + '/website';
        if (req.url === '/config') return res.end(JSON.stringify({video:{sites}}));
        if (req.url.endsWith('/detail')) {
            const msg = http.request({host:'127.0.0.1', port:catDartServerPort(), path:'/msg', method:'POST'}, r => {
                r.resume();
                res.end(JSON.stringify({list:[{vod_content:body.includes('config-center') ? page : ''}]}));
            });
            return msg.end(JSON.stringify({action:'openInternalWebview', opt:{url:page}}));
        }
        if (req.url === '/full-config') return res.end('all sites');
        if (req.url === '/website') {
            res.setHeader('set-cookie','panel=login; HttpOnly');
            if (req.headers.accept?.includes('text/html')) {
                res.setHeader('Content-Type', 'text/html');
                return res.end(`<body><script>
                    fetch('/full-config').then(r => r.text()).then(list => {
                        if (list !== 'all sites') throw Error('missing list');
                        return fetch('/website/sites/list', {method:'PUT', headers:{'X-CatPaw-Panel':'1'}, body:'{"enabled":true}'});
                    })
                       .then(r => r.text()).then(t => document.body.textContent = t);
                </script></body>`);
            }
            return res.end('panel');
        }
        if (['/website/api/sites?q=a%20b', '/website/sites/list'].includes(req.url) && req.headers.cookie === 'panel=login'
            && !req.headers.authorization && body === '{"enabled":true}' &&
            req.method === 'PUT' && (req.url.includes('/api/') || req.headers['x-catpaw-panel'] === '1')) {
            fs.writeFileSync(file, body);
            return res.end('saved');
        }
        res.end('{}');
    });
    server.listen();
};
""")
    control = job / 'control'
    # Advance only the panel expiry timer on demand, without shortening production sessions.
    preload = job / 'clock.cjs'
    preload.write_text('''
const later = global.setTimeout;
global.setTimeout = (fn, ms, ...args) => {
    if (ms === 600000 && require('fs').existsSync(__dirname + '/expire')) ms = 50;
    return later(fn, ms, ...args);
};
''')
    process = subprocess.Popen(['node', '--require', str(preload), str(root / 'Runtime/NodeHost/main.mjs'), str(control), str(job / 'signal')])
    try:
        for _ in range(200):
            if control.exists() or process.poll() is not None:
                break
            time.sleep(.025)
        config = json.loads(control.read_text())

        def call(**data):
            conn = http.client.HTTPConnection('127.0.0.1', config['port'], timeout=8)
            conn.request('POST', '/call', json.dumps(data), {'x-yingxia-token': config['token']})
            result = json.load(conn.getresponse())
            conn.close()
            return result

        def source(**params):
            return json.loads(call(bundle=str(bundle), api='http://127.0.0.1:1/index.js',
                                   profile=folder, params=params)['result'])

        assert source(catConfig='1')['video']['sites'] == ['config']
        for entry in ['openInternalWebsite', 'config-center']:
            page = source(catPawOpen='/spider/settings/3', ids=entry)['list'][0]['vod_content']
            assert page.endswith('/website')
            assert 'error' in call(openPanel=entry, page=page, profile='wrong', host=host)
            assert 'error' in call(openPanel=entry, page=page + '/../call', profile=folder, host=host)
            link = urlsplit(call(openPanel=entry, page=page, profile=folder, host=host)['result'])

            def phone(path, verb='GET', headers=None, body=None, status=200):
                conn = http.client.HTTPConnection(link.hostname, link.port, timeout=3)
                conn.request(verb, path, body, headers or {})
                response = conn.getresponse()
                data = response.read()
                conn.close()
                assert response.status == status, (path, response.status, data[:60])
                return data, response.headers

            assert b'/pair' in phone('/')[0]
            phone('/website', status=403)
            phone('/pair', 'POST', {'X-Pair':'bad'}, status=403)
            pair = {'X-Pair':link.fragment, 'Origin':'http://' + link.netloc}
            cookie = phone('/pair', 'POST', pair, status=204)[1]['Set-Cookie'].split(';')[0]
            phone('/pair', 'POST', pair, status=403)
            auth = {'Cookie':cookie, 'Origin':pair['Origin'], 'Authorization':'private'}
            phone('/website', headers={**auth, 'Host':'example.org'}, status=403)
            phone('/website', headers={**auth, 'Origin':'http://example.org'}, status=403)
            for path in ['/call', '/config', '/spider/a/proxy', '/website/../call', '/website/%2e%2e/config']:
                phone(path, headers=auth, status=404)
            data, headers = phone('/website', headers=auth)
            assert data == b'panel' and 'Set-Cookie' not in headers
            assert phone('/full-config', headers=auth)[0] == b'all sites'
            phone('/full-config', 'PUT', auth, status=404)
            if entry == 'openInternalWebsite':
                auth['X-CatPaw-Panel'] = '1'
            path = '/website/sites/list' if entry == 'openInternalWebsite' else '/website/api/sites?q=a%20b'
            assert phone(path, 'PUT', auth, '{"enabled":true}')[0] == b'saved'
            call(closePanel='stale')
            phone('/website', headers=auth)
            call(closePanel=entry)
            try:
                phone('/website', headers=auth)
                raise AssertionError('Listener still open')
            except ConnectionRefusedError:
                pass
            assert call(restartBehind=page)['result']
            assert source(catConfig='1')['video']['sites'] == ['config', 'enabled']
        # Optional real browser check, with an isolated profile and no network proxy.
        if chrome := os.environ.get('PANEL_TEST_CHROME'):
            page = source(catPawOpen='/spider/settings/3', ids='config-center')['list'][0]['vod_content']
            url = call(openPanel='browser', page=page, profile=folder, host=host)['result']
            browser = subprocess.run([chrome, '--headless', '--no-first-run', '--no-proxy-server',
                                      '--disable-background-networking', '--user-data-dir=' + str(job / 'chrome'),
                                      '--virtual-time-budget=5000', '--dump-dom', url],
                                     capture_output=True, timeout=30)
            assert b'<body>saved</body>' in browser.stdout, browser.stdout[:300]
            call(closePanel='browser')
            print('Browser pairing and save passed')
        (job / 'expire').touch()
        page = source(catPawOpen='/spider/settings/3', ids='config-center')['list'][0]['vod_content']
        link = urlsplit(call(openPanel='expiry', page=page, profile=folder, host=host)['result'])
        time.sleep(.2)
        try:
            phone('/')
            raise AssertionError('Expired listener still open')
        except ConnectionRefusedError:
            pass
        print('Phone config sessions passed')
    finally:
        process.kill()
        process.wait()
