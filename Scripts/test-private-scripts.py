#!/usr/bin/env python3
"""Private scripts in the hosts (Docs/PRIVATE_SCRIPTS.md): the app opens a .yxpy/.yxjs and hands the host its source,
which the host runs without keeping it on disk; a sealed script that reaches a host unopened fails with a clear message.

Runs Runtime/PythonHost/host.py with build/PythonHost's interpreter and Runtime/ScriptHost/host.mjs with
build/ScriptHost's Node (Scripts/build-python-host.sh, Scripts/build-script-host.sh).
"""
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PYTHON = ROOT / 'build/PythonHost/python/bin/python3'
if PYTHON.exists() and Path(sys.executable).resolve() != PYTHON.resolve():
    os.execv(str(PYTHON), [str(PYTHON), '-I', __file__, *sys.argv[1:]])
sys.path[:0] = [str(ROOT / 'Runtime/PythonHost'), str(ROOT / 'build/PythonHost/site-packages')]
spec = importlib.util.spec_from_file_location('private_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)

PY_SOURCE = '''from base.spider import Spider as BaseSpider
SECRET = "only-in-memory"
class Spider(BaseSpider):
    def init(self, extend=''): pass
    def homeContent(self, filter):
        return {"class": [], "list": [{"vod_id": "1", "vod_name": SECRET}]}
    def searchContent(self, key, quick, pg="1"):
        raise ValueError("boom")
'''
JS_SOURCE = '''export default {
  home() { return {class: [], list: [{vod_id: '1', vod_name: 'only-in-memory'}]}; },
};
'''
# What `yingxia encrypt --key dev` makes of a script: only the header matters to the hosts.
SEALED = 'YXS1.py.dev.gwOhP1G_GH_3WYutJAZxj4vi5_l2R__ENZbx1gKFDkmEI5m_3v4VlFel0Av0Af6cmxTmbcGd\n'


class PythonHost(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder, True)

    def handle(self, session, **request):
        request = dict(dict(session=session, cache=str(self.folder / session), api='https://a.example/s.yxpy', key=session, params={}), **request)
        return json.loads(host.handle(json.dumps(request)))

    def test_the_source_in_the_request_runs_without_a_file(self):
        script = self.folder / 'Scripts/never-written.py'
        answer = self.handle('ios', script=str(script), source=PY_SOURCE)
        self.assertEqual(json.loads(answer['result'])['list'][0]['vod_name'], 'only-in-memory', answer)
        self.assertFalse(script.exists())
        self.assertEqual(list(self.folder.rglob('*.pyc')), [], 'no bytecode of a private script is cached')
        # Its failures name the error but show none of its lines.
        failed = self.handle('ios', script=str(script), source=PY_SOURCE, params={'wd': 'x'})
        self.assertIn('boom', failed.get('error', ''), failed)
        self.assertNotIn('raise ValueError', json.dumps(failed))

    def test_the_mac_session_file_is_gone_once_read(self):
        script = self.folder / 'job/plugin.py'
        script.parent.mkdir(parents=True)
        script.write_text(PY_SOURCE)
        answer = self.handle('mac', script=str(script), scriptEphemeral=True)
        self.assertEqual(json.loads(answer['result'])['list'][0]['vod_name'], 'only-in-memory', answer)
        self.assertFalse(script.exists())
        again = self.handle('mac', script=str(script), scriptEphemeral=True)
        self.assertIn('result', again, again)

    def test_a_sealed_script_says_only_the_app_opens_it(self):
        script = self.folder / 'sealed.py'
        script.write_text(SEALED)
        answer = self.handle('sealed', script=str(script))
        self.assertIn('Yingxia private script', answer.get('error', ''), answer)


class NodeHost(unittest.TestCase):
    def setUp(self):
        built = ROOT / 'build/ScriptHost'
        if not (built / 'node').exists():
            self.skipTest('build/ScriptHost is missing (Scripts/build-script-host.sh)')
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder, True)
        # The built host with this checkout's host.mjs.
        self.host = self.folder / 'host'
        self.host.mkdir()
        for entry in built.iterdir():
            if entry.name != 'host.mjs':
                (self.host / entry.name).symlink_to(entry)
        shutil.copy(ROOT / 'Runtime/ScriptHost/host.mjs', self.host / 'host.mjs')

    def serve(self, text, ephemeral):
        job = self.folder / ('job-' + str(ephemeral))
        job.mkdir()
        script = job / 'plugin.js'
        script.write_text(text)
        request = job / 'request.json'
        request.write_text(json.dumps(dict(script=str(script), cache=str(job), api='https://a.example/s.yxjs', key='k', scriptEphemeral=ephemeral)))
        log = open(job / 'log', 'w')
        process = subprocess.Popen([str(self.host / 'node'), '--no-warnings', '--experimental-vm-modules', str(self.host / 'host.mjs'), '--serve', str(request)],
                                   stdin=subprocess.PIPE, stdout=log, stderr=log, text=True)
        self.addCleanup(lambda: (process.kill(), process.wait(), log.close()))
        process.stdin.write(json.dumps(dict(id='1', params={})) + '\n')
        process.stdin.flush()
        answer = job / 'responses/1.json'
        until = time.monotonic() + 15
        while not answer.exists() and process.poll() is None and time.monotonic() < until:
            time.sleep(.05)
        if not answer.exists():
            # A spider that fails to start ends the host, which logs why (the app reports the log).
            process.wait(timeout=5)
            return script, {'error': (job / 'log').read_text()}
        return script, json.loads(answer.read_text())

    def test_the_mac_session_file_is_gone_once_read(self):
        script, answer = self.serve(JS_SOURCE, True)
        self.assertEqual(json.loads(answer['result'])['list'][0]['vod_name'], 'only-in-memory', answer)
        self.assertFalse(script.exists())

    def test_a_sealed_script_says_only_the_app_opens_it(self):
        _, answer = self.serve(SEALED.replace('YXS1.py', 'YXS1.js'), False)
        self.assertIn('Yingxia private script', json.dumps(answer), answer)


if __name__ == '__main__':
    unittest.main()
