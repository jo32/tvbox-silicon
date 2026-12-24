"""The CatVod Python spider base class that TVBox subscriptions import as `base.spider`.

Method names and defaults follow the TVBox pyramid contract so existing spiders run unmodified.
The host (`host.py`) installs the proxy URL, cache file, module loader and cloud-drive sign-ins file
through `_runtime`, or per source through a spider's `_tvbox_runtime` when one interpreter runs many
sources (iOS and tvOS).
"""
import base64
import contextlib
import hashlib
import json
import os
import re
import sys
import threading
import time
from abc import ABCMeta
from collections import OrderedDict
from concurrent.futures import ThreadPoolExecutor
from http.cookiejar import Cookie, DefaultCookiePolicy
from importlib.machinery import SourceFileLoader
from urllib.parse import urlencode, urlsplit
from urllib.request import Request

import requests

try:
    import cancellation  # host.py's: requests stop when the app gives up on them
except ImportError:
    cancellation = None


class _Runtime:
    proxy_url = 'http://127.0.0.1:-1/proxy?do=py'
    site_key = ''  # the source's key, which FongMi's proxyUrl adds to the query
    cache_file = None
    load_module = None
    drives = None  # this call's drive sign-ins by ENV key: those the source's subscription may read
    drive_requests = None  # ENV keys this call read without a value, reported to the app
    drive_updates = None  # ENV keys this call wrote: renewed sign-ins the app may keep
    site_cookies = None  # this call's cookies from the viewer, (domain, name, value): host.py sends them


_runtime = _Runtime()


def _runtime_of(spider):
    return getattr(spider, '_tvbox_runtime', None) or _runtime


def _profile_of(spider):
    runtime = _runtime_of(spider)
    return os.path.dirname(runtime.cache_file) if runtime.cache_file else None


# getCache/setCache/delCache read-modify-write one file, and a spider's own thread pool can call them
# side by side (as can its proxy): without a lock two writers each keep the other's key out, and the
# shared '.tmp' name lets one replace the file with the other's half-written values. The lock is the
# cache file's, process-wide like _local_lock/_store_lock below; the temporary is per writer.
_cache_lock = threading.Lock()


def _read_cache(runtime):
    try:
        with open(runtime.cache_file, encoding='utf-8') as stream:
            values = json.load(stream)
    except (OSError, TypeError, ValueError):
        return {}
    return values if isinstance(values, dict) else {}


def _write_cache(runtime, values):
    if not runtime.cache_file:
        return
    temporary = f'{runtime.cache_file}.{os.getpid()}.{threading.get_ident()}.tmp'
    try:
        with open(temporary, 'w', encoding='utf-8') as stream:
            json.dump(values, stream, ensure_ascii=False)
        os.replace(temporary, runtime.cache_file)
    except BaseException:
        with contextlib.suppress(OSError):
            os.remove(temporary)
        raise


def _update_cache(runtime, change):
    """`change(values)` under the cache lock, written back when it answers true."""
    with _cache_lock:
        values = _read_cache(runtime)
        if change(values):
            _write_cache(runtime, values)
        return values


# Drive sign-ins by `ENV` key, as drpy-node names them (Sources/TVCore/DriveAccess.swift; keep in step). Each call
# carries only those the source's subscription may read. A key read without a value is reported with the call: the
# app then asks the viewer whether this subscription may read that drive, and once allowed runs the call again.
_DRIVE_KEYS = ('quark_cookie', 'quark_service_ticket', 'uc_cookie', 'uc_token', 'ali_token', 'baidu_cookie',
               'pan115_cookie', 'tianyi_token', 'pan123_token', 'yun139_authorization',
               # The viewer's Yingxia account (read-only), under its own question.
               'yingxia_tier', 'yingxia_points', 'yingxia_telegram_id', 'yingxia_skus')
# `self.cloudDrive`'s field names for the same keys.
_CLOUD_DRIVE_FIELDS = {'quarkCookie': 'quark_cookie', 'quarkServiceTicket': 'quark_service_ticket',
                       'ucCookie': 'uc_cookie', 'ucToken': 'uc_token', 'token': 'ali_token',
                       'baiduCookie': 'baidu_cookie', 'pan115Cookie': 'pan115_cookie', 'tianyiToken': 'tianyi_token',
                       'pan123Token': 'pan123_token', 'yun139Authorization': 'yun139_authorization'}


def _drive_value(runtime, key):
    value = (getattr(runtime, 'drives', None) or {}).get(key)
    if isinstance(value, str) and value:
        return value
    requests = getattr(runtime, 'drive_requests', None)
    if requests is not None:
        requests.add(key)
    return ''


class Env:
    """`Spider.env`, drpy-node's `ENV`: `self.env.get('quark_cookie')`. Drive keys (`_DRIVE_KEYS`) are the app's sign-ins,
    read only as the viewer allowed; `set` hands a renewed one back to the app, which keeps it while it names the same
    account. The viewer's own values (Source Variables) come with the call too, under any key. Any other key is the
    source's own value, kept with its profile like `local`."""

    def __init__(self, spider):
        self._spider = spider

    def get(self, key, default=''):
        key = str(key)
        # What the call brought first: allowed sign-ins and the viewer's own values (Source Variables).
        given = (getattr(_runtime_of(self._spider), 'drives', None) or {}).get(key)
        if isinstance(given, str) and given:
            return given
        if key in _DRIVE_KEYS:
            return _drive_value(_runtime_of(self._spider), key) or default
        value = self._spider.local.get('env:' + key)
        return default if value is None else value

    def set(self, key, value):
        key, value = str(key), '' if value is None else str(value)
        if key in _DRIVE_KEYS:
            updates = getattr(_runtime_of(self._spider), 'drive_updates', None)
            if updates is not None:
                updates[key] = value
            return
        self._spider.local.set('env:' + key, value)

    def delete(self, key):
        key = str(key)
        if key not in _DRIVE_KEYS:
            self._spider.local.delete('env:' + key)


class _CloudDrive(dict):
    """`self.cloudDrive`'s fields. Reading one reads its `ENV` key, so it asks for the drive the same way; a drive the
    subscription may not read, or the app has no sign-in for, is an empty string."""

    def __init__(self, runtime):
        super().__init__({field: '' for field in _CLOUD_DRIVE_FIELDS})
        self._runtime = runtime

    def __getitem__(self, field):
        if field in _CLOUD_DRIVE_FIELDS:
            return _drive_value(self._runtime, _CLOUD_DRIVE_FIELDS[field])
        return super().__getitem__(field)

    def get(self, field, default=None):
        if field in _CLOUD_DRIVE_FIELDS:
            return self[field]
        return super().get(field, default)

    def items(self):
        return [(field, self[field]) for field in self]

    def values(self):
        return [self[field] for field in self]

    def copy(self):
        return dict(self.items())


# FongMi's newer Python spiders (FongMi/TV chaquo runtime/net.py) call `self.net.req(url, options)` and keep small
# values in `self.local` instead of fetch/post and the cache. The Java host has the same API (catvod/net/Net.java);
# here it runs on requests, so host.py's `send` still records failures and stops cancelled requests.
_USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/151.0.0.0 Safari/537.36'
_METHODS = {'GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'}
_local_lock = threading.Lock()
_store_lock = threading.Lock()
_CHUNK = 64 * 1024


_COOKIE_FIELDS = ('version', 'name', 'value', 'port', 'port_specified', 'domain', 'domain_specified', 'domain_initial_dot',
                  'path', 'path_specified', 'secure', 'expires', 'discard', 'comment', 'comment_url')


def _load_cookies(jar, path):
    with _store_lock:
        records = _read_json(path).get('cookies')
    now = time.time()
    for record in records if isinstance(records, list) else []:
        try:
            values = {field: record.get(field) for field in _COOKIE_FIELDS}
            if values['expires'] is None or values['expires'] > now:
                jar.set_cookie(Cookie(rest=dict(record.get('rest') or {}), **values))
        except (AttributeError, TypeError, ValueError):
            continue


def _save_cookies(jar, path, saved=None):
    """Writes the jar unless it is what was `saved` last; answers what it now holds."""
    now = time.time()
    with jar._cookies_lock:
        cookies = list(jar)
    records = [dict({field: getattr(cookie, field) for field in _COOKIE_FIELDS}, rest=dict(cookie._rest))
               for cookie in cookies if cookie.expires is None or cookie.expires > now]
    if records != saved:
        with _store_lock:
            _write_json(path, {'cookies': records})
    return records


class _SetCookie:
    """One Set-Cookie value as a response, for CookieJar.extract_cookies."""

    def __init__(self, value):
        self._value = value

    def info(self):
        return self

    def get_all(self, name, default=None):
        return [self._value] if name.lower() == 'set-cookie' and self._value else default


class _NoCookies(DefaultCookiePolicy):
    def set_ok(self, cookie, request):
        return False

    def return_ok(self, cookie, request):
        return False


def _buffer(options):
    value = options.get('buffer')
    if value is None:
        return 0
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value != int(value) or not 0 <= value <= 3:
        raise ValueError('Buffer must be an integer from 0 to 3')
    return int(value)


def _text_map(value):
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:
            return {}
    if not isinstance(value, dict):
        return {}
    return {str(key): str(item).lower() if isinstance(item, bool) else str(item).strip() if isinstance(item, (str, int, float)) else ''
            for key, item in value.items()}


def _headers(response):
    """Upstream headers by lowercase name (a list for a repeated one), as OkHttp's. requests already undid gzip/deflate, so
    the body no longer has the encoding its headers name."""
    headers = {}
    raw = getattr(response.raw, 'headers', None) or response.headers
    for key in raw:
        values = raw.getlist(key) if hasattr(raw, 'getlist') else [raw[key]]
        headers[key.lower()] = values[0] if len(values) == 1 else values
    if str(headers.get('content-encoding', '')).lower() in getattr(response.raw, 'CONTENT_DECODERS', ('gzip', 'deflate')):
        headers.pop('content-encoding', None)
        headers.pop('content-length', None)
    return headers


def _read_json(path):
    try:
        with open(path, encoding='utf-8') as stream:
            value = json.load(stream)
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def _write_json(path, value):
    temporary = path + '.tmp'
    with open(temporary, 'w', encoding='utf-8') as stream:
        json.dump(value, stream, ensure_ascii=False)
    os.replace(temporary, path)


def _failure(error):
    if isinstance(error, requests.exceptions.SSLError):
        message = 'TLS verification failed'
    elif isinstance(error, requests.Timeout):
        message = 'Timed out'
    elif isinstance(error, (ValueError, TypeError)) and not isinstance(error, requests.RequestException):
        message = 'Invalid request options'
    else:
        message = 'Network request failed'
    return {'code': '', 'headers': {}, 'error': f'{type(error).__name__}: {message}', 'content': ''}


class Net:
    """`Spider.net`: requests return `{code, headers, content}` (content as text, or bytes for `buffer: 3`, a byte list
    for 1, base64 for 2), or `{code: '', headers: {}, error, content: ''}` when no answer came; they don't raise."""

    def __init__(self, keeps_cookies=False, folder=None, persists=True):
        self._keeps_cookies = keeps_cookies
        self._folder = folder  # the source's profile: relative download paths, persisted cache values
        self._cache = _Cache(os.path.join(folder, 'net-cache.json') if folder and persists else None)
        # `cookie: True` requests and get/setCookie use the site's jar, kept in its profile across launches, as FongMi's
        # WebView cookie store keeps them. A session's jar is its own and isn't saved.
        self._cookie_file = os.path.join(folder, 'cookies.json') if folder and persists else None
        self._cookies_saved = None
        self._clients = {}
        self._lock = threading.Lock()

    def _client(self, cookies):
        keep = bool(cookies) or self._keeps_cookies
        with self._lock:
            client = self._clients.get(keep)
            if client is None:
                client = self._clients[keep] = requests.Session()
                if not keep:
                    client.cookies.set_policy(_NoCookies())
                elif self._cookie_file:
                    _load_cookies(client.cookies, self._cookie_file)
            return client

    def _save_cookies(self):
        client = self._clients.get(True)
        if self._cookie_file and client is not None:
            self._cookies_saved = _save_cookies(client.cookies, self._cookie_file, self._cookies_saved)

    def _send(self, url, options, stream=False):
        if not isinstance(url, str) or not isinstance(options, dict):
            raise TypeError('Request requires a URL and an options dict')
        _buffer(options)
        method = str(options.get('method') or 'get').upper()
        method = 'HEAD' if method == 'HEADER' else method
        if method not in _METHODS:
            raise ValueError('Unsupported method')
        headers = _text_map(options.get('headers'))
        content_type = next((value for key, value in headers.items() if key.lower() == 'content-type'), None)
        data, body = options.get('data'), options.get('body')
        post_type = options.get('postType') or 'json'
        if data is not None and body is not None:
            raise ValueError('data and body are mutually exclusive')
        if post_type not in ('json', 'form', 'form-data'):
            raise ValueError('Unsupported postType')
        if method in ('GET', 'HEAD') and (data is not None or body is not None):
            raise ValueError('Method does not accept a body')
        arguments = {}
        if data is not None:
            if post_type != 'json' and not isinstance(data, dict):
                raise ValueError('Form data must be an object')
            if post_type == 'json':
                arguments['data'] = json.dumps(data, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
                if content_type is None:
                    headers['Content-Type'] = 'application/json; charset=utf-8'
            elif post_type == 'form':
                arguments['data'] = _text_map(data)
            else:
                arguments['files'] = {key: (None, value) for key, value in _text_map(data).items()}
        elif body is not None:
            if content_type is None:
                raise ValueError('Raw body requires Content-Type')
            arguments['data'] = body.encode('utf-8') if isinstance(body, str) else bytes(body)
        elif method in ('POST', 'PUT', 'PATCH'):
            arguments['data'] = b''
        params = options.get('params')
        if params is not None and not isinstance(params, dict):
            raise ValueError('params must be an object')
        timeout = options.get('timeout', 10000)
        if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or timeout < 0:
            raise ValueError('timeout requires milliseconds')
        # `timeout` bounds connecting and each read; `callTimeout` the whole request, body included.
        call_timeout = options.get('callTimeout')
        if call_timeout is not None and (isinstance(call_timeout, bool) or not isinstance(call_timeout, (int, float)) or call_timeout < 0):
            raise ValueError('callTimeout requires milliseconds')
        limit = timeout / 1000 if timeout else None
        deadline = None
        if call_timeout:
            deadline = time.monotonic() + call_timeout / 1000
            limit = min(limit, call_timeout / 1000) if limit else call_timeout / 1000
        cookies = options.get('cookie') is True
        # Lenient TLS, as FongMi's OkHttp under this API and the JAR host's (Runtime/JavaHost .../net/OkHttp.java): the
        # spiders expect it. certifi has only Mozilla's roots, so a chain Apple and Android accept (one through a root
        # Mozilla dropped, like Sectigo's AAA Certificate Services) or a self-signed API host otherwise answers nothing.
        response = self._client(cookies).request(
            method, url, headers=headers, params=params, timeout=limit, verify=False,
            allow_redirects=options.get('redirect', 1) == 1, stream=stream or deadline is not None, **arguments)
        if cookies or self._keeps_cookies:
            self._save_cookies()
        if deadline is not None and not stream:
            _read_by(response, deadline)
        return response

    @staticmethod
    def _result(response, options):
        headers = _headers(response)
        buffer, body = _buffer(options), response.content
        if buffer == 3:
            content = body
        elif buffer == 1:
            content = [value - 256 if value > 127 else value for value in body]  # signed, as Java bytes
        elif buffer == 2:
            content = base64.b64encode(body).decode('ascii')
        else:
            content = Net._text(body, response.headers.get('Content-Type') or '')
        return {'code': response.status_code, 'headers': headers, 'content': content}

    @staticmethod
    def _text(body, content_type):
        charset = next((part.strip()[8:].strip('"') for part in content_type.split(';') if part.strip().lower().startswith('charset=')), '')
        try:
            return body.decode(charset or 'utf-8-sig', errors='replace')
        except LookupError:
            return body.decode('utf-8-sig', errors='replace')

    def req(self, url, options=None):
        options = {} if options is None else options
        try:
            return self._result(self._send(url, options), options)
        except (requests.RequestException, ValueError, TypeError) as error:
            return _failure(error)

    def json(self, url, options=None):
        options = {} if options is None else options
        if _buffer(options) != 0:
            raise ValueError('JSON requests require text content')
        response = self._send(url, options)
        if not 200 <= response.status_code < 300:
            raise RuntimeError(f'HTTP {response.status_code}')
        return json.loads(self._text(response.content, response.headers.get('Content-Type') or ''), parse_constant=_invalid_constant)

    def batch(self, requests, limit=4):
        if not isinstance(requests, list) or isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
            raise ValueError('batch requires a request list and positive limit')
        for item in requests:
            if not isinstance(item, dict) or not isinstance(item.get('url'), str) or item.get('options') is not None and not isinstance(item['options'], dict):
                raise ValueError('Invalid batch request')
        return _pooled(lambda item, index: self.req(item['url'], item.get('options') or {}), requests, limit)

    def map(self, items, mapper, limit=4):
        if not isinstance(items, list) or not callable(mapper) or type(limit) is not int or limit < 1:
            raise ValueError('map requires a list, callable mapper and positive limit')
        return _pooled(mapper, items, limit)

    def sleep(self, ms):
        if isinstance(ms, bool) or not isinstance(ms, int) or ms < 0:
            raise TypeError('sleep requires integer milliseconds')
        (cancellation.sleep if cancellation else time.sleep)(ms / 1000)

    def getUserAgent(self):
        return _USER_AGENT

    def getCookie(self, url):
        return requests.cookies.get_cookie_header(self._client(True).cookies, requests.Request('GET', url).prepare()) or ''

    def setCookie(self, url, cookie):
        """One Set-Cookie value for `url` (`sid=1; Path=/; Max-Age=600`), as WebView's CookieManager.setCookie takes it."""
        if not isinstance(url, str) or not urlsplit(url).hostname:
            return False
        self._client(True).cookies.extract_cookies(_SetCookie(str(cookie or '').strip()), Request(url))
        self._save_cookies()
        return True

    def ws(self, url, options=None):
        raise RuntimeError("This app can't open the plugin's WebSockets (net.ws)")

    def connect(self, url, options=None, callback=None):
        raise RuntimeError("This app can't open the plugin's WebSockets (net.connect)")

    def openStream(self, url, options=None):
        """An upstream body to read in chunks, as it arrives. Close it when done (`with`)."""
        return _Stream(self._send(url, {} if options is None else options, stream=True))

    def stream(self, source, options=None):
        """A body for a proxy answer, `[r['code'], r['contentType'], r['stream'], r['headers']]`, that reaches the player as
        it arrives: an upstream URL's, or the bytes a generator yields (run only when the player reads it). host.py
        closes the stream it is given."""
        if isinstance(source, str):
            response = self._send(source, {} if options is None else options, stream=True)
            return {'code': response.status_code, 'headers': _headers(response),
                    'contentType': response.headers.get('Content-Type') or 'application/octet-stream', 'stream': response}
        if options:
            raise TypeError('Stream body does not accept request options')
        if isinstance(source, (bytes, bytearray, memoryview, dict)) or not hasattr(source, '__iter__'):
            raise TypeError('Stream body requires a byte iterable')
        return {'code': 200, 'headers': {}, 'contentType': 'application/octet-stream', 'stream': source}

    def download(self, url, path, options=None):
        """Saves a URL's body at `path` (relative paths are in the source's profile). Raises unless it all arrived."""
        options = {} if options is None else options
        if not isinstance(options, dict):
            raise TypeError('download requires an options dict')
        limit, size = options.get('maxBytes'), options.get('size')
        for name, value in (('maxBytes', limit), ('size', size)):
            if value is not None and (isinstance(value, bool) or not isinstance(value, int) or value < 0):
                raise ValueError(f'{name} requires a nonnegative integer')
        path = os.fspath(path)
        if not os.path.isabs(path):
            path = os.path.join(self._folder or os.getcwd(), path)
        temporary = path + '.part'
        response = self._send(url, options, stream=True)
        try:
            if not 200 <= response.status_code < 300:
                raise RuntimeError(f'HTTP {response.status_code}')
            os.makedirs(os.path.dirname(path), exist_ok=True)
            written = 0
            with open(temporary, 'wb') as stream:
                for chunk in response.iter_content(_CHUNK):
                    written += len(chunk)
                    if limit is not None and written > limit:
                        raise ValueError('Download exceeds maxBytes')
                    stream.write(chunk)
            if size is not None and written != size:
                raise OSError(f'Downloaded {written} of {size} bytes')
            os.replace(temporary, path)
        except BaseException:
            with contextlib.suppress(OSError):
                os.remove(temporary)
            raise
        finally:
            response.close()

    def cachedText(self, key, options, loader):
        """`loader()`'s value as JSON text, kept `ttl` ms under `key`. See _Cache."""
        ttl, stale, persist = _cache_arguments(key, options, loader, 'cached')
        return self._cache.text(key, ttl, stale, persist, loader)

    def cached(self, key, options, loader):
        return json.loads(self.cachedText(key, options, loader))

    def peek(self, key):
        """The kept value, even an expired one, or None. Never loads."""
        if not isinstance(key, str) or not key:
            raise ValueError('peek requires a nonempty string key')
        value = self._cache.peek(key)
        return None if value is None else json.loads(value)

    def refresh(self, key, options, loader):
        """Returns at once. Loads `key` in the background unless its value is still fresh."""
        ttl, _, persist = _cache_arguments(key, options, loader, 'refresh')

        def load():
            try:
                self._cache.text(key, ttl, False, persist, loader)
            except Exception as error:
                print('PY_CACHE_REFRESH_FAILED', key, f'{type(error).__name__}: {error}', file=sys.stderr, flush=True)

        threading.Thread(target=load, daemon=True).start()

    def clearCache(self, key=None):
        if key is not None and (not isinstance(key, str) or not key):
            raise ValueError('clearCache requires a nonempty string key or none')
        self._cache.clear(key)

    def session(self):
        # Its own cookies and TTL cache, nothing persisted, as FongMi's.
        return Net(keeps_cookies=True, folder=self._folder, persists=False)

    def close(self):
        with self._lock:
            clients, self._clients = list(self._clients.values()), {}
        for client in clients:
            client.close()
        self._cache.clear(None, keep_saved=True)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()


def _invalid_constant(value):
    raise ValueError('Invalid JSON constant: ' + value)


def _read_by(response, deadline):
    """Reads the body before a request's `callTimeout` deadline, or raises Timeout."""
    chunks = []
    try:
        if time.monotonic() > deadline:
            raise requests.Timeout('The request exceeded its callTimeout')
        for chunk in response.iter_content(_CHUNK):
            chunks.append(chunk)
            if time.monotonic() > deadline:
                raise requests.Timeout('The request exceeded its callTimeout')
    except BaseException:
        response.close()
        raise
    response._content = b''.join(chunks)
    response._content_consumed = True


class _Stream:
    """`net.openStream`: `read(size)` answers the next bytes, None at the end. host.py can also pass it on as a body."""

    def __init__(self, response):
        self._response = response
        self.code = response.status_code
        self.headers = _headers(response)
        self.contentType = response.headers.get('Content-Type') or ''

    def read(self, size=65536):
        if isinstance(size, bool) or not isinstance(size, int) or not 1 <= size <= 1048576:
            raise ValueError('Chunk size must be 1..1048576 bytes')
        return self._response.raw.read(size, decode_content=True) or None

    def close(self):
        self._response.close()

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()


def _cache_arguments(key, options, loader, name):
    if not isinstance(key, str) or not key:
        raise ValueError(f'{name} requires a nonempty string key')
    if not isinstance(options, dict):
        raise TypeError(f'{name} requires an options dict')
    if not callable(loader):
        raise TypeError(f'{name} requires a callable loader')
    for option in options:
        if option not in ('ttl', 'stale', 'persist'):
            raise ValueError(f'Invalid cache option: {option}')
    ttl = options.get('ttl')
    if isinstance(ttl, bool) or not isinstance(ttl, int) or ttl < 0:
        raise TypeError(f'{name} ttl requires nonnegative integer milliseconds')
    flags = [options.get('stale', True), options.get('persist', False)]
    if any(not isinstance(flag, bool) for flag in flags):
        raise TypeError(f'{name} stale and persist require booleans')
    return ttl, flags[0], flags[1]


class _Flight:
    def __init__(self):
        self.done = threading.Event()
        self.value = None
        self.error = None


class _Cache:
    """`net.cached`: a loader's JSON value kept `ttl` ms per key, one load at a time for a key. With `stale` (the
    default) an expired value answers at once while a new one loads in the background. `persist` also keeps it in the
    profile, for the next launch. As catvod/net/NetCache.java: at most 64 keys, and about 16 MB."""
    CAPACITY = 64
    MAX_CHARS = 8 * 1024 * 1024

    def __init__(self, path):
        self._path = path
        self._lock = threading.Lock()
        self._entries = OrderedDict()  # key -> [JSON text, time.monotonic() when it was loaded]
        self._flights = {}

    def _entry(self, key, restore):
        entry = self._entries.get(key)
        if entry is None and restore and self._path:
            with _store_lock:
                record = _read_json(self._path).get(key)
            if isinstance(record, dict) and 'value' in record and isinstance(record.get('time'), (int, float)):
                age = max(0.0, time.time() - record['time'] / 1000)
                entry = self._entries[key] = [json.dumps(record['value'], ensure_ascii=False, separators=(',', ':')), time.monotonic() - age]
                self._trim()
        if key in self._entries:
            self._entries.move_to_end(key)
        return entry

    def _trim(self):
        size = sum(len(value) for value, _ in self._entries.values())
        while self._entries and (len(self._entries) > self.CAPACITY or size > self.MAX_CHARS):
            _, (value, _) = self._entries.popitem(last=False)
            size -= len(value)

    def peek(self, key):
        with self._lock:
            entry = self._entry(key, True)
            return None if entry is None else entry[0]

    def text(self, key, ttl, stale, persist, loader):
        if persist and not self._path:
            raise ValueError('Persistent cache requires a site owner')
        if ttl == 0:
            return _loaded(loader)
        with self._lock:
            entry = self._entry(key, persist)
            if entry is not None and (time.monotonic() - entry[1]) * 1000 < ttl:
                return entry[0]
            flight = self._flights.get(key)
            owner = flight is None
            if owner:
                flight = self._flights[key] = _Flight()
            old = entry[0] if entry is not None and stale else None
        if old is not None:
            if owner:
                threading.Thread(target=self._fill, args=(key, flight, loader, persist), daemon=True).start()
            return old
        if owner:
            self._fill(key, flight, loader, persist)  # on the caller's thread: a cancelled request also stops it
        flight.done.wait()
        if flight.error is not None:
            raise flight.error
        return flight.value

    def _fill(self, key, flight, loader, persist):
        try:
            flight.value = _loaded(loader)
        except BaseException as error:
            flight.error = error
        with self._lock:
            current = self._flights.get(key) is flight  # not cleared meanwhile
            if current:
                del self._flights[key]
                if flight.error is None:
                    self._entries[key] = [flight.value, time.monotonic()]
                    self._entries.move_to_end(key)
                    self._trim()
        if current and flight.error is None and persist:
            with _store_lock:
                values = _read_json(self._path)
                values[key] = {'time': int(time.time() * 1000), 'value': json.loads(flight.value)}
                _write_json(self._path, values)
        flight.done.set()

    def clear(self, key, keep_saved=False):
        with self._lock:
            if key is None:
                self._entries.clear()
                self._flights.clear()
            else:
                self._entries.pop(key, None)
                self._flights.pop(key, None)
        if self._path and not keep_saved:
            with _store_lock:
                values = {} if key is None else _read_json(self._path)
                values.pop(key, None)
                _write_json(self._path, values)


def _loaded(loader):
    return json.dumps(loader(), ensure_ascii=False, separators=(',', ':'), allow_nan=False)


class _Js:
    """`Spider.js`: FongMi runs these snippets in its QuickJS module, which this host doesn't have (nor the Java host)."""

    def eval(self, source, options=None):
        raise RuntimeError("This app can't run the plugin's JavaScript (Spider.js)")


def _no_dialog(options, callback=None):
    raise RuntimeError('Dialog requires a compatible App')  # the app has no spider dialogs yet, as for Java spiders


def _pooled(function, items, limit):
    """`function(item, index)` for each item, at most `limit` at a time, in the caller's request scope."""
    if len(items) < 2 or limit == 1:
        return [function(item, index) for index, item in enumerate(items)]
    call = cancellation.carried(function) if cancellation else function
    with ThreadPoolExecutor(max_workers=min(limit, len(items))) as pool:
        return list(pool.map(call, items, range(len(items))))


class Local:
    """`Spider.local`: JSON values kept with the source's profile, as FongMi's per-site store."""

    def __init__(self, runtime):
        self._path = os.path.join(os.path.dirname(runtime.cache_file), 'local.json') if runtime.cache_file else None
        self._memory = {}

    def _read(self):
        if not self._path:
            return self._memory
        try:
            with open(self._path, encoding='utf-8') as stream:
                return json.load(stream)
        except (OSError, ValueError):
            return {}

    def _write(self, values):
        if not self._path:
            self._memory = values
            return
        temporary = self._path + '.tmp'
        with open(temporary, 'w', encoding='utf-8') as stream:
            json.dump(values, stream, ensure_ascii=False)
        os.replace(temporary, self._path)

    def get(self, key, default=None):
        with _local_lock:
            value = self._read().get(key)
        return default if value is None else value

    def set(self, key, value):
        json.dumps(value, allow_nan=False)
        with _local_lock:
            values = self._read()
            values[key] = value
            self._write(values)

    def delete(self, key):
        with _local_lock:
            values = self._read()
            values.pop(key, None)
            self._write(values)


class Spider(metaclass=ABCMeta):
    siteKey = ''  # host.py sets the source's key before init, as FongMi's runtime does

    def __init__(self):
        self.extend = ''

    def init(self, extend=''):
        pass

    def homeContent(self, filter):
        return {}

    def homeVideoContent(self):
        return {}

    def categoryContent(self, tid, pg, filter, extend):
        return {}

    def detailContent(self, ids):
        return {}

    def searchContent(self, key, quick, pg='1'):
        return {}

    def searchContentPage(self, key, quick, pg):
        return self.searchContent(key, quick, pg)

    def playerContent(self, flag, id, vipFlags):
        return {}

    def liveContent(self, url):
        return ''

    def proxy(self, params):
        return [404, 'text/plain', '']

    def localProxy(self, param):
        # FongMi's newer spiders answer in `proxy(params)`, for the URLs `proxyUrl(params)` makes.
        answer = self.proxy
        return answer(param) if callable(answer) else [404, 'text/plain', '']

    def isVideoFormat(self, url):
        return False

    def manualVideoCheck(self):
        return False

    def action(self, action):
        return ''

    def destroy(self):
        pass

    def getName(self):
        return ''

    def getDependence(self):
        return []

    def setExtendInfo(self, extend):
        self.extend = extend

    @property
    def net(self):
        net = self.__dict__.get('_net')
        return net if net is not None else self.__dict__.setdefault('_net', Net(folder=_profile_of(self)))

    @net.setter
    def net(self, value):
        self.__dict__['_net'] = value

    @property
    def local(self):
        local = self.__dict__.get('_local')
        return local if local is not None else self.__dict__.setdefault('_local', Local(_runtime_of(self)))

    @local.setter
    def local(self, value):
        self.__dict__['_local'] = value

    @property
    def env(self):
        """drpy-node's `ENV`: the app's cloud-drive sign-ins by key (`self.env.get('quark_cookie')`), which the viewer
        allows for each subscription the first time one is read, and the source's own values by any other key."""
        return Env(self)

    @property
    def cloudDrive(self):
        """The app's cloud-drive sign-ins (Settings -> Cloud Drive Accounts) as a dict: `quarkCookie`, `ucCookie`,
        `ucToken`, `token` (Aliyun's refresh token) and the other drives' fields. Reading a field reads its `env` key:
        the viewer allows each drive for the source's subscription the first time; until then, and for a drive the
        user hasn't signed in to, it is an empty string. Read-only; `env.set` renews a sign-in."""
        return _CloudDrive(_runtime_of(self))

    js = _Js()
    dialog = staticmethod(_no_dialog)

    def danmakuUrl(self, id):
        raise RuntimeError('Danmaku requires a compatible App')  # the app has no spider danmaku entry yet

    @staticmethod
    def link(name, target):
        if not isinstance(target, dict):
            raise TypeError('link requires a target dict')
        target = json.dumps(target, ensure_ascii=False, separators=(',', ':'), allow_nan=False)
        return f'[a=cr:{target}/]{name!s}[/a]'

    @staticmethod
    def page(items, pg, limit, total=None):
        pg = max(1, int(pg))
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
            raise ValueError('page requires a positive limit')
        if total is None:
            total = len(items)
            items = items[(pg - 1) * limit:pg * limit]
        if isinstance(total, bool) or not isinstance(total, int) or total < 0:
            raise ValueError('page requires a nonnegative total')
        return {'list': items, 'page': pg, 'pagecount': max(1, (total + limit - 1) // limit), 'limit': limit, 'total': total}

    def loadSpider(self, name):
        spider = self.loadModule(name).Spider()
        spider._tvbox_runtime = _runtime_of(self)
        # As FongMi's: the child shares this site's net, local, js and dialog (unless its class has its own), and isn't
        # initialized here.
        for name in ('net', 'local', 'js', 'dialog', 'siteKey'):
            if getattr(type(spider), name, None) is getattr(Spider, name):
                setattr(spider, name, getattr(self, name))
        return spider

    def loadModule(self, name):
        runtime = _runtime_of(self)
        if runtime.load_module:
            return runtime.load_module(name)
        path = os.path.join('..', 'plugin', name + '.py')
        return SourceFileLoader(name, path).load_module()

    def regStr(self, reg, src, group=1):
        match = re.search(reg, src)
        return match.group(group) if match else ''

    def removeHtmlTags(self, src):
        return re.sub('<.*?>', '', src)

    def cleanText(self, src):
        return re.sub('[\U0001F600-\U0001F64F\U0001F300-\U0001F5FF\U0001F680-\U0001F6FF\U0001F1E0-\U0001F1FF]', '', src)

    def fetch(self, url, params=None, cookies=None, headers=None, timeout=5, verify=True, stream=False, allow_redirects=True):
        response = requests.get(url, params=params, cookies=cookies, headers=headers, timeout=timeout,
                                verify=verify, stream=stream, allow_redirects=allow_redirects)
        response.encoding = 'utf-8'
        return response

    def post(self, url, params=None, data=None, json=None, cookies=None, headers=None, timeout=5, verify=True, stream=False, allow_redirects=True):
        response = requests.post(url, params=params, data=data, json=json, cookies=cookies, headers=headers, timeout=timeout,
                                 verify=verify, stream=stream, allow_redirects=allow_redirects)
        response.encoding = 'utf-8'
        return response

    def html(self, content):
        from lxml import etree
        return etree.HTML(content)

    def str2json(self, text):
        return json.loads(text)

    def json2str(self, value):
        return json.dumps(value, ensure_ascii=False)

    def e64(self, text):
        return base64.b64encode(str(text).encode('utf-8')).decode('utf-8')

    def d64(self, text):
        return base64.b64decode(str(text).encode('utf-8')).decode('utf-8')

    def md5(self, text):
        return hashlib.md5(str(text).encode('utf-8')).hexdigest()

    def getProxyUrl(self, local=True):
        return _runtime_of(self).proxy_url

    def proxyUrl(self, params=None, local=True):
        """FongMi's newer form of getProxyUrl: the loopback proxy's URL with `params`, which `proxy(params)` receives."""
        params = {} if params is None else params
        if not isinstance(params, dict) or any(not isinstance(key, str) or not isinstance(value, str) for key, value in params.items()):
            raise TypeError('Proxy parameters require a dict with string keys and values')
        if not isinstance(local, bool):
            raise TypeError('Proxy local flag requires a boolean')
        if 'do' in params or 'siteKey' in params:
            raise ValueError('Reserved proxy parameter')
        runtime = _runtime_of(self)
        query = {'siteKey': runtime.site_key, **params} if runtime.site_key else params
        url = runtime.proxy_url
        return url + ('&' if '?' in url else '?') + urlencode(query) if query else url

    def log(self, message):
        print(json.dumps(message, ensure_ascii=False) if isinstance(message, (dict, list)) else message, flush=True)

    def getCache(self, key):
        expired = []

        def read(values):
            value = values.get(key)
            if isinstance(value, dict) and 'expiresAt' in value and value['expiresAt'] < int(time.time()):
                expired.append(True)
                values.pop(key, None)
                return True
            return False

        values = _update_cache(_runtime_of(self), read)
        return None if expired else values.get(key)

    def setCache(self, key, value):
        def write(values):
            values[key] = str(value) if isinstance(value, (int, float)) else value
            return True

        _update_cache(_runtime_of(self), write)
        return 'succeed'

    def delCache(self, key):
        def delete(values):
            if key not in values:
                return False
            del values[key]
            return True

        _update_cache(_runtime_of(self), delete)
        return 'succeed'


# Some spiders import the class under this name, so they need no `class Spider(Spider)`.
BaseSpider = Spider
