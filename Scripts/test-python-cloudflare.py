#!/usr/bin/env python3
"""Cloudflare's check in Python sources (Runtime/PythonHost/host.py `relayed`): a check page sends the request
through the app's relay (Sources/TVCore/CloudflareRelay.swift), played here by a fake that answers like the app.

Runs with build/PythonHost's interpreter (Scripts/build-python-host.sh), whose site-packages has requests.
"""
import base64
import importlib.util
import json
import os
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PYTHON = ROOT / 'build/PythonHost/python/bin/python3'
if PYTHON.exists() and Path(sys.executable).resolve() != PYTHON.resolve() and not os.environ.get('CLOUDFLARE_TEST_ANY_PYTHON'):
    os.execv(str(PYTHON), [str(PYTHON), '-I', __file__, *sys.argv[1:]])
sys.path[:0] = [str(ROOT / 'Runtime/PythonHost'), str(ROOT / 'build/PythonHost/site-packages')]
spec = importlib.util.spec_from_file_location('cloudflare_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)
requests = host.requests

CHECK = b'<!DOCTYPE html><html><head><title>Just a moment...</title></head><body><script src="/cdn-cgi/challenge-platform/h/g/orchestrate/chl_page/v1"></script></body></html>'


def serve(handler):
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


class CloudflareTests(unittest.TestCase):
    def setUp(self):
        test = self
        self.origin_hits = []
        self.relayed = []
        self.relay_answer = None  # None: answer like the app, as if the check passed

        class Origin(BaseHTTPRequestHandler):
            def log_message(self, *_): pass

            def answer(self):
                test.origin_hits.append(self.path)
                if self.path.startswith('/open'):
                    body, status, headers = b'open page', 200, {}
                elif self.path.startswith('/blocked'):
                    body, status = b'<title>Attention Required! | Cloudflare</title>', 403
                    headers = {'Server': 'cloudflare', 'Content-Type': 'text/html; charset=UTF-8'}
                elif self.path.startswith('/old-check'):  # no cf-mitigated header: the page gives it away
                    body, status, headers = CHECK, 503, {'Server': 'cloudflare', 'Content-Type': 'text/html'}
                else:
                    body, status = CHECK, 403
                    headers = {'Server': 'cloudflare', 'cf-mitigated': 'challenge', 'Content-Type': 'text/html; charset=UTF-8'}
                self.send_response(status)
                for name, value in headers.items():
                    self.send_header(name, value)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            do_GET = do_POST = answer

        class Relay(BaseHTTPRequestHandler):
            def log_message(self, *_): pass

            def do_POST(self):
                request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                test.relayed.append((self.path, request))
                answer = test.relay_answer or {
                    'status': 200, 'url': request['url'],
                    'headers': [['Content-Type', 'text/html; charset=utf-8'], ['X-From', 'relay']],
                    'cookies': [{'name': 'sid', 'value': 'abc', 'domain': '127.0.0.1', 'path': '/'}],
                    'body': base64.b64encode('页面 via relay'.encode('utf-8')).decode('ascii')}
                data = json.dumps(answer).encode('utf-8')
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)

        self.origin = serve(Origin)
        self.relay = serve(Relay)
        self.base = 'http://127.0.0.1:%d' % self.origin.server_port
        host.use_clearance_relay({'port': self.relay.server_port, 'token': 'secret'})
        host._relayed_hosts.clear()

    def tearDown(self):
        host.use_clearance_relay(None)
        host._relayed_hosts.clear()
        for server in (self.origin, self.relay):
            server.shutdown()
            server.server_close()

    def test_check_page_is_fetched_through_the_app_and_the_host_stays_relayed(self):
        session = requests.Session()
        response = session.get(self.base + '/list?page=2', headers={'Referer': 'https://example.com/'})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.text, '页面 via relay')
        self.assertEqual(response.headers['x-from'], 'relay')
        self.assertEqual(response.url, self.base + '/list?page=2')
        self.assertEqual(session.cookies.get('sid'), 'abc')
        path, request = self.relayed[0]
        self.assertEqual(path, '/secret/fetch')
        self.assertEqual((request['method'], request['url'], request['redirect']), ('GET', self.base + '/list?page=2', True))
        self.assertIn(['Referer', 'https://example.com/'], request['headers'])
        # Later requests to that host skip the check page and go straight through the app.
        self.assertEqual(session.get(self.base + '/next').text, '页面 via relay')
        self.assertEqual(self.origin_hits, ['/list?page=2'])
        self.assertEqual(len(self.relayed), 2)

    def test_post_body_and_redirect_choice_reach_the_app(self):
        requests.post(self.base + '/search', data={'wd': '关键'}, allow_redirects=False)
        request = self.relayed[0][1]
        self.assertEqual(request['method'], 'POST')
        self.assertFalse(request['redirect'])
        self.assertEqual(base64.b64decode(request['body']), b'wd=%E5%85%B3%E9%94%AE')

    def test_check_page_without_the_header_is_recognised(self):
        self.assertEqual(requests.get(self.base + '/old-check').status_code, 200)
        self.assertEqual(len(self.relayed), 1)

    def test_bot_block_page_is_tried_through_the_app(self):
        self.assertEqual(requests.get(self.base + '/blocked').text, '页面 via relay')

    def test_open_pages_never_touch_the_app(self):
        self.assertEqual(requests.get(self.base + '/open').text, 'open page')
        self.assertEqual(self.relayed, [])

    def test_relayed_host_is_forgotten_when_the_relay_answers_with_the_check(self):
        session = requests.Session()
        self.assertEqual(session.get(self.base + '/x').text, '页面 via relay')
        self.assertIn('127.0.0.1', host._relayed_hosts)
        # The clearance stopped working: the relay answers with the check, so this request falls back
        # to direct (here an open page) and the host leaves the relayed set instead of failing for good.
        self.relay_answer = {'status': 403, 'url': self.base + '/open', 'cookies': [],
                             'body': base64.b64encode(CHECK).decode(),
                             'headers': [['cf-mitigated', 'challenge'], ['Server', 'cloudflare']]}
        self.assertEqual(session.get(self.base + '/open').text, 'open page')
        self.assertNotIn('127.0.0.1', host._relayed_hosts)
        self.assertEqual(len(self.relayed), 2)
        # Later requests go direct without touching the relay again.
        self.assertEqual(session.get(self.base + '/open').text, 'open page')
        self.assertEqual(len(self.relayed), 2)

    def test_relayed_host_is_forgotten_when_the_app_cannot_fetch(self):
        session = requests.Session()
        self.assertEqual(session.get(self.base + '/x').text, '页面 via relay')
        self.relay_answer = {'error': 'The request timed out.'}
        self.assertEqual(session.get(self.base + '/open').text, 'open page')
        self.assertNotIn('127.0.0.1', host._relayed_hosts)

    def test_relayed_host_expires_and_direct_is_tried_again(self):
        session = requests.Session()
        self.assertEqual(session.get(self.base + '/x').text, '页面 via relay')
        host._relayed_hosts['127.0.0.1'] = 0  # half an hour on
        self.assertEqual(session.get(self.base + '/open').text, 'open page')
        self.assertEqual(len(self.relayed), 1)
        # Still checked direct: it re-enters the relayed set through the usual check path.
        self.assertEqual(session.get(self.base + '/x').text, '页面 via relay')
        self.assertIn('127.0.0.1', host._relayed_hosts)
        self.assertEqual(len(self.relayed), 2)

    def test_check_that_did_not_pass_returns_the_page_and_retries_later(self):
        self.relay_answer = {'status': 403, 'url': self.base + '/x', 'cookies': [], 'body': base64.b64encode(CHECK).decode(),
                             'headers': [['cf-mitigated', 'challenge'], ['Server', 'cloudflare']]}
        response = requests.get(self.base + '/x')
        self.assertEqual(response.status_code, 403)
        self.assertIn(b'challenge-platform', response.content)
        self.assertNotIn('127.0.0.1', host._relayed_hosts)
        requests.get(self.base + '/x')
        self.assertEqual(len(self.origin_hits), 2)

    def test_app_error_or_no_app_keeps_the_direct_answer(self):
        self.relay_answer = {'error': 'The request timed out.'}
        self.assertEqual(requests.get(self.base + '/x').status_code, 403)
        host.use_clearance_relay(None)  # Apple TV, or an older app
        self.assertEqual(requests.get(self.base + '/x').status_code, 403)
        self.assertEqual(len(self.relayed), 1)

    def test_streamed_reads_work_on_a_relayed_answer(self):
        response = requests.get(self.base + '/x', stream=True)
        self.assertEqual(b''.join(response.iter_content(3)), '页面 via relay'.encode('utf-8'))

    def test_spider_net_api_goes_through_the_app_too(self):
        net = host.base.Net()
        result = net.req(self.base + '/x', {'headers': {'User-Agent': 'spider'}})
        self.assertEqual((result['code'], result['content']), (200, '页面 via relay'))

    def test_embedded_requests_carry_the_relay_settings(self):
        host.use_clearance_relay(None)
        host.handle(json.dumps({'command': 'noop'}))  # commands don't change it
        self.assertIsNone(host.clearance_relay)
        host.handle(json.dumps({'session': 'none', 'cloudflare': {'port': 1, 'token': 't'}}))
        self.assertEqual(host.clearance_relay, 'http://127.0.0.1:1/t/fetch')
        host.handle(json.dumps({'session': 'none', 'cloudflare': None}))
        self.assertIsNone(host.clearance_relay)


if __name__ == '__main__':
    unittest.main()
