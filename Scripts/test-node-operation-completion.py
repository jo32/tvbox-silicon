#!/usr/bin/env python3
"""Node operation completion, with local event gates (no external network or app build)."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.request
import uuid
from textwrap import dedent

parser = argparse.ArgumentParser()
parser.add_argument('--host-root', type=Path, default=Path(__file__).resolve().parents[1])
args, remaining = parser.parse_known_args()
node = os.environ.get('NODE_BIN') or shutil.which('node')


class Gates:
    def __init__(self):
        self.entered = {}
        self.counts = {}
        self.release = {}
        self.lock = threading.Lock()
        self.changed = threading.Condition(self.lock)
        gates = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                key = self.path.lstrip('/')
                with gates.lock:
                    event = gates.entered.setdefault(key, threading.Event())
                    gates.counts[key] = gates.counts.get(key, 0) + 1
                    gates.changed.notify_all()
                    release = gates.release.get(key)
                    event.set()
                if release and not release.wait(12):
                    self.send_error(504)
                    return
                self.send_response(200)
                self.end_headers()
                try:
                    self.wfile.write(b'{}')
                except (BrokenPipeError, ConnectionResetError):
                    pass  # A failing ownership regression can terminate the fixture's worker.

            def log_message(self, *unused):
                pass

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def hold(self, name):
        self.release[name] = threading.Event()

    def open(self, name):
        self.release[name].set()

    def seen(self, name, timeout=4):
        with self.lock:
            event = self.entered.setdefault(name, threading.Event())
        return event.wait(timeout)

    def close(self):
        for event in self.release.values():
            event.set()
        self.server.shutdown()
        self.server.server_close()

    def count(self, name, count, timeout=4):
        with self.changed:
            return self.changed.wait_for(lambda: self.counts.get(name, 0) >= count, timeout)


class CompletionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='node-operation-')
        self.job = Path(self.temp.name)
        self.gates = Gates()
        self.pool = ThreadPoolExecutor(20)
        (self.job / 'relisten').touch()
        self.log = (self.job / 'host.log').open('w')
        self.process = subprocess.Popen([
            node, str(args.host_root / 'Runtime/NodeHost/main.mjs'),
            str(self.job / 'control.json'), str(self.job / 'relisten'),
        ], stdout=self.log, stderr=self.log, env={**os.environ, 'YINGXIA_NODE_WORKERS': '1'})
        deadline = time.monotonic() + 8
        while not (self.job / 'control.json').exists():
            if self.process.poll() is not None or time.monotonic() > deadline:
                self.fail((self.job / 'host.log').read_text())
            time.sleep(.01)
        self.control = json.loads((self.job / 'control.json').read_text())

    def tearDown(self):
        self.gates.close()
        self.process.terminate()
        self.process.wait(timeout=5)
        self.pool.shutdown(wait=True)
        self.log.close()
        if self.process.returncode not in (-15, 0):
            print((self.job / 'host.log').read_text())
        self.temp.cleanup()

    def send(self, value, timeout=10):
        req = urllib.request.Request(f'http://127.0.0.1:{self.control["port"]}/call',
                                     data=json.dumps(value).encode(), headers={
                                         'x-yingxia-token': self.control['token'],
                                         'content-type': 'application/json',
                                     })
        with urllib.request.urlopen(req, timeout=timeout) as response:
            return json.load(response)

    def status(self, operation, cancel=False):
        return self.send({'sourceOperation': 'cancel' if cancel else 'status', 'operationId': operation})

    def complete(self, operation):
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            state = self.status(operation)
            if state.get('completed') is True:
                return state
            time.sleep(.01)
        self.fail(f'operation did not complete: {state}; log={(self.job / "host.log").read_text()}')

    def bundle(self, name='source', startup=False):
        folder = self.job / name
        folder.mkdir()
        file = folder / 'index.js'
        base = f'http://127.0.0.1:{self.gates.server.server_port}/'
        file.write_text('''
const http = require('http');
const gate = key => new Promise((resolve, reject) => {
    const req = http.get(BASE + key, res => { res.resume(); res.on('end', resolve); });
    req.on('error', reject);
});
exports.start = async () => {
    await gate(NAME + '/startup');
    const server = globalThis.catServerFactory(async (req, res) => {
        let body = ''; for await (const chunk of req) body += chunk;
        if (req.url.endsWith('/init')) { await gate(NAME + '/init'); res.end('{}'); return; }
        const mode = JSON.parse(body || '{}').wd;
        try {
            await gate(NAME + '/entered');
            if (mode !== 'early') await gate(NAME + '/work');
            if (mode === 'exit') process.exit(7);
            res.end(JSON.stringify({list: [{vod_id: 'ok', vod_name: String(server.address().port)}]}));
        } finally {
            await gate(NAME + '/finally');
            await gate(NAME + '/finished');
        }
    });
    server.listen();
};
'''.replace('BASE', json.dumps(base)).replace('NAME', json.dumps(name)))
        if startup:
            self.gates.hold(name + '/startup')
        return file

    def input(self, bundle, operation, mode='early'):
        return {'operationId': operation, 'bundle': str(bundle), 'api': 'http://127.0.0.1:1/index.js',
                'profile': str(bundle.parent / 'profile'), 'params': {'catPawOpen': '/spider/test/3', 'wd': mode}}

    def redirect_bundle(self):
        bundle = self.bundle()
        base = f'http://127.0.0.1:{self.gates.server.server_port}/'
        bundle.write_text('''
const http = require('http');
const gate = key => new Promise((resolve, reject) => {
    const req = http.get(BASE + key, res => { res.resume(); res.on('end', resolve); });
    req.on('error', reject);
});
exports.start = async () => {
    const server = globalThis.catServerFactory(async (req, res) => {
        let body = ''; for await (const chunk of req) body += chunk;
        if (req.url.endsWith('/init')) { res.end('{}'); return; }
        const mode = JSON.parse(body || '{}').wd;
        const url = new URL(req.url, 'http://127.0.0.1');
        const hop = req.url.endsWith('/search') ? 'search' : url.pathname.slice(1);
        if (hop === 'target') res.once('close', () => { gate('redirect/closed').catch(() => {}); });
        try {
            if (hop === 'search') res.writeHead(302, {location: '/middle?mode=' + mode});
            else if (hop === 'middle') res.writeHead(307, {location: 'http://127.0.0.1:' + server.address().port + '/target?mode=' + mode});
            else {
                if (mode === 'blocked') await gate('redirect/work');
                res.end(JSON.stringify({list: [{vod_id: 'ok', vod_name: mode, vod_remarks: req.method}]}));
                return;
            }
            res.end();
        } finally {
            await gate('redirect/' + hop + '/finally');
            await gate('redirect/' + hop + '/finished');
        }
    });
    server.listen();
};
'''.replace('BASE', json.dumps(base)))
        return bundle

    def test_redirect_target_finally_cannot_complete_the_operation(self):
        bundle = self.redirect_bundle()
        self.gates.hold('redirect/target/finally')
        operation = str(uuid.uuid4())
        answer = self.send(self.input(bundle, operation))
        self.assertEqual(json.loads(answer['result'])['list'],
                         [{'vod_id': 'ok', 'vod_name': 'early', 'vod_remarks': 'POST'}])
        self.assertTrue(self.gates.seen('redirect/search/finished'))
        self.assertTrue(self.gates.seen('redirect/middle/finished'))
        self.assertTrue(self.gates.seen('redirect/target/finally'))
        self.assertEqual(self.status(operation).get('completed'), False,
                         'a redirect predecessor acknowledged the target handler still in finally')
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False,
                         'cancelling the redirect chain bypassed its target finally')
        self.gates.open('redirect/target/finally')
        self.complete(operation)
        self.assertTrue(self.gates.seen('redirect/target/finished'))

    def test_redirect_chain_retains_every_predecessor_finally(self):
        bundle = self.redirect_bundle()
        for hop in ('search', 'middle', 'target'):
            self.gates.hold('redirect/' + hop + '/finally')
        operation = str(uuid.uuid4())
        self.assertIn('result', self.send(self.input(bundle, operation)))
        for hop in ('search', 'middle', 'target'):
            self.assertTrue(self.gates.seen('redirect/' + hop + '/finally'))
        self.assertEqual(self.status(operation).get('completed'), False)
        # The target finishes first. Both redirect predecessors still own returned-promise work.
        self.gates.open('redirect/target/finally')
        self.assertTrue(self.gates.seen('redirect/target/finished'))
        self.assertEqual(self.status(operation).get('completed'), False, 'the last HTTP hop released its predecessors')
        self.gates.open('redirect/middle/finally')
        self.assertTrue(self.gates.seen('redirect/middle/finished'))
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('redirect/search/finally')
        self.complete(operation)

    def test_redirect_cancellation_retains_work_until_its_finally_settles(self):
        bundle = self.redirect_bundle()
        self.gates.hold('redirect/work')
        self.gates.hold('redirect/target/finally')
        operation = str(uuid.uuid4())
        result = self.pool.submit(self.send, self.input(bundle, operation, 'blocked'))
        self.assertTrue(self.gates.seen('redirect/work'))
        self.assertTrue(self.gates.seen('redirect/search/finished'))
        self.assertTrue(self.gates.seen('redirect/middle/finished'))
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.assertTrue(self.gates.seen('redirect/closed'))
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('redirect/work')
        self.assertTrue(self.gates.seen('redirect/target/finally'))
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.gates.open('redirect/target/finally')
        self.complete(operation)
        self.assertIn('error', result.result(timeout=5))

    def test_redirect_to_external_server_has_no_worker_completion_lease(self):
        bundle = self.bundle()
        received = {}

        class ExternalHandler(BaseHTTPRequestHandler):
            def do_POST(self):
                received['headers'] = dict(self.headers)
                received['body'] = self.rfile.read(int(self.headers['content-length'])).decode()
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"list":[{"vod_id":"outside"}]}')

            def log_message(self, *unused):
                pass

        external = ThreadingHTTPServer(('127.0.0.1', 0), ExternalHandler)
        thread = threading.Thread(target=external.serve_forever, daemon=True)
        thread.start()
        bundle.write_text('''
exports.start = async () => {
    const server = globalThis.catServerFactory(async (req, res) => {
        for await (const ignored of req) {}
        if (req.url.endsWith('/init')) { res.end('{}'); return; }
        res.writeHead(302, {location: TARGET}); res.end();
    });
    server.listen();
};
'''.replace('TARGET', json.dumps(f'http://127.0.0.1:{external.server_port}/outside')))
        try:
            operation = str(uuid.uuid4())
            answer = self.send(self.input(bundle, operation))
            self.assertEqual(json.loads(answer['result']), {'list': [{'vod_id': 'outside'}]})
            self.complete(operation)
            self.assertEqual(json.loads(received['body'])['wd'], 'early')
            self.assertFalse(any(key.lower() == 'x-yingxia-request' for key in received['headers']),
                             'worker completion IDs must not be forwarded outside its server')
        finally:
            external.shutdown()
            external.server_close()

    def test_traditional_request_listener_keeps_its_server_receiver(self):
        bundle = self.bundle()
        bundle.write_text('''
exports.start = async () => {
    const server = globalThis.catServerFactory(function (req, res) {
        req.resume();
        res.end(JSON.stringify({list: [{vod_id: 'ok', vod_name: String(this === server),
            vod_content: this.marker || '', vod_remarks: this === server ? String(this.address().port) : ''}]}));
    });
    server.marker = 'bundle-server';
    server.listen();
};
''')
        answer = self.send(self.input(bundle, str(uuid.uuid4())))
        self.assertIn('result', answer)
        video = json.loads(answer['result'])['list'][0]
        self.assertEqual(video['vod_name'], 'true', 'the listener lost http.Server as its receiver')
        self.assertEqual(video['vod_content'], 'bundle-server')
        self.assertGreater(int(video['vod_remarks']), 0)

    def test_early_response_waits_for_handler_finally_and_keeps_worker_lease(self):
        bundle = self.bundle()
        self.gates.hold('source/finally')
        operation = str(uuid.uuid4())
        answer = self.send(self.input(bundle, operation))
        self.assertIn('result', answer)
        self.assertTrue(self.gates.seen('source/finally'))
        self.assertEqual(self.status(operation).get('completed'), False,
                         'an HTTP response is not the handler finally acknowledgement')
        other = self.bundle('other')
        second_id = str(uuid.uuid4())
        second = self.pool.submit(self.send, self.input(other, second_id))
        self.assertFalse(self.gates.seen('other/startup', .4), 'a busy worker was evicted before finally')
        self.gates.open('source/finally')
        self.complete(operation)
        self.assertTrue(self.gates.seen('source/finished'))
        self.assertIn('result', second.result(timeout=5))
        self.complete(second_id)

    def test_early_response_alone_must_not_make_worker_evictable(self):
        # This asserts the old resource-ownership bug directly, without depending on the new control protocol.
        bundle = self.bundle()
        self.gates.hold('source/finally')
        first = str(uuid.uuid4())
        self.assertIn('result', self.send(self.input(bundle, first)))
        self.assertTrue(self.gates.seen('source/finally'))
        other = self.bundle('other')
        second = self.pool.submit(self.send, self.input(other, str(uuid.uuid4())))
        self.assertFalse(self.gates.seen('other/startup', .4), 'early HTTP end evicted a handler still in finally')
        self.gates.open('source/finally')
        self.assertTrue(self.gates.seen('source/finished'))
        self.assertIn('result', second.result(timeout=5))

    def test_cancel_retains_work_and_late_result_through_finally(self):
        bundle = self.bundle()
        self.gates.hold('source/work')
        self.gates.hold('source/finally')
        operation = str(uuid.uuid4())
        result = self.pool.submit(self.send, self.input(bundle, operation, 'blocked'))
        self.assertTrue(self.gates.seen('source/work'))
        before = time.monotonic()
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.assertLess(time.monotonic() - before, 1, 'control requests waited behind source work')
        self.gates.open('source/work')
        self.assertTrue(self.gates.seen('source/finally'))
        self.assertEqual(self.status(operation).get('completed'), False, 'late result released the lease')
        self.gates.open('source/finally')
        self.complete(operation)
        self.assertIn('error', result.result(timeout=5))
        self.assertTrue(self.gates.seen('source/finished'))

    def test_disconnect_does_not_acknowledge_handler_completion(self):
        bundle = self.bundle()
        self.gates.hold('source/work')
        self.gates.hold('source/finally')
        operation = str(uuid.uuid4())
        connection = http.client.HTTPConnection('127.0.0.1', self.control['port'])
        connection.request('POST', '/call', json.dumps(self.input(bundle, operation, 'blocked')), {
            'x-yingxia-token': self.control['token'], 'content-type': 'application/json'})
        self.assertTrue(self.gates.seen('source/work'))
        connection.close()
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('source/work')
        self.assertTrue(self.gates.seen('source/finally'))
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('source/finally')
        self.complete(operation)

    def test_unknown_status_and_cancellation_before_original_post(self):
        bundle = self.bundle()
        operation = str(uuid.uuid4())
        self.assertEqual(self.status(operation), {'known': False, 'completed': False})
        self.assertEqual(self.status(operation, cancel=True).get('completed'), True)
        self.assertIn('error', self.send(self.input(bundle, operation)))
        self.assertFalse(self.gates.seen('source/startup', .1), 'a cancelled late POST started a worker')
        self.assertIn('error', self.status('not-an-operation-id', cancel=True))
        self.assertIn('error', self.send({'sourceOperation': 'unknown', 'operationId': str(uuid.uuid4())}))

    def test_cancel_during_startup_waits_for_startup_exit(self):
        bundle = self.bundle(startup=True)
        operation = str(uuid.uuid4())
        result = self.pool.submit(self.send, self.input(bundle, operation))
        self.assertTrue(self.gates.seen('source/startup'))
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.gates.open('source/startup')
        self.complete(operation)
        self.assertIn('error', result.result(timeout=5))
        self.assertFalse(self.gates.seen('source/init', .1), 'cancelled startup issued source work')

    def test_worker_exit_acknowledges_operation_and_host_survives(self):
        bundle = self.bundle()
        self.gates.hold('source/work')
        operation = str(uuid.uuid4())
        result = self.pool.submit(self.send, self.input(bundle, operation, 'exit'))
        self.assertTrue(self.gates.seen('source/work'))
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('source/work')
        self.assertIn('stopped', result.result(timeout=5).get('error', ''))
        self.complete(operation)
        self.assertIsNone(self.process.poll())

    def test_queued_start_cancel_does_not_start_that_bundle(self):
        first = self.bundle('first', startup=True)
        waiting = self.bundle('waiting')
        first_id, waiting_id = str(uuid.uuid4()), str(uuid.uuid4())
        first_call = self.pool.submit(self.send, self.input(first, first_id))
        self.assertTrue(self.gates.seen('first/startup'))
        waiting_call = self.pool.submit(self.send, self.input(waiting, waiting_id))
        deadline = time.monotonic() + 3
        while not self.status(waiting_id).get('known'):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.01)
        self.assertEqual(self.status(waiting_id, cancel=True).get('completed'), False)
        self.gates.open('first/startup')
        self.assertIn('result', first_call.result(timeout=5))
        self.assertIn('error', waiting_call.result(timeout=5))
        self.complete(waiting_id)
        self.assertFalse(self.gates.seen('waiting/startup', .1))

    def test_shared_startup_cancels_only_its_owner(self):
        bundle = self.bundle(startup=True)
        first_id, second_id = str(uuid.uuid4()), str(uuid.uuid4())
        first = self.pool.submit(self.send, self.input(bundle, first_id))
        self.assertTrue(self.gates.seen('source/startup'))
        second = self.pool.submit(self.send, self.input(bundle, second_id))
        deadline = time.monotonic() + 3
        while not self.status(second_id).get('known'):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.01)
        self.assertEqual(self.status(first_id, cancel=True).get('completed'), False)
        self.gates.open('source/startup')
        self.assertIn('error', first.result(timeout=5))
        self.assertIn('result', second.result(timeout=5))
        self.complete(first_id)
        self.complete(second_id)
        self.assertEqual(self.gates.counts['source/startup'], 1)
        self.assertEqual(self.gates.counts['source/entered'], 1)

    def test_duplicate_id_never_replays_or_finishes_live_work(self):
        bundle = self.bundle()
        self.gates.hold('source/finally')
        operation = str(uuid.uuid4())
        self.assertIn('result', self.send(self.input(bundle, operation)))
        self.assertTrue(self.gates.seen('source/finally'))
        self.assertIn('error', self.send(self.input(bundle, operation)))
        self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('source/finally')
        self.complete(operation)
        self.assertIn('error', self.send(self.input(bundle, operation)))
        self.assertEqual(self.gates.counts['source/entered'], 1)

    def test_worker_cancellation_overtakes_its_loopback_http_request(self):
        bundle = self.bundle()
        script = dedent('''
            import assert from 'node:assert/strict';
            import http from 'node:http';
            import { pathToFileURL } from 'node:url';
            import { Worker } from 'node:worker_threads';
            const worker = new Worker(pathToFileURL(process.argv[1]), {
                workerData: {bundle: process.argv[2], messagesPort: 0}, execArgv: [],
            });
            const message = test => new Promise((resolve, reject) => {
                const timer = setTimeout(() => { worker.off('message', listener); reject(new Error('worker reply timed out')); }, 2000);
                const listener = value => { if (!test(value)) return; clearTimeout(timer); worker.off('message', listener); resolve(value); };
                worker.on('message', listener);
            });
            try {
                const ready = await message(value => 'ready' in value);
                const id = '01234567-0123-4567-89ab-0123456789ab';
                const cancelled = message(value => value.requestFinished === id);
                worker.postMessage({cancelRequest: id});
                await cancelled;
                await assert.rejects(new Promise((resolve, reject) => {
                    const req = http.request({host: '127.0.0.1', port: ready.port, method: 'POST', path: '/spider/test/3/search',
                        headers: {'x-yingxia-request': id}}, response => { response.resume(); response.on('end', resolve); });
                    req.on('error', reject); req.end('{"wd":"early"}');
                }));
            } finally { await worker.terminate(); }
        ''')
        result = subprocess.run([node, '--input-type=module', '-e', script,
                                 str(args.host_root / 'Runtime/NodeHost/worker.mjs'), str(bundle)],
                                capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.gates.seen('source/entered', .1))

    def test_operation_registry_capacity_never_evicts_live_or_cancelled_ids(self):
        module = args.host_root / 'Runtime/NodeHost/operations.mjs'
        script = dedent('''
            import assert from 'node:assert/strict';
            import { pathToFileURL } from 'node:url';
            const { Operations } = await import(pathToFileURL(process.argv[1]));
            const ids = [1, 2, 3].map(value => `00000000-0000-0000-0000-${String(value).padStart(12, '0')}`);
            const registry = new Operations({maximum: 1, retained: 2, retainedMs: 100000});
            const live = registry.begin(ids[0]);
            assert.throws(() => registry.begin(ids[1]), /still running/);
            assert.deepEqual(registry.status(ids[1], true), {known: true, completed: true});
            assert.throws(() => registry.status(ids[2], true), /retained/);
            assert.deepEqual(registry.status(ids[0], true), {known: true, completed: false});
            assert.equal(live.controller.signal.aborted, true);
            registry.finish(ids[0], live);
            assert.throws(() => registry.begin(ids[1]), /cancelled/);
            assert.deepEqual(registry.status(ids[0]), {known: true, completed: true});
            assert.deepEqual(registry.status(ids[2]), {known: false, completed: false});
            registry.completed.set(ids[0], 0);
            registry.completed.set(ids[1], 0);
            assert.deepEqual(registry.status(ids[2], true), {known: true, completed: true});
        ''')
        result = subprocess.run([node, '--input-type=module', '-e', script, str(module)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_control_remains_reachable_with_sixteen_data_requests_occupied(self):
        bundle = self.bundle()
        self.gates.hold('source/work')
        self.gates.hold('source/finally')
        ids = [str(uuid.uuid4()) for unused in range(16)]
        calls = [self.pool.submit(self.send, self.input(bundle, operation, 'blocked')) for operation in ids]
        self.assertTrue(self.gates.count('source/work', 16), 'data requests did not all enter the worker')
        before = time.monotonic()
        for operation in ids:
            self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.assertLess(time.monotonic() - before, 2, 'control was queued behind data requests')
        self.gates.open('source/work')
        self.assertTrue(self.gates.count('source/finally', 16))
        for operation in ids:
            self.assertEqual(self.status(operation).get('completed'), False)
        self.gates.open('source/finally')
        for operation, call in zip(ids, calls):
            self.complete(operation)
            self.assertIn('error', call.result(timeout=5))

    def test_noncompleting_startup_terminates_worker_before_acknowledgement(self):
        folder = self.job / 'stuck'
        folder.mkdir()
        file = folder / 'index.js'
        base = f'http://127.0.0.1:{self.gates.server.server_port}/stuck/startup'
        file.write_text('''
const http = require('http');
exports.start = async () => {
    await new Promise((resolve, reject) => {
        const req = http.get(BASE, res => { res.resume(); res.on('end', resolve); }); req.on('error', reject);
    });
    await new Promise(() => {});
};
'''.replace('BASE', json.dumps(base)))
        operation = str(uuid.uuid4())
        call = self.pool.submit(self.send, self.input(file, operation), 35)
        self.assertTrue(self.gates.seen('stuck/startup'))
        self.assertEqual(self.status(operation, cancel=True).get('completed'), False)
        self.assertIn('did not start', call.result(timeout=32).get('error', ''))
        self.complete(operation)
        self.assertIn(f'CATPAW_WORKER_EXIT {file}', (self.job / 'host.log').read_text())


if __name__ == '__main__':
    unittest.main(argv=[__file__, *remaining], verbosity=2)
