#!/usr/bin/env python3
"""Exercise the embedded Node host against local HTTP/HTTPS sites (no external network)."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import urllib.request

root = Path(__file__).resolve().parents[1]
node = os.environ.get('NODE_BIN') or shutil.which('node') or str(root / 'build/ScriptHost/node')
with tempfile.TemporaryDirectory(prefix='yingxia-node-test-') as folder:
    job = Path(folder)
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-subj', '/CN=localhost', '-keyout', str(job / 'key.pem'), '-out', str(job / 'cert.pem')],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    (job / 'relisten').touch()
    # Model nodejs-mobile 18's defaults even when the check runs with desktop Node 19+.
    (job / 'runner.mjs').write_text('''
import http from 'node:http';
import https from 'node:https';
http.globalAgent.keepAlive = false;
https.globalAgent.keepAlive = false;
process.argv = ['node', process.argv[2], ...process.argv.slice(3)];
await import(process.argv[1]);
''')
    # A source that needs two requests to one upstream. A new TCP/TLS connection for its second
    # request is rejected, as sites that drop rapid repeat handshakes do. Only the fixture's own
    # self-signed certificate opts out of verification; the host must retain normal verification.
    (job / 'index.js').write_text('''
const http = require('http'), https = require('https'), fs = require('fs');
const path = require('path');
const servers = {};
exports.start = async () => {
  for (const [name, mod] of [['http', http], ['https', https]]) {
    const sockets = new Set();
    const handler = (req, res) => {
      sockets.add(req.socket);
      res.writeHead(sockets.size === 1 ? 200 : 503);
      res.end('site response');
    };
    const server = name === 'https' ? https.createServer({
      key: fs.readFileSync(path.join(__dirname, 'key.pem')),
      cert: fs.readFileSync(path.join(__dirname, 'cert.pem')),
    }, handler) : http.createServer(handler);
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    servers[name] = server;
  }
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    const name = req.url.includes('/https/') ? 'https' : 'http';
    const mod = name === 'https' ? https : http;
    const get = () => new Promise((resolve, reject) => {
      const r = mod.get({host: '127.0.0.1', port: servers[name].address().port,
                        rejectUnauthorized: false}, response => {
        response.resume(); response.on('end', () => resolve(response.statusCode));
      }); r.on('error', reject);
    });
    const first = await get();
    await new Promise(resolve => setImmediate(resolve));
    const second = await get();
    const ok = first === 200 && second === 200;
    res.writeHead(ok ? 200 : 500, {'content-type': 'application/json'});
    res.end(JSON.stringify(ok ? {list:[{vod_id:name, vod_name:'Found'}]} : {message:'The site rejected a new connection'}));
  });
  server.listen();
};
''')
    # A bundle that prints its own log, longer each time, until its heap is full. Handing that text to the main thread as a
    # message is what ran out in #9779's crash (Message::Serialize), and V8 then ended the whole host. 60 MB of text at most.
    (job / 'journal').mkdir()
    (job / 'journal' / 'index.js').write_text('''
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    let journal = '';
    for (let turn = 0; turn < 30; turn++) {
      for (let i = 0; i < 100000; i++) journal += 'line of output number';
      console.log(journal);
      await new Promise(resolve => setTimeout(resolve, 20));
    }
    res.end('{}');
  });
  server.listen();
};
''')
    (job / 'grow').mkdir()
    (job / 'grow' / 'index.js').write_text('''
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    if (req.url.includes('/grow/')) { const kept = []; for (;;) kept.push(new Array(100000).fill(kept.length)); }
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list: [{vod_id: 'ok', vod_name: 'Alive'}]}));
  });
  server.listen();
};
''')
    # A bundle that tries to start a process, in a worker that takes itself for an iPhone or Apple TV one: every way of
    # starting one must fail with an error the bundle can catch. On Apple TV Node aborted the app instead (#8220).
    (job / 'ios.cjs').write_text('''
const { workerData } = require('node:worker_threads');
if (workerData?.bundle?.includes('/starts/')) Object.defineProperty(process, 'platform', { value: 'ios' });
''')
    (job / 'starts').mkdir()
    (job / 'starts' / 'index.js').write_text('''
const cp = require('child_process');
exports.start = async () => {
  const named = await import('node:child_process');
  const ways = { spawn: () => cp.spawn('true'), exec: () => cp.exec('true'), execFile: () => cp.execFile('true'),
                 fork: () => cp.fork('none.js'), named: () => named.spawn('true'),
                 spawnSync: () => cp.spawnSync('true'), execSync: () => cp.execSync('true'),
                 execFileSync: () => cp.execFileSync('true'), namedSync: () => named.spawnSync('true') };
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    const list = Object.entries(ways).map(([way, start]) => {
      try { start().on('error', () => {}); return {vod_id: way, vod_name: 'started'}; } catch (e) { return {vod_id: way, vod_name: e.code}; }
    });
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list}));
  });
  server.listen();
};
''')
    # A bundle that logs what JSON can't write and throws a value its own uncaughtException listener logs, as the
    # xptv bundles' listener does. Node ends the bundle's worker (in nodejs-mobile 18 builds before workers, the app)
    # when a listener throws, so the bundle must still hold its count on the next call.
    (job / 'noisy').mkdir()
    (job / 'noisy' / 'index.js').write_text('''
process.on('uncaughtException', e => console.log('[uncaughtException]', e && e.message ? e.message : e));
let calls = 0;
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    const circular = {big: 10n}; circular.self = circular;
    console.log('noisy', circular, 10n);
    calls += 1;
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list: [{vod_id: String(calls), vod_name: 'Noisy'}]}));
    setTimeout(() => { throw circular; });
    setTimeout(() => { throw Object.create(null); });
  });
  server.listen();
};
''')
    # A bundle that keeps what it answered for as long as it runs, as the 9280.kstore.vip bundle keeps drive links (#2135).
    # Its answer names its own port, where its media proxy addresses point.
    (job / 'links').mkdir()
    (job / 'links' / 'index.js').write_text('''
let calls = 0;
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    calls += 1;
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list: [{vod_id: String(calls), vod_name: String(server.address().port)}]}));
  });
  server.listen();
};
''')
    # A bundle that reads its sites from the settings beside it.
    (job / 'settings').mkdir()
    (job / 'settings' / 'index.js').write_text('''
exports.start = async config => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    try { res.end(JSON.stringify({list: req.url.endsWith('/init') ? [] : config.sites.list})); }
    catch (error) { res.writeHead(500); res.end(JSON.stringify({message: error.message})); }
  });
  server.listen();
};
''')
    (job / 'given.config.js').write_text("exports.default = {sites: {list: [{vod_id: 'a', vod_name: 'Given'}]}};")
    # Bundles that take a second to answer a search, with a media route that streams for two seconds. The host runs with
    # YINGXIA_NODE_WORKERS=2: only two bundles' workers run at a time (#2956).
    for name in ('slow1', 'slow2', 'slow3'):
        (job / name).mkdir()
        (job / name / 'index.js').write_text('''
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    if (req.url === '/stream') {
      for (let i = 0; i < 20; i++) { res.write('x'); await new Promise(resolve => setTimeout(resolve, 100)); }
      res.end(); return;
    }
    await new Promise(resolve => setTimeout(resolve, 1000));
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list: [{vod_id: 'slow', vod_name: String(server.address().port)}]}));
  });
  server.listen();
};
''')
    # A bundle that prints far more than the host's own heap holds. Node passed a worker's output through that heap, and the
    # host, which is the app on iPhone, ended with it (#9249). The host gets 64 MB here, its workers 768 MB.
    (job / 'prints').mkdir()
    (job / 'prints' / 'index.js').write_text('''
exports.start = async () => {
  const server = globalThis.catServerFactory(async (req, res) => {
    for await (const ignored of req) {}
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    const text = 'x'.repeat(1 << 20);
    for (let i = 0; i < 100; i++) { console.log(text); process.stdout.write(text); process.stderr.write(Buffer.from(text)); }
    res.writeHead(200, {'content-type': 'application/json'});
    res.end(JSON.stringify({list: [{vod_id: 'ok', vod_name: 'Printed'}]}));
  });
  server.listen();
};
''')
    (job / 'heap.cjs').write_text("require('node:v8').setFlagsFromString('--max-old-space-size=768');")
    with (job / 'prints.log').open('w') as log:
        process = subprocess.Popen([node, '--max-old-space-size=64', '--require', str(job / 'heap.cjs'), str(root / 'Runtime/NodeHost/main.mjs'),
                                    str(job / 'prints.json'), str(job / 'relisten')], stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 10
            while not (job / 'prints.json').exists():
                assert process.poll() is None and time.monotonic() < deadline, 'the host did not start'
                time.sleep(.02)
            config = json.loads((job / 'prints.json').read_text())
            for _ in range(2):
                req = urllib.request.Request(f'http://127.0.0.1:{config["port"]}/call', headers={'x-yingxia-token': config['token']},
                                             data=json.dumps(dict(bundle=str(job / 'prints' / 'index.js'), api='http://127.0.0.1:1/index.js',
                                                                  profile=str(job / 'profile'), params={'catPawOpen': '/spider/ok/3', 'wd': 'test'})).encode())
                envelope = json.load(urllib.request.urlopen(req, timeout=60))
                assert 'Printed' in envelope.get('result', ''), envelope
                time.sleep(1)
                assert process.poll() is None, f'a bundle that prints a lot ended the host ({process.returncode})'
        finally:
            process.kill()
            process.wait(timeout=5)
        assert (job / 'prints.log').stat().st_size >= 600 << 20, 'what the bundle printed is missing'
    control = job / 'control.json'
    with (job / 'host.log').open('w') as log:
        process = subprocess.Popen([node, '--require', str(job / 'ios.cjs'), str(job / 'runner.mjs'), str(root / 'Runtime/NodeHost/main.mjs'),
                                    str(control), str(job / 'relisten')], stdout=log, stderr=log,
                                   env={**os.environ, 'YINGXIA_NODE_HEAP_MB': '64', 'YINGXIA_NODE_WORKERS': '2'})
        try:
            deadline = time.monotonic() + 10
            while not control.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise AssertionError((job / 'host.log').read_text())
                time.sleep(.02)
            config = json.loads(control.read_text())
            def send(data):
                req = urllib.request.Request(f'http://127.0.0.1:{config["port"]}/call',
                                             data=json.dumps(data).encode(),
                                             headers={'x-yingxia-token': config['token'], 'content-type':'application/json'})
                return json.load(urllib.request.urlopen(req, timeout=60))
            def call(bundle, api):
                return send(dict(bundle=str(bundle), api='http://127.0.0.1:1/index.js',
                                 profile=str(job / 'profile'), params={'catPawOpen': api, 'wd': 'test'}))
            for scheme in ('http', 'https'):
                envelope = call(job / 'index.js', f'/spider/{scheme}/3')
                assert 'error' not in envelope, envelope
                result = json.loads(envelope['result'])
                assert result['list'] == [{'vod_id':scheme, 'vod_name':'Found'}], result
            # A bundle that runs out of memory fails its call and ends alone: the host and the other bundle carry on,
            # and the bundle answers again on its next call.
            envelope = call(job / 'grow' / 'index.js', '/spider/grow/3')
            assert 'ran out of memory' in envelope.get('error', ''), envelope
            assert process.poll() is None, (job / 'host.log').read_text()
            envelope = call(job / 'index.js', '/spider/http/3')
            assert 'error' not in envelope, envelope
            envelope = call(job / 'journal' / 'index.js', '/spider/journal/3')
            assert process.poll() is None, f'a bundle printing a long log ended the host ({process.returncode})'
            assert 'ran out of memory' in envelope.get('error', ''), envelope
            envelope = call(job / 'grow' / 'index.js', '/spider/ok/3')
            assert json.loads(envelope.get('result', '{}')).get('list') == [{'vod_id': 'ok', 'vod_name': 'Alive'}], envelope
            envelope = call(job / 'starts' / 'index.js', '/spider/starts/3')
            assert 'error' not in envelope, envelope
            started = {way['vod_id']: way['vod_name'] for way in json.loads(envelope['result'])['list']}
            assert started == dict.fromkeys(('spawn', 'exec', 'execFile', 'fork', 'named',
                                              'spawnSync', 'execSync', 'execFileSync', 'namedSync'), 'ENOSYS'), started
            for count in ('1', '2'):
                envelope = call(job / 'noisy' / 'index.js', '/spider/noisy/3')
                assert 'error' not in envelope, envelope
                assert json.loads(envelope['result'])['list'] == [{'vod_id': count, 'vod_name': 'Noisy'}], envelope
                time.sleep(.3)
            assert process.poll() is None, (job / 'host.log').read_text()
            assert f"CATPAW_WORKER_EXIT {job / 'noisy' / 'index.js'}" not in (job / 'host.log').read_text(), (job / 'host.log').read_text()
            # Settings that couldn't be had fail the bundle's calls, and its next call starts it again with those the app
            # has by then, instead of failing until the app quits.
            def settings(path):
                return send(dict(bundle=str(job / 'settings' / 'index.js'), api='http://127.0.0.1:1/index.js', settings=path,
                                 profile=str(job / 'profile'), params={'catPawOpen': '/spider/site/3', 'wd': 'test'}))
            envelope = settings('')
            assert "reading 'list'" in envelope.get('error', ''), envelope
            envelope = settings(str(job / 'given.config.js'))
            assert json.loads(envelope.get('result', '{}')).get('list') == [{'vod_id': 'a', 'vod_name': 'Given'}], envelope
            # A media proxy address the drive refused restarts the bundle behind it, once it has run long enough: its next call
            # starts it afresh, without what it kept. A younger bundle, or an address of no bundle, is left alone.
            def links():
                envelope = call(job / 'links' / 'index.js', '/spider/links/3')
                assert 'error' not in envelope, envelope
                video = json.loads(envelope['result'])['list'][0]
                return video['vod_id'], video['vod_name']
            assert links()[0] == '1'
            count, port = links()
            assert count == '2'
            proxy = f'http://127.0.0.1:{port}/spider/links/3/proxy/baidu/session?pst=x'
            assert send({'restartBehind': proxy, 'olderThan': 3_600_000}) == {'result': False}
            assert send({'restartBehind': 'http://127.0.0.1:1/spider/links/3/proxy/x', 'olderThan': 0}) == {'result': False}
            assert links()[0] == '3'
            assert send({'restartBehind': proxy, 'olderThan': 0}) == {'result': True}
            assert links()[0] == '1', 'the restarted bundle kept its state'
            assert process.poll() is None, (job / 'host.log').read_text()
            # Each worker reserves address space of its own, and on iPhone and Apple TV the app ran out of it with a
            # worker for every bundle (#2956). A third bundle waits for one of two busy workers to finish, then ends it.
            def slow(name):
                envelope = call(job / name / 'index.js', f'/spider/{name}/3')
                assert 'error' not in envelope, envelope
                return int(json.loads(envelope['result'])['list'][0]['vod_name'])
            started = time.monotonic()
            with ThreadPoolExecutor(3) as pool:
                list(pool.map(slow, ('slow1', 'slow2', 'slow3')))
            assert time.monotonic() - started >= 1.9, 'a third worker started while two were busy'
            text = (job / 'host.log').read_text()
            assert 'CATPAW_IDLE_END' in text, text
            assert 'starting one more' not in text, text
            # A worker streaming through its media proxy is never ended for another bundle; an idle one is.
            port = slow('slow1')
            stream = urllib.request.urlopen(f'http://127.0.0.1:{port}/stream', timeout=30)
            slow('slow2')
            slow('slow3')
            assert stream.read() == b'x' * 20
            assert slow('slow1') == port, 'the streaming bundle was ended'
            assert process.poll() is None, (job / 'host.log').read_text()
            # Leaving the screen (BackgroundMemory) ends every idle bundle at once; one streaming through its media proxy
            # stays, and an ended bundle starts again on its next call.
            slow('slow2')
            stream = urllib.request.urlopen(f'http://127.0.0.1:{port}/stream', timeout=30)
            time.sleep(.1)
            assert send({'trim': True}) == {'result': 1}
            assert stream.read() == b'x' * 20
            assert slow('slow1') == port, 'the streaming bundle was ended'
            assert send({'trim': True}) == {'result': 1}
            assert send({'trim': True}) == {'result': 0}
            slow('slow2')
            assert process.poll() is None, (job / 'host.log').read_text()
        finally:
            process.terminate()
            process.wait(timeout=5)
print('Embedded Node host checks passed: HTTP and HTTPS source requests reuse upstream connections; '
      'a bundle that runs out of memory ends alone and starts again; logging never ends a bundle or the host; '
      'a bundle on iPhone or Apple TV gets an error for a process it tries to start; '
      'a refused media proxy restarts the bundle behind it; two workers run at a time, never ending a busy one; '
      'leaving the screen ends the idle bundles.')
