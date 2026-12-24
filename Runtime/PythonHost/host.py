"""Run TVBox Python spiders with the same file protocol as ScriptHost/host.mjs.

macOS runs one sandboxed process per source: `host.py --serve request.json` loads the spider, writes
`ready.json`, then reads one JSON command per stdin line and writes `responses/<id>.json`. Without
`--serve` it answers `params` once on stdout. iOS and tvOS embed the interpreter and import this module
instead: `handle(json)` answers one request for any of the app's Python sources (ApplePython.c).
Spider `localProxy` (or FongMi's newer `proxy`) responses are served from a loopback HTTP server for playback.
"""
import base64
import contextlib
import datetime
import gc
import http.client
import inspect
import io
import json
import math
import gzip
import os
import re
import sys
import threading
import time
import urllib.error
import urllib.request
import traceback
import weakref
import builtins
import importlib
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from types import ModuleType
from urllib.parse import parse_qsl, urljoin, urlsplit
from uuid import uuid4

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, 'site-packages')]
try:
    import certifi
    os.environ.setdefault('SSL_CERT_FILE', certifi.where())
except ImportError:
    pass

import requests
import urllib3
from base import spider as base
import cancellation
from cancellation import RequestScope, RequestStopped
from base.proxy_children import MANIFEST_LIMIT, bind_manifest, bind_values, manifest_kind

urllib3.disable_warnings()

# The embedded interpreter (iOS and tvOS): CPython gives every thread Python starts a 16 MB stack there, and
# an app has only a few GB of address space, shared with the Java and Node runtimes. A request's deadline
# timer, each HTTP call, each source's media proxy and every worker of a spider's thread pool is such a
# thread, so checking or searching many Python sources ran out of address space: "can't start new thread",
# and then the app quit (#5611). 1 MB is a thread's stack on Android, which these spiders are written for;
# recursion that deep still ends in RecursionError. Requests themselves run on the app's own 8 MB threads.
if sys.platform in ('ios', 'tvos'):
    try:
        threading.stack_size(1024 * 1024)
    except (ValueError, RuntimeError):
        pass

# A spider's thread pools belong to its source. Many scripts keep one for good (`self.pool = ThreadPoolExecutor(16)`)
# and never shut it down, so its idle workers outlived the source: the embedded interpreter closes the least
# recently used sources, and after 40 such sources 640 workers were still parked (#5611). Each pool made while a
# source's code runs is noted here and shut down when that source closes.
_owner = threading.local()
_executor_init = ThreadPoolExecutor.__init__


def _owned_executor_init(executor, *args, **kwargs):
    _executor_init(executor, *args, **kwargs)
    session = getattr(_owner, 'session', None)
    if session is not None:
        session.executors.add(executor)


ThreadPoolExecutor.__init__ = _owned_executor_init


def log(*values):
    print(*values, file=sys.stderr, flush=True)


def write_json(path, value):
    with open(path + '.tmp', 'w', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False)
    os.replace(path + '.tmp', path)


class RemoteFailure(Exception):
    def __init__(self, host, status, message):
        super().__init__(message)
        self.host, self.status = host, status


# The last upstream failure, so an empty spider result can explain itself. A process that serves one
# source keeps it process-wide (spiders fetch on their own threads too); an embedded interpreter
# serves many sources at once, so there each request thread keeps its own.
last_failure = None
_thread = threading.local()
_shared = True
_send = requests.Session.send


def record_failure(failure):
    global last_failure
    if _shared:
        last_failure = failure
    else:
        _thread.failure = failure


def recorded_failure():
    return last_failure if _shared else getattr(_thread, 'failure', None)


# iOS and tvOS: the HTTP proxy set in Settings > Wi-Fi, {host, port, exceptions} from EmbeddedPythonHost on every
# request. CPython reads the system proxy only on macOS (_scproxy), so without it requests went direct and failed
# ("HTTP 0") on networks that reach a site only through that proxy. A VPN-style proxy app needs nothing: iOS routes
# Python's sockets through it. Loopback, LAN and the proxy's exceptions stay direct, like EmbeddedNodeHost's agents.
system_proxy = None
_DIRECT = re.compile(r'^(127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.|::1$|fe80:)')


def use_system_proxy(value):
    global system_proxy
    try:
        host, port = str(value['host']), int(value['port'])
    except (KeyError, TypeError, ValueError):
        system_proxy = None
        return
    exceptions = tuple(str(rule).lower() for rule in value.get('exceptions') or ())
    system_proxy = ('http://' + ('[' + host + ']' if ':' in host else host) + ':' + str(port), exceptions) if host else None


def with_system_proxy(url, proxies):
    """A request's proxies: the spider's own for the URL's scheme, else the system proxy unless the host is direct."""
    if not system_proxy:
        return proxies
    parts = urlsplit(url)
    host = (parts.hostname or '').lower()
    if not host or (proxies or {}).get(parts.scheme) or (proxies or {}).get('all') or host == 'localhost' \
            or host.endswith('.local') or _DIRECT.match(host) \
            or any(host.endswith(rule[1:]) if rule.startswith('*.') else host == rule for rule in system_proxy[1]):
        return proxies
    return {**(proxies or {}), parts.scheme: system_proxy[0]}


# Cloudflare's check ("Just a moment...") on iPhone, iPad and Mac. The app passes it in a web view, which earns a
# cf_clearance cookie; Cloudflare takes that cookie only with the browser's User-Agent and from Apple's network stack,
# never from Python's OpenSSL. So a host that answered with the check is fetched through the app from then on
# (Sources/TVCore/CloudflareRelay.swift), and the spider gets the page as if requests had fetched it. Apple TV has no
# web view: there the check page reaches the spider as before.
clearance_relay = None
# Hosts fetched through the app, and when each stops being relayed without being asked again: a site can
# drop its check (or the network change under it), and relaying for good would keep every later request on
# the slower app path — and, once the relay itself answers with the check, return that page without ever
# trying direct again. Half an hour on, the next request tries direct first and re-enters only on a check.
_relayed_hosts = {}
_RELAYED_FOR = 1800
_relay_client = requests.Session()
_relay_client.trust_env = False  # loopback: never through a proxy


def use_clearance_relay(value):
    global clearance_relay
    try:
        clearance_relay = 'http://127.0.0.1:%d/%s/fetch' % (int(value['port']), str(value['token']))
    except (KeyError, TypeError, ValueError):
        clearance_relay = None


def is_challenge(response):
    """Cloudflare's check page, or its block page for clients it takes for bots (Apple's network stack often passes)."""
    if response.status_code not in (403, 429, 503):
        return False
    if response.headers.get('cf-mitigated', '').lower() == 'challenge':
        return True
    if 'cloudflare' not in response.headers.get('Server', '').lower() \
            or 'html' not in response.headers.get('Content-Type', '').lower():
        return False
    try:
        head = response.content[:65536]
    except Exception:
        return False
    return b'challenge-platform' in head or b'_cf_chl_opt' in head or b'Attention Required! | Cloudflare' in head


def relayed(session, prepared, options, scope):
    """`prepared` fetched by the app, as a requests Response; None when the app can't fetch it."""
    body = prepared.body
    if body is not None and not isinstance(body, (bytes, bytearray, str)):
        return None  # a streamed upload
    if isinstance(body, str):
        body = body.encode('utf-8')
    timeout = options.get('timeout')
    timeout = timeout[-1] if isinstance(timeout, tuple) else timeout
    payload = {'method': prepared.method, 'url': prepared.url,
               'headers': [[str(name), str(value)] for name, value in prepared.headers.items()],
               'body': base64.b64encode(bytes(body)).decode('ascii') if body else None,
               'redirect': options.get('allow_redirects', True) is not False,
               'timeout': timeout if isinstance(timeout, (int, float)) else 20}
    request = requests.Request('POST', clearance_relay, data=json.dumps(payload).encode('utf-8'),
                               headers={'Content-Type': 'application/json'}).prepare()
    # The app may wait for the viewer to finish the check, for up to 55 s.
    limit = (5, scope.timeout(130) if scope else 130)
    try:
        answer = (scope.run(_send, _relay_client, request, timeout=limit) if scope
                  else _send(_relay_client, request, timeout=limit)).json()
    except (requests.RequestException, ValueError) as error:
        log('PY_RELAY_FAILED', error)
        return None
    if not isinstance(answer, dict) or 'status' not in answer:
        log('PY_RELAY_FAILED', answer.get('error') if isinstance(answer, dict) else answer)
        return None
    response = requests.Response()
    response.status_code = int(answer['status'])
    response.reason = http.client.responses.get(response.status_code, '')
    response.headers = requests.structures.CaseInsensitiveDict((name, value) for name, value in answer.get('headers') or ())
    response._content = base64.b64decode(answer.get('body') or '')
    response._content_consumed = True
    response.raw = io.BytesIO(response._content)
    response.url = answer.get('url') or prepared.url
    response.request = prepared
    response.encoding = requests.utils.get_encoding_from_headers(response.headers)
    response.elapsed = datetime.timedelta(0)
    keeps = not isinstance(getattr(session.cookies, '_policy', None), base._NoCookies)
    for item in answer.get('cookies') or ():
        cookie = requests.cookies.create_cookie(item['name'], item['value'], domain=item.get('domain') or '',
                                                path=item.get('path') or '/')
        response.cookies.set_cookie(cookie)
        if keeps:
            session.cookies.set_cookie(cookie)
    return response


def take_drives(given):
    """A call's `drives` (strings by `self.env` key) without the viewer's cookies, and those cookies: Source Variables ›
    Cookies (Sources/TVCore/SourceCookies.swift) come under '@cookies' as a JSON list of [domain, name, value], a site
    before its subdomains. Mirrored in ScriptHost/host.mjs and ScriptAssets/tvbox/prelude.js."""
    drives = {str(key): value for key, value in given.items() if isinstance(value, str)} if isinstance(given, dict) else {}
    packed = drives.pop('@cookies', '')
    try:
        cookies = [tuple(str(part) for part in item) for item in json.loads(packed)
                   if isinstance(item, list) and len(item) == 3] if packed else []
    except ValueError:
        cookies = []
    return drives, cookies


def with_site_cookies(prepared):
    """The viewer's cookies for the request's site or a parent site, in place of a cookie of the same name the request
    names itself (a spider's `cookies=`, its session's jar, its own header). They are the running source's: the thread's
    owner, or the one source a Mac process serves."""
    owner = getattr(_owner, 'session', None)
    cookies = getattr(owner.runtime if owner else base._runtime, 'site_cookies', None)
    if not cookies:
        return
    host = (urlsplit(prepared.url).hostname or '').lower()
    mine = {}
    for domain, name, value in cookies:
        if host and (host == domain or host.endswith('.' + domain)):
            mine[name] = value
    if not mine:
        return
    own = [part.strip() for part in (prepared.headers.get('Cookie') or '').split(';')
           if part.strip() and part.split('=', 1)[0].strip() not in mine]
    prepared.headers['Cookie'] = '; '.join(own + [f'{name}={value}' for name, value in mine.items()])


def comic_home():
    return getattr(getattr(_owner, 'session', None), 'comic_home', False)


def send(session, prepared, **options):
    """Record the last upstream failure, bound waits, use the system proxy, add the viewer's cookies, and get past
    Cloudflare's check."""
    with_site_cookies(prepared)
    parts = urlsplit(prepared.url)
    host = (parts.hostname or '') if comic_home() else parts.netloc
    if system_proxy:
        options['proxies'] = with_system_proxy(prepared.url, options.get('proxies'))
    # In an embedded request, the call also ends when the app gives up on the request (cancellation.py).
    scope = cancellation.current()
    if scope:
        options['timeout'] = scope.timeout(options.get('timeout'))
    elif options.get('timeout') is None:
        options['timeout'] = 20
    hostname = (parts.hostname or '').lower()
    relay_tried = False
    if clearance_relay and _relayed_hosts.get(hostname, 0) > time.monotonic():
        relay_tried = True
        response = relayed(session, prepared, options, scope)
        if response is not None and not is_challenge(response):
            return checked(host, parts.path, response, 'PY_HTTP_RELAY')
        # The app couldn't fetch it, or answered with the check itself: forget the host and try direct
        # below, rather than relaying (and failing) on every later request for the process's life.
        _relayed_hosts.pop(hostname, None)
    try:
        response = scope.run(_send, session, prepared, **options) if scope else _send(session, prepared, **options)
    except requests.RequestException as error:
        detail = host if comic_home() else str(error)
        record_failure(RemoteFailure(host, 0, f'Network request failed: {detail}'))
        log('PY_HTTP_FAILED', host, type(error).__name__ if comic_home() else error)
        raise
    if clearance_relay and not relay_tried and is_challenge(response):
        answer = relayed(session, prepared, options, scope)
        if answer is not None and not is_challenge(answer):
            now = time.monotonic()
            for stale in [name for name, until in _relayed_hosts.items() if until <= now]:
                del _relayed_hosts[stale]
            _relayed_hosts[hostname] = now + _RELAYED_FOR
            return checked(host, parts.path, answer, 'PY_HTTP_RELAY')
    return checked(host, parts.path, response, 'PY_HTTP')


def checked(host, path, response, label):
    log(label, host + path, response.status_code)
    if response.status_code >= 400:
        record_failure(RemoteFailure(host, response.status_code, f'The source {host} returned HTTP {response.status_code}'))
    elif (failure := recorded_failure()) and failure.host == host:
        record_failure(None)
    return response


requests.Session.send = send

_urlopen = urllib.request.urlopen


def urlopen(url, *args, **kwargs):
    """Only a comic home needs to explain a swallowed urllib failure."""
    if not comic_home():
        return _urlopen(url, *args, **kwargs)
    address = url.full_url if isinstance(url, urllib.request.Request) else str(url)
    host = urlsplit(address).hostname or ''
    scope = cancellation.current()
    if scope:
        if len(args) >= 2:
            args = (args[0], scope.timeout(args[1]), *args[2:])
        else:
            kwargs['timeout'] = scope.timeout(kwargs.get('timeout'))
    try:
        response = scope.run(_urlopen, url, *args, **kwargs) if scope else _urlopen(url, *args, **kwargs)
    except urllib.error.HTTPError as error:
        record_failure(RemoteFailure(host, error.code, f'The source {host} returned HTTP {error.code}'))
        raise
    except OSError:
        record_failure(RemoteFailure(host, 0, f'Network request failed: {host}'))
        raise
    if (failure := recorded_failure()) and failure.host == host:
        record_failure(None)
    return response


urllib.request.urlopen = urlopen


def envelope(error):
    """The app's answer for a failed call, with what the source asked of `self.env` before it failed (`Session.call`)."""
    response = _failure(error)
    response.update(getattr(error, 'tvbox_drive_report', None) or {})
    return response


def _failure(error):
    if isinstance(error, RequestStopped):
        return {'error': str(error), 'errorCode': error.code}
    log(''.join(traceback.format_exception(error)))
    if isinstance(error, requests.RequestException) and recorded_failure():
        error = recorded_failure()
    if isinstance(error, RemoteFailure):
        return {'error': str(error), 'errorCode': 'source_http' if error.status else 'source_network', 'host': error.host, 'status': error.status}
    return {'error': f'{type(error).__name__}: {error}', 'errorCode': 'script_error'}


class OpenedSourceLoader(SourceFileLoader):
    """Runs a private script's opened source (Docs/PRIVATE_SCRIPTS.md), which is never kept as a file: no bytecode
    is cached for it, and tracebacks show no lines of it."""

    def __init__(self, name, path, text):
        super().__init__(name, path)
        self.text = text.encode('utf-8')

    def get_data(self, path):
        return self.text if path == self.path else super().get_data(path)

    def path_stats(self, path):
        raise OSError('no file')

    def set_data(self, *args, **kwargs):
        pass

    def get_source(self, name):
        return None


def refuse_private_script(path, text=None):
    """A clear failure for a private script that reached the host unopened (the CLI, or a build without its key)."""
    if text is None:
        try:
            with open(path, 'rb') as file:
                text = file.read(96).decode('utf-8', 'replace')
        except OSError:
            return
    if re.match(r'\ufeff?\s*YXS1\.', text[:96]):
        raise RuntimeError('This is a Yingxia private script: only the Yingxia app opens it. Run the original .py file instead.')


def load_source(name, path, session, dependency=None, text=None, importer=None):
    if dependency is None:
        refuse_private_script(path, text)
    loader = SourceFileLoader(name, path) if text is None else OpenedSourceLoader(name, path, text)
    module = module_from_spec(spec_from_loader(name, loader))
    module.__dict__['__builtins__'] = dict(vars(builtins), __import__=importer or session.import_dependency)
    with session.module_lock:
        if session.modules_closed:
            raise RuntimeError('Source modules are closed')
        sys.modules[name] = session.owned_modules[name] = module
        if dependency is not None:
            # As upstream's loader, publish the partial object before running source code.
            # A helper can join a worker that imports itself or a previously loaded peer.
            session.modules[dependency] = module
            session.pending_modules.pop(dependency).set()
    try:
        loader.exec_module(module)
        cancellation.bind(module)
        with session.module_lock:
            if session.modules_closed:
                raise RuntimeError('Source modules are closed')
        return module
    except BaseException:
        with session.module_lock:
            if sys.modules.get(name) is module:
                del sys.modules[name]
            if session.owned_modules.get(name) is module:
                del session.owned_modules[name]
            if dependency is not None and session.modules.get(dependency) is module:
                del session.modules[dependency]
        raise


def proxy_failure_status(error):
    """What a spider's failed proxy answers the player: the server's own 4xx (an expired or refused link, which asking
    again won't change), 504 when it took too long, otherwise 502 (the player asks a 502, 503 or 504 once more)."""
    status = getattr(error, 'status', None)
    if not isinstance(status, int):
        status = getattr(getattr(error, 'response', None), 'status_code', None)
    if isinstance(status, int) and 400 <= status < 500:
        return status
    if isinstance(error, (requests.Timeout, TimeoutError)):
        return 504
    return 502


_RANGE = re.compile(r'bytes=(\d*)-(\d*)$')
_CHUNK = 64 * 1024
# Streamed bodies up to this size are read whole when a range of them is asked for, and kept for the next
# range; larger ones are sent range by range from the stream, never held in memory.
_RANGE_CACHE_LIMIT = 32 * 1024 * 1024


def body_chunks(body):
    """A proxied body that isn't bytes (an upstream response, a file, an iterator), as it arrives. An upstream
    response is decoded, as `content` is."""
    if isinstance(body, requests.Response):
        parts = body.iter_content(_CHUNK)
    elif hasattr(body, 'read'):
        parts = iter(lambda: body.read(_CHUNK), b'')
    else:
        parts = body
    for part in parts:
        if not part:  # also a text file's '' at its end
            if hasattr(body, 'read'):
                return
            continue
        yield bytes(part) if isinstance(part, (bytes, bytearray, memoryview)) else str(part).encode('utf-8')


def close_body(body):
    close = getattr(body, 'close', None)
    if callable(close):
        try:
            close()
        except Exception:
            pass


def buffered(body, limit=None):
    """The whole body as bytes: what a range is cut from, and what the proxy keeps for the next range."""
    if isinstance(body, bytes):
        if limit is not None and len(body) > limit:
            raise ValueError('The Python media manifest exceeds the 2 MiB limit')
        return body
    try:
        chunks, size = [], 0
        for chunk in body_chunks(body):
            size += len(chunk)
            if limit is not None and size > limit:
                raise ValueError('The Python media manifest exceeds the 2 MiB limit')
            chunks.append(chunk)
        return b''.join(chunks)
    finally:
        close_body(body)


def _declared_length(headers, body):
    """The body's total length when it is declared up front (spider headers, or an upstream
    response's own), else None. A content coding makes a declared length the encoded length,
    not the length of what `body_chunks` yields, so it is not trusted then."""
    sources = [headers]
    if isinstance(body, requests.Response):
        sources.append(body.headers)
    declared = None
    for source in sources:
        for name, value in source.items():
            value = value[0] if isinstance(value, list) and value else value
            if name.lower() == 'content-encoding' \
                    and str(value).strip().lower() not in ('', 'identity'):
                return None
            if name.lower() == 'content-length' and str(value).strip().isdigit():
                declared = int(str(value).strip())
    return declared


def ranged_body(body, match, total):
    """One byte range cut from a streamed body, as (data, first, last, total); first is None
    for an unsatisfiable range. Spiders never see the player's Range, so the bytes before the
    range are read and discarded and reading stops at the range's end: a `bytes=0-1` probe of a
    movie costs one chunk, not the whole file in memory. Without a declared total the stream
    must be read to its end to know the total for Content-Range, but only the range itself
    (or the tail, for a suffix range) is kept."""
    suffix = not match.group(1)
    wanted_first = None if suffix else int(match.group(1))
    wanted_last = int(match.group(2)) if match.group(2) else None
    if total is not None:
        if suffix:
            first, last = max(0, total - wanted_last), total - 1
        else:
            first = wanted_first
            last = min(wanted_last, total - 1) if wanted_last is not None else total - 1
        if first >= total or first > last:
            close_body(body)
            return b'', None, None, total
    else:
        first, last = wanted_first, wanted_last
    kept, tail, position, exhausted = [], bytearray(), 0, True
    try:
        for chunk in body_chunks(body):
            start, position = position, position + len(chunk)
            if suffix and total is None:
                tail += chunk
                del tail[:max(0, len(tail) - wanted_last)]
                continue
            overlap_first = max(start, first)
            overlap_last = position - 1 if last is None else min(position - 1, last)
            if overlap_first <= overlap_last:
                kept.append(chunk[overlap_first - start:overlap_last - start + 1])
            if total is not None and last is not None and position > last:
                exhausted = False
                break
    finally:
        close_body(body)
    if total is None:
        total = position
        if suffix:
            first, last = max(0, total - wanted_last), total - 1
            kept = [bytes(tail)]
        elif last is None or last >= total:
            last = total - 1
    elif exhausted and position < total:
        # The stream ended before its declared length: the bytes that arrived are the truth.
        total = position
        last = min(last, total - 1)
    if first >= total or first > last:
        return b'', None, None, total
    return b''.join(kept), first, last, total


class ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    session = None  # set on each source's subclass

    def do_GET(self):
        with self.session.proxying():
            self.answer(True)

    def do_HEAD(self):
        with self.session.proxying():
            self.answer(False)

    def answer(self, include_body):
        session = self.session
        match = _RANGE.match(self.headers.get('Range', '').strip())
        ranged = bool(match and (match.group(1) or match.group(2)))
        sliced = None  # (first, last, total) when data is already the requested range
        streamed_range = None  # the total length, when the range is sent from the stream as it arrives
        try:
            with open(os.path.join(session.cache, 'proxy-active'), 'w'):
                pass
            # AVPlayer reads progressive media in byte ranges, starting with `bytes=0-1`. Keep the last
            # complete response so each range does not make the spider download the file again. The lock
            # only guards that one cache slot: calling the spider and reading its body happen outside it,
            # so one slow download does not queue every other proxied request of this source behind it.
            with session.cache_lock:
                cached_path, response = session.cached_response
            if cached_path != self.path:
                response = session.proxy_response(self.path, include_body=include_body or ranged)
                if ranged and not isinstance(response[3], bytes):
                    if response[0] == 200 and not manifest_kind(response[1], response[3]):
                        # Cut the range from the stream instead of buffering the whole body first:
                        # buffering had no limit, and a body over the cache limit below was thrown
                        # away after buffering, so every range downloaded the file again in full.
                        total = _declared_length(response[2], response[3])
                        if total is not None and total <= _RANGE_CACHE_LIMIT:
                            # A small file is still read once and kept, so its other ranges cost nothing.
                            response = response[:3] + (buffered(response[3]),)
                            with session.cache_lock:
                                session.cached_response = (self.path, response)
                        elif total is not None:
                            # A large one goes out range by range as it arrives: a player's `bytes=0-`
                            # read of a whole movie holds one chunk, not the movie.
                            streamed_range = total
                        else:
                            data, first, last, total = ranged_body(response[3], match, None)
                            response = response[:3] + (data,)
                            sliced = first, last, total
                    elif manifest_kind(response[1], response[3]):
                        response = response[:3] + (buffered(response[3], MANIFEST_LIMIT),)
                    # Any other streamed body (an upstream error, say) is sent as it arrives below.
                elif isinstance(response[3], bytes) and response[0] == 200 \
                        and not manifest_kind(response[1], response[3]) \
                        and len(response[3]) <= 512 * 1024 * 1024:
                    with session.cache_lock:
                        session.cached_response = (self.path, response)
            status, mime, headers, data = response
        except Exception as error:
            log('PY_PROXY_FAILED', ''.join(traceback.format_exception(error)))
            status, mime, headers, data = proxy_failure_status(error), 'text/plain', {}, str(error).encode()
        if streamed_range is not None:
            return self.stream_range(mime, headers, data, match, streamed_range, include_body)
        if not isinstance(data, bytes):
            return self.stream(status, mime, headers, data, include_body)
        extra = {}
        if status == 200:
            extra['Accept-Ranges'] = 'bytes'
            if sliced is not None:
                first, last, total = sliced
                if first is None:
                    status, data, extra = 416, b'', {'Content-Range': f'bytes */{total}'}
                else:
                    status = 206
                    extra['Content-Range'] = f'bytes {first}-{last}/{total}'
            elif ranged:
                total = len(data)
                if match.group(1):
                    first = int(match.group(1))
                    last = min(int(match.group(2)), total - 1) if match.group(2) else total - 1
                else:
                    first, last = max(0, total - int(match.group(2))), total - 1
                if first >= total or first > last:
                    status, data, extra = 416, b'', {'Content-Range': f'bytes */{total}'}
                else:
                    status, data = 206, data[first:last + 1]
                    extra['Content-Range'] = f'bytes {first}-{last}/{total}'
        self.send_response(status)
        self.send_spider_headers(headers)
        for key, value in extra.items():
            self.send_header(key, value)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        if include_body:
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass  # Players routinely drop a range once they have the bytes they need.

    def stream_range(self, mime, headers, body, match, total, include_body):
        """Sends one byte range of a streamed body whose total length is known, as it arrives. Spiders never
        see the player's Range, so the bytes before it are read and dropped, and reading stops at its end."""
        if match.group(1):
            first = int(match.group(1))
            last = min(int(match.group(2)), total - 1) if match.group(2) else total - 1
        else:
            first, last = max(0, total - int(match.group(2))), total - 1
        try:
            if first >= total or first > last:
                self.send_response(416)
                self.send_spider_headers(headers)
                self.send_header('Content-Range', f'bytes */{total}')
                self.send_header('Content-Type', mime)
                self.send_header('Content-Length', '0')
                self.end_headers()
                return
            self.send_response(206)
            self.send_spider_headers(headers)
            self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Content-Range', f'bytes {first}-{last}/{total}')
            self.send_header('Content-Type', mime)
            self.send_header('Content-Length', str(last - first + 1))
            self.end_headers()
            if not include_body:
                return
            position = 0
            for chunk in body_chunks(body):
                start, position = position, position + len(chunk)
                if position > first:
                    piece = chunk[max(0, first - start):last - start + 1]
                    if piece:
                        self.wfile.write(piece)
                if position > last:
                    break
            if position <= last:
                # The upstream ended before its declared length: the player sees a short answer and asks again.
                self.close_connection = True
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True  # Players routinely drop a range once they have the bytes they need.
        finally:
            close_body(body)

    def send_spider_headers(self, headers):
        for key, value in headers.items():
            if key.lower() not in ('content-length', 'transfer-encoding', 'connection', 'content-type', 'content-range', 'accept-ranges'):
                for item in value if isinstance(value, list) else [value]:  # net.stream's headers list repeated ones
                    self.send_header(key, str(item))

    def stream(self, status, mime, headers, body, include_body):
        """Sends a body that isn't bytes as it arrives: with the upstream's length when that is the length of what
        is sent (no content coding), otherwise in chunks. Ranges of it go through `answer`'s whole-body path."""
        length = None
        if isinstance(body, requests.Response) and not (status == 200 and manifest_kind(mime, body)):
            coding = body.headers.get('Content-Encoding', '').strip().lower()
            declared = body.headers.get('Content-Length', '').strip()
            if coding in ('', 'identity') and declared.isdigit():
                length = int(declared)
        try:
            self.send_response(status)
            self.send_spider_headers(headers)
            if status == 200:
                self.send_header('Accept-Ranges', 'bytes')
            self.send_header('Content-Type', mime)
            if length is None:
                self.send_header('Transfer-Encoding', 'chunked')
            else:
                self.send_header('Content-Length', str(length))
            self.end_headers()
            if not include_body:
                return
            sent = 0
            for chunk in body_chunks(body):
                if length is None:
                    self.wfile.write(b'%x\r\n' % len(chunk) + chunk + b'\r\n')
                    continue
                chunk = chunk[:length - sent]
                self.wfile.write(chunk)
                sent += len(chunk)
                if sent >= length:
                    break
            if length is None:
                self.wfile.write(b'0\r\n\r\n')
            elif sent < length:
                self.close_connection = True  # The upstream ended early: the player sees a short body.
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True  # The player went away: it drops streams and ranges it no longer needs.
        except Exception as error:
            # Headers are out: the answer can only be cut short, and this connection's framing is lost.
            log('PY_PROXY_FAILED', ''.join(traceback.format_exception(error)))
            self.close_connection = True
        finally:
            close_body(body)

    def log_message(self, format, *args):
        pass


def accepts(method, count):
    try:
        parameters = inspect.signature(method).parameters.values()
    except (TypeError, ValueError):
        return True
    if any(item.kind == item.VAR_POSITIONAL for item in parameters):
        return True
    return len([item for item in parameters if item.kind in (item.POSITIONAL_ONLY, item.POSITIONAL_OR_KEYWORD)]) >= count


def json_safe(value):
    """A spider's result with non-finite floats (NaN, ±Infinity) turned into None, recursively.

    Python's json happily writes those as bare `NaN`/`Infinity` tokens, which are not JSON: the app's parser
    then rejects the whole answer, so one bad score field kills an otherwise fine list. A JSON-envelope string
    holding such tokens is cleaned the same way; ordinary strings are left alone.
    """
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, dict):
        return {(None if isinstance(key, float) and not math.isfinite(key) else key): json_safe(item)
                for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [json_safe(item) for item in value]
    if isinstance(value, str) and ('NaN' in value or 'Infinity' in value):
        try:
            nested = json.loads(value)
        except ValueError:
            return value
        if isinstance(nested, (dict, list)):
            return json.dumps(json_safe(nested), ensure_ascii=False, allow_nan=False)
    return value


def parsed(value):
    if isinstance(value, (bytes, bytearray)):
        value = value.decode('utf-8')
    if isinstance(value, str):
        return json.loads(value) if value.strip() else {}
    return value or {}


class Session:
    """One source's spider, its profile and its loopback media proxy."""

    serving = 0  # requests to the proxy under way (`proxying`)

    def __init__(self, request, process_wide=False):
        self.request = request
        self.cache = request['cache']
        self.profile = request.get('profile') or os.path.join(self.cache, 'profile')
        os.makedirs(self.profile, exist_ok=True)
        os.makedirs(os.path.join(self.cache, 'responses'), exist_ok=True)
        self.cached_response = (None, None)  # (path, response): players read one proxied file in many ranges
        self.cache_lock = threading.Lock()
        self.runtime = base._Runtime()
        self.runtime.cache_file = os.path.join(self.profile, 'cache.json')
        self.runtime.load_module = self.load_dependency
        self.runtime.site_key = str(request.get('key') or '')
        # Drive sign-ins come with each call (`drives`), only those the source's subscription may read: `call`. The
        # session's first ones are here too, for a spider that reads `self.cloudDrive` in init(); what init() read
        # without a value is reported with the first answer.
        self.runtime.drives, self.runtime.site_cookies = take_drives(request.get('drives'))
        self.runtime.drive_requests = set()
        self.runtime.drive_updates = {}
        self.modules = {}  # this source's loadModule/getDependence modules
        self.declared_dependencies = set()
        self.module_name = 'tvbox_spider_' + uuid4().hex  # independent even for two versions of one API
        self.owned_modules = {}
        self.module_lock = threading.Lock()  # guards registration/cleanup, never source execution or HTTP
        self.pending_modules = {}  # name -> event: same-name callers wait only until an object is published
        self.modules_closed = False
        self.executors = weakref.WeakSet()  # thread pools this source's code made; see _owned_executor_init
        # Only source code receives this view. Third-party libraries keep the real importlib,
        # and imports of its ordinary submodules keep their normal module identity.
        self.source_importlib = ModuleType('importlib')
        self.source_importlib.__dict__.update(vars(importlib))
        self.source_importlib.import_module = self.import_module
        self.source_importlib.__getattr__ = lambda name: getattr(importlib, name)
        if process_wide:
            base._runtime = self.runtime  # also for spiders the host never sees created
        self.server = None
        self.music = request.get('kind') == 'musicdl'
        # A comic source is a TVBox spider read as comics (ComicPythonSource): it keeps its
        # loopback proxy, which serves its cover and page images, and answers the same
        # home/category/search/detail/play params as a video spider.
        self.comic = request.get('kind') == 'comic'
        self.comic_home = self.comic and request.get('home', not request.get('params'))
        record_failure(None)
        if not self.music:
            self.runtime.proxy_url = self.start_proxy()
        try:
            with self.owning():
                self.spider = self.initialize()
                self.init_failure = recorded_failure() if self.comic_home else None
        except BaseException:
            try:
                if self.server:
                    self.server.shutdown()
                    self.server.server_close()
            finally:
                self.close_executors()
                self.close_modules()
            raise

    @contextlib.contextmanager
    def owning(self):
        """While this source's code runs on this thread, the thread pools it makes are this source's."""
        previous = getattr(_owner, 'session', None)
        _owner.session = self
        try:
            yield
        except OSError:
            if self.comic_home and recorded_failure():
                raise recorded_failure() from None
            raise
        finally:
            _owner.session = previous

    def close_executors(self):
        for executor in list(self.executors):
            try:
                executor.shutdown(wait=False, cancel_futures=True)
            except Exception as error:
                log('PY_POOL_SHUTDOWN_FAILED', error)

    def load_dependency(self, name):
        """`Spider.loadModule(name)`: a sibling `<name>.py` of the spider, cached in the profile. Each source loads its own:
        one interpreter runs many sources on iOS and tvOS."""
        while True:
            with self.module_lock:
                if self.modules_closed:
                    raise RuntimeError('Source modules are closed')
                module = self.modules.get(name)
                if module is not None:
                    return module
                if name in sys.modules and not hasattr(sys.modules[name], '__tvbox_source__'):
                    return sys.modules[name]  # a bundled library; never owned or removed by this session
                if not re.fullmatch(r'[\w.-]{1,80}', name):
                    raise ValueError('Invalid module name: ' + name)
                pending = self.pending_modules.get(name)
                if pending is None:
                    pending = self.pending_modules[name] = threading.Event()
                    break
            pending.wait()  # release the session lock so cached/other helpers and close can proceed
        try:
            folder = os.path.join(self.profile, 'modules')
            os.makedirs(folder, exist_ok=True)
            address = urljoin(self.request['api'], name + '.py')
            path = os.path.join(folder, sha256(address.encode()).hexdigest() + '.py')
            if not os.path.exists(path):
                response = requests.get(address, headers={'User-Agent': 'Mozilla/5.0'}, timeout=20)
                response.raise_for_status()
                with open(path, 'wb') as stream:
                    stream.write(response.content)
            qualified = self.module_name + '_dependency_' + sha256(name.encode()).hexdigest()[:16]
            module = load_source(qualified, path, self, name)
            module.__tvbox_source__ = self.request['api']
            return module
        finally:
            with self.module_lock:
                if self.pending_modules.get(name) is pending:
                    del self.pending_modules[name]
                    pending.set()  # downloading/compiling failed before an object was published

    def import_dependency(self, name, globals=None, locals=None, fromlist=(), level=0):
        # These are sibling .py files, not remote packages. Keep ordinary/third-party imports
        # unchanged, and keep this hook in each source/helper's builtins for later method calls.
        if not level and '.' not in name and (name in self.declared_dependencies or name in self.modules or name in self.pending_modules):
            module = self.load_dependency(name)
        else:
            module = builtins.__import__(name, globals, locals, fromlist, level)
        return self.source_importlib if module is importlib else module

    def import_module(self, name, package=None):
        if '.' not in name and (name in self.declared_dependencies or name in self.modules or name in self.pending_modules):
            return self.load_dependency(name)
        return importlib.import_module(name, package)

    def close_modules(self):
        with self.module_lock:
            self.modules_closed = True
            for name, module in self.owned_modules.items():
                if sys.modules.get(name) is module:
                    del sys.modules[name]
            self.owned_modules.clear()
            self.modules.clear()
            for pending in self.pending_modules.values():
                pending.set()
            self.pending_modules.clear()

    @contextlib.contextmanager
    def proxying(self):
        """A request to the source's proxy under way: the source isn't idle (`trim`), and `_retire` must not
        close it mid-answer. `proxy-serving` in the cache folder says so outside this process too: on the Mac
        each source is its own process and the app's pool reads the marker before retiring one."""
        with self.cache_lock:
            self.serving += 1
            if self.serving == 1:
                with contextlib.suppress(OSError), open(os.path.join(self.cache, 'proxy-serving'), 'w'):
                    pass
        try:
            yield
        finally:
            with self.cache_lock:
                self.serving -= 1
                idle = not self.serving
                if idle:
                    with contextlib.suppress(OSError):
                        os.remove(os.path.join(self.cache, 'proxy-serving'))
            if idle:
                # The cap may have been left exceeded while this proxy was serving; now that it
                # has stopped, another source may have become retirable (`_retire`).
                _recheck_cap(keep_session=self)

    def proxy_busy(self):
        """Whether the source's proxy is answering a request right now."""
        with self.cache_lock:
            return bool(self.serving)

    def streaming(self):
        """Whether the source's proxy answers a request now or answered one in the last five minutes, as a player
        reading a file range by range does (the JVM's rule for its plugins, SharedPluginRuntime.streaming)."""
        if self.proxy_busy():
            return True
        try:
            return time.time() - os.path.getmtime(os.path.join(self.cache, 'proxy-active')) < 300
        except OSError:
            return False

    def start_proxy(self):
        with contextlib.suppress(OSError):
            os.remove(os.path.join(self.cache, 'proxy-serving'))  # a marker a killed process left behind
        self.server = ThreadingHTTPServer(('127.0.0.1', 0), type('SourceProxyHandler', (ProxyHandler,), {'session': self}))
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        # Not `/proxy?`: the app treats that path as an unsupported plugin proxy and never loads it.
        return f'http://127.0.0.1:{self.server.server_address[1]}/py-proxy?do=py'

    def initialize(self):
        request = self.request
        text = request.get('source')
        if text is None and request.get('scriptEphemeral'):
            # A private script's opened source on the Mac: read once, then gone from the disk (Docs/PRIVATE_SCRIPTS.md).
            with open(request['script'], encoding='utf-8') as file:
                text = request['source'] = file.read()
            with contextlib.suppress(OSError):
                os.remove(request['script'])
        if self.music:
            from base.music import MusicSource, MusicImports
            imports = MusicImports(self, load_source)
            module = load_source(self.module_name, request['script'], self, text=text, importer=imports)
            return MusicSource(module, self.profile)
        module = load_source(self.module_name, request['script'], self, text=text)
        if not hasattr(module, 'Spider'):
            raise RuntimeError('The script defines no Spider class')
        spider_class = module.Spider
        # Some scripts declare a bare `class Spider:` instead of extending base.spider's. Put the base class
        # behind theirs, so the calls a script leaves out (getDependence, homeVideoContent…) get its defaults.
        if isinstance(spider_class, type) and not issubclass(spider_class, base.Spider):
            spider_class = type(spider_class.__name__, (spider_class, base.Spider), {'__module__': spider_class.__module__})
        instance = spider_class()
        instance._tvbox_runtime = self.runtime
        # FongMi's runtime names the site and its runtime before init(); spiders must not depend on the runtime's insides.
        # An older spider's own siteKey or runtime stays.
        if 'siteKey' not in vars(instance) and all('siteKey' not in vars(cls) for cls in type(instance).__mro__ if cls is not base.Spider):
            instance.siteKey = self.runtime.site_key
        if not hasattr(instance, 'runtime'):
            instance.runtime = self.runtime
        extension = request.get('ext') or ''
        if not extension:
            extension = dict(parse_qsl(urlsplit(request['api']).query)).get('extend', '')
        instance.extend = extension
        dependencies = [str(name) for name in instance.getDependence() or []]
        self.declared_dependencies.update(dependencies)
        for name in dependencies:
            self.load_dependency(name)
        instance.init(extension)
        return instance

    def proxy_response(self, path, include_body=True):
        """Call the spider's localProxy and normalize its [status, mime, body, headers?, base64?] result. The body
        is bytes, or what the spider gave to be read on: an upstream response, a file or an iterator."""
        params = dict(parse_qsl(urlsplit(path).query, keep_blank_values=True))
        result = list(self.spider.localProxy(params) or [])
        status = int(result[0]) if result else 404
        mime = str(result[1]) if len(result) > 1 and result[1] else 'application/octet-stream'
        body = result[2] if len(result) > 2 else b''
        headers = result[3] if len(result) > 3 and isinstance(result[3], dict) else {}
        if len(result) > 4 and result[4] == 1 and isinstance(body, str):
            import base64
            body = base64.b64decode(body.split('base64,', 1)[-1])
        if isinstance(body, requests.Response):
            # Spiders return [200, mime, response] and let the upstream answer stand: a refusal stays one, not a
            # 200 whose error page the player (and the range cache) would take for the media.
            if status == 200 and body.status_code >= 400:
                status = body.status_code
        elif body is None:
            body = b''
        elif isinstance(body, str):
            body = body.encode('utf-8')
        elif isinstance(body, (bytes, bytearray, memoryview)):
            body = bytes(body)
        kind = manifest_kind(mime, body)
        if status == 200 and kind:
            coding = next((value for name, value in headers.items() if name.lower() == 'content-encoding'), '')
            coding = ', '.join(str(item) for item in coding) if isinstance(coding, list) else str(coding)
            coding = coding.strip().lower()
            if isinstance(body, requests.Response):
                response_coding = body.headers.get('Content-Encoding', coding).strip().lower()
                if (body._content_consumed or hasattr(body.raw, 'stream')) and response_coding \
                        and all(item.strip() in urllib3.response.HTTPResponse.CONTENT_DECODERS
                                for item in response_coding.split(',')):
                    coding = ''  # requests.iter_content already decodes this representation.
            if coding in ('', 'identity', 'gzip', 'x-gzip'):
                if include_body or isinstance(body, bytes):
                    data = buffered(body, MANIFEST_LIMIT)
                    if coding in ('gzip', 'x-gzip'):
                        # Bound both encoded input and decoded output; gzip.decompress would expand without a limit.
                        with gzip.GzipFile(fileobj=io.BytesIO(data)) as decoded:
                            data = buffered(decoded.read(MANIFEST_LIMIT + 1), MANIFEST_LIMIT)
                    body = bind_manifest(data, kind, self.runtime.proxy_url)
                # A decoded/rebound body has its own length and representation validators.
                # An unread streamed HEAD cannot promise the original length or validators either.
                excluded = {'content-encoding', 'content-length', 'etag', 'content-md5', 'digest'}
                headers = {name: value for name, value in headers.items() if name.lower() not in excluded}
            # Unknown raw codings stay opaque: preserve their body, coding and representation metadata.
            elif include_body or isinstance(body, bytes):
                body = buffered(body, MANIFEST_LIMIT)
        return status, mime, headers, body

    def call(self, params, drives=None):
        """Answers one TVBox call. `drives`: the sign-ins the source's subscription may read through `self.env`, by
        key. The answer reports the keys read without a value (`driveRequests`) and written (`driveUpdates`); a failed
        call's error carries them to `envelope`."""
        runtime = self.runtime
        runtime.drives, runtime.site_cookies = take_drives(drives)
        try:
            with self.owning():
                response = self.respond(params)
        except BaseException as error:
            report = self.drive_report()
            if report:
                try:
                    error.tvbox_drive_report = report
                except Exception:
                    pass
            raise
        response.update(self.drive_report())
        return response

    def drive_report(self):
        """What the spider asked of `self.env` since the last answer (init() included), then forgotten."""
        runtime, report = self.runtime, {}
        if runtime.drive_requests:
            report['driveRequests'] = sorted(runtime.drive_requests)
        if runtime.drive_updates:
            report['driveUpdates'] = dict(runtime.drive_updates)
        runtime.drive_requests = set()
        runtime.drive_updates = {}
        return report

    def respond(self, params):
        spider = self.spider
        self.comic_home = self.comic and not params
        response = {}
        record_failure(self.init_failure if self.comic_home else None)
        self.init_failure = None
        if self.music:
            from base.music_client import SearchFailure
            try:
                result = spider.call(params['function'], json.loads(params['argument']))
            except SearchFailure:
                if failure := recorded_failure():
                    raise failure from None
                raise
            return {'result': json.dumps(json_safe(result), ensure_ascii=False, allow_nan=False)}
        if 'play' in params:
            result = spider.playerContent(params.get('flag') or '', params['play'], [])
        elif 'ids' in params:
            result = spider.detailContent([params['ids']])
        elif 'wd' in params:
            page = params.get('pg') or '1'
            if accepts(spider.searchContent, 3):
                result = spider.searchContent(params['wd'], False, page)
            else:
                result = spider.searchContent(params['wd'], False)
        elif 't' in params:
            result = spider.categoryContent(params['t'], params.get('pg') or '1', True, json.loads(params.get('filters') or '{}'))
        else:
            result = parsed(spider.homeContent(True))
            # Clean empty lists may have recommendations. Don't repeat a failed comic fetch.
            failed = self.comic_home and (recorded_failure() or result.get('error') or result.get('errorCode')
                                          or result.get('success') is False or str(result.get('code', 1)) not in ('1', '200', '0'))
            if not result.get('list') and not failed:
                # Recommendations are optional: when only they fail, the home page keeps its categories.
                try:
                    videos = parsed(spider.homeVideoContent())
                    if videos.get('list'):
                        result['list'] = videos['list']
                        if self.comic_home:
                            result.pop('msg', None)
                    elif self.comic_home and videos.get('msg'):
                        result['msg'] = videos['msg']
                except (Exception, SystemExit) as error:
                    if not result.get('class'):
                        raise
                    log('PY_HOME_VIDEO_FAILED', error)
                    if self.comic_home:
                        response['comicFailure'] = _failure(recorded_failure() or error)
        if result is None or result == '' or result == {}:
            if recorded_failure():
                raise recorded_failure()
            result = {}
        elif self.comic_home and isinstance(result, dict) and not result.get('list') and not result.get('url') \
                and not result.get('pics') and recorded_failure() and not response:
            # An empty answer beside its categories: say why it is empty, so the reader shows
            # the site's failure instead of an unexplained empty page.
            response['comicFailure'] = _failure(recorded_failure())
        result = bind_values(result, self.runtime.proxy_url)
        response['result'] = json_safe(result) if isinstance(result, str) else json.dumps(json_safe(result), ensure_ascii=False, allow_nan=False)
        return response

    def close(self):
        if self.modules_closed:
            return
        try:
            try:
                self.spider.destroy()
            except Exception as error:
                log('PY_DESTROY_FAILED', error)
            net = self.spider.__dict__.get('_net')
            if net is not None:
                net.close()
        finally:
            try:
                if self.server:
                    self.server.shutdown()
                    self.server.server_close()
            finally:
                self.close_executors()
                self.close_modules()
                with self.cache_lock:
                    self.cached_response = (None, None)


class _Slot:
    def __init__(self):
        self.lock = threading.Lock()  # a spider answers one request at a time
        self.session = None
        self.used = 0
        self.users = 0  # includes callers waiting for this source's lock


_slots = {}
_slots_lock = threading.Lock()
_uses = 0
MAX_SESSIONS = 8


def handle(text):
    """One request from the app (iOS and tvOS): `session` names the source's spider, opened on first use
    from `script`, `cache`, `profile`, `api`, `key` and `ext`, `params` is the TVBox call and `drives` the sign-ins it may read. Answers like
    `responses/<id>.json`. Requests for different sources run side by side."""
    global _shared, _uses
    _shared = False
    try:
        request = json.loads(text)
        if request.get('command') == 'cancel':
            cancellation.cancel(str(request.get('request') or ''))
            return '{}'
        if request.get('command') == 'restart':
            return json.dumps({'result': restart(str(request.get('profile') or ''))})
        if request.get('command') == 'trim':
            return json.dumps({'result': trim()})
        if request.get('command'):
            return '{}'
        use_system_proxy(request.get('proxy'))
        use_clearance_relay(request.get('cloudflare'))
        try:
            timeout = min(140, max(.05, float(request.get('timeoutSeconds', 140))))
        except (TypeError, ValueError):
            timeout = 140
        with RequestScope(str(request.get('request') or ''), timeout) as scope:
            scope.check()
            key = str(request['session'])
            with _slots_lock:
                _uses += 1
                slot = _slots.get(key) or _slots.setdefault(key, _Slot())
                slot.used = _uses
                slot.users += 1
                retired = _retire(keep=slot)
            try:
                for session in retired:
                    session.close()
                while not slot.lock.acquire(timeout=.05):
                    scope.check()
                try:
                    scope.check()
                    if slot.session is None:
                        slot.session = Session(request)
                    response = slot.session.call(request.get('params') or {}, request.get('drives'))
                finally:
                    # HTTP cancellation wakes the read, but capacity belongs to actual work until it leaves.
                    scope.drain(stopping=sys.exc_info()[0] is not None)
                    slot.lock.release()
                scope.check()
            finally:
                scope.drain(stopping=sys.exc_info()[0] is not None)
                with _slots_lock:
                    slot.users -= 1
                # A source a caller waited for wasn't retirable when the cap was last checked;
                # this release may have made one so.
                _recheck_cap(keep=slot)
    # SystemExit too: a spider's sys.exit() or exit() must not reach ApplePython.c, whose PyErr_Print
    # exits the whole app on it, with no crash report (issue #187).
    except (Exception, SystemExit, RequestStopped) as error:
        response = envelope(error)
    return json.dumps(response, ensure_ascii=False)


def restart(profile):
    """Closes the spider of the source with this profile (its sessions are `<profile>-<script digest>`) when no request
    uses it, so the source's next request opens it afresh: its script runs again from the top, and with it a local server
    the script keeps by itself. The app asks after a play link on such a server was refused: iOS and tvOS take a suspended
    app's listening sockets, and the script's server then stays dead while the spider goes on answering with its address
    (issue #5538). True when a spider was closed."""
    closing = []
    with _slots_lock:
        for key, slot in list(_slots.items()):
            if not profile or not key.startswith(profile + '-') or slot.users or not slot.lock.acquire(blocking=False):
                continue
            try:
                del _slots[key]
                if slot.session:
                    closing.append(slot.session)
                    slot.session = None
            finally:
                slot.lock.release()
    for session in closing:
        try:
            session.close()
        except Exception as error:
            log('PY_RESTART_CLOSE_FAILED', error)
    return bool(closing)


def trim():
    """Closes every source with no request under way or waiting and nothing played through its proxy in the last five
    minutes, and collects what they held: the spider, its modules and thread pools, and the last response its proxy
    kept (up to 512 MB). For an app that has left the screen (BackgroundMemory in the app): a suspended app hears no
    memory warning, and the system ends the largest suspended apps first. Each source's next request opens it again;
    its profile stays. Answers how many were closed."""
    closing = []
    with _slots_lock:
        for key, slot in list(_slots.items()):
            if slot.users or not slot.lock.acquire(blocking=False):
                continue
            try:
                if slot.session is not None and slot.session.streaming():
                    continue
                del _slots[key]
                if slot.session:
                    closing.append(slot.session)
                    slot.session = None
            finally:
                slot.lock.release()
    closed = len(closing)
    while closing:
        session = closing.pop()
        try:
            session.close()
        except Exception as error:
            log('PY_TRIM_CLOSE_FAILED', error)
        session = None  # collected below, with the cycles its proxy's handler class makes
    gc.collect()
    return closed


def _retire(keep, keep_session=None):
    """Closes idle sources past MAX_SESSIONS. One a caller waits for isn't idle, and neither is one whose proxy
    is answering a request right now: closing it kills the loopback port its covers and pages were handed out
    on, so opening a ninth source broke the first one's images in bulk. Victims are the least recently used
    quiet sources first — proxy silent for five minutes (`streaming`, as `trim` checks) — and only under
    pressure one that served recently; exempting every recently used source would defeat the cap. When every
    excess source is actively serving the cap stays exceeded until a release rechecks it (`_recheck_cap`).
    Call with `_slots_lock` held."""
    if len(_slots) <= MAX_SESSIONS:
        return []

    def rank(item):
        slot = item[1]
        session = slot.session
        released = slot is keep or (keep_session is not None and session is keep_session)
        return (released, session is not None and session.streaming(), slot.used)

    retired = []
    for key, slot in sorted(_slots.items(), key=rank):
        if len(_slots) <= MAX_SESSIONS:
            break
        if slot.users or not slot.lock.acquire(blocking=False):
            continue
        if slot.session is not None and slot.session.proxy_busy():
            slot.lock.release()
            continue
        try:
            del _slots[key]
            if slot.session:
                retired.append(slot.session)
                slot.session = None
        finally:
            slot.lock.release()
    return retired


def _recheck_cap(keep=None, keep_session=None):
    """`_retire` again after a release — a proxy that stopped serving, a caller that stopped waiting — for a
    cap that was left exceeded while every excess source was protected. Use the newly released slot last."""
    with _slots_lock:
        if len(_slots) <= MAX_SESSIONS:
            return
        retired = _retire(keep, keep_session)
    for session in retired:
        try:
            session.close()
        except Exception as error:
            log('PY_RETIRE_CLOSE_FAILED', error)


def main(arguments):
    serving = arguments[:1] == ['--serve']
    with open(arguments[1 if serving else 0], encoding='utf-8') as stream:
        request = json.load(stream)
    use_clearance_relay(request.get('cloudflare'))
    cache = request['cache']
    try:
        os.makedirs(cache, exist_ok=True)
        os.chdir(cache)
        session = Session(request, process_wide=True)
        if serving:
            write_json(os.path.join(cache, 'ready.json'), {'ready': True})
            for line in sys.stdin:
                if not line.strip():
                    continue
                command = json.loads(line)
                if not re.fullmatch(r'[A-Za-z0-9-]{1,80}', str(command.get('id'))):
                    raise ValueError('Invalid request identifier')
                try:
                    response = session.call(command.get('params') or {}, command.get('drives'))
                except Exception as error:
                    response = envelope(error)
                write_json(os.path.join(cache, 'responses', command['id'] + '.json'), response)
        else:
            print(json.dumps(session.call(request.get('params') or {}), ensure_ascii=False), flush=True)
        return 0
    except Exception as error:
        response = envelope(error)
        if serving:
            write_json(os.path.join(cache, 'ready.json'), response)
        else:
            print(json.dumps(response, ensure_ascii=False), flush=True)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
