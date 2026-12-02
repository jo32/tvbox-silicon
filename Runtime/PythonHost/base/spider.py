"""The CatVod Python spider base class that TVBox subscriptions import as `base.spider`.

Method names and defaults follow the TVBox pyramid contract so existing spiders run unmodified.
The host (`host.py`) installs the proxy URL, cache file, and module loader through `_runtime`, or per
source through a spider's `_tvbox_runtime` when one interpreter runs many sources (iOS and tvOS).
"""
import base64
import hashlib
import json
import os
import re
import threading
import time
from abc import ABCMeta
from concurrent.futures import ThreadPoolExecutor
from http.cookiejar import DefaultCookiePolicy
from importlib.machinery import SourceFileLoader
from urllib.parse import urlsplit

import requests

try:
    import cancellation  # host.py's: requests stop when the app gives up on them
except ImportError:
    cancellation = None


class _Runtime:
    proxy_url = 'http://127.0.0.1:-1/proxy?do=py'
    cache_file = None
    load_module = None


_runtime = _Runtime()


def _runtime_of(spider):
    return getattr(spider, '_tvbox_runtime', None) or _runtime


def _read_cache(runtime):
    try:
        with open(runtime.cache_file, encoding='utf-8') as stream:
            return json.load(stream)
    except (OSError, TypeError, ValueError):
        return {}


def _write_cache(runtime, values):
    if not runtime.cache_file:
        return
    temporary = runtime.cache_file + '.tmp'
    with open(temporary, 'w', encoding='utf-8') as stream:
        json.dump(values, stream, ensure_ascii=False)
    os.replace(temporary, runtime.cache_file)


# FongMi's newer Python spiders (FongMi/TV chaquo runtime/net.py) call `self.net.req(url, options)` and keep small
# values in `self.local` instead of fetch/post and the cache. The Java host has the same API (catvod/net/Net.java);
# here it runs on requests, so host.py's `send` still records failures and stops cancelled requests.
_USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/151.0.0.0 Safari/537.36'
_METHODS = {'GET', 'HEAD', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS'}
_local_lock = threading.Lock()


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

    def __init__(self, keeps_cookies=False):
        self._keeps_cookies = keeps_cookies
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
            return client

    def _send(self, url, options):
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
        return self._client(options.get('cookie') is True).request(
            method, url, headers=headers, params=params, timeout=timeout / 1000 if timeout else None,
            allow_redirects=options.get('redirect', 1) == 1, **arguments)

    @staticmethod
    def _result(response, options):
        headers = {}
        raw = getattr(response.raw, 'headers', None) or response.headers
        for key in raw:
            values = raw.getlist(key) if hasattr(raw, 'getlist') else [raw[key]]
            headers[key.lower()] = values[0] if len(values) == 1 else values
        # requests already undid gzip/deflate, so the body no longer has the encoding its headers name.
        if str(headers.get('content-encoding', '')).lower() in getattr(response.raw, 'CONTENT_DECODERS', ('gzip', 'deflate')):
            headers.pop('content-encoding', None)
            headers.pop('content-length', None)
        buffer, body = _buffer(options), response.content
        if buffer == 3:
            content = body
        elif buffer == 1:
            content = list(body)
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
        return json.loads(self._text(response.content, response.headers.get('Content-Type') or ''))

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
        host = urlsplit(url).hostname
        if not host:
            return False
        jar = self._client(True).cookies
        for part in str(cookie or '').split(';'):
            name, _, value = part.strip().partition('=')
            if name and name.lower() not in ('path', 'domain', 'expires', 'max-age', 'secure', 'httponly', 'samesite'):
                jar.set(name, value, domain=host, path='/')
        return True

    def session(self):
        return Net(keeps_cookies=True)

    def close(self):
        with self._lock:
            clients, self._clients = list(self._clients.values()), {}
        for client in clients:
            client.close()

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self.close()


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

    def localProxy(self, param):
        return [404, 'text/plain', '']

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
        return net if net is not None else self.__dict__.setdefault('_net', Net())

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

    def log(self, message):
        print(json.dumps(message, ensure_ascii=False) if isinstance(message, (dict, list)) else message, flush=True)

    def getCache(self, key):
        value = _read_cache(_runtime_of(self)).get(key)
        if isinstance(value, dict) and 'expiresAt' in value and value['expiresAt'] < int(time.time()):
            self.delCache(key)
            return None
        return value

    def setCache(self, key, value):
        runtime = _runtime_of(self)
        values = _read_cache(runtime)
        values[key] = str(value) if isinstance(value, (int, float)) else value
        _write_cache(runtime, values)
        return 'succeed'

    def delCache(self, key):
        runtime = _runtime_of(self)
        values = _read_cache(runtime)
        values.pop(key, None)
        _write_cache(runtime, values)
        return 'succeed'
