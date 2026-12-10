#!/usr/bin/env python3
"""Thread pools a Python source keeps end with the source in the shared interpreter (iOS and tvOS, #5611).

Run with build/PythonHost/python/bin/python3 -I -B Scripts/test-python-thread-pools.py.
"""
import json
import pathlib
import sys
import tempfile
import textwrap
import threading
import time
import unittest

root = pathlib.Path(__file__).resolve().parents[1]
sys.path[:0] = [str(root / 'Runtime/PythonHost'), str(root / 'build/PythonHost/site-packages')]
import host

WORKERS = 4
# As many published scripts do: a pool made once, kept on the spider and never shut down.
SPIDER = textwrap.dedent('''
    import time
    from concurrent.futures import ThreadPoolExecutor
    from base.spider import Spider


    class Spider(Spider):
        def init(self, extend=''):
            self.pool = ThreadPoolExecutor(max_workers=%d, thread_name_prefix='qa-pool')

        def _item(self, number):
            time.sleep(.05)  # long enough that every worker starts
            return {'vod_id': str(number), 'vod_name': 'Item %%d' %% number}

        def homeContent(self, filter):
            return {'class': [], 'list': list(self.pool.map(self._item, range(%d)))}
''' % (WORKERS, WORKERS))


def pool_threads():
    return [thread for thread in threading.enumerate() if thread.name.startswith('qa-pool')]


def settled(limit):
    deadline = time.monotonic() + 5
    while len(pool_threads()) > limit and time.monotonic() < deadline:
        time.sleep(.02)
    return len(pool_threads())


class ThreadPoolTests(unittest.TestCase):
    def test_a_closed_source_ends_its_thread_pool(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = pathlib.Path(temporary)
            script = folder / 'pool.py'
            script.write_text(SPIDER)
            for index in range(host.MAX_SESSIONS + 6):
                request = {'session': 'pool-%d' % index, 'script': str(script), 'cache': str(folder / ('cache-%d' % index)),
                           'api': 'http://127.0.0.1/pool.py', 'key': 'pool-%d' % index, 'ext': '', 'params': {}}
                answer = json.loads(host.handle(json.dumps(request)))
                self.assertIn('result', answer, answer)
                self.assertEqual(len(json.loads(answer['result'])['list']), WORKERS)
            # The sources still open keep their pools; the ones closed to make room gave their workers back.
            self.assertLessEqual(len(host._slots), host.MAX_SESSIONS)
            self.assertEqual(settled(host.MAX_SESSIONS * WORKERS), host.MAX_SESSIONS * WORKERS)
            with host._slots_lock:
                sessions = [slot.session for slot in host._slots.values() if slot.session]
                host._slots.clear()
            for session in sessions:
                session.close()
            self.assertEqual(settled(0), 0)

    def test_a_source_that_fails_to_open_ends_its_thread_pool(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = pathlib.Path(temporary)
            script = folder / 'broken.py'
            script.write_text(SPIDER.replace("thread_name_prefix='qa-pool')", "thread_name_prefix='qa-pool')\n        list(self.pool.map(self._item, range(%d)))\n        raise RuntimeError('no site')" % WORKERS))
            request = {'session': 'broken', 'script': str(script), 'cache': str(folder / 'cache'), 'api': 'http://127.0.0.1/broken.py',
                       'key': 'broken', 'ext': '', 'params': {}}
            answer = json.loads(host.handle(json.dumps(request)))
            self.assertIn('no site', answer.get('error', ''), answer)
            self.assertEqual(settled(0), 0)


if __name__ == '__main__':
    unittest.main()
