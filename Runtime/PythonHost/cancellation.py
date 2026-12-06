"""Cancelling a request of the embedded Python host (iOS and tvOS).

The app gives up on a request it no longer waits for (`{"command": "cancel"}`), and each request has a
deadline. Running Python can't be stopped from outside, so a request stops where it waits on the host: an
HTTP call through requests/urllib and the source module's own `time.sleep`. Tracked HTTP transports close on
cancellation or deadline. Other blocking code runs to its end, retaining the source's ownership until it leaves.
Nothing is traced: scope is carried into blocking workers and executor submissions. The Mac's one-source
processes never open a scope, so their networking and executor work keep their normal behavior.
"""
import http.client
import logging
import socket
import threading
import time
import types
import weakref
from concurrent.futures import Future, ThreadPoolExecutor

_local = threading.local()
_lock = threading.Lock()
_active = {}
_early = {}  # cancels that came before their request started: id -> when to forget it


class RequestStopped(BaseException):
    """A BaseException, so a source's `except Exception:` retry loop doesn't swallow it. `source_timeout` is the
    app's (localized) "took too long" error, as the Java host's; nobody waits for a cancelled request's answer."""
    def __init__(self, code):
        self.code = code
        super().__init__('The source took too long to respond.' if code == 'source_timeout'
                         else 'The source request was cancelled.')


def current():
    return getattr(_local, 'scope', None)


class RequestScope:
    """One request on its thread: `id` is the app's request id (empty: not cancellable), `timeout` in seconds."""

    def __init__(self, ident, timeout):
        self.id = ident
        self.deadline = time.monotonic() + timeout
        self.code = None
        self.changed = threading.Condition()
        self.owners = 1  # the caller, plus actual blocking/executor work (including queued submissions)
        self.finished = False
        self.transports = set()
        self.futures = set()
        self.timer = threading.Timer(timeout, self.stop, args=('source_timeout',))
        self.timer.daemon = True

    def __enter__(self):
        self.previous = current()
        _local.scope = self
        with _lock:
            if self.id:
                if _early.pop(self.id, 0) > time.monotonic():
                    self.code = 'request_cancelled'
                _active[self.id] = self
        self.timer.start()
        return self

    def __exit__(self, kind, *_):
        try:
            self.drain(stopping=kind is not None)
        finally:
            _local.scope = self.previous
            self.release()

    def drain(self, stopping=False):
        """Before returning/releasing capacity, wait for actual work, including noncooperative calls.

        Errors close HTTP transports first. Cancellation's control call still returns promptly; native code
        that ignores cancellation can delay this request's return until it leaves by itself.
        """
        if stopping:
            self.stop()
        with self.changed:
            self.changed.wait_for(lambda: self.owners == 1)

    def retain(self):
        self.check()
        with self.changed:
            if self.code:
                raise RequestStopped(self.code)
            if self.finished:
                raise RequestStopped('request_cancelled')
            self.owners += 1

    def release(self):
        with self.changed:
            self.owners -= 1
            self.changed.notify_all()
            if self.owners:
                return
            self.finished = True
            transports, self.transports = self.transports, set()
        self.timer.cancel()
        _close_transports(transports)
        with _lock:
            if _active.get(self.id) is self:
                del _active[self.id]

    def remaining(self):
        return self.deadline - time.monotonic()

    def check(self):
        if self.code is None and self.remaining() <= 0:
            self.stop('source_timeout')
        if self.code:
            raise RequestStopped(self.code)

    def stop(self, code='request_cancelled'):
        with self.changed:
            if self.finished:
                return
            if self.code is None:
                self.code = code
            transports, self.transports = self.transports, set()
            futures = tuple(self.futures)
            self.changed.notify_all()
        _close_transports(transports)
        if futures:
            # Future.cancel() invokes source callbacks synchronously. Keep them off the control thread;
            # each registered callback retains this scope until it has actually left.
            def cancel_futures():
                for future in futures:
                    future.cancel()
            threading.Thread(target=cancel_futures, daemon=True, name='Python source cancellation').start()

    def timeout(self, value):
        """An HTTP call's timeout: the source's, or 20 s as outside a request, never past the deadline."""
        remaining = max(0.001, self.remaining())
        if value is None:
            return min(20, remaining)
        if isinstance(value, tuple):
            return tuple(remaining if part is None else min(part, remaining) for part in value)
        if isinstance(value, (int, float)):
            return min(value, remaining)
        return value  # urllib3's Timeout: the source's own

    def sleep(self, seconds):
        self.check()
        with self.changed:
            self.changed.wait_for(lambda: self.code is not None, max(0, min(seconds, self.remaining())))
        self.check()

    def run(self, function, *args, **kwargs):
        """Calls a blocking function on its own thread and waits for it, or for a cancel or the deadline. A call
        given up on retains ownership until it really leaves. Tracked HTTP reads are interrupted by stop()."""
        self.check()
        outcome = {}
        self.retain()

        def call():
            previous = current()
            _local.scope = self
            try:
                self.check()
                outcome['value'] = function(*args, **kwargs)
            except BaseException as error:
                outcome['error'] = error
            finally:
                _local.scope = previous
                with self.changed:
                    outcome['done'] = True
                    self.changed.notify_all()
                self.release()

        try:
            threading.Thread(target=call, daemon=True, name='Python source request').start()
        except BaseException:
            self.release()
            raise
        with self.changed:
            while 'done' not in outcome and self.code is None and self.remaining() > 0:
                self.changed.wait(self.remaining())
        self.check()
        if 'error' in outcome:
            raise outcome['error']
        return outcome['value']


def carried(function):
    """`function` for a worker thread, inside this thread's request (Spider.net's batch and map)."""
    scope = current()

    def call(*args, **kwargs):
        previous = current()
        _local.scope = scope
        try:
            if scope:
                scope.check()
            return function(*args, **kwargs)
        finally:
            _local.scope = previous
    return call


_submit = ThreadPoolExecutor.submit
_add_done_callback = Future.add_done_callback


def _scoped_callback(future, function):
    scope = current() or getattr(future, '_request_scope', None)
    if scope is None:
        return _add_done_callback(future, function)
    with scope.changed:
        active = not scope.finished
        if active:
            # Completion/cancellation callbacks must still run their cleanup after stop().
            scope.owners += 1
    if not active:
        return _add_done_callback(future, function)

    def call(answer):
        previous = current()
        _local.scope = scope
        try:
            function(answer)
        except RequestStopped:
            pass  # do not abort Future's remaining callbacks or their ownership cleanup
        except BaseException as error:
            if isinstance(error, Exception):
                raise  # Future keeps its usual callback error logging
            logging.getLogger('concurrent.futures').exception('exception calling source callback')
        finally:
            _local.scope = previous
            scope.release()
    try:
        return _add_done_callback(future, call)
    except BaseException:
        scope.release()
        raise


def _scoped_submit(executor, function, /, *args, **kwargs):
    """Capture on submission, so a reused pool never leaks another source's scope."""
    scope = current()
    if scope is None:
        return _submit(executor, function, *args, **kwargs)
    scope.retain()
    try:
        future = _submit(executor, carried(function), *args, **kwargs)
    except BaseException:
        scope.release()
        raise
    future._request_scope = scope
    # A queued Future can be cancelled without entering the wrapper at all.
    with scope.changed:
        scope.futures.add(future)
        stopped = scope.code is not None
    def finished(answer):
        with scope.changed:
            scope.futures.discard(answer)
        scope.release()
    _add_done_callback(future, finished)
    if stopped:
        future.cancel()
    return future


ThreadPoolExecutor.submit = _scoped_submit
Future.add_done_callback = _scoped_callback


class _Transport:
    def __init__(self, scope, response, sock):
        self.scope, self.sock = scope, sock
        self.response = weakref.ref(response, lambda _: self.forget())

    def forget(self):
        with self.scope.changed:
            self.scope.transports.discard(self)
            self.sock = None  # a completed keep-alive socket may now belong to another request

    def shutdown(self):
        # Serialize with unregistering at EOF, before urllib3 can return the socket to its pool.
        with self.scope.changed:
            sock, self.sock = self.sock, None
            if sock is None:
                return None
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            sock.close()
            return self.response()


def _close_transports(transports):
    # shutdown wakes BufferedReader's blocking read before close waits for its lock.
    responses = [transport.shutdown() for transport in transports]
    for response in responses:
        try:
            if response is not None:
                response.close()
        except (OSError, ValueError):
            pass


_response_init = http.client.HTTPResponse.__init__
_response_close_conn = http.client.HTTPResponse._close_conn


def _http_response(response, sock, *args, **kwargs):
    _response_init(response, sock, *args, **kwargs)
    scope = current()
    response._request_scope = scope
    if scope is not None:
        # urllib3's chunk parser reads fp.readline/_safe_read directly, bypassing HTTPResponse.read.
        response.fp = _HTTPReader(response.fp, scope)
        transport = response._request_transport = _Transport(scope, response, sock)
        with scope.changed:
            stopped = scope.code is not None or scope.finished
            if not stopped:
                scope.transports.add(transport)
        if stopped:
            _close_transports((transport,))
        scope.check()


def _http_close_conn(response):
    try:
        return _response_close_conn(response)
    finally:
        transport = getattr(response, '_request_transport', None)
        if transport:
            transport.forget()


def _http_wait(function):
    def call(response, *args, **kwargs):
        scope = getattr(response, '_request_scope', None)
        if scope is None:
            return function(response, *args, **kwargs)
        scope.check()
        try:
            result = function(response, *args, **kwargs)
        except BaseException:
            scope.check()  # interrupted sockets report the owning request's cancellation/deadline
            raise
        scope.check()
        return result
    return call


class _HTTPReader:
    def __init__(self, stream, scope):
        self.stream, self._request_scope = stream, scope

    def __getattr__(self, name):
        return getattr(self.stream, name)

    @_http_wait
    def read(self, *args, **kwargs):
        return self.stream.read(*args, **kwargs)

    @_http_wait
    def readline(self, *args, **kwargs):
        return self.stream.readline(*args, **kwargs)


# Both urllib and requests/urllib3 use HTTPResponse, including the wait before any headers arrive.
# Completed/closed responses unregister before their keep-alive socket can serve another request.
http.client.HTTPResponse.__init__ = _http_response
http.client.HTTPResponse._close_conn = _http_close_conn
for _method in ('begin', 'read', 'read1', 'readinto', 'readline'):
    setattr(http.client.HTTPResponse, _method, _http_wait(getattr(http.client.HTTPResponse, _method)))


def cancel(ident):
    """Stops the request `ident` at its next wait, also when its cancel comes before it starts."""
    with _lock:
        scope = _active.get(ident)
        if scope is None and ident:
            now = time.monotonic()
            for key in [key for key, expiry in _early.items() if expiry < now]:
                del _early[key]
            _early[ident] = now + 60
            while len(_early) > 256:
                del _early[next(iter(_early))]
    if scope:
        scope.stop()


def sleep(seconds):
    """`time.sleep` for a source module: a request's wait ends when it is cancelled."""
    scope = current()
    if scope is None:
        return time.sleep(seconds)
    scope.sleep(seconds)


class _SourceTime(types.ModuleType):
    """The `time` module as a source module sees it: everything is time's, except `sleep`."""
    sleep = staticmethod(sleep)

    def __getattr__(self, name):
        return getattr(time, name)


_source_time = _SourceTime('time')


def bind(module):
    """Gives a source module the cancellable sleep: its `import time` and `from time import sleep`."""
    if getattr(module, 'time', None) is time:
        module.time = _source_time
    if getattr(module, 'sleep', None) is time.sleep:
        module.sleep = sleep
    return module
