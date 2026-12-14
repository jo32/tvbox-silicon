#!/usr/bin/env python3
"""Exercise the app's music extension protocol in the shared Python host, offline."""
import contextlib
import io
import json
import pathlib
import sys
import tempfile
import time
import unittest
from unittest import mock
from uuid import uuid4

root = pathlib.Path(__file__).resolve().parents[1]
sys.path[:0] = [str(root / 'Runtime/PythonHost'), str(root / 'build/PythonHost/site-packages')]
import host


SOURCE = '''
from .base import BaseMusicClient, BaseMusicClientKwargs
from ..utils import SongInfo, SongInfoUtils, usesearchheaderscookies
from rich.progress import Progress

class ExampleMusicClient(BaseMusicClient):
    source = 'ExampleMusicClient'

    def _constructsearchurls(self, keyword, rule=None, request_overrides=None):
        return [dict(page=n + 1) for n in range(self.search_size_per_source // self.search_size_per_page)]

    @usesearchheaderscookies
    def _search(self, keyword, search_url, request_overrides, song_infos, progress: Progress):
        page = search_url['page']
        progress.update(progress.add_task('Searching'), completed=1)
        song_infos.append(SongInfo(song_name=keyword, identifier=str(page), singers='A/B', album='LP',
                                   duration=SongInfoUtils.seconds2hms(125), cover_url='https://img.example/1.jpg',
                                   download_url=f'https://media.example/{page}.mp3?temp=1',
                                   default_download_headers={'Referer': 'https://music.example/'}))
        return song_infos
'''


class MusicTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.profile = uuid4().hex
        self.addCleanup(host.restart, self.profile)
        self.request = dict(kind='musicdl', session=self.profile + '-v1', cache=folder.name,
                            source=SOURCE, script='example.py')

    def call(self, function, **args):
        params = dict(function=function, argument=json.dumps(args))
        reply = json.loads(host.handle(json.dumps(dict(self.request, params=params))))
        self.assertNotIn('error', reply)
        return json.loads(reply['result'])

    def test_client_with_search_only_and_bad_rows(self):
        self.request['source'] = '''
from musicdl.modules.sources.base import BaseMusicClient
class CustomMusicClient(BaseMusicClient):
    def search(self, keyword):
        return [None, {'song_name': 'Invalid', 'download_url': 'file:///tmp/track'},
                {'identifier': '7', 'song_name': keyword, 'singers': ['A', 'B'], 'duration_s': 210,
                 'download_url': 'https://cdn.example/live.m3u8',
                 'default_download_headers': {'Origin': 'https://example.org', 'Cookie': 'private'}},
                {'identifier': '7', 'song_name': 'Duplicate', 'download_url': 'https://example.org/other'}]
'''
        self.assertEqual(self.call('search', text='test', type='playlist'), {'list': []})
        self.assertEqual(self.call('search', text='test', page=2), {'list': []})
        song, = self.call('search', text='test')['list']
        self.assertEqual((song['name'], song['duration'], song['artist']), ('test', 210, 'A/B'))
        self.assertEqual(self.call('getSongInfo', **song['ext'])['headers'], {'Origin': 'https://example.org'})
        self.assertEqual(self.call('getSongInfo', id='missing', text='test'), {})

    def test_ordinary_spiders_and_invalid_sources_are_not_music_clients(self):
        self.request.update(source='class Spider: pass', api='https://example.test/spider.py')
        with contextlib.redirect_stderr(io.StringIO()):
            error = json.loads(host.handle(json.dumps(self.request)))
        self.assertIn('BaseMusicClient', error['error'])
        self.request.pop('kind')
        self.request.update(source='class Spider:\n    def searchContent(self, key, quick): return {"list": [key]}',
                            params={'wd': 'normal'})
        answer = json.loads(host.handle(json.dumps(self.request)))
        self.assertEqual(json.loads(answer['result']), {'list': ['normal']})

    def test_optional_desktop_imports_and_audio_probe(self):
        self.request['source'] = '''
from .base import BaseMusicClient
from ..utils import AudioLinkTester
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
class PortableMusicClient(BaseMusicClient):
    def search(self, keyword):
        if keyword == 'unsupported':
            AESGCM(b'')
        url = 'https://cdn.example/song'
        status = self.audio_link_tester.test(url)
        return [dict(song_name=keyword, download_url=url, download_url_status=status)]
'''
        with mock.patch.dict(sys.modules, {'cryptography': None}), mock.patch('requests.get') as get:
            response = get.return_value.__enter__.return_value
            response.status_code = 206
            response.url = 'https://cdn.example/song'
            response.headers = {'Content-Type': 'audio/mpeg', 'Content-Range': 'bytes 0-63/1100555'}
            response.iter_content.return_value = iter([b'ID3'])
            song, = self.call('search', text='public')['list']
            self.assertEqual(self.call('getSongInfo', **song['ext'])['url'], response.url)
            self.assertEqual(get.call_args.kwargs['headers']['Range'], 'bytes=0-63')
            response.headers = {'Content-Type': 'text/html'}
            self.assertEqual(self.call('search', text='invalid'), {'list': []})
            params = dict(function='search', argument='{"text":"unsupported"}')
            with contextlib.redirect_stderr(io.StringIO()):
                error = json.loads(host.handle(json.dumps(dict(self.request, params=params))))
            self.assertIn('cryptography', error['error'])
        self.assertTrue(host.restart(self.profile))

    def test_direct_audio_defers_the_probe_to_yingxia(self):
        from base.music_client import AudioLinkTester
        with mock.patch('requests.get') as get:
            tester = AudioLinkTester()
            for url in ('https://example.org/music.mp3?temporary=1', 'https://example.org/track.flac'):
                self.assertEqual(tester.test(url)['download_url'], url)
            self.assertFalse(tester.test('file:///local.mp3')['ok'])
            get.assert_not_called()

    def test_network_error_is_reported_when_the_client_swallows_it(self):
        self.request['source'] = '''
from .base import BaseMusicClient
class FailingMusicClient(BaseMusicClient):
    def _constructsearchurls(self, **kwargs):
        return ['https://example.test/search']
    def _search(self, keyword, url, overrides, songs, progress):
        try:
            self.get(url).raise_for_status()
        except Exception:
            self.logger_handle.error('failed')
        return songs
'''
        import requests
        response = requests.Response()
        response.status_code = 429
        response.url = 'https://example.test/search'
        params = dict(function='search', argument='{"text":"piano"}')
        with mock.patch.object(host, '_send', return_value=response), contextlib.redirect_stderr(io.StringIO()):
            error = json.loads(host.handle(json.dumps(dict(self.request, params=params))))
        self.assertEqual(error['errorCode'], 'source_http')
        self.assertEqual(error['status'], 429)

    def test_cache_hit_and_tampered_helper(self):
        from base import music_helpers
        from hashlib import sha256
        data = b'VALUE = 42'
        self.request['source'] = 'from ..utils.fixture import VALUE\nassert VALUE == 42\n' + SOURCE
        digest = sha256(data).hexdigest()
        with mock.patch.dict(music_helpers.CHECKSUMS, fixture=digest), mock.patch('requests.get') as get:
            get.return_value.__enter__.return_value.iter_content.return_value = [data]
            self.assertEqual(self.call('describe')['name'], 'ExampleMusicClient')
            self.assertTrue(host.restart(self.profile))
            self.call('describe')
            get.assert_called_once()
            self.assertTrue(host.restart(self.profile))
            path = pathlib.Path(self.request['cache']) / 'profile' / (digest + '.py')
            path.write_bytes(b'raise ValueError("invalid cache ran")')
            self.call('describe')
            self.assertEqual(get.call_count, 2)
            self.assertEqual(path.read_bytes(), data)

    def test_missing_library_or_unlisted_helper_is_an_error(self):
        # A runtime without a library a file imports (an older build, or one tvOS lacks) answers an error.
        self.request['source'] = 'import yingxia_missing_library\n' + SOURCE
        with contextlib.redirect_stderr(io.StringIO()):
            failure = json.loads(host.handle(json.dumps(self.request)))
        self.assertIn('yingxia_missing_library', failure['error'])
        # A helper that isn't pinned is never downloaded.
        self.request['source'] = 'from ..utils.unlistedutils import Helper\n' + SOURCE
        with mock.patch('requests.get') as get, contextlib.redirect_stderr(io.StringIO()):
            failure = json.loads(host.handle(json.dumps(self.request)))
            get.assert_not_called()
        self.assertIn('unlistedutils', failure['error'])

    def test_unverified_helper_is_never_run(self):
        self.request['source'] = 'from ..utils.kuwoutils import KuwoMusicClientUtils\n' + SOURCE
        with mock.patch('requests.get') as get, contextlib.redirect_stderr(io.StringIO()):
            get.return_value.__enter__.return_value.iter_content.return_value = [b'raise ValueError("ran unexpected code")']
            failure = json.loads(host.handle(json.dumps(self.request)))
        self.assertIn('checksum', failure['error'])

    def test_expired_audio_is_refetched_by_id(self):
        self.request['source'] = '''
from .base import BaseMusicClient
class RotatingMusicClient(BaseMusicClient):
    revision = 0
    def search(self, keyword, page=1):
        self.revision += 1
        return [dict(song_name=keyword, identifier='track',
                     download_url=f'https://cdn.example/{page}/{self.revision}.mp3')]
'''
        song, = self.call('search', text='song', page=3)['list']
        self.assertEqual(self.call('getSongInfo', **song['ext'])['url'], 'https://cdn.example/3/1.mp3')
        from base import music
        with mock.patch.object(music, 'time') as clock:
            clock.monotonic.return_value = time.monotonic() + 181
            self.assertEqual(self.call('getSongInfo', **song['ext'])['url'], 'https://cdn.example/3/2.mp3')

    def test_search_and_play_after_restart(self):
        self.assertEqual(self.call('describe')['name'], 'ExampleMusicClient')
        shelf = self.call('search', text='晴天', type='song', page=2)
        song, = shelf['list']
        self.assertEqual((song['id'], song['name'], song['artist'], song['album']['name'], song['duration']),
                         ('2', '晴天', 'A/B', 'LP', 125))
        self.assertNotIn('media.example', json.dumps(song))
        self.assertTrue(host.restart(self.profile))
        answer = self.call('getSongInfo', **song['ext'])
        self.assertEqual(answer, {'url': 'https://media.example/2.mp3?temp=1',
                                  'headers': {'Referer': 'https://music.example/'}})


if __name__ == '__main__':
    unittest.main()
