#!/usr/bin/env python3
"""`self.net` and `self.local` of FongMi's newer Python spiders (Runtime/PythonHost/base/spider.py), against a local server.

Runs with build/PythonHost's interpreter (Scripts/build-python-host.sh), whose site-packages has requests.
"""
import gzip
import importlib.util
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
PYTHON = ROOT / 'build/PythonHost/python/bin/python3'
if PYTHON.exists() and Path(sys.executable).resolve() != PYTHON.resolve() and not os.environ.get('NET_TEST_ANY_PYTHON'):
    os.execv(str(PYTHON), [str(PYTHON), '-I', __file__, *sys.argv[1:]])
sys.path[:0] = [str(ROOT / 'Runtime/PythonHost'), str(ROOT / 'build/PythonHost/site-packages')]
spec = importlib.util.spec_from_file_location('net_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)
base = host.base

# The shape of 茶杯狐.py (FongMi v1.1.2): no fetch, only self.net.req with its own gzip handling, errors swallowed.
SOURCE = '''import gzip, json, re
from base.spider import Spider as BaseSpider
class Spider(BaseSpider):
    def init(self, extend=''): self.origin = json.loads(extend)['origin']
    def _fetch(self, url):
        try:
            resp = self.net.req(url, {"headers": {"Accept-Encoding": "gzip, deflate"}, "timeout": 8000, "buffer": 3})
        except Exception:
            return ""
        if resp.get("error") or not 200 <= resp.get("code", 0) < 300:
            return ""
        raw = resp.get("content") or b""
        if raw.startswith(b"\\x1f\\x8b") or (resp.get("headers") or {}).get("content-encoding") == "gzip":
            try:
                raw = gzip.decompress(raw)
            except Exception:
                return ""
        return raw.decode("utf-8")
    def categoryContent(self, tid, pg, filter, extend):
        html = self._fetch(self.origin + "/list")
        return {"list": [{"vod_id": i, "vod_name": n} for i, n in re.findall(r'<a href="/v/(\\d+)">([^<]+)</a>', html)]}
    def searchContent(self, key, quick, pg="1"):
        if key == "batch-hold":
            self.net.batch([{"url": self.origin + "/hold"}, {"url": self.origin + "/hold"}])
        return {"list": [{"vod_id": key}]}
'''


class NetTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = Path(self.folder.name)
        self.release = threading.Event()
        test = self

        class Origin(BaseHTTPRequestHandler):
            def log_message(self, *_): pass

            def answer(self, status, body, headers=()):
                self.send_response(status)
                for key, value in headers:
                    self.send_header(key, value)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                path = urlsplit(self.path).path
                if path == '/list':
                    page = '<a href="/v/1">一</a><a href="/v/2">二</a>'.encode()
                    self.answer(200, gzip.compress(page), [('Content-Type', 'text/html; charset=utf-8'), ('Content-Encoding', 'gzip')])
                elif path == '/hold':
                    test.release.wait(30)
                    self.answer(200, b'ok')
                elif path == '/set':
                    self.answer(200, b'set', [('Set-Cookie', 'sid=abc; Path=/')])
                elif path == '/missing':
                    self.answer(404, b'gone')
                elif path == '/gbk':
                    self.answer(200, '中文'.encode('gbk'), [('Content-Type', 'text/plain; charset=gbk')])
                else:
                    self.echo()

            def do_POST(self):
                self.echo()

            def echo(self):
                length = int(self.headers.get('Content-Length') or 0)
                body = self.rfile.read(length).decode() if length else ''
                value = {'method': self.command, 'path': self.path, 'type': self.headers.get('Content-Type'),
                         'cookie': self.headers.get('Cookie'), 'body': body}
                self.answer(200, json.dumps(value).encode(), [('Content-Type', 'application/json'), ('X-Many', 'a'), ('X-Many', 'b')])

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Origin)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.origin = 'http://127.0.0.1:%d' % self.server.server_address[1]
        self.spider = base.Spider()

    def tearDown(self):
        self.release.set()
        for slot in tuple(host._slots.values()):
            if slot.session:
                slot.session.close()
        host._slots.clear()
        self.spider.net.close()
        self.server.shutdown(); self.server.server_close()
        self.folder.cleanup()

    def request(self, ident, params, timeout=60):
        entry = self.path / 'entry.py'
        entry.write_text(SOURCE)
        return {'request': ident, 'session': str(entry), 'script': str(entry), 'sourceDirectory': str(self.path),
                'cache': str(self.path / 'cache'), 'profile': str(self.path / 'profile'), 'api': entry.as_uri(),
                'ext': json.dumps({'origin': self.origin}), 'timeoutSeconds': timeout, 'params': params}

    def call(self, ident, params):
        answer = json.loads(host.handle(json.dumps(self.request(ident, params))))
        return json.loads(answer['result']) if 'result' in answer else answer

    def test_a_fongmi_spider_lists_a_gzipped_page(self):
        result = self.call('r1', {'t': '1', 'pg': '1'})
        self.assertEqual(result['list'], [{'vod_id': '1', 'vod_name': '一'}, {'vod_id': '2', 'vod_name': '二'}])

    def test_req_answers_with_code_headers_and_content(self):
        response = self.spider.net.req(self.origin + '/list', {'buffer': 3})
        self.assertEqual(response['code'], 200)
        self.assertEqual(response['content'].decode(), '<a href="/v/1">一</a><a href="/v/2">二</a>')
        self.assertNotIn('content-encoding', response['headers'])  # already undone
        echo = self.spider.net.req(self.origin + '/echo')
        self.assertEqual(echo['headers']['x-many'], ['a', 'b'])
        self.assertEqual(json.loads(echo['content'])['method'], 'GET')
        self.assertEqual(self.spider.net.req(self.origin + '/gbk')['content'], '中文')
        self.assertEqual(self.spider.net.req(self.origin + '/missing')['code'], 404)
        self.assertEqual(self.spider.net.req(self.origin + '/echo', {'buffer': 2})['content'][:4], 'eyJt')
        self.assertIsInstance(self.spider.net.req(self.origin + '/echo', {'buffer': 1})['content'], list)

    def test_req_reports_failures_instead_of_raising(self):
        self.server.shutdown(); self.server.server_close()
        response = self.spider.net.req(self.origin + '/echo', {'timeout': 2000})
        self.assertEqual((response['code'], response['content']), ('', ''))
        self.assertIn('Network request failed', response['error'])
        self.assertIn('Invalid request options', self.spider.net.req(self.origin, {'buffer': 7})['error'])
        self.assertIn('Invalid request options', self.spider.net.req(self.origin, {'method': 'GET', 'data': {'a': 1}})['error'])

    def test_bodies_and_params(self):
        net = self.spider.net
        sent = json.loads(net.req(self.origin + '/echo', {'method': 'post', 'data': {'a': 1}})['content'])
        self.assertEqual((sent['method'], sent['type'], sent['body']), ('POST', 'application/json; charset=utf-8', '{"a":1}'))
        sent = json.loads(net.req(self.origin + '/echo', {'method': 'post', 'postType': 'form', 'data': {'a': 'x y'}})['content'])
        self.assertEqual((sent['type'], sent['body']), ('application/x-www-form-urlencoded', 'a=x+y'))
        sent = json.loads(net.req(self.origin + '/echo', {'method': 'post', 'body': 'raw', 'headers': {'Content-Type': 'text/plain'}})['content'])
        self.assertEqual((sent['type'], sent['body']), ('text/plain', 'raw'))
        sent = net.json(self.origin + '/echo', {'params': {'q': '庆', 'n': [1, 2]}})
        self.assertEqual(sent['path'], '/echo?q=%E5%BA%86&n=1&n=2')
        with self.assertRaises(RuntimeError):
            net.json(self.origin + '/missing')

    def test_batch_and_map_keep_order(self):
        answers = self.spider.net.batch([{'url': self.origin + '/echo?n=%d' % n} for n in range(6)], 3)
        self.assertEqual([json.loads(a['content'])['path'] for a in answers], ['/echo?n=%d' % n for n in range(6)])
        self.assertEqual(self.spider.net.map([3, 1, 2], lambda item, index: item * 10 + index), [30, 11, 22])

    def test_cookies_stay_only_in_sessions(self):
        net = self.spider.net
        net.req(self.origin + '/set')
        self.assertIsNone(json.loads(net.req(self.origin + '/echo')['content'])['cookie'])
        with net.session() as session:
            session.req(self.origin + '/set')
            self.assertEqual(json.loads(session.req(self.origin + '/echo')['content'])['cookie'], 'sid=abc')
        net.setCookie(self.origin, 'token=1')
        self.assertEqual(net.getCookie(self.origin + '/'), 'token=1')
        self.assertEqual(json.loads(net.req(self.origin + '/echo', {'cookie': True})['content'])['cookie'], 'token=1')

    def test_local_link_and_page(self):
        runtime = base._Runtime()
        runtime.cache_file = str(self.path / 'cache.json')
        self.spider._tvbox_runtime = runtime
        self.spider.local.set('k', {'a': [1]})
        again = base.Spider()
        again._tvbox_runtime = runtime
        self.assertEqual(again.local.get('k'), {'a': [1]})
        again.local.delete('k')
        self.assertEqual(self.spider.local.get('k', 'none'), 'none')
        self.assertEqual(base.Spider.link('张三', {'id': '张三'}), '[a=cr:{"id":"张三"}/]张三[/a]')
        self.assertEqual(base.Spider.page(list(range(10)), 3, 4), {'list': [8, 9], 'page': 3, 'pagecount': 3, 'limit': 4, 'total': 10})

    def test_cancel_ends_a_batch_wait(self):
        result, done = {}, threading.Event()
        def run():
            result.update(json.loads(host.handle(json.dumps(self.request('r1', {'wd': 'batch-hold'})))))
            done.set()
        threading.Thread(target=run, daemon=True).start()
        time.sleep(.3)
        host.handle(json.dumps({'command': 'cancel', 'request': 'r1'}))
        self.assertTrue(done.wait(2), 'the batch kept its source busy')
        self.assertEqual(result.get('errorCode'), 'request_cancelled', result)


if __name__ == '__main__':
    unittest.main(verbosity=2)
