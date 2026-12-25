#!/usr/bin/env python3
"""Proxy descendants retain their source session; all HTTP traffic stays on loopback."""
import gzip
import http.client
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PYTHON = ROOT / 'build/PythonHost/python/bin/python3'
if PYTHON.exists() and Path(sys.executable).resolve() != PYTHON.resolve() and not os.environ.get('PROXY_TEST_ANY_PYTHON'):
    os.execv(str(PYTHON), [str(PYTHON), '-I', __file__, *sys.argv[1:]])
sys.path[:0] = [str(ROOT / 'Runtime/PythonHost'), str(ROOT / 'build/PythonHost/site-packages')]
spec = importlib.util.spec_from_file_location('children_proxy_host', ROOT / 'Runtime/PythonHost/host.py')
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)


class TrackedFile(io.BytesIO):
    def __init__(self, data):
        super().__init__(data)
        self.bytes_read = 0
        self.closed_event = threading.Event()

    def read(self, size=-1):
        data = super().read(size)
        self.bytes_read += len(data)
        return data

    def close(self):
        super().close()
        self.closed_event.set()


class ProxyChildrenTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.calls = []
        self.routes = {}
        self.result = {}
        test = self

        class Spider:
            def playerContent(self, flag, ident, vip):
                return test.result

            def localProxy(self, params):
                test.calls.append(dict(params))
                result = test.routes.get(params.get('kind'))
                if result is not None:
                    return result() if callable(result) else result
                return [200, 'application/json', json.dumps(params)]

        session = self.session = host.Session.__new__(host.Session)
        session.spider = Spider()
        session.music = session.comic = False
        session.cache = self.folder.name
        session.cached_response = (None, None)
        session.cache_lock = threading.Lock()
        session.runtime = host.base._Runtime()
        session.runtime.proxy_url = session.start_proxy()
        self.url = session.runtime.proxy_url

    def tearDown(self):
        self.session.server.shutdown()
        self.session.server.server_close()
        self.folder.cleanup()

    def request(self, address, method='GET', headers=None):
        parts = urlsplit(address)
        # Do not contact a legacy placeholder's port (or any remote host) on a failing test.
        self.assertEqual((parts.hostname, parts.port, parts.path),
                         ('127.0.0.1', self.session.server.server_port, '/py-proxy'))
        client = http.client.HTTPConnection(parts.hostname, parts.port, timeout=3)
        try:
            client.request(method, parts.path + '?' + parts.query, headers=headers or {})
            response = client.getresponse()
            return response.status, dict((k.lower(), v) for k, v in response.getheaders()), response.read()
        finally:
            client.close()

    def player(self, result):
        self.result = result
        return json.loads(self.session.call({'play': 'fixture'})['result'])

    def test_supported_placeholders_rebind_without_decoding_the_query(self):
        # Without rebinding, derived HTTP calls go to an Android/fixed port instead of this source.
        addresses = [
            'proxy://do=py&kind=child&token=a%2Bb%26c&blank=',
            'proxy://?do=py&kind=child&token=a%2Bb%26c&blank=',
            'http://127.0.0.1:-1/proxy?do=py&kind=child&token=a%2Bb%26c&blank=',
            'http://localhost:9978/proxy?do=py&kind=child&token=a%2Bb%26c&blank=',
            'HTTP://[::1]:65535/proxy?do=py&kind=child&token=a%2Bb%26c&blank=',
            'http://127.0.0.1/proxy?do=py&kind=child&token=a%2Bb%26c&blank=',
        ]
        for address in addresses:
            with self.subTest(address=address):
                url = self.player({'url': address})['url']
                self.assertEqual(url, self.url + '&kind=child&token=a%2Bb%26c&blank=')
                params = json.loads(self.request(url)[2])
                self.assertEqual(params, {'do': 'py', 'kind': 'child', 'token': 'a+b&c', 'blank': ''})
        for address in ('proxy://', 'http://localhost:0/proxy', 'http://[::1]/proxy?'):
            with self.subTest(empty=address):
                self.assertEqual(self.player({'url': address})['url'], self.url)

    def test_nested_and_json_encoded_result_envelopes_keep_their_wire_shape(self):
        # A top-level-only replacement misses nested play/results accepted by the native normalizer.
        nested = {'data': json.dumps({'result': json.dumps({'play': {'url': 'proxy://?kind=child'}})}),
                  'tracks': [{'url': 'http://localhost:9978/proxy?kind=audio'}], 'opaque': 'not json'}
        for source in (nested, json.dumps(nested)):
            with self.subTest(source=type(source).__name__):
                answer = self.player(source)
                self.assertIsInstance(answer['data'], str)
                data = json.loads(answer['data'])
                self.assertIsInstance(data['result'], str)
                url = json.loads(data['result'])['play']['url']
                self.assertEqual(json.loads(self.request(url)[2])['kind'], 'child')
                self.assertEqual(json.loads(self.request(answer['tracks'][0]['url'])[2])['kind'], 'audio')
                self.assertEqual(answer['opaque'], 'not json')

    def test_remote_lookalike_and_unrelated_local_urls_remain_byte_identical(self):
        # Matching by prefix/substring would steal remote/proxy URLs and credentials into the spider.
        addresses = [
            'https://cdn.example/proxy?do=py', 'http://cdn.example/proxy?do=py',
            'http://127.0.0.1.evil/proxy?do=py', 'http://127.0.0.1:1@evil/proxy?do=py',
            'http://user@127.0.0.1/proxy?do=py', 'http://localhost.evil:9978/proxy?do=py',
            'http://127.0.0.2:9978/proxy?do=py', 'http://localhost:65536/proxy?do=py',
            'http://localhost:-2/proxy?do=py', 'http://localhost:9978/proxy/child?do=py',
            'http://localhost:9978/Proxy?do=py',
            'http://localhost:9978/py-proxy?do=py', 'https://localhost:9978/proxy?do=py',
            'http://[::1]evil/proxy?do=py', '//localhost:9978/proxy?do=py',
            'https://cdn.example/a?next=http://localhost:9978/proxy?do=py',
        ]
        for address in addresses:
            with self.subTest(address=address):
                self.assertEqual(self.player({'url': address})['url'], address)

    def test_hls_master_media_key_and_map_are_fetched_through_the_same_spider(self):
        # Rewriting only media lines still bypasses authorization for master variants, KEY and MAP.
        self.routes['master'] = [200, 'application/vnd.apple.mpegurl; charset=utf-8',
            '#EXTM3U\r\n#EXT-X-MEDIA:TYPE=AUDIO,URI="proxy://?kind=audio"\r\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=1000\r\n http://localhost:9978/proxy?kind=media \r\n']
        self.routes['media'] = [200, 'application/octet-stream',
            '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="proxy://kind=key&token=a%2Bb%26c"\n'
            '#EXT-X-MAP:URI="http://[::1]:9978/proxy?kind=init"\n'
            '#EXTINF:6,\nhttp://127.0.0.1:-1/proxy?kind=segment\n'
            'https://cdn.example/untouched.ts?token=a%2Bb%26c\n']
        master = self.request(self.url + '&kind=master')[2].decode()
        self.assertIn('\r\n', master)
        audio = master.split('URI="', 1)[1].split('"', 1)[0]
        self.assertEqual(json.loads(self.request(audio)[2])['kind'], 'audio')
        variant = next(line.strip() for line in master.splitlines() if line.strip() and not line.startswith('#'))
        media = self.request(variant)[2].decode()
        attrs = [line.split('URI="', 1)[1].split('"', 1)[0] for line in media.splitlines() if 'URI="' in line]
        key, init = (json.loads(self.request(address)[2]) for address in attrs)
        self.assertEqual(key, {'kind': 'key', 'token': 'a+b&c'})
        self.assertEqual(init, {'kind': 'init'})
        segment = next(line for line in media.splitlines() if line and not line.startswith('#'))
        self.assertEqual(json.loads(self.request(segment)[2])['kind'], 'segment')
        self.assertIn('https://cdn.example/untouched.ts?token=a%2Bb%26c\n', media)

    def test_dash_templates_entities_attributes_and_baseurl_preserve_xml_semantics(self):
        # XML entity decoding is required before recognizing a placeholder; templates must remain literal.
        data = b'''<?xml version="1.0"?>
<d:MPD xmlns:d="urn:mpeg:dash:schema:mpd:2011"><d:Period><d:AdaptationSet>
<!-- <BaseURL>proxy://?kind=comment</BaseURL> -->
<d:Representation id="v"><d:SegmentTemplate initialization="http:&#47;&#47;localhost:9978/proxy?kind=init&amp;token=a%2Bb%26c" media="http://127.0.0.1:-1/proxy?kind=segment&amp;n=$Number%05d$&amp;t=$Time$&amp;r=$RepresentationID$"/>
<d:SegmentList><d:Initialization sourceURL='proxy://?kind=init&amp;name=a&apos;b'/><d:SegmentURL media="proxy://kind=media" index="http://[::1]:9978/proxy?kind=index"/></d:SegmentList>
<d:BaseURL>  proxy://?kind=base&amp;token=a%2Bb%26c  </d:BaseURL></d:Representation>
<d:Representation id="remote"><d:BaseURL>https://cdn.example/v?x=1&amp;y=2</d:BaseURL>
<d:SegmentTemplate media="http://localhost.evil/proxy?kind=remote" data-media="proxy://kind=metadata"/></d:Representation>
</d:AdaptationSet></d:Period></d:MPD>'''
        self.routes['dash'] = [200, 'application/dash+xml', data]
        body = self.request(self.url + '&kind=dash')[2]
        ns = {'d': 'urn:mpeg:dash:schema:mpd:2011'}
        tree = ET.fromstring(body)
        template = tree.find('.//d:SegmentTemplate', ns)
        self.assertEqual(json.loads(self.request(template.attrib['initialization'])[2]),
                         {'kind': 'init', 'token': 'a+b&c'})
        media = template.attrib['media']
        self.assertIn('$Number%05d$', media)
        self.assertIn('$Time$', media)
        self.assertIn('$RepresentationID$', media)
        actual = media.replace('$Number%05d$', '00042').replace('$Time$', '9000').replace('$RepresentationID$', 'v')
        self.assertEqual(json.loads(self.request(actual)[2]), {'kind': 'segment', 'n': '00042', 't': '9000', 'r': 'v'})
        for tag, attr, expected in [('Initialization', 'sourceURL', {'kind': 'init', 'name': "a'b"}),
                                    ('SegmentURL', 'media', {'kind': 'media'}), ('SegmentURL', 'index', {'kind': 'index'})]:
            self.assertEqual(json.loads(self.request(tree.find('.//d:' + tag, ns).attrib[attr])[2]), expected)
        bases = tree.findall('.//d:BaseURL', ns)
        self.assertEqual(json.loads(self.request(bases[0].text.strip())[2]), {'kind': 'base', 'token': 'a+b&c'})
        self.assertEqual(bases[1].text, 'https://cdn.example/v?x=1&y=2')
        self.assertIn(b'<!-- <BaseURL>proxy://?kind=comment</BaseURL> -->', body)
        self.assertIn(b'data-media="proxy://kind=metadata"', body)

    def test_manifest_metadata_that_mentions_uri_attributes_is_preserved(self):
        # Searching inside an attribute value would rewrite source metadata or descriptive HLS names.
        hls = b'''#EXTM3U
#EXT-X-MEDIA:NAME="example URI='proxy://kind=name'",URI="proxy://kind=audio"
#EXTINF:6,example URI="proxy://kind=title"
#EXT-X-MEDIA:X-URI="proxy://kind=metadata",URI = 'proxy://kind=audio'
# comment URI="proxy://kind=comment"
'''
        dash = b'''<MPD><SupplementalProperty value="example media='proxy://kind=metadata'"/>
<SegmentURL media="proxy://kind=segment"/></MPD>'''
        for kind, mime, data, fragment in [('hls-meta', 'application/vnd.apple.mpegurl', hls,
                                          b'''NAME="example URI='proxy://kind=name'"'''),
                                         ('dash-meta', 'application/dash+xml', dash,
                                          b'''value="example media='proxy://kind=metadata'"''')]:
            with self.subTest(kind=kind):
                self.routes[kind] = [200, mime, data]
                body = self.request(self.url + '&kind=' + kind)[2]
                self.assertIn(fragment, body)
                self.assertIn(self.url.split('?')[0].encode(), body)
                if kind == 'hls-meta':
                    self.assertIn(b'# comment URI="proxy://kind=comment"', body)
                    self.assertIn(b'#EXTINF:6,example URI="proxy://kind=title"', body)
                    self.assertIn(b'X-URI="proxy://kind=metadata"', body)

    def test_dash_baseurl_cdata_keeps_its_literal_query(self):
        # CDATA is also XML text, but its query ampersands must never be XML-unescaped/re-escaped.
        self.routes['cdata'] = [200, 'application/dash+xml',
            '<MPD><BaseURL><![CDATA[ proxy://kind=child&token=a%2Bb%26c&text=&amp; ]]></BaseURL></MPD>']
        body = self.request(self.url + '&kind=cdata')[2]
        self.assertIn(b'<![CDATA[', body)
        child = ET.fromstring(body).find('BaseURL').text.strip()
        self.assertEqual(json.loads(self.request(child)[2]), {'kind': 'child', 'token': 'a+b&c', 'text': '', 'amp;': ''})

    def test_unmatched_xml_delimiters_are_preserved(self):
        # An incomplete XML token must not be dropped while rebuilding the source document.
        self.routes['broken-xml'] = [200, 'application/dash+xml', b'<MPD><BaseURL>proxy://kind=child</BaseURL></MPD>' + b'<' * 1000]
        body = self.request(self.url + '&kind=broken-xml')[2]
        self.assertTrue(body.endswith(b'</MPD>' + b'<' * 1000))

    def test_streamed_manifests_are_bounded_rewritten_and_closed_before_sending(self):
        # A file/iterator manifest previously bypassed both rewriting and the memory bound.
        for mime, data in [('application/vnd.apple.mpegurl', b'#EXTM3U\nproxy://?kind=segment\n'),
                           ('application/dash+xml', b'<MPD><BaseURL>proxy://?kind=segment</BaseURL></MPD>')]:
            for mode in ('file', 'iterator'):
                with self.subTest(mime=mime, mode=mode):
                    stream = TrackedFile(data)
                    closed = threading.Event()

                    def chunks():
                        try:
                            yield data[:10]
                            yield data[10:]
                        finally:
                            closed.set()

                    self.routes['stream'] = [200, mime, stream if mode == 'file' else chunks(),
                        {'Content-Length': str(len(data)), 'Content-Encoding': 'identity', 'ETag': 'old', 'Content-MD5': 'old'}]
                    status, headers, body = self.request(self.url + '&kind=stream&mode=' + mode + '&mime=' + mime)
                    self.assertEqual(status, 200)
                    self.assertIn(self.url.split('?')[0].encode(), body)
                    self.assertEqual(int(headers['content-length']), len(body))
                    self.assertNotIn('content-encoding', headers)
                    self.assertNotIn('etag', headers)
                    self.assertNotIn('content-md5', headers)
                    self.assertTrue(stream.closed if mode == 'file' else closed.wait(1))

    def test_oversized_manifest_stops_reading_and_closes_before_success_headers(self):
        # An unlimited read would consume the entire 8 MiB fixture (or an endless remote stream).
        for mime in ('application/vnd.apple.mpegurl', 'application/dash+xml'):
            with self.subTest(mime=mime):
                stream = TrackedFile(b'x' * (8 * 1024 * 1024))
                self.routes['large'] = [200, mime, stream]
                status, _, _ = self.request(self.url + '&kind=large&mime=' + mime)
                self.assertEqual(status, 502)
                self.assertLessEqual(stream.bytes_read, 2 * 1024 * 1024 + 65536)
                self.assertTrue(stream.closed)

    def test_compressed_requests_manifest_is_rewritten_after_decoding_and_closed(self):
        # requests iter_content decodes gzip; forwarding the old encoding/length corrupts the manifest.
        data = b'<MPD><BaseURL>http://localhost:9978/proxy?kind=segment&amp;x=1</BaseURL></MPD>'
        compressed = gzip.compress(data, mtime=0)

        class Origin(BaseHTTPRequestHandler):
            def log_message(self, *_): pass

            def do_GET(self):
                self.send_response(200)
                self.send_header('Content-Encoding', 'gzip')
                self.send_header('Content-Length', str(len(compressed)))
                self.end_headers()
                self.wfile.write(compressed)

        origin = ThreadingHTTPServer(('127.0.0.1', 0), Origin)
        threading.Thread(target=origin.serve_forever, daemon=True).start()
        try:
            response = host.requests.get('http://127.0.0.1:%d/' % origin.server_port, stream=True)
            self.routes['compressed'] = [200, 'application/dash+xml', response,
                                         {'Content-Encoding': 'gzip', 'ETag': 'old', 'Content-Length': str(len(compressed))}]
            status, headers, body = self.request(self.url + '&kind=compressed')
            self.assertEqual(status, 200)
            self.assertNotIn('content-encoding', headers)
            self.assertNotIn('etag', headers)
            self.assertEqual(int(headers['content-length']), len(body))
            child = ET.fromstring(body).find('BaseURL').text
            self.assertEqual(json.loads(self.request(child)[2]), {'kind': 'segment', 'x': '1'})
            self.assertTrue(response.raw.closed)
        finally:
            origin.shutdown()
            origin.server_close()

    def encoded_body(self, data, mode):
        if mode == 'bytes':
            return data, None
        if mode == 'file':
            stream = TrackedFile(data)
            return stream, stream.closed_event
        closed = threading.Event()

        def chunks():
            try:
                for offset in range(0, len(data), 7):
                    yield data[offset:offset + 7]
            finally:
                closed.set()

        return chunks(), closed

    def test_raw_gzip_manifests_decode_before_uri_binding(self):
        # A raw encoded body used to lose Content-Encoding while still containing gzip bytes.
        for mime, data in [('application/vnd.apple.mpegurl', b'#EXTM3U\nproxy://kind=child&token=a%2Bb%26c\n'),
                           ('application/dash+xml', b'<MPD><BaseURL>proxy://kind=child&amp;token=a%2Bb%26c</BaseURL></MPD>')]:
            for mode in ('bytes', 'file', 'iterator'):
                with self.subTest(mime=mime, mode=mode):
                    encoded = gzip.compress(data, mtime=0)
                    stream, closed = self.encoded_body(encoded, mode)
                    self.routes['raw-gzip'] = [200, mime, stream,
                        {'cOnTeNt-EnCoDiNg': 'GZip', 'ETag': 'original', 'Content-Length': str(len(encoded))}]
                    status, headers, body = self.request(self.url + '&kind=raw-gzip')
                    self.assertEqual(status, 200)
                    self.assertNotIn('content-encoding', headers)
                    self.assertNotIn('etag', headers)
                    self.assertEqual(int(headers['content-length']), len(body))
                    self.assertTrue(body.startswith(b'#EXTM3U' if 'mpegurl' in mime else b'<MPD>'),
                                    'the successful response still contains gzip bytes without its decoding header')
                    child = body.decode().splitlines()[1] if 'mpegurl' in mime else ET.fromstring(body).find('BaseURL').text
                    self.assertEqual(json.loads(self.request(child)[2]), {'kind': 'child', 'token': 'a+b&c'})
                    if closed:
                        self.assertTrue(closed.wait(1))

    def test_raw_gzip_expansion_is_limited_by_decoded_bytes(self):
        # A tiny gzip body can expand beyond the manifest budget and must fail before success headers.
        encoded = gzip.compress(b'#EXTM3U\n' + b'x' * (4 * 1024 * 1024), mtime=0)
        self.assertLess(len(encoded), 8192)
        for mode in ('bytes', 'file', 'iterator'):
            with self.subTest(mode=mode):
                stream, closed = self.encoded_body(encoded, mode)
                self.routes['gzip-large'] = [200, 'application/vnd.apple.mpegurl', stream,
                                            {'Content-Encoding': 'gzip'}]
                status, _, _ = self.request(self.url + '&kind=gzip-large')
                self.assertEqual(status, 502)
                if closed:
                    self.assertTrue(closed.wait(1))

    def test_opaque_manifest_content_codings_keep_their_wire_representation(self):
        # An unsupported coding must retain both encoded bytes and Content-Encoding.
        data = b'opaque-encoded-manifest'
        for mode in ('bytes', 'file', 'iterator'):
            with self.subTest(mode=mode):
                stream, closed = self.encoded_body(data, mode)
                self.routes['opaque'] = [200, 'application/dash+xml', stream,
                    {'Content-Encoding': 'fixture-coding', 'ETag': 'original'}]
                status, headers, body = self.request(self.url + '&kind=opaque')
                self.assertEqual((status, body), (200, data))
                self.assertEqual(headers.get('content-encoding'), 'fixture-coding')
                self.assertEqual(headers.get('etag'), 'original')
                if closed:
                    self.assertTrue(closed.wait(1))

    def test_valid_manifest_attribute_runs_finish_in_a_bounded_process(self):
        # Failed unanchored attribute matches retried every suffix of valid titles/XML whitespace.
        script = r'''
import json, sys, time
sys.path.insert(0, sys.argv[1])
from base.proxy_children import bind_manifest
kind = sys.argv[2]
proxy = 'http://127.0.0.1:54321/py-proxy?do=py'
timings = []
for size in (32768, 262144):
    if kind == 'hls':
        prefix = b'#EXTM3U\n#EXTINF:6,' + b'A' * size + b'\n'
        source = prefix + b'proxy://kind=child\n'
        expected = prefix + b'http://127.0.0.1:54321/py-proxy?kind=child\n'
    else:
        prefix = b'<MPD' + b' ' * size + b'>'
        source = prefix + b'<BaseURL>proxy://kind=child</BaseURL></MPD>'
        expected = prefix + b'<BaseURL>http://127.0.0.1:54321/py-proxy?kind=child</BaseURL></MPD>'
    started = time.monotonic()
    result = bind_manifest(source, kind, proxy)
    elapsed = time.monotonic() - started
    assert result == expected, (kind, size, len(result))
    timings.append({'bytes': len(source), 'seconds': elapsed})
print(json.dumps({'kind': kind, 'timings': timings}))
'''
        for kind in ('hls', 'dash'):
            with self.subTest(kind=kind):
                try:
                    done = subprocess.run([sys.executable, '-I', '-B', '-c', script,
                                           str(ROOT / 'Runtime/PythonHost'), kind],
                                          capture_output=True, text=True, timeout=5)
                except subprocess.TimeoutExpired:
                    self.fail(kind + ' attribute scanning exceeded five seconds for a manifest below 263 KiB')
                self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
                self.assertEqual(json.loads(done.stdout)['kind'], kind)
                print(done.stdout.strip())

    def test_head_does_not_consume_a_streamed_manifest(self):
        # Rewriting HEAD by eagerly draining a stream would wait for data the player never requested.
        stream = TrackedFile(b'#EXTM3U\nproxy://kind=child\n')
        self.routes['head'] = [200, 'application/vnd.apple.mpegurl', stream]
        status, _, body = self.request(self.url + '&kind=head', method='HEAD')
        self.assertEqual((status, body), (200, b''))
        self.assertEqual(stream.bytes_read, 0)
        self.assertTrue(stream.closed_event.wait(1))

    def test_head_range_cannot_bypass_the_manifest_read_bound(self):
        # The existing HEAD+Range path buffers for range headers; it must keep the manifest bound.
        stream = TrackedFile(b'x' * (8 * 1024 * 1024))
        self.routes['head-range'] = [200, 'application/dash+xml', stream]
        status, _, body = self.request(self.url + '&kind=head-range', method='HEAD', headers={'Range': 'bytes=0-1'})
        self.assertEqual((status, body), (502, b''))
        self.assertLessEqual(stream.bytes_read, 2 * 1024 * 1024 + 65536)
        self.assertTrue(stream.closed_event.wait(1))

    def test_streamed_manifest_head_does_not_advertise_the_original_representation(self):
        # GET changes URI lengths/validators, so an unread HEAD cannot promise the upstream's representation.
        data = b'#EXTM3U\nproxy://kind=child\n'
        response = host.requests.Response()
        response.status_code = 200
        response.raw = TrackedFile(data)
        response.headers = {'Content-Length': str(len(data))}
        self.routes['head-metadata'] = [200, 'application/vnd.apple.mpegurl', response,
            {'Content-Length': str(len(data)), 'Content-Encoding': 'identity', 'ETag': 'original'}]
        status, headers, body = self.request(self.url + '&kind=head-metadata', method='HEAD')
        self.assertEqual((status, body), (200, b''))
        self.assertNotIn('content-length', headers)
        self.assertNotIn('etag', headers)
        self.assertNotIn('content-encoding', headers)
        self.assertEqual(response.raw.bytes_read, 0)
        self.assertTrue(response.raw.closed_event.wait(1))

    def test_ranges_use_rewritten_manifest_bytes_and_refreshes_are_not_cached(self):
        # A cached manifest freezes a live sequence; using original length makes rewritten ranges invalid.
        count = 0

        def live():
            nonlocal count
            count += 1
            return [200, 'application/vnd.apple.mpegurl', '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:%d\nproxy://kind=child\n' % count]

        self.routes['live'] = live
        url = self.url + '&kind=live'
        self.assertIn(b'MEDIA-SEQUENCE:1', self.request(url)[2])
        self.assertIn(b'MEDIA-SEQUENCE:2', self.request(url)[2])
        self.routes['range'] = [200, 'application/vnd.apple.mpegurl', '#EXTM3U\nproxy://kind=child\n']
        data = ('#EXTM3U\n' + self.url.split('?')[0] + '?kind=child\n').encode()
        status, headers, body = self.request(self.url + '&kind=range', headers={'Range': 'bytes=-8'})
        self.assertEqual((status, body), (206, data[-8:]))
        self.assertEqual(headers['content-range'], 'bytes %d-%d/%d' % (len(data) - 8, len(data) - 1, len(data)))

    def test_upstream_refusal_and_partial_response_bodies_are_not_rewritten(self):
        # A refused or already-partial response must keep its status/body instead of becoming a manifest.
        for status in (403, 404, 206):
            with self.subTest(status=status):
                response = host.requests.Response()
                response.status_code = status
                data = b'#EXTM3U\nproxy://?kind=child\n'
                response.headers = {'Content-Length': str(len(data))}
                response.raw = TrackedFile(data)
                self.routes['refusal'] = [200 if status != 206 else 206, 'application/vnd.apple.mpegurl', response]
                actual, _, body = self.request(self.url + '&kind=refusal&status=' + str(status))
                self.assertEqual(actual, status)
                self.assertEqual(body, b'#EXTM3U\nproxy://?kind=child\n')
                self.assertTrue(response.raw.closed_event.wait(1))


class PackagedPythonHostTests(unittest.TestCase):
    def start_host(self, folder, job):
        # -I prevents the source tree/PYTHONPATH from hiding a missing packaged module.
        packages = folder / 'site-packages'
        if not packages.exists():
            packages.symlink_to(ROOT / 'build/PythonHost/site-packages', target_is_directory=True)
        job.mkdir(parents=True)
        spider = job / 'fixture.py'
        spider.write_text('''from base.spider import Spider as Base
class Spider(Base):
    def playerContent(self, flag, ident, vip):
        return {'parse': 0, 'url': 'proxy://kind=packaged'}
''')
        request = job / 'request.json'
        request.write_text(json.dumps({'script': str(spider), 'api': 'https://fixture.invalid/spider.py',
                                       'cache': str(job), 'key': 'packaged'}))
        done = subprocess.run([sys.executable, '-I', '-B', str(folder / 'host.py'), '--serve', str(request)],
                              input=json.dumps({'id': 'play', 'params': {'play': 'fixture'}}) + '\n',
                              capture_output=True, text=True, cwd=job, timeout=10)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        self.assertEqual(json.loads((job / 'ready.json').read_text()), {'ready': True})
        answer = json.loads((job / 'responses/play.json').read_text())
        self.assertNotIn('error', answer)
        url = urlsplit(json.loads(answer['result'])['url'])
        self.assertEqual((url.scheme, url.hostname, url.path, url.query),
                         ('http', '127.0.0.1', '/py-proxy', 'kind=packaged'))
        self.assertGreater(url.port, 0)

    def copy_host(self, script, stage, folder):
        folder.mkdir(parents=True)
        # Run the production Python-host copy statements, without downloading runtimes or invoking builds.
        commands = [line for line in script.read_text().splitlines()
                    if line.startswith('cp ') and 'Runtime/PythonHost/' in line]
        env = {**os.environ, 'REPO': str(ROOT), 'DEST': str(stage), 'STAGE': str(stage)}
        done = subprocess.run(['bash', '-eu', '-c', '\n'.join(commands)], cwd=ROOT,
                              env=env, capture_output=True, text=True, timeout=10)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)

    def test_existing_host_copy_routes_start_from_their_assembled_files(self):
        # Both app-host assembly scripts must carry every host import through their recursive base copy.
        for relative, target in [('Scripts/build-python-host.sh', ''),
                                 ('Scripts/build-apple-python.sh', 'PythonHost')]:
            with self.subTest(route=relative), tempfile.TemporaryDirectory() as temporary:
                job = Path(temporary)
                stage = job / 'stage'
                folder = stage / target
                self.copy_host(ROOT / relative, stage, folder)
                self.start_host(folder, job / 'job')

    @unittest.skipUnless((ROOT / 'Tools/yingxia-cli/scripts/package.sh').exists(),
                         'CLI release route is absent from this source revision')
    def test_cli_release_copy_starts_the_assembled_python_host(self):
        # The release bundle formerly omitted proxy_children and the Python demo exited before ready.json.
        with tempfile.TemporaryDirectory() as temporary:
            job = Path(temporary)
            stage = job / 'stage'
            folder = stage / 'hosts/python'
            self.copy_host(ROOT / 'Tools/yingxia-cli/scripts/package.sh', stage, folder)
            self.start_host(folder, job / 'job')

    @unittest.skipUnless((ROOT / 'Tools/yingxia-cli/src/paths.mjs').exists() and shutil.which('node'),
                         'CLI development route or Node is unavailable in this source revision')
    def test_cli_development_sync_starts_the_assembled_python_host(self):
        # Run the actual checkout layout assembler in an isolated repo, with no preassembled host sources.
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary)
            shutil.copytree(ROOT / 'Runtime/PythonHost', repo / 'Runtime/PythonHost')
            for relative in ('Tools/yingxia-cli/src/paths.mjs', 'Runtime/ScriptHost/host.mjs',
                             'Runtime/sandbox/spider.sb'):
                target = repo / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / relative, target)
            built = repo / 'build/PythonHost'
            built.mkdir(parents=True)
            (built / 'python').symlink_to(Path(sys.executable).resolve().parents[1], target_is_directory=True)
            (built / 'site-packages').symlink_to(ROOT / 'build/PythonHost/site-packages', target_is_directory=True)
            script = '''import { pathToFileURL } from 'node:url';
const { layout } = await import(pathToFileURL(process.argv[1]).href);
process.stdout.write(JSON.stringify(layout()));'''
            env = dict(os.environ)
            env.pop('YINGXIA_HOME', None)
            done = subprocess.run(['node', '--input-type=module', '-e', script,
                                   str(repo / 'Tools/yingxia-cli/src/paths.mjs')], cwd=repo,
                                  env=env, capture_output=True, text=True, timeout=10)
            self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
            layout = json.loads(done.stdout)
            self.assertEqual(layout['kind'], 'checkout')
            self.start_host(Path(layout['pythonHost']), repo / 'job')


if __name__ == '__main__':
    unittest.main(verbosity=2)
