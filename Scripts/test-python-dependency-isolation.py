#!/usr/bin/env python3
"""Exercise remote getDependence imports in a shared interpreter, using only loopback HTTP.

Run with build/PythonHost/python/bin/python3 -I -B Scripts/test-python-dependency-isolation.py.
"""
import concurrent.futures
import importlib
import json
import pathlib
import sys
import tempfile
import textwrap
import threading
import types
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

root = pathlib.Path(__file__).resolve().parents[1]
sys.path[:0] = [str(root / 'Runtime/PythonHost'), str(root / 'build/PythonHost/site-packages')]
import host
import bs4
import requests

HELPER = 'tvbox_isolation_helper'
PEER = 'tvbox_isolation_peer'
BROKEN = 'tvbox_isolation_broken'


class DependencyIsolationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = {}
        cls.fetched = []
        cls.etags = {}
        cls.conditions = []
        cls.fetch_gates = {}

        class Origin(BaseHTTPRequestHandler):
            def do_GET(self):
                cls.fetched.append(self.path)
                cls.conditions.append(self.headers.get('If-None-Match'))
                if self.path in cls.fetch_gates:
                    entered, release = cls.fetch_gates[self.path]
                    entered.set()
                    release.wait(5)
                content = cls.files.get(self.path)
                etag = cls.etags.get(self.path)
                if content is not None and etag and self.headers.get('If-None-Match') == etag:
                    self.send_response(304)
                    self.send_header('ETag', etag)
                    self.end_headers()
                    return
                self.send_response(200 if content is not None else 404)
                data = (content or '').encode()
                self.send_header('Content-Length', str(len(data)))
                if etag:
                    self.send_header('ETag', etag)
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *_):
                pass

        cls.origin = ThreadingHTTPServer(('127.0.0.1', 0), Origin)
        cls.thread = threading.Thread(target=cls.origin.serve_forever, daemon=True)
        cls.thread.start()
        cls.address = 'http://127.0.0.1:%d' % cls.origin.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.origin.shutdown()
        cls.origin.server_close()
        cls.thread.join(timeout=2)

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.folder = pathlib.Path(self.temporary.name)
        self.sessions = []
        self.files.clear()
        self.fetched.clear()
        self.etags.clear()
        self.conditions.clear()
        self.fetch_gates.clear()
        self.saved_modules = dict(sys.modules)

    def tearDown(self):
        for session in reversed(self.sessions):
            session.close()
        # The unpatched host leaves source modules behind. Test cleanup owns only the fixtures
        # created in this test, so each regression also reproduces independently on that host.
        for name, module in tuple(sys.modules.items()):
            path = getattr(module, '__file__', '') or ''
            if str(path).startswith(str(self.folder)) or name in (HELPER, PEER, BROKEN):
                if name in self.saved_modules:
                    sys.modules[name] = self.saved_modules[name]
                elif sys.modules.get(name) is module:
                    del sys.modules[name]
        self.temporary.cleanup()

    def session(self, site, body=None, dependencies=(HELPER,), init='pass', api_site=None, prefix=''):
        folder = self.folder / site
        folder.mkdir(exist_ok=True)
        body = body or f'import {HELPER}\nreturn {{"value": {HELPER}.VALUE}}'
        code = prefix + '\nfrom base.spider import Spider as BaseSpider\nclass Spider(BaseSpider):\n'
        code += '    def getDependence(self):\n        return ' + repr(list(dependencies)) + '\n'
        code += '    def init(self, extend=""):\n' + textwrap.indent(textwrap.dedent(init), '        ') + '\n'
        code += '    def homeContent(self, filter):\n' + textwrap.indent(textwrap.dedent(body), '        ') + '\n'
        script = folder / 'spider.py'
        script.write_text(code)
        request = dict(script=str(script), cache=str(folder), api=self.address + '/' + (api_site or site) + '/spider.py')
        session = host.Session(request)
        self.sessions.append(session)
        return session

    def helper(self, site, version, code=None):
        self.files[f'/{site}/{HELPER}.py'] = code or f'VALUE = {version!r}\n'

    def answer(self, session):
        return json.loads(session.call({})['result'])

    def fixture_modules(self):
        return {name: module for name, module in tuple(sys.modules.items())
                if str(getattr(module, '__file__', '') or '').startswith(str(self.folder))}

    def test_later_imports_keep_the_first_sources_declared_helper(self):
        self.helper('a', 'A')
        self.helper('b', 'B')
        a = self.session('a')
        b = self.session('b')
        self.assertEqual(self.answer(a), {'value': 'A'})
        self.assertEqual(self.answer(b), {'value': 'B'})
        self.assertFalse(HELPER in sys.modules, 'remote helper leaked under its bare name')

    def test_source_importlib_dynamic_imports_keep_the_source_after_another_starts(self):
        original_import = importlib.import_module
        self.helper('a', 'A')
        self.helper('b', 'B')
        body = f'''import importlib
from importlib import import_module
return {{'values': [importlib.import_module({HELPER!r}).VALUE, import_module({HELPER!r}).VALUE]}}'''
        a = self.session('a', body)
        b = self.session('b', body)
        self.assertEqual(self.answer(a), {'values': ['A', 'A']})
        self.assertEqual(self.answer(b), {'values': ['B', 'B']})
        self.assertIs(importlib.import_module, original_import)
        with self.assertRaises(ModuleNotFoundError):
            original_import(HELPER)  # source imports never publish an interpreter-wide alias

    def test_helper_importlib_can_load_a_declared_peer_and_import_it_later(self):
        code = f'''import importlib.util
from importlib import import_module
INITIAL = import_module({PEER!r}).VALUE
def read():
    return [INITIAL, importlib.import_module({PEER!r}).VALUE, import_module({PEER!r}).VALUE]
'''
        for site, value in [('a', 'A'), ('b', 'B')]:
            self.helper(site, value, code)
            self.files[f'/{site}/{PEER}.py'] = f'VALUE = {value!r}\n'
        body = f'from {HELPER} import read\nreturn {{"values": read()}}'
        a = self.session('a', body, (HELPER, PEER))
        self.session('b', body, (HELPER, PEER))
        self.assertEqual(self.answer(a), {'values': ['A', 'A', 'A']})

    def test_importlib_standard_and_third_party_imports_keep_normal_module_identity(self):
        body = '''import importlib.util
from importlib.util import find_spec
from importlib import import_module
import requests
import requests.sessions as sessions
return {'same': import_module('requests') is requests and import_module('requests.sessions') is sessions,
        'spec': find_spec('requests').name, 'util': importlib.util is import_module('importlib.util')}'''
        a = self.session('a', body, ())
        self.assertEqual(self.answer(a), {'same': True, 'spec': 'requests', 'util': True})

    def test_declaring_bundled_importlib_keeps_dynamic_imports_and_explicit_library_reuse(self):
        self.helper('a', 'A')
        body = f'''import importlib, sys
return {{'value': importlib.import_module({HELPER!r}).VALUE,
        'reused': self.loadModule('importlib') is sys.modules['importlib']}}'''
        a = self.session('a', body, (HELPER, 'importlib'))
        self.assertEqual(self.answer(a), {'value': 'A', 'reused': True})

    def test_import_from_alias_and_explicit_import_use_the_same_source(self):
        self.helper('a', 'A')
        self.helper('b', 'B')
        body = f'''import {HELPER} as alias
from {HELPER} import VALUE as value
dynamic = __import__({HELPER!r})
return {{'values': [alias.VALUE, value, dynamic.VALUE, self.loadModule({HELPER!r}).VALUE]}}'''
        a = self.session('a', body)
        self.session('b', body)
        self.assertEqual(self.answer(a), {'values': ['A', 'A', 'A', 'A']})

    def test_helpers_can_import_a_later_declared_peer_and_import_again_on_calls(self):
        code = f'''from {PEER} import VALUE as INITIAL
def read():
    import {PEER}
    return [INITIAL, {PEER}.VALUE]
'''
        for site, value in [('a', 'A'), ('b', 'B')]:
            self.helper(site, value, code)
            self.files[f'/{site}/{PEER}.py'] = f'VALUE = {value!r}\n'
        body = f'from {HELPER} import read\nreturn {{"values": read()}}'
        a = self.session('a', body, (HELPER, PEER))
        b = self.session('b', body, (HELPER, PEER))
        self.assertEqual(self.answer(a), {'values': ['A', 'A']})
        self.assertEqual(self.answer(b), {'values': ['B', 'B']})

    def test_circular_helpers_observe_their_own_partially_loaded_module(self):
        for site, value in [('a', 'A'), ('b', 'B')]:
            self.helper(site, value, f'VALUE = {value!r}\nimport {PEER}\nPEER_VALUE = {PEER}.VALUE\n')
            self.files[f'/{site}/{PEER}.py'] = f'from {HELPER} import VALUE\n'
        body = f'from {HELPER} import VALUE, PEER_VALUE\nreturn {{"values": [VALUE, PEER_VALUE]}}'
        a = self.session('a', body, (HELPER, PEER))
        self.session('b', body, (HELPER, PEER))
        self.assertEqual(self.answer(a), {'values': ['A', 'A']})

    def threaded_helper(self, statement):
        return f'''from threading import Thread, Event
VALUE = 'A'
done = Event()
values = {{}}
def read_peer():
    try:
{textwrap.indent(statement, '        ')}
    except BaseException as error:
        values['error'] = repr(error)
    finally:
        done.set()
worker = Thread(target=read_peer, daemon=True)
worker.start()
if not done.wait(2):
    raise RuntimeError('helper initialization blocked its import worker')
if 'error' in values:
    raise RuntimeError(values['error'])
worker.join()
RESULT = values['value']
'''

    def test_initializing_helper_can_join_a_worker_importing_a_loaded_peer(self):
        self.files[f'/a/{PEER}.py'] = "VALUE = 'A'\n"
        self.helper('a', 'A', self.threaded_helper(f'import {PEER}\nvalues[\"value\"] = {PEER}.VALUE'))
        a = self.session('a', f'from {HELPER} import RESULT\nreturn {{\"value\": RESULT}}', (PEER, HELPER))
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_initializing_helper_can_join_a_worker_importing_a_bundled_library(self):
        self.helper('a', 'A', self.threaded_helper('import requests\nvalues["value"] = requests.__name__'))
        a = self.session('a', f'from {HELPER} import RESULT\nreturn {{\"value\": RESULT}}', (HELPER, 'requests'))
        self.assertEqual(self.answer(a), {'value': 'requests'})

    def test_initializing_helper_can_join_a_worker_importing_a_new_declared_peer(self):
        self.files[f'/a/{PEER}.py'] = "VALUE = 'A'\n"
        self.helper('a', 'A', self.threaded_helper(f'from importlib import import_module\nvalues[\"value\"] = import_module({PEER!r}).VALUE'))
        a = self.session('a', f'from {HELPER} import RESULT\nreturn {{\"value\": RESULT}}', (HELPER, PEER))
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_initializing_helper_can_join_a_worker_importing_its_partial_object(self):
        self.helper('a', 'A', self.threaded_helper(f'import {HELPER}\nvalues[\"value\"] = {HELPER}.VALUE'))
        a = self.session('a', f'from {HELPER} import RESULT\nreturn {{\"value\": RESULT}}')
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_loadmodule_helper_can_import_its_partial_object_without_a_declaration(self):
        self.helper('a', 'A', f'import {HELPER}\nSELF = {HELPER}\nfrom importlib import import_module\nDYNAMIC = import_module({HELPER!r})\nVALUE = \"A\"\n')
        a = self.session('a', dependencies=())
        module = a.spider.loadModule(HELPER)
        self.assertIs(module.SELF, module)
        self.assertIs(module.DYNAMIC, module)
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_pending_download_does_not_block_cached_or_bundled_module_reads(self):
        self.helper('a', 'A')
        a = self.session('a')
        self.files[f'/a/{BROKEN}.py'] = "VALUE = 'later'\n"
        entered, release = threading.Event(), threading.Event()
        self.fetch_gates[f'/a/{BROKEN}.py'] = entered, release
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
            pending = executor.submit(a.spider.loadModule, BROKEN)
            try:
                self.assertTrue(entered.wait(2), 'helper download never reached the origin')
                cached = executor.submit(lambda: [a.spider.loadModule(HELPER).VALUE,
                                                  a.spider.loadModule('requests') is requests])
                self.assertEqual(cached.result(timeout=1), ['A', True])
            finally:
                release.set()
            self.assertEqual(pending.result(timeout=3).VALUE, 'later')

    def test_concurrent_loads_share_one_download_and_one_module_execution(self):
        a = self.session('a', dependencies=())
        counter = self.folder / 'executions'
        self.helper('a', 'A', f'from pathlib import Path\nwith Path({str(counter)!r}).open(\"a\") as output:\n    output.write(\"exec\\n\")\nVALUE = \"A\"\n')
        entered, release = threading.Event(), threading.Event()
        self.fetch_gates[f'/a/{HELPER}.py'] = entered, release
        ready = threading.Barrier(2)

        def load():
            ready.wait(timeout=2)
            return a.spider.loadModule(HELPER)

        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
            first, second = executor.submit(load), executor.submit(load)
            try:
                self.assertTrue(entered.wait(2), 'helper download never reached the origin')
            finally:
                release.set()
            one, two = first.result(timeout=3), second.result(timeout=3)
        self.assertIs(one, two)
        self.assertEqual(self.fetched.count(f'/a/{HELPER}.py'), 1)
        self.assertEqual(counter.read_text(), 'exec\n')

    def test_close_while_a_download_is_pending_prevents_late_module_registration(self):
        a = self.session('a', dependencies=())
        self.helper('a', 'A')
        entered, release = threading.Event(), threading.Event()
        self.fetch_gates[f'/a/{HELPER}.py'] = entered, release
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as executor:
            pending = executor.submit(a.spider.loadModule, HELPER)
            try:
                self.assertTrue(entered.wait(2), 'helper download never reached the origin')
                waiter = executor.submit(a.spider.loadModule, HELPER)
                closing = executor.submit(a.close)
                closing.result(timeout=1.5)
                with self.assertRaises(RuntimeError):
                    waiter.result(timeout=1)  # queued importer retires before the HTTP response arrives
            finally:
                release.set()
            with self.assertRaises(RuntimeError):
                pending.result(timeout=3)
        self.assertEqual(self.fixture_modules(), {})

    def test_close_while_helper_code_runs_prevents_late_module_recommit(self):
        control_name = 'tvbox_isolation_control'
        control = types.ModuleType(control_name)
        control.entered, control.release = threading.Event(), threading.Event()
        sys.modules[control_name] = control
        try:
            a = self.session('a', dependencies=())
            self.helper('a', 'A', f'from {control_name} import entered, release\nentered.set()\nrelease.wait(5)\nVALUE = \"A\"\n')
            with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
                pending = executor.submit(a.spider.loadModule, HELPER)
                try:
                    self.assertTrue(control.entered.wait(2), 'helper code never started')
                    closing = executor.submit(a.close)
                    closing.result(timeout=1.5)
                    self.assertEqual(self.fixture_modules(), {})
                finally:
                    control.release.set()
                with self.assertRaises(RuntimeError):
                    pending.result(timeout=3)
            self.assertEqual(self.fixture_modules(), {})
        finally:
            if sys.modules.get(control_name) is control:
                del sys.modules[control_name]

    def test_failed_execution_can_be_retried_without_reusing_partial_state(self):
        a = self.session('a', dependencies=())
        counter = self.folder / 'attempts'
        self.helper('a', 'A', f'''from pathlib import Path
counter = Path({str(counter)!r})
if not counter.exists():
    counter.write_text('started')
    raise RuntimeError('first load failed')
VALUE = 'A'
''')
        kept = self.fixture_modules()
        with self.assertRaisesRegex(RuntimeError, 'first load failed'):
            a.spider.loadModule(HELPER)
        self.assertEqual(self.fixture_modules(), kept)
        self.assertEqual(a.spider.loadModule(HELPER).VALUE, 'A')

    def test_sources_import_concurrently_without_swapping_the_global_import_table(self):
        self.helper('a', 'A')
        self.helper('b', 'B')
        body = f'''import {HELPER}
from importlib import import_module
return {{'value': {HELPER}.VALUE, 'dynamic': import_module({HELPER!r}).VALUE}}'''
        a = self.session('a', body)
        b = self.session('b', body)
        ready = threading.Barrier(2)

        def call(session):
            ready.wait(timeout=5)
            return [self.answer(session) for _ in range(30)]

        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
            first = executor.submit(call, a)
            second = executor.submit(call, b)
            self.assertEqual(first.result(timeout=10), [{'value': 'A', 'dynamic': 'A'}] * 30)
            self.assertEqual(second.result(timeout=10), [{'value': 'B', 'dynamic': 'B'}] * 30)

    def test_same_api_different_versions_keep_separate_module_ownership(self):
        self.helper('same', 'old')
        a = self.session('old', api_site='same', prefix='VERSION = "old"')
        old_helper = a.spider.loadModule(HELPER)
        self.helper('same', 'new')
        b = self.session('new', api_site='same', prefix='VERSION = "new"')
        new_helper = b.spider.loadModule(HELPER)
        self.assertEqual(self.answer(a), {'value': 'old'})
        self.assertEqual(self.answer(b), {'value': 'new'})
        self.assertNotEqual(a.spider.__class__.__module__, b.spider.__class__.__module__)
        self.assertNotEqual(old_helper.__name__, new_helper.__name__)
        a.close()
        self.assertIs(sys.modules[new_helper.__name__], new_helper)
        self.assertEqual(self.answer(b), {'value': 'new'})

    def test_close_reopen_removes_owned_modules_and_reloads_mutable_state(self):
        self.helper('a', 'A', 'COUNT = 0\ndef advance():\n    global COUNT\n    COUNT += 1\n    return COUNT\n')
        body = f'from {HELPER} import advance\nreturn {{"count": advance()}}'
        a = self.session('a', body)
        old = a.spider.loadModule(HELPER)
        entry = a.spider.__class__.__module__
        self.assertEqual(self.answer(a), {'count': 1})
        a.close()
        self.assertFalse(old.__name__ in sys.modules, 'closed helper stayed registered')
        self.assertFalse(entry in sys.modules, 'closed entry stayed registered')
        reopened = self.session('a', body)
        self.assertIsNot(reopened.spider.loadModule(HELPER), old)
        self.assertEqual(self.answer(reopened), {'count': 1})

    def test_unmarked_bundled_modules_are_reused_and_survive_close(self):
        bundled = types.ModuleType(HELPER)
        bundled.VALUE = 'bundled'
        sys.modules[HELPER] = bundled
        self.helper('a', 'remote')
        a = self.session('a')
        self.assertIs(a.spider.loadModule(HELPER), bundled)
        self.assertEqual(self.answer(a), {'value': 'bundled'})
        a.close()
        self.assertIs(sys.modules[HELPER], bundled)
        self.assertNotIn(f'/a/{HELPER}.py', self.fetched)

    def test_a_retired_sources_late_import_cannot_repopulate_owned_modules(self):
        self.helper('a', 'A')
        a = self.session('a')
        a.close()
        with self.assertRaises(RuntimeError):
            self.answer(a)
        self.assertEqual(self.fixture_modules(), {})

    def test_third_party_imports_from_source_and_helper_keep_normal_identity(self):
        self.helper('a', 'A', 'import requests\nfrom bs4 import BeautifulSoup\n')
        body = f'''import requests
from bs4 import BeautifulSoup
from {HELPER} import requests as other, BeautifulSoup as soup
return {{'same': requests is other and BeautifulSoup is soup, 'text': soup('<b>ok</b>', 'html.parser').b.text}}'''
        a = self.session('a', body, (HELPER, 'requests', 'bs4'))
        self.assertEqual(self.answer(a), {'same': True, 'text': 'ok'})
        a.close()
        self.assertIs(sys.modules['requests'], requests)
        self.assertIs(sys.modules['bs4'], bs4)
        self.assertFalse(any(path.endswith('/requests.py') or path.endswith('/bs4.py') for path in self.fetched))

    def test_a_marked_module_owned_elsewhere_is_never_replaced_or_removed(self):
        legacy = types.ModuleType(HELPER)
        legacy.VALUE = 'elsewhere'
        legacy.__tvbox_source__ = 'https://other.example/spider.py'
        sys.modules[HELPER] = legacy
        self.helper('a', 'A')
        a = self.session('a')
        self.assertEqual(self.answer(a), {'value': 'A'})
        self.assertIs(sys.modules[HELPER], legacy)
        a.close()
        self.assertIs(sys.modules[HELPER], legacy)

    def test_failed_initialization_removes_only_its_own_modules(self):
        self.helper('a', 'A')
        self.helper('b', 'B')
        a = self.session('a')
        kept = self.fixture_modules()
        with self.assertRaisesRegex(RuntimeError, 'init failed'):
            self.session('b', init='raise RuntimeError("init failed")')
        self.assertEqual(self.fixture_modules(), kept)
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_failed_entry_execution_leaves_no_registered_source(self):
        with self.assertRaisesRegex(RuntimeError, 'entry failed'):
            self.session('a', dependencies=(), prefix='raise RuntimeError("entry failed")')
        self.assertEqual(self.fixture_modules(), {})

    def test_failed_declared_helper_cleans_the_entry_and_earlier_helpers(self):
        self.helper('a', 'A')
        self.files[f'/a/{BROKEN}.py'] = 'raise RuntimeError("dependency failed")\n'
        with self.assertRaisesRegex(RuntimeError, 'dependency failed'):
            self.session('a', dependencies=(HELPER, BROKEN))
        self.assertEqual(self.fixture_modules(), {})

    def test_failed_dependency_execution_leaves_no_partial_module(self):
        self.helper('a', 'A')
        a = self.session('a')
        kept = self.fixture_modules()
        self.files[f'/a/{BROKEN}.py'] = 'VALUE = "partial"\nraise RuntimeError("dependency failed")\n'
        with self.assertRaisesRegex(RuntimeError, 'dependency failed'):
            a.spider.loadModule(BROKEN)
        self.assertEqual(self.fixture_modules(), kept)
        self.assertEqual(self.answer(a), {'value': 'A'})

    def test_close_preserves_a_foreign_replacement_in_the_module_table(self):
        self.helper('a', 'A')
        a = self.session('a')
        owned = a.spider.loadModule(HELPER)
        replacement = types.ModuleType(owned.__name__)
        sys.modules[owned.__name__] = replacement
        try:
            a.close()
            self.assertIs(sys.modules.get(owned.__name__), replacement)
        finally:
            if sys.modules.get(owned.__name__) is replacement:
                del sys.modules[owned.__name__]

    def test_declared_files_do_not_expand_into_remote_packages(self):
        self.helper('a', 'A')
        body = f'from {HELPER}.missing import VALUE\nreturn {{"value": VALUE}}'
        a = self.session('a', body)
        with self.assertRaises(ModuleNotFoundError):
            self.answer(a)
        self.assertEqual(self.fetched, [f'/a/{HELPER}.py'])

    def test_cached_dependency_revalidates_after_its_ttl(self):
        path = f'/a/{HELPER}.py'
        self.helper('a', 'A')
        self.etags[path] = '"v1"'
        a = self.session('a')
        self.assertEqual(self.answer(a), {'value': 'A'})
        a.close()
        # Inside the TTL the cached copy is used as-is, even though upstream moved on.
        self.helper('a', 'B')
        self.etags[path] = '"v2"'
        a = self.session('a')
        self.assertEqual(self.answer(a), {'value': 'A'})
        self.assertEqual(self.fetched.count(path), 1)
        a.close()
        # Past the TTL it revalidates with the stored ETag and picks up the new helper.
        meta = next(self.folder.rglob('*.meta.json'))
        aged = json.loads(meta.read_text())
        aged['fetched_at'] = 0
        meta.write_text(json.dumps(aged))
        a = self.session('a')
        self.assertEqual(self.answer(a), {'value': 'B'})
        self.assertIn('"v1"', self.conditions)
        a.close()
        # Unchanged upstream answers 304: the same copy is kept and its TTL restarts.
        aged = json.loads(meta.read_text())
        aged['fetched_at'] = 0
        meta.write_text(json.dumps(aged))
        a = self.session('a')
        self.assertEqual(self.answer(a), {'value': 'B'})
        self.assertEqual(self.conditions[-1], '"v2"')
        self.assertGreater(json.loads(meta.read_text())['fetched_at'], 0)
        # Atomic writes leave no temp files behind.
        self.assertEqual(list(self.folder.rglob('*.tmp-*')), [])


if __name__ == '__main__':
    unittest.main(verbosity=2)
