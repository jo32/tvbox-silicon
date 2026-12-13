"""Search-side musicdl API for individual sources. Yingxia handles saving and playback."""
import functools
import html
import re
from pathlib import Path
from typing import TypedDict
from urllib.parse import urlsplit

import requests


class BaseMusicClientKwargs(TypedDict, total=False):
    search_size_per_source: int
    search_size_per_page: int
    work_dir: str


def address(value):
    if isinstance(value, str) and not any(c in value for c in '\r\n\0'):
        try:
            url = urlsplit(value)
            if url.scheme in ('http', 'https') and url.hostname and url.username is None:
                return value
        except ValueError:
            pass
    return None


class SongInfo(dict):
    """Clients mix dict and attribute access and extend a song in several steps."""
    def __init__(self, **fields):
        super().__init__(raw_data={}, download_url_status={}, default_download_headers={}, default_download_cookies={})
        self.update(fields)

    def __getattr__(self, name):
        if name.startswith('_'):
            raise AttributeError(name)
        return self.get(name)

    __setattr__ = dict.__setitem__

    @property
    def with_valid_download_url(self):
        return bool(address(self.download_url) and (self.download_url_status or {}).get('ok', True))

    def largerthan(self, other):
        return (self.file_size_bytes or 0) > (other.file_size_bytes or 0)

    @classmethod
    def fromdict(cls, data):
        return cls(**data)

    def todict(self):
        return dict(self)


class SongInfoUtils:
    @staticmethod
    def seconds2hms(seconds):
        minutes, seconds = divmod(int(float(seconds or 0)), 60)
        return f'{minutes // 60:02}:{minutes % 60:02}:{seconds:02}'

    @staticmethod
    def byte2mb(size):
        return f'{(size or 0) / 1048576:.2f} MB'

    @staticmethod
    def naiveguessextfromaudiobytes(data):
        for prefix, ext in ((b'fLaC', 'flac'), (b'OggS', 'ogg'), (b'RIFF', 'wav'), (b'ID3', 'mp3')):
            if data.startswith(prefix):
                return ext
        return 'm4a' if data[4:8] == b'ftyp' else 'mp3'


class AudioLinkTester:
    VALID_AUDIO_EXTS = {'mp3', 'flac', 'ogg', 'aac', 'opus', 'm4a', 'wav', 'ape', 'wma', 'mp4', 'm3u8', 'webm'}

    def __init__(self, headers=None, cookies=None, **kwargs):
        self.headers = headers or {}
        self.cookies = cookies or {}

    def test(self, url, request_overrides=None, renew_session=True):
        # Probe a prefix. Many clients try a second quality if this address is an error page.
        failed = dict(ok=False, download_url=None, ext=None, file_size_bytes=0, file_size=None)
        if not address(url):
            return failed
        # The music resolver probes the selected stream before playback. Skip an extra
        # round trip per search hit when the catalog gives us a direct audio link.
        parts = urlsplit(url)
        ext = Path(parts.path).suffix.lower().lstrip('.')
        if parts.hostname == 'api.audius.co' and parts.path.endswith('/stream'):
            ext = 'mp3'
        if ext in self.VALID_AUDIO_EXTS:
            return dict(ok=True, download_url=url, ext=ext, file_size_bytes=0, file_size=None)
        options = dict(request_overrides or {})
        headers = {**self.headers, **(options.pop('headers', None) or {}), 'Range': 'bytes=0-63'}
        options.update(stream=True, headers=headers)
        options.setdefault('timeout', 5)
        options.setdefault('cookies', self.cookies)
        try:
            with requests.get(url, **options) as response:
                mime = response.headers.get('Content-Type', '').split(';')[0].lower()
                if response.status_code not in (200, 206) or 'html' in mime or 'json' in mime:
                    return failed
                sample = next(response.iter_content(64), b'')
                if not sample or sample.lstrip().startswith((b'<', b'{', b'[')):
                    return failed
                length = response.headers.get('Content-Range', '').split('/')[-1] or response.headers.get('Content-Length')
                size = int(length) if length and length.isdigit() else 0
                ext = Path(urlsplit(response.url).path).suffix.lower().lstrip('.')
                if ext not in self.VALID_AUDIO_EXTS:
                    ext = 'm3u8' if sample.startswith(b'#EXTM3U') else SongInfoUtils.naiveguessextfromaudiobytes(sample)
                return dict(ok=True, download_url=url, ext=ext, file_size_bytes=size, file_size=SongInfoUtils.byte2mb(size))
        except requests.RequestException:
            return failed


def _phase(phase):
    def decorate(method):
        @functools.wraps(method)
        def run(self, *args, **kwargs):
            self.default_headers = getattr(self, 'default_' + phase + '_headers')
            self.default_cookies = getattr(self, 'default_' + phase + '_cookies')
            self._initsession()
            return method(self, *args, **kwargs)
        return run
    return decorate


usesearchheaderscookies = _phase('search')
useparseheaderscookies = _phase('parse')
usedownloadheaderscookies = _phase('download')


class Progress:
    """No terminal or rendering thread in the embedded interpreter."""
    def add_task(self, *args, **kwargs):
        return 0

    def update(self, *args, **kwargs):
        pass

    advance = update
    remove_task = update


class SearchFailure(RuntimeError):
    """A client caught its own exception and logged an error instead of returning a page."""


class _Log:
    # Sources log exceptions with URLs, parameters and response bodies. Keep those out of diagnostics.
    failed = False

    def error(self, *args, **kwargs):
        self.failed = True

    def info(self, *args, **kwargs):
        pass

    warning = info
    debug = info


class BaseMusicClient:
    def __init__(self, work_dir=None, search_size_per_page=5, **kwargs):
        self.work_dir = work_dir
        self.search_size_per_page = self.search_size_per_source = search_size_per_page
        self.strict_limit_search_size_per_page = self.disable_print = True
        self.logger_handle = _Log()
        self.enable_curl_cffi = False
        for phase in ('search', 'parse', 'download'):
            setattr(self, f'default_{phase}_headers', {})
            key = f'default_{phase}_cookies'
            setattr(self, key, kwargs.get(key) or {})
        self.default_headers = self.default_search_headers
        self.default_cookies = self.default_search_cookies
        self.session = requests.Session()
        self._initsession()

    def _initsession(self):
        self.session.headers = requests.structures.CaseInsensitiveDict(self.default_headers)
        self.audio_link_tester = AudioLinkTester(self.default_download_headers, self.default_download_cookies)

    def _request(self, method, url, **kwargs):
        kwargs.setdefault('timeout', 6)
        kwargs.setdefault('cookies', self.default_cookies)
        return self.session.request(method, url, **kwargs)

    def get(self, url, **kwargs):
        return self._request('GET', url, **kwargs)

    def post(self, url, **kwargs):
        return self._request('POST', url, **kwargs)

    def search(self, keyword, page=1):
        # Upstream submits all constructed pages. Only issue the request for this page.
        self.search_size_per_source = page * self.search_size_per_page
        urls = self._constructsearchurls(keyword=keyword, rule={}, request_overrides={})
        if page > len(urls):
            return []
        self.logger_handle.failed = False
        songs = []
        result = self._search(keyword, urls[page - 1], {}, songs, Progress()) or songs
        if not result and self.logger_handle.failed:
            raise SearchFailure('The musicdl source could not search this page.')
        return result


def legalizestring(string, **kwargs):
    return html.unescape(re.sub(r'<[^>]+>', '', str(string or ''))).strip()


def resp2json(resp):
    try:
        return resp.json() or {}
    except ValueError:
        import json_repair
        return json_repair.loads(resp.text) or {}


def safeextractfromdict(data, progressive_keys, default_value=None):
    try:
        for key in progressive_keys:
            data = data[key]
        return data
    except (TypeError, IndexError, KeyError):
        return default_value


def cookies2string(cookies):
    return '; '.join(f'{key}={value}' for key, value in cookies.items()) if isinstance(cookies, dict) else str(cookies or '')


def obtainhostname(url):
    return urlsplit(url).hostname


def hostmatchessuffix(host, suffixes):
    return any(host == suffix or (host or '').endswith('.' + suffix) for suffix in suffixes)


class IOUtils:
    @staticmethod
    def touchdir(directory, **kwargs):
        Path(directory).mkdir(exist_ok=True, parents=True)


def searchdictbykey(obj, target_key):
    wanted = [target_key] if isinstance(target_key, str) else target_key
    matches = []
    if isinstance(obj, dict):
        for key, value in obj.items():
            if key in wanted:
                matches.append(value)
            matches.extend(searchdictbykey(value, wanted))
    elif isinstance(obj, list):
        for value in obj:
            matches.extend(searchdictbykey(value, wanted))
    return matches


class RandomIPGenerator:
    # Keep the real connection address. Skip optional queries that require a fabricated address.
    def addrandomipv4toheaders(self, headers=None, **kwargs):
        return headers or {}

    def ipv4(self):
        raise NotImplementedError('Unsupported address override.')


class DesktopCommand:
    def __init__(self, *args, **kwargs):
        raise NotImplementedError('Desktop download tools are unavailable for playback.')


NM3U8DLREDownloadCommand = ExtractAudioFromVideoFFmpegCommand = DesktopCommand


class LyricSearchClient:
    # The app has its own lyric search. Avoid an extra network request for each search hit.
    def search(self, **kwargs):
        return {}, ''


def cleanlrc(lyric, **kwargs):
    return (lyric or '').strip()


def extractdurationsecondsfromlrc(lyric):
    return max((int(m) * 60 + int(s) for m, s in re.findall(r'\[(\d+):(\d+)', lyric or '')), default=0)
