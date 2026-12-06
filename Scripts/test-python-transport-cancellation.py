#!/usr/bin/env python3
"""Cooperative HTTP/executor retirement, against loopback transports (no external network).

Run with a Python interpreter whose site-packages supplies the host's requests dependencies.
These tests check the peer socket and actual worker lifetime, as well as the cancelled waiter.
"""
import importlib.util
import json
import select
import socket
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
from concurrent.futures import CancelledError, ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Runtime/PythonHost'))
spec = importlib.util.spec_from_file_location('transport_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)
cancellation = host.cancellation


class TransportTests(unittest.TestCase):
    def setUp(self):
        self.started = threading.Event()
        self.disconnected = threading.Event()
        self.release = threading.Event()
        self.threads = []
        test = self

        class Origin(BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'

            def log_message(self, *_): pass

            def do_GET(self):
                if self.path in ('/complete', '/redirect'):
                    self.send_response(200 if self.path == '/complete' else 302)
                    self.send_header('Content-Length', '2' if self.path == '/complete' else '0')
                    if self.path == '/redirect': self.send_header('Location', '/body')
                    self.end_headers()
                    if self.path == '/complete': self.wfile.write(b'ok'); self.wfile.flush()
                    return
                if self.path.startswith('/chunk-'):
                    self.send_response(200)
                    self.send_header('Transfer-Encoding', 'chunked')
                    self.end_headers()
                    self.wfile.write(b'1\r\nx\r\n' if self.path == '/chunk-size' else b'400\r\nx')
                    self.wfile.flush()
                elif self.path != '/headers':
                    self.send_response(200)
                    self.send_header('Content-Length', '10000')
                    self.end_headers()
                    self.wfile.write(b'x'); self.wfile.flush()
                test.started.set()
                try:
                    while not test.release.is_set():
                        ready, _, _ = select.select([self.connection], [], [], .02)
                        if ready and not self.connection.recv(1):
                            test.disconnected.set()
                            return
                        if self.path == '/trickle':
                            self.wfile.write(b'x'); self.wfile.flush()
                    if self.path == '/headers':
                        self.send_response(200)
                        self.send_header('Content-Length', '10000')
                        self.end_headers()
                    if self.path == '/chunk-size':
                        self.wfile.write(b'0\r\n\r\n')
                    elif self.path == '/chunk-data':
                        self.wfile.write(b'x' * 1023 + b'\r\n0\r\n\r\n')
                    else:
                        self.wfile.write(b'x' * 9999)
                except (OSError, ValueError):
                    test.disconnected.set()
                finally:
                    self.close_connection = True

        self.server = ThreadingHTTPServer(('127.0.0.1', 0), Origin)
        self.server.daemon_threads = True
        self.server_thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.server_thread.start()
        self.origin = 'http://127.0.0.1:%d' % self.server.server_address[1]

    def tearDown(self):
        self.release.set()
        for thread in self.threads:
            thread.join(4)
        self.server.shutdown(); self.server.server_close()
        self.server_thread.join(1)

    def start(self, function, timeout=5):
        result, done = {}, threading.Event()

        def call():
            try:
                with cancellation.RequestScope('transport', timeout):
                    result['value'] = function()
            except BaseException as error:
                result['error'] = error
            finally:
                done.set()

        thread = threading.Thread(target=call, daemon=True)
        self.threads.append(thread)
        thread.start()
        self.assertTrue(self.started.wait(2), 'the peer never received the request')
        return result, done

    def assert_stopped(self, result, done, code='request_cancelled'):
        self.assertTrue(done.wait(1), 'the source read did not leave')
        self.assertIsInstance(result.get('error'), cancellation.RequestStopped, result)
        self.assertEqual(result['error'].code, code)
        self.assertTrue(self.disconnected.wait(1), 'the actual HTTP peer remained connected')

    def test_requests_header_cancel_retires_the_real_transport_and_worker(self):
        finished = threading.Event()
        original = host._send

        def sending(*args, **kwargs):
            try:
                return original(*args, **kwargs)
            finally:
                finished.set()

        host._send = sending
        try:
            result, done = self.start(lambda: host.requests.get(self.origin + '/headers'))
            cancellation.cancel('transport')
            self.assert_stopped(result, done)
            self.assertTrue(finished.wait(1), 'the real blocking send outlived cancellation')
        finally:
            host._send = original

    def test_requests_body_cancel_closes_the_real_transport(self):
        result, done = self.start(lambda: host.requests.get(self.origin + '/body').content)
        cancellation.cancel('transport')
        self.assert_stopped(result, done)

    def test_requests_stream_body_cancel_interrupts_the_read(self):
        def read():
            with host.requests.get(self.origin + '/body', stream=True) as response:
                return response.content
        result, done = self.start(read)
        cancellation.cancel('transport')
        self.assert_stopped(result, done)

    def test_redirected_requests_body_keeps_the_scope(self):
        result, done = self.start(lambda: host.requests.get(self.origin + '/redirect').content)
        cancellation.cancel('transport')
        self.assert_stopped(result, done)

    def test_urllib_header_cancel_interrupts_the_read(self):
        def read():
            with urllib.request.urlopen(self.origin + '/headers', timeout=4) as response:
                return response.read()
        result, done = self.start(read)
        cancellation.cancel('transport')
        self.assert_stopped(result, done)

    def test_urllib_body_cancel_interrupts_the_read(self):
        def read():
            with urllib.request.urlopen(self.origin + '/body', timeout=4) as response:
                return response.read()
        result, done = self.start(read)
        cancellation.cancel('transport')
        self.assert_stopped(result, done)

    def test_deadline_closes_a_requests_body_that_keeps_trickling(self):
        result, done = self.start(lambda: host.requests.get(self.origin + '/trickle').content, timeout=.25)
        self.assert_stopped(result, done, 'source_timeout')

    def test_deadline_interrupts_a_streamed_urllib_body(self):
        def read():
            with urllib.request.urlopen(self.origin + '/trickle', timeout=4) as response:
                return response.read()
        result, done = self.start(read, timeout=.25)
        self.assert_stopped(result, done, 'source_timeout')

    def chunked_stops(self, path, deadline=False):
        consumed, swallowed = threading.Event(), threading.Event()
        def read():
            try:
                with host.requests.get(self.origin + path, stream=True) as response:
                    for _ in response.iter_content(1):
                        consumed.set()
            except Exception:
                swallowed.set()  # a source retry handler must not intercept cancellation
                raise
        result, done = self.start(read, timeout=.3 if deadline else 5)
        self.assertTrue(consumed.wait(2), 'the source did not start consuming chunked data')
        if not deadline:
            cancellation.cancel('transport')
        self.assert_stopped(result, done, 'source_timeout' if deadline else 'request_cancelled')
        self.assertFalse(swallowed.is_set(), 'an ordinary source exception handler intercepted cancellation')

    def test_chunk_size_wait_preserves_cancellation(self):
        self.chunked_stops('/chunk-size')

    def test_chunk_data_wait_preserves_cancellation(self):
        self.chunked_stops('/chunk-data')

    def test_chunk_size_wait_preserves_deadline(self):
        self.chunked_stops('/chunk-size', deadline=True)

    def test_chunk_data_wait_preserves_deadline(self):
        self.chunked_stops('/chunk-data', deadline=True)

    def test_owner_error_closes_and_drains_its_executor_http_read(self):
        with ThreadPoolExecutor(max_workers=1) as pool:
            futures = []
            def fail():
                futures.append(pool.submit(lambda: host.requests.get(self.origin + '/body').content))
                if not self.started.wait(2):
                    raise AssertionError('the executor did not reach the peer')
                raise ValueError('source failure')
            result, done = self.start(fail)
            self.assertTrue(done.wait(1), 'error cleanup left its actual HTTP descendant running')
            self.assertIsInstance(result.get('error'), ValueError, result)
            self.assertTrue(self.disconnected.wait(1))
            with self.assertRaises(cancellation.RequestStopped):
                futures[0].result(1)

    def test_completed_keepalive_transport_can_be_reused_outside_the_old_scope(self):
        done, result = threading.Event(), {}
        with host.requests.Session() as session:
            with cancellation.RequestScope('completed', 3):
                self.assertEqual(session.get(self.origin + '/complete').content, b'ok')
                def media():
                    with session.get(self.origin + '/body', stream=True) as response:
                        result['body'] = response.content
                    done.set()
                thread = threading.Thread(target=media, daemon=True)
                self.threads.append(thread); thread.start()
                self.assertTrue(self.started.wait(2))
                cancellation.cancel('completed')
                self.assertFalse(done.is_set())
                self.assertFalse(self.disconnected.is_set())
                self.release.set()
                self.assertTrue(done.wait(2))
                self.assertEqual(len(result['body']), 10000)

    def test_unscoped_media_read_outlives_an_unrelated_catalogue_cancel(self):
        result, done = {}, threading.Event()

        def media():
            with host.requests.get(self.origin + '/body', stream=True) as response:
                result['body'] = response.content
            done.set()

        thread = threading.Thread(target=media, daemon=True)
        self.threads.append(thread); thread.start()
        self.assertTrue(self.started.wait(2))
        with cancellation.RequestScope('catalogue', 2):
            cancellation.cancel('catalogue')
        self.assertFalse(done.is_set())
        self.assertFalse(self.disconnected.is_set())
        self.release.set()
        self.assertTrue(done.wait(2))
        self.assertEqual(len(result['body']), 10000)


class DescendantTests(unittest.TestCase):
    def test_run_propagates_scope_to_the_actual_blocking_worker(self):
        with cancellation.RequestScope('worker', 2) as scope:
            self.assertEqual(scope.run(lambda: getattr(cancellation.current(), 'id', None)), 'worker')

    def test_executor_worker_restores_scope_after_success_and_failure(self):
        def fail():
            raise ValueError('fixture')
        with ThreadPoolExecutor(max_workers=1) as pool:
            for ident in ('a', 'b'):
                with cancellation.RequestScope(ident, 2):
                    self.assertEqual(pool.submit(lambda: getattr(cancellation.current(), 'id', None)).result(), ident)
                    with self.assertRaisesRegex(ValueError, 'fixture'):
                        pool.submit(fail).result()
                self.assertIsNone(pool.submit(cancellation.current).result())

    def test_executor_callbacks_restore_scope_after_callback_failure(self):
        release, called, scopes = threading.Event(), threading.Event(), []
        def failed(answer):
            scopes.append(getattr(cancellation.current(), 'id', None))
            raise ValueError('callback fixture')
        def following(answer):
            scopes.append(getattr(cancellation.current(), 'id', None))
            called.set()
        with ThreadPoolExecutor(max_workers=1) as pool:
            with self.assertLogs('concurrent.futures', level='ERROR'):
                with cancellation.RequestScope('callbacks', 2):
                    future = pool.submit(release.wait, 2)
                    future.add_done_callback(failed)
                    future.add_done_callback(following)
                    release.set()
                    self.assertTrue(called.wait(1))
            self.assertIsNone(pool.submit(cancellation.current).result())
        self.assertEqual(scopes, ['callbacks', 'callbacks'])

    def test_callback_registration_carries_the_request_on_an_existing_unscoped_future(self):
        release, started, called = (threading.Event() for _ in range(3))
        scopes = []
        def block():
            started.set(); release.wait(2)
        def callback(answer):
            scopes.append(getattr(cancellation.current(), 'id', None))
            called.set()
        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(block)
            self.assertTrue(started.wait(1))
            with cancellation.RequestScope('registration', 2):
                future.add_done_callback(callback)
                release.set()
                self.assertTrue(called.wait(1))
            self.assertIsNone(pool.submit(cancellation.current).result())
        self.assertEqual(scopes, ['registration'])

    def test_cancellation_inside_callback_does_not_skip_later_callback_cleanup(self):
        release, entered, following = (threading.Event() for _ in range(3))
        scopes = []
        def callback(answer):
            scopes.append(getattr(cancellation.current(), 'id', None))
            entered.set()
            cancellation.sleep(2)
        def following_callback(answer):
            scopes.append(getattr(cancellation.current(), 'id', None))
            following.set()
        with ThreadPoolExecutor(max_workers=1) as pool:
            with cancellation.RequestScope('callback-cancel', 2):
                future = pool.submit(release.wait, 2)
                future.add_done_callback(callback)
                future.add_done_callback(following_callback)
                release.set()
                self.assertTrue(entered.wait(1))
                cancellation.cancel('callback-cancel')
                self.assertTrue(following.wait(1), 'cancelled callback skipped remaining owned callbacks')
            self.assertIsNone(pool.submit(cancellation.current).result())
        self.assertEqual(scopes, ['callback-cancel', 'callback-cancel'])

    def test_callback_base_exception_does_not_strand_remaining_registered_callbacks(self):
        release, following = threading.Event(), threading.Event()
        def callback(answer):
            raise SystemExit('callback fixture')
        with ThreadPoolExecutor(max_workers=1) as pool:
            with self.assertLogs('concurrent.futures', level='ERROR'):
                with cancellation.RequestScope('callback-exit', 2):
                    future = pool.submit(release.wait, 2)
                    future.add_done_callback(callback)
                    future.add_done_callback(lambda answer: following.set())
                    release.set()
                    self.assertTrue(following.wait(1))
            self.assertIsNone(pool.submit(cancellation.current).result())

    def test_cancelled_queued_executor_child_never_starts_source_work(self):
        release, occupied, ran = threading.Event(), threading.Event(), threading.Event()
        def block():
            occupied.set(); release.wait(3)
        with ThreadPoolExecutor(max_workers=1) as pool:
            first = pool.submit(block)
            self.assertTrue(occupied.wait(1))
            try:
                with cancellation.RequestScope('queued', 2) as scope:
                    future = pool.submit(ran.set)
                    scope.stop()
                    release.set()
                first.result(1)
                with self.assertRaises((CancelledError, cancellation.RequestStopped)):
                    future.result(1)
                self.assertFalse(ran.is_set())
            finally:
                release.set()

    def test_carried_work_checks_the_owner_before_entering_source_code(self):
        ran = threading.Event()
        with cancellation.RequestScope('carried', 2) as scope:
            child = cancellation.carried(ran.set)
            scope.stop()
        with self.assertRaises(cancellation.RequestStopped):
            child()
        self.assertFalse(ran.is_set())
        self.assertIsNone(cancellation.current())

    def test_cancelled_queued_future_does_not_wait_for_an_unrelated_pool_blocker(self):
        release, occupied, submitted, done = (threading.Event() for _ in range(4))
        ran, futures = threading.Event(), []
        def block():
            occupied.set(); release.wait(4)
        with ThreadPoolExecutor(max_workers=1) as pool:
            hold = pool.submit(block)
            self.assertTrue(occupied.wait(1))
            def owner():
                with cancellation.RequestScope('queued-cancel', 3):
                    futures.append(pool.submit(ran.set))
                    submitted.set()
                done.set()
            thread = threading.Thread(target=owner, daemon=True)
            thread.start()
            try:
                self.assertTrue(submitted.wait(1))
                cancellation.cancel('queued-cancel')
                self.assertTrue(done.wait(.5), 'cancelled unstarted work waited behind an unrelated task')
                self.assertTrue(futures[0].cancelled())
                self.assertFalse(ran.is_set())
            finally:
                release.set(); hold.result(1); thread.join(2)

    def test_executor_submission_failure_does_not_leak_scope_ownership(self):
        done, errors = threading.Event(), []
        pool = ThreadPoolExecutor(max_workers=1)
        pool.shutdown()
        def owner():
            with cancellation.RequestScope('submission-failed', 2):
                try:
                    pool.submit(lambda: None)
                except RuntimeError as error:
                    errors.append(error)
            done.set()
        thread = threading.Thread(target=owner, daemon=True)
        thread.start()
        self.assertTrue(done.wait(1), 'a failed submission kept its owner from returning')
        self.assertEqual(len(errors), 1)
        thread.join(1)

    def test_future_cancel_before_execution_releases_its_ownership(self):
        release, occupied, done = threading.Event(), threading.Event(), threading.Event()
        def block():
            occupied.set(); release.wait(2)
        with ThreadPoolExecutor(max_workers=1) as pool:
            hold = pool.submit(block)
            self.assertTrue(occupied.wait(1))
            try:
                cancelled = []
                def owner():
                    with cancellation.RequestScope('future-cancel', 2):
                        cancelled.append(pool.submit(lambda: None).cancel())
                    done.set()
                thread = threading.Thread(target=owner, daemon=True)
                thread.start()
                self.assertTrue(done.wait(1), 'an unstarted cancelled Future retained the source forever')
                self.assertEqual(cancelled, [True])
                thread.join(1)
            finally:
                release.set(); hold.result(1)


SOURCE = '''from base.spider import Spider as Base
import cancellation, threading
from concurrent.futures import ThreadPoolExecutor
class Spider(Base):
    def init(self, extend=''):
        self.started = threading.Event()
        self.release = threading.Event()
        self.after = threading.Event()
        self.callback_registered = threading.Event()
        self.callback_started = threading.Event()
        self.callback_release = threading.Event()
        self.callback_finished = threading.Event()
        self.child_ran = threading.Event()
        self.destroyed = False
    def block(self):
        self.started.set()
        self.release.wait(5)  # deliberately non-cooperative, like an uninterruptible extension
    def callback(self, answer):
        self.callback_scope = getattr(cancellation.current(), 'id', None)
        self.callback_started.set()
        self.callback_release.wait(5)
        self.callback_finished.set()
    def searchContent(self, key, quick):
        self.scope = cancellation.current()
        if key == 'blocking': cancellation.current().run(self.block)
        if key == 'executor':
            self.pool = ThreadPoolExecutor(max_workers=1)
            self.future = self.pool.submit(self.block)
            self.started.wait(2)
        if key == 'callback':
            self.pool = ThreadPoolExecutor(max_workers=1)
            self.future = self.pool.submit(self.block)
            self.future.add_done_callback(self.callback)
            self.callback_registered.set()
        if key == 'queued-callback':
            self.future = self.pool.submit(self.child_ran.set)
            self.future.add_done_callback(self.callback)
            self.callback_registered.set()
            self.started.set()
        if key == 'after': self.after.set()
        return {'list': []}
    def destroy(self): self.destroyed = True
'''


class OwnershipTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.path = Path(self.folder.name)
        self.entry = self.path / 'entry.py'
        self.entry.write_text(SOURCE)
        self.threads = []

    def request(self, ident, keyword, session='source', timeout=4):
        return dict(request=ident, session=session, script=str(self.entry), sourceDirectory=str(self.path),
                    cache=str(self.path / session / 'cache'), profile=str(self.path / session / 'profile'),
                    api=self.entry.as_uri(), timeoutSeconds=timeout, params={'wd': keyword})

    def start(self, ident, keyword, session='source', timeout=4):
        result, done = {}, threading.Event()
        def call():
            result.update(json.loads(host.handle(json.dumps(self.request(ident, keyword, session, timeout)))))
            done.set()
        thread = threading.Thread(target=call, daemon=True)
        self.threads.append(thread); thread.start()
        return result, done

    def spider(self):
        until = time.monotonic() + 2
        while time.monotonic() < until:
            slot = host._slots.get('source')
            if slot and slot.session and slot.session.spider.started.wait(.01):
                return slot.session.spider
        self.fail('the real source worker never started')

    def tearDown(self):
        for slot in tuple(host._slots.values()):
            if slot.session:
                slot.session.spider.release.set()
                slot.session.spider.callback_release.set()
                pool = getattr(slot.session.spider, 'pool', None)
                if pool:
                    pool.shutdown(wait=True)
        for thread in self.threads:
            thread.join(3)
        for slot in tuple(host._slots.values()):
            if slot.session:
                slot.session.close()
        host._slots.clear()
        self.folder.cleanup()

    def test_cancelled_waiter_keeps_source_capacity_until_blocking_work_leaves(self):
        result, done = self.start('blocking', 'blocking')
        spider = self.spider()
        cancelled = threading.Event()
        def cancel():
            self.assertEqual(host.handle(json.dumps({'command': 'cancel', 'request': 'blocking'})), '{}')
            cancelled.set()
        control = threading.Thread(target=cancel, daemon=True)
        self.threads.append(control); control.start()
        self.assertTrue(cancelled.wait(1), 'the cancellation control call waited for noncooperative work')
        self.assertFalse(done.wait(.15), 'handle returned while its real blocking worker still ran')
        after, after_done = self.start('after', 'after')
        self.assertFalse(spider.after.wait(.15), 'a new call entered a still-busy source')
        self.assertFalse(after_done.is_set())
        spider.release.set()
        self.assertTrue(done.wait(2))
        self.assertEqual(result.get('errorCode'), 'request_cancelled')
        self.assertTrue(after_done.wait(2))
        self.assertIn('result', after)

    def test_handle_waits_for_executor_descendants_before_session_becomes_idle(self):
        result, done = self.start('executor', 'executor')
        spider = self.spider()
        self.assertFalse(done.wait(.15), 'handle returned while an executor descendant still ran')
        previous = host.MAX_SESSIONS
        host.MAX_SESSIONS = 1
        try:
            other, other_done = self.start('other', 'after', session='other')
            self.assertTrue(other_done.wait(1))
            self.assertIn('result', other)
            self.assertFalse(spider.destroyed, 'LRU retired a source with a live executor descendant')
        finally:
            host.MAX_SESSIONS = previous
            spider.release.set()
        self.assertTrue(done.wait(2))
        self.assertIn('result', result)

    def test_cancel_during_executor_drain_waits_for_real_work_and_reports_cancellation(self):
        result, done = self.start('executor-cancel', 'executor')
        spider = self.spider()
        self.assertEqual(host.handle(json.dumps({'command': 'cancel', 'request': 'executor-cancel'})), '{}')
        self.assertFalse(done.wait(.15), 'handle released external capacity while its executor still ran')
        spider.release.set()
        self.assertTrue(done.wait(2))
        self.assertEqual(result.get('errorCode'), 'request_cancelled', result)

    def test_deadline_during_executor_drain_waits_for_real_work_and_reports_timeout(self):
        result, done = self.start('executor-timeout', 'executor', timeout=.25)
        spider = self.spider()
        with spider.scope.changed:
            self.assertTrue(spider.scope.changed.wait_for(lambda: spider.scope.code is not None, 1))
        self.assertFalse(done.is_set(), 'a deadline released external capacity before real work left')
        spider.release.set()
        self.assertTrue(done.wait(2))
        self.assertEqual(result.get('errorCode'), 'source_timeout', result)

    def test_native_request_and_source_capacity_include_running_future_callbacks(self):
        result, done = self.start('callback-owner', 'callback')
        spider = self.spider()
        self.assertTrue(spider.callback_registered.wait(1))
        spider.release.set()
        self.assertTrue(spider.callback_started.wait(1))
        self.assertFalse(done.wait(.15), 'handle returned while the source callback still ran')
        self.assertEqual(spider.callback_scope, 'callback-owner')
        after, after_done = self.start('after-callback', 'after')
        self.assertFalse(spider.after.wait(.15), 'a second call entered a source still used by a callback')
        self.assertFalse(after_done.is_set())
        spider.callback_release.set()
        self.assertTrue(done.wait(2))
        self.assertTrue(spider.callback_finished.is_set())
        self.assertIn('result', result)
        self.assertTrue(after_done.wait(2))
        self.assertIn('result', after)

    def test_queued_cancel_control_does_not_run_or_wait_for_source_callback(self):
        answer = json.loads(host.handle(json.dumps(self.request('setup', 'setup'))))
        self.assertIn('result', answer)
        spider = host._slots['source'].session.spider
        spider.pool = ThreadPoolExecutor(max_workers=1)
        occupied = threading.Event()
        def block():
            occupied.set(); spider.release.wait(5)
        spider.pool.submit(block)
        self.assertTrue(occupied.wait(1))
        result, done = self.start('queued-callback', 'queued-callback')
        self.assertTrue(spider.callback_registered.wait(1))
        cancelled = threading.Event()
        def cancel():
            host.handle(json.dumps({'command': 'cancel', 'request': 'queued-callback'}))
            cancelled.set()
        control = threading.Thread(target=cancel, daemon=True)
        self.threads.append(control); control.start()
        self.assertTrue(spider.callback_started.wait(1))
        self.assertTrue(cancelled.wait(.5), 'the control call waited for a source callback')
        self.assertFalse(done.is_set(), 'native return escaped a running cancellation callback')
        self.assertEqual(spider.callback_scope, 'queued-callback')
        self.assertFalse(spider.child_ran.is_set())
        spider.callback_release.set()
        self.assertTrue(done.wait(2), 'cancelled queued work waited for an unrelated pool blocker')
        self.assertEqual(result.get('errorCode'), 'request_cancelled', result)


if __name__ == '__main__':
    unittest.main(verbosity=2)
