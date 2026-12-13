"""Adapt one musicdl Python source to the app's search / getSongInfo contract."""
import hashlib
import inspect
import json
import math
import time
from collections import OrderedDict
from itertools import islice
from types import SimpleNamespace

from . import music_client as api
from .music_helpers import helper


class _UnavailableCrypto:
    """Some sources import desktop-only helpers for optional download and parsing paths.

    On Apple mobile platforms let public search run, but fail on any use of an absent library.
    """
    def __getattr__(self, name):
        raise ModuleNotFoundError('This musicdl operation needs the cryptography package.')

    def __call__(self, *args, **kwargs):
        raise ModuleNotFoundError('This musicdl operation needs the cryptography package.')


class MusicImports:
    """Resolve the source's package-relative imports without replacing process-wide modules."""
    def __init__(self, session, load_source):
        self.session = session
        self.load_source = load_source
        self.helpers = {}

    def __call__(self, name, globals=None, locals=None, fromlist=(), level=0):
        path = '.' * level + name
        if path in ('.base', '..utils', '.misc', 'musicdl.modules.sources.base', 'musicdl.modules.utils'):
            return api
        if path in ('..utils.hosts', 'musicdl.modules.utils.hosts'):
            # These sets only authorize playlist URLs. This adapter accepts song searches only.
            hosts = {k: frozenset() for k in fromlist if k.endswith(('_MUSIC_HOSTS', '_MUSIC_HOST'))}
            return SimpleNamespace(**hosts, obtainhostname=api.obtainhostname, hostmatchessuffix=api.hostmatchessuffix)
        if path in ('..utils.soundcloudutils', 'musicdl.modules.utils.soundcloudutils'):
            # The public streams need none of the separate desktop download functions.
            return SimpleNamespace(SoundCloudMusicClientUtils=api.DesktopCommand)
        if path.startswith(('..utils.', 'musicdl.modules.utils.')):
            key = path.split('utils.', 1)[1]
            if key not in self.helpers:
                filename, source = helper(key, self.session.profile)
                self.helpers[key] = self.load_source(self.session.module_name + '_' + key, filename, self.session,
                                                     text=source, importer=self)
            return self.helpers[key]
        if path == 'orjson':
            # qqutils uses the compact UTF-8 bytes form. No native extension on the phone.
            return SimpleNamespace(loads=json.loads, dumps=lambda data: json.dumps(
                data, ensure_ascii=False, separators=(',', ':')).encode())
        if path == 'rich.progress' and fromlist:
            return SimpleNamespace(**{key: api.Progress for key in fromlist})
        if path.startswith('Cryptodome.'):
            name = 'Crypto.' + name[len('Cryptodome.'):]
        try:
            return self.session.import_dependency(name, globals, locals, fromlist, level)
        except ModuleNotFoundError:
            if path.startswith('cryptography.hazmat.') and fromlist:
                return SimpleNamespace(**{key: _UnavailableCrypto() for key in fromlist})
            raise


def text(value):
    if isinstance(value, (tuple, list)):
        return '/'.join(filter(None, map(text, value)))
    if not isinstance(value, (int, str)):
        return ''
    value = str(value).strip()
    return '' if value.upper() in ('NULL', 'NONE') else value


def seconds(value):
    total = 0
    try:
        for part in str(value).split(':'):
            total = total * 60 + float(part)
    except (ValueError, OverflowError):
        return None
    return total if 0 < total and math.isfinite(total) else None


class MusicSource:
    def __init__(self, module, profile):
        clients = [c for c in vars(module).values() if isinstance(c, type) and c.__module__ == module.__name__
                   and issubclass(c, api.BaseMusicClient) and (c.search is not api.BaseMusicClient.search or
                   (callable(getattr(c, '_search', None)) and callable(getattr(c, '_constructsearchurls', None))))]
        if len(clients) != 1:
            raise ValueError('Expected one searchable musicdl BaseMusicClient in this file.')
        client, = clients
        self.name = text(getattr(client, 'source', None))[:100] or client.__name__
        params = inspect.signature(client).parameters
        work_dir = 'work_dir' in params or any(p.kind == p.VAR_KEYWORD for p in params.values())
        self.client = client(work_dir=profile) if work_dir else client()
        self.paged = 'page' in inspect.signature(self.client.search).parameters
        self.streams = OrderedDict()

    def destroy(self):
        session = getattr(self.client, 'session', None)
        if session:
            session.close()
        self.streams.clear()

    def call(self, function, argument):
        if function == 'describe':
            return {'name': self.name}
        if function == 'search' and argument.get('type', 'song') != 'song':
            return {'list': []}
        if function not in ('search', 'getSongInfo'):
            raise ValueError('Unsupported musicdl request.')
        query = text(argument.get('text'))
        page = int(argument.get('page', 1))
        if not query or len(query) > 512 or not 1 <= page <= 100:
            raise ValueError('Invalid musicdl search or page.')
        if function == 'search':
            return {'list': self.search(query, page)}
        # Favorites store just the original search and a stable ID. URLs and request
        # headers stay in this session. Refresh after expiry or process eviction.
        key = (query, page, text(argument.get('id')))
        if key not in self.streams or time.monotonic() - self.streams[key][0] > 180:
            self.streams.pop(key, None)
            self.search(query, page)
        return self.streams[key][1] if key in self.streams else {}

    def search(self, query, page):
        if not self.paged and page != 1:
            return []
        songs = self.client.search(query, page=page) if self.paged else self.client.search(query)
        items = {}
        for song in islice(songs or (), 100):
            if not isinstance(song, dict):
                song = vars(song) if hasattr(song, '__dict__') else {}
            name = text(song.get('song_name'))
            url = api.address(song.get('download_url'))
            status = song.get('download_url_status') or {}
            if not name or not url or not isinstance(status, dict) or status.get('ok') is False:
                continue
            artist, album = text(song.get('singers')), text(song.get('album'))
            identifier = text(song.get('identifier'))
            if not identifier or api.address(identifier):
                # Some clients use the media URL when the catalog has no track ID.
                identifier = hashlib.sha256('\n'.join((name, artist, album)).encode()).hexdigest()
            if identifier in items:
                continue
            headers = song.get('default_download_headers') or getattr(self.client, 'default_download_headers', {})
            if not isinstance(headers, dict):
                headers = {}
            headers = {k: v for k, v in headers.items() if isinstance(k, str) and isinstance(v, str)
                       and k.lower() in ('referer', 'origin', 'user-agent', 'accept', 'accept-language')
                       and not any(c in v for c in '\r\n\0')}
            key = (query, page, identifier)
            self.streams[key] = time.monotonic(), {'url': url, 'headers': headers}
            self.streams.move_to_end(key)
            if len(self.streams) > 200:
                self.streams.popitem(last=False)
            items[identifier] = dict(id=identifier, name=name, artist=artist, album={'name': album},
                                     cover=api.address(song.get('cover_url')),
                                     duration=seconds(song.get('duration_s')) or seconds(song.get('duration')),
                                     ext=dict(id=identifier, text=query, page=page))
        return list(items.values())
