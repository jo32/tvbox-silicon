#!/usr/bin/env python3
"""`self.env` and `self.cloudDrive` (Runtime/PythonHost/base/spider.py): a source reads only the drive sign-ins its call
carries, and the answer reports the keys it read without a value and those it renewed (Sources/TVCore/DriveAccess.swift).

Runs with build/PythonHost's interpreter (Scripts/build-python-host.sh), whose site-packages has requests.
"""
import importlib.util
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PYTHON = ROOT / 'build/PythonHost/python/bin/python3'
if PYTHON.exists() and Path(sys.executable).resolve() != PYTHON.resolve() and not os.environ.get('ENV_TEST_ANY_PYTHON'):
    os.execv(str(PYTHON), [str(PYTHON), '-I', __file__, *sys.argv[1:]])
sys.path[:0] = [str(ROOT / 'Runtime/PythonHost'), str(ROOT / 'build/PythonHost/site-packages')]
spec = importlib.util.spec_from_file_location('env_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)

SOURCE = '''import json
from base.spider import Spider as BaseSpider
class Spider(BaseSpider):
    def init(self, extend=''): pass
    def homeContent(self, filter):
        return {"class": [], "list": [{"vod_id": "q", "vod_name": self.env.get("quark_cookie") or "none"}]}
    def categoryContent(self, tid, pg, filter, extend):
        drive = self.cloudDrive
        return {"list": [{"vod_id": "uc", "vod_name": drive["ucCookie"] or "none"},
                          {"vod_id": "ali", "vod_name": drive.get("token") or "none"}]}
    def searchContent(self, key, quick, pg="1"):
        if key == "renew":
            self.env.set("quark_cookie", "__pus=a; __puus=new")
            self.env.set("site_token", "kept")
            return {"list": []}
        if key == "custom":
            return {"list": [{"vod_id": "c", "vod_name": self.env.get("bili_cookie", "missing")}]}
        if key == "member":
            self.env.set("yingxia_tier", "pro")
            return {"list": [{"vod_id": "m", "vod_name": self.env.get("yingxia_tier", "none") + "|" + self.env.get("yingxia_skus")}]}
        if key == "own":
            return {"list": [{"vod_id": "own", "vod_name": self.env.get("site_token", "missing")}]}
        if key == "fail":
            self.env.get("baidu_cookie")
            raise ValueError("no sign-in")
        if key.startswith("http"):
            import requests
            own = self.fetch(key + "a", headers={"Cookie": "b=source; keep=1"}).text
            plain = requests.get(key + "b").text
            return {"list": [{"vod_id": "own", "vod_name": own}, {"vod_id": "plain", "vod_name": plain},
                             {"vod_id": "env", "vod_name": self.env.get("@cookies", "hidden")}]}
        return {"list": []}
'''


# The common shape: the cookie is read once, in init(), and kept.
INIT_SOURCE = '''from base.spider import Spider as BaseSpider
class Spider(BaseSpider):
    def init(self, extend=''): self.cookie = self.cloudDrive.get("quarkCookie", "")
    def homeContent(self, filter): return {"class": [], "list": [{"vod_id": "q", "vod_name": self.cookie or "none"}]}
'''


class EnvTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = Path(self.folder.name)
        self.entry = self.path / 'entry.py'
        self.entry.write_text(SOURCE)

    def tearDown(self):
        for slot in tuple(host._slots.values()):
            if slot.session:
                slot.session.close()
        host._slots.clear()
        self.folder.cleanup()

    def call(self, params, drives=None):
        request = {'request': 'r', 'session': str(self.entry), 'script': str(self.entry), 'sourceDirectory': str(self.path),
                   'cache': str(self.path / 'cache'), 'profile': str(self.path / 'profile'), 'api': self.entry.as_uri(),
                   'ext': '', 'timeoutSeconds': 30, 'params': params}
        if drives is not None:
            request['drives'] = drives
        return json.loads(host.handle(json.dumps(request)))

    def names(self, answer):
        return [item['vod_name'] for item in json.loads(answer['result'])['list']]

    def test_an_allowed_sign_in_is_read_and_not_asked_for(self):
        answer = self.call({}, {'quark_cookie': '__pus=a; __puus=b'})
        self.assertEqual(self.names(answer), ['__pus=a; __puus=b'])
        self.assertNotIn('driveRequests', answer)

    def test_the_yingxia_account_is_read_like_a_drive_and_never_set_by_the_source(self):
        answer = self.call({'wd': 'member'})
        self.assertEqual(self.names(answer), ['none|'])
        self.assertEqual(answer['driveRequests'], ['yingxia_skus', 'yingxia_tier'])
        # `set` goes to the app (which drops it), not to the source's own values.
        self.assertEqual(answer['driveUpdates'], {'yingxia_tier': 'pro'})
        answer = self.call({'wd': 'member'}, {'yingxia_tier': 'core', 'yingxia_skus': 'ifdian-pro-2'})
        self.assertEqual(self.names(answer), ['core|ifdian-pro-2'])
        self.assertNotIn('driveRequests', answer)

    def test_a_missing_sign_in_is_empty_and_reported(self):
        answer = self.call({})
        self.assertEqual(self.names(answer), ['none'])
        self.assertEqual(answer['driveRequests'], ['quark_cookie'])

    def test_sign_ins_do_not_outlive_their_call(self):
        self.call({}, {'quark_cookie': '__pus=a'})
        answer = self.call({})
        self.assertEqual(self.names(answer), ['none'])
        self.assertEqual(answer['driveRequests'], ['quark_cookie'])

    def test_cloud_drive_fields_read_their_keys(self):
        answer = self.call({'t': '1', 'pg': '1'}, {'uc_cookie': '__pus=u'})
        self.assertEqual(self.names(answer), ['__pus=u', 'none'])
        self.assertEqual(answer['driveRequests'], ['ali_token'])

    def test_renewed_sign_ins_go_back_and_other_keys_stay_with_the_source(self):
        answer = self.call({'wd': 'renew'}, {'quark_cookie': '__pus=a; __puus=old'})
        self.assertEqual(answer['driveUpdates'], {'quark_cookie': '__pus=a; __puus=new'})
        answer = self.call({'wd': 'own'})
        self.assertEqual(self.names(answer), ['kept'])
        self.assertNotIn('driveUpdates', answer)

    def test_init_reads_the_starting_calls_sign_ins_and_reports_a_missing_one(self):
        self.entry.write_text(INIT_SOURCE)
        answer = self.call({})
        self.assertEqual(self.names(answer), ['none'])
        self.assertEqual(answer['driveRequests'], ['quark_cookie'])
        self.assertNotIn('driveRequests', self.call({}))
        # Allowed: the app starts the spider afresh, and init() gets the sign-in.
        self.tearDown(); self.setUp(); self.entry.write_text(INIT_SOURCE)
        answer = self.call({}, {'quark_cookie': '__pus=a'})
        self.assertEqual(self.names(answer), ['__pus=a'])
        self.assertNotIn('driveRequests', answer)

    def test_the_viewers_own_values_come_with_the_call_under_any_key(self):
        answer = self.call({'wd': 'custom'}, {'bili_cookie': 'SESSDATA=x'})
        self.assertEqual(self.names(answer), ['SESSDATA=x'])
        self.assertNotIn('driveRequests', answer)
        # Not a drive key: nothing to ask for when it is missing.
        answer = self.call({'wd': 'custom'})
        self.assertEqual(self.names(answer), ['missing'])
        self.assertNotIn('driveRequests', answer)

    def test_the_viewers_cookies_go_with_requests_to_their_site(self):
        class Echo(BaseHTTPRequestHandler):
            def do_GET(self):
                body = (self.headers.get('Cookie') or '').encode()
                self.send_response(200)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(('127.0.0.1', 0), Echo)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            base = f'http://127.0.0.1:{server.server_port}/'
            cookies = json.dumps([['example.com', 'x', 'no'], ['127.0.0.1', 'a', '1'], ['127.0.0.1', 'b', 'viewer']])
            answer = self.call({'wd': base}, {'@cookies': cookies})
            # In place of the request's own cookie of that name, with its others kept; ENV doesn't show them.
            self.assertEqual(self.names(answer), ['keep=1; a=1; b=viewer', 'a=1; b=viewer', 'hidden'])
            # Only the call's cookies: a call without them sends none.
            self.assertEqual(self.names(self.call({'wd': base}))[1], '')
        finally:
            server.shutdown()
            server.server_close()

    def test_a_failed_call_still_reports_what_it_read(self):
        answer = self.call({'wd': 'fail'})
        self.assertEqual(answer['errorCode'], 'script_error')
        self.assertEqual(answer['driveRequests'], ['baidu_cookie'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
