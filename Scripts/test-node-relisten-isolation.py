#!/usr/bin/env python3
"""Relisten must recover healthy sources while another worker is stuck or still starting.

All bundles, sockets and lifecycle markers are local; no external service is contacted.
"""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
NODE = os.environ.get('NODE_BIN') or shutil.which('node')
BUNDLE = r'''
const fs = require('node:fs');
const path = require('node:path');
const { threadId, parentPort } = require('node:worker_threads');
const marker = name => path.join(__dirname, name);
let calls = 0, files;
exports.start = async () => {
  fs.writeFileSync(marker('booted'), String(threadId));
  if (fs.existsSync(marker('before-server'))) {
    await new Promise(resolve => setTimeout(resolve, 1800));
  }
  const server = globalThis.catServerFactory(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    if (req.url.endsWith('/init')) { res.end('{}'); return; }
    if (req.url.endsWith('/detail')) {
      res.end(JSON.stringify({list: [{vod_name: 'Show', vod_play_url: 'Episode$ep'}]})); return;
    }
    if (req.url.endsWith('/play')) {
      const url = `http://localhost:${JSON.parse(body).flag}/comments`;
      await fetch(`http://127.0.0.1:${globalThis.catDartServerPort()}/msg`, {
        method: 'POST', body: JSON.stringify({action: 'danmuPush', opt: {url}})
      });
      res.end('{}'); return;
    }
    if (req.url === '/close') { files.close(); res.end('closed'); return; }
    if (req.url === '/freeze') {
      res.end('frozen');
      setImmediate(() => {
        fs.writeFileSync(marker('frozen'), 'yes');
        for (;;) {}
      });
      return;
    }
    if (req.url === '/exit') { process.exit(0); return; }
    if (req.url === '/media') { res.end('media'); return; }
    res.end(JSON.stringify({list: [{vod_id: String(++calls), vod_name: String(server.address().port),
                                  thread: threadId, messages: globalThis.catDartServerPort()}]}));
  });
  await new Promise(resolve => server.listen(resolve));
  fs.writeFileSync(marker('listening'), String(server.address().port));
  if (fs.existsSync(marker('fail-relisten'))) {
    server.listen = () => { throw new Error('fixture listener failed'); };
  }
  if (fs.existsSync(marker('exit-relisten'))) {
    parentPort.on('message', message => { if (message.relisten) process.exit(0); });
  }
  if (fs.existsSync(marker('own-server'))) {
    // Beside it, a server of the bundle's own that its play links name. The system takes the socket under Node.
    files = require('node:http').createServer((req, res) => res.end('file ' + ++calls));
    await new Promise(resolve => files.listen(0, '127.0.0.1', resolve));
    fs.writeFileSync(marker('own-port'), String(files.address().port));
    fs.watch(marker('own-server'), () => files._handle?.close());
  }
  if (fs.existsSync(marker('after-server'))) {
    await new Promise(resolve => setTimeout(resolve, 1800));
  }
};
'''


class RelistenIsolationTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory(prefix='node-relisten-')
        self.job = Path(self.folder.name)
        self.control = self.job / 'control.json'
        self.signal = self.job / 'relisten'
        self.signal.touch()
        self.log = (self.job / 'host.log').open('w')
        self.process = subprocess.Popen(
            [NODE, str(ROOT / 'Runtime/NodeHost/main.mjs'), str(self.control), str(self.signal)],
            stdout=self.log, stderr=self.log,
            env={**os.environ, 'YINGXIA_NODE_WORKERS': '4', 'YINGXIA_NODE_HEAP_MB': '64'})
        self.wait(self.control.exists)

    def tearDown(self):
        self.process.terminate()
        self.process.wait(timeout=5)
        self.log.close()
        self.folder.cleanup()

    def wait(self, predicate, timeout=4):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if predicate():
                return
            if self.process.poll() is not None:
                self.fail((self.job / 'host.log').read_text())
            time.sleep(.01)
        self.fail('condition did not complete in %.1fs\n%s' % (timeout, (self.job / 'host.log').read_text()))

    def bundle(self, name, delay=None):
        folder = self.job / name
        folder.mkdir()
        (folder / 'index.js').write_text(BUNDLE)
        if delay:
            (folder / delay).touch()
        return folder

    def send(self, value):
        config = json.loads(self.control.read_text())
        request = urllib.request.Request(
            'http://127.0.0.1:%s/call' % config['port'], data=json.dumps(value).encode(),
            headers={'content-type': 'application/json', 'x-yingxia-token': config['token']})
        with urllib.request.urlopen(request, timeout=8) as response:
            return json.load(response)

    def call(self, bundle):
        envelope = self.send({'bundle': str(bundle / 'index.js'), 'api': 'http://127.0.0.1:1/index.js',
                              'profile': str(bundle / 'profile'),
                              'params': {'catPawOpen': '/spider/fixture/3', 'wd': 'test'}})
        self.assertNotIn('error', envelope)
        return json.loads(envelope['result'])['list'][0]

    def wake(self, timeout=1):
        before = json.loads(self.control.read_text())
        self.signal.write_text(str(time.monotonic()))
        self.wait(lambda: json.loads(self.control.read_text())['port'] != before['port'], timeout)
        after = json.loads(self.control.read_text())
        self.assertEqual(after['token'], before['token'])

    def test_control_and_healthy_source_recover_beside_a_frozen_worker(self):
        frozen = self.bundle('frozen')
        frozen_info = self.call(frozen)  # Its bundle is deliberately inserted first.
        healthy = self.bundle('healthy')
        healthy_info = self.call(healthy)
        old_media = 'http://127.0.0.1:%s/media' % healthy_info['vod_name']
        with urllib.request.urlopen('http://127.0.0.1:%s/freeze' % frozen_info['vod_name'], timeout=2) as response:
            self.assertEqual(response.read(), b'frozen')
        self.wait(lambda: (frozen / 'frozen').exists())
        self.wake()
        moved = self.send({'relocate': old_media})['result']
        with urllib.request.urlopen(moved, timeout=1) as response:
            self.assertEqual(response.read(), b'media')
        healthy_next = self.call(healthy)
        self.assertEqual(healthy_next['thread'], healthy_info['thread'])
        self.assertEqual(healthy_next['vod_id'], '2', 'relisten discarded healthy source state')
        self.assertNotEqual(healthy_next['messages'], healthy_info['messages'])
        self.wait(lambda: 'CATPAW_WORKER_EXIT' in (self.job / 'host.log').read_text(), timeout=4)
        self.assertEqual(self.send({'relocate': 'http://127.0.0.1:%s/media' % frozen_info['vod_name']}),
                         {'result': 'http://127.0.0.1:%s/media' % frozen_info['vod_name']})
        self.assertNotEqual(self.call(frozen)['thread'], frozen_info['thread'])

    def test_control_publication_does_not_wait_for_source_startup(self):
        slow = self.bundle('slow', 'before-server')
        with ThreadPoolExecutor(1) as pool:
            pending = pool.submit(self.call, slow)
            self.wait(lambda: (slow / 'booted').exists())
            self.wake()
            self.assertEqual(pending.result(timeout=5)['vod_id'], '1')

    def test_socket_created_before_ready_is_rebound_and_its_old_address_relocated(self):
        slow = self.bundle('slow', 'after-server')
        with ThreadPoolExecutor(1) as pool:
            pending = pool.submit(self.call, slow)
            self.wait(lambda: (slow / 'listening').exists())
            old_port = (slow / 'listening').read_text()
            self.wake()
            info = pending.result(timeout=5)
        self.assertNotEqual(info['vod_name'], old_port)
        self.assertEqual(self.send({'relocate': 'http://127.0.0.1:%s/media' % old_port}),
                         {'result': 'http://127.0.0.1:%s/media' % info['vod_name']})

    def test_a_server_the_bundle_opened_itself_listens_again_on_its_port(self):
        source = self.bundle('files', 'own-server')
        first = self.call(source)
        link = 'http://127.0.0.1:%s/s/1.mkv' % (source / 'own-port').read_text()

        def answer():
            try:
                with urllib.request.urlopen(link, timeout=1) as response:
                    return response.read().decode()
            except OSError:
                return None
        self.assertEqual(answer(), 'file 2')
        for count in ('3', '5'):
            (source / 'own-server').write_text(count)
            self.wait(lambda: answer() is None)
            self.wake()
            self.wait(lambda: (answer() or '').startswith('file '))
            self.assertEqual(self.call(source)['thread'], first['thread'])

    def test_danmaku_only_from_the_playing_bundles_live_server(self):
        source = self.bundle('comments', 'own-server')
        other = self.bundle('other', 'own-server')
        self.call(other)
        main = self.call(source)['vod_name']
        port = (source / 'own-port').read_text()

        def ask(bundle=source, **params):
            return json.loads(self.send({'bundle': str(bundle / 'index.js'), 'profile': str(bundle / 'profile'),
                                         'params': {'catPawOpen': '/spider/fixture/3', **params}})['result'])

        def comments(bundle=source):
            return ask(bundle, catDanmaku='1', name='Show', episode='Episode')

        ask(ids='show')
        ask(play='ep', flag=main)
        self.assertTrue(comments()['pushed'])
        ask(play='ep', flag=(other / 'own-port').read_text())
        self.assertFalse(comments()['pushed'])
        self.assertFalse(comments(other)['pushed'])
        ask(play='ep', flag=port)
        self.assertEqual(comments(), {'pushed': True, 'pending': False, 'url': f'http://127.0.0.1:{port}/comments'})
        with urllib.request.urlopen(f'http://127.0.0.1:{main}/close', timeout=2) as response:
            self.assertEqual(response.read(), b'closed')
        self.assertFalse(comments()['pushed'])

    def test_repeated_recovery_keeps_live_state_and_current_port_mapping(self):
        source = self.bundle('repeated')
        first = self.call(source)
        old_media = 'http://127.0.0.1:%s/media' % first['vod_name']
        for count in ('2', '3', '4'):
            self.wake()
            current = self.call(source)
            self.assertEqual(current['thread'], first['thread'])
            self.assertEqual(current['vod_id'], count)
            self.assertEqual(self.send({'relocate': old_media}),
                             {'result': 'http://127.0.0.1:%s/media' % current['vod_name']})

    def test_failed_rebind_removes_stale_mapping_and_does_not_delay_healthy_source(self):
        failed = self.bundle('failed')
        (failed / 'fail-relisten').touch()
        first = self.call(failed)
        healthy = self.bundle('healthy')
        healthy_first = self.call(healthy)
        self.wake()
        self.wait(lambda: 'CATPAW_WORKER_EXIT' in (self.job / 'host.log').read_text())
        old_media = 'http://127.0.0.1:%s/media' % first['vod_name']
        self.assertEqual(self.send({'relocate': old_media}), {'result': old_media})
        self.assertEqual(self.call(healthy)['thread'], healthy_first['thread'])
        self.assertNotEqual(self.call(failed)['thread'], first['thread'])

    def test_worker_exit_during_rebind_does_not_leave_recovery_waiting(self):
        ended = self.bundle('ended')
        (ended / 'exit-relisten').touch()
        first = self.call(ended)
        self.wake()
        self.wait(lambda: 'CATPAW_WORKER_EXIT' in (self.job / 'host.log').read_text())
        self.wake()
        self.assertNotEqual(self.call(ended)['thread'], first['thread'])

    def test_new_wake_publishes_a_new_generation_while_an_old_worker_is_still_unresponsive(self):
        frozen = self.bundle('frozen')
        first = self.call(frozen)
        with urllib.request.urlopen('http://127.0.0.1:%s/freeze' % first['vod_name'], timeout=2) as response:
            self.assertEqual(response.read(), b'frozen')
        self.wait(lambda: (frozen / 'frozen').exists())
        self.wake()
        self.wake()


if __name__ == '__main__':
    unittest.main(verbosity=2)
