#!/usr/bin/env python3
"""Offline HTTP contract tests; no account, credentials, or Telegram network access."""
import importlib.util
from pathlib import Path
import json
import os
import tempfile
import sys
from types import SimpleNamespace
import asyncio
import unittest
from unittest.mock import patch

from aiohttp.test_utils import TestClient, TestServer
from aiohttp import web
from telethon import types, errors

spec = importlib.util.spec_from_file_location('telegram_probe', Path(__file__).with_name('telegram-probe.py'))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
DATA = bytes(range(251)) * 5000


class FakeTelegram:
    def __init__(self):
        self.offsets = []
        self.closed = 0

    async def get_messages(self, entity, ids):
        doc = SimpleNamespace(size=len(DATA), mime_type='video/mp4', attributes=[])
        return SimpleNamespace(document=doc, media=doc)

    def iter_download(self, media, offset, request_size):
        return FakeDownload(self, offset, request_size)


class FakeDownload:
    """Match Telethon's async iterator with its explicit async close() API."""
    def __init__(self, owner, offset, request_size):
        self.owner = owner
        self.stream = self.chunks(offset, request_size)

    def __aiter__(self):
        return self.stream

    async def close(self):
        await self.stream.aclose()

    async def chunks(self, offset, request_size):
        self.owner.offsets.append(offset)
        try:
            for pos in range(offset, len(DATA), request_size):
                yield memoryview(DATA)[pos:pos + request_size]
        finally:
            self.owner.closed += 1


class HTTPTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.telegram = FakeTelegram()
        source = probe.Probe(self.telegram, None, [SimpleNamespace(id=7)], 'test')
        app = web.Application()
        app.router.add_get('/media/{id:\\d+}', source.media)
        app.router.add_get('/check/{id:\\d+}', source.check)
        app.router.add_get('/browser/{id:\\d+}', source.browser)
        self.http = TestClient(TestServer(app))
        await self.http.start_server()

    async def asyncTearDown(self):
        await self.http.close()

    async def test_seek_returns_exact_bytes_and_closes_reader(self):
        response = await self.http.get('/media/7', headers={'Range': 'bytes=12345-600000'})
        self.assertEqual(response.status, 206)
        self.assertEqual(await response.read(), DATA[12345:600001])
        self.assertEqual(response.headers['Content-Range'], f'bytes 12345-600000/{len(DATA)}')
        self.assertEqual(self.telegram.offsets, [0, 524288])
        self.assertEqual(self.telegram.closed, 2)

    async def test_suffix_and_open_range(self):
        for header, expected in [('bytes=-19', DATA[-19:]), (f'bytes={len(DATA)-25}-', DATA[-25:])]:
            response = await self.http.get('/media/7', headers={'Range': header})
            self.assertEqual(response.status, 206)
            self.assertEqual(await response.read(), expected)

    async def test_full_file(self):
        response = await self.http.get('/media/7')
        self.assertEqual(response.status, 200)
        self.assertEqual(await response.read(), DATA)

    async def test_head_does_not_download(self):
        response = await self.http.head('/media/7', headers={'Range': 'bytes=10-20'})
        self.assertEqual(response.status, 206)
        self.assertEqual(response.headers['Content-Length'], '11')
        self.assertEqual(await response.read(), b'')
        self.assertEqual(self.telegram.offsets, [])

    async def test_invalid_ranges(self):
        for header in ['bytes=999999999-', 'bytes=9-2', 'bytes=-0', 'bytes=-', 'bytes=0-1,3-4']:
            response = await self.http.get('/media/7', headers={'Range': header})
            self.assertEqual(response.status, 416)
            self.assertEqual(response.headers['Content-Range'], f'bytes */{len(DATA)}')
        self.assertEqual(self.telegram.offsets, [])

    async def test_unknown_message(self):
        response = await self.http.get('/media/8')
        self.assertEqual(response.status, 404)

    async def test_diagnostic_reads_only_one_chunk(self):
        response = await self.http.get('/check/7')
        result = await response.json()
        self.assertEqual(result['received_bytes'], 64 * 1024)
        self.assertEqual(result['file_size'], len(DATA))
        self.assertEqual(self.telegram.closed, 1)

    async def test_stalled_download_times_out(self):
        async def stalled():
            await asyncio.Event().wait()
            yield b''
        stream = stalled()
        try:
            with self.assertRaises(TimeoutError):
                async for _ in probe.timed_chunks(stream, timeout=0.01):
                    self.fail('stalled transport must not return data')
        finally:
            await stream.aclose()

    async def test_first_chunk_timeout_is_http_504(self):
        async def stalled_chunks(*args):
            await asyncio.Event().wait()
            yield b''
        original = probe.bounded_read
        def short_deadline(awaitable, seconds, phase):
            return original(awaitable, 0.01, phase)
        with patch.object(FakeDownload, 'chunks', stalled_chunks), patch.object(probe, 'bounded_read', short_deadline):
            response = await self.http.get('/media/7')
            self.assertEqual(response.status, 504)
            self.assertIn('首块读取超时', await response.text())

    async def test_prefetch_is_parallel_but_returns_file_order(self):
        active, peak = 0, 0
        async def delayed_chunks(reader, offset, request_size):
            nonlocal active, peak
            active += 1
            peak = max(peak, active)
            try:
                await asyncio.sleep(0.02 if offset == 0 else 0.001)
                yield DATA[offset:offset + request_size]
            finally:
                active -= 1
        with patch.object(FakeDownload, 'chunks', delayed_chunks):
            blocks = [block async for block in probe.prefetched_chunks(self.telegram, None, 0, len(DATA)-1)]
        self.assertEqual(b''.join(blocks), DATA)
        self.assertEqual(peak, 3)
        self.assertEqual(active, 0)

    async def test_prefetch_cancellation_closes_background_reads(self):
        active = 0
        async def delayed_chunks(reader, offset, request_size):
            nonlocal active
            active += 1
            try:
                if offset:
                    await asyncio.Event().wait()
                yield DATA[offset:offset + request_size]
            finally:
                active -= 1
        with patch.object(FakeDownload, 'chunks', delayed_chunks):
            chunks = probe.prefetched_chunks(self.telegram, None, 0, len(DATA)-1)
            await anext(chunks)
            await chunks.aclose()
        self.assertEqual(active, 0)

    async def test_independent_download_is_serial_and_bounded(self):
        result = await probe.download_check(self.telegram, None, 7, 600000, 524288)
        self.assertEqual(result['status'], 'ok')
        self.assertEqual(result['received_bytes'], 600000)
        self.assertEqual(len(result['blocks']), 2)
        self.assertEqual(self.telegram.closed, 1)

    async def test_independent_download_exposes_flood_wait(self):
        async def limited(*args):
            raise errors.FloodWaitError(request=None, capture=12)
            yield b''
        with patch.object(FakeDownload, 'chunks', limited):
            result = await probe.download_check(self.telegram, None, 7, 524288, 524288)
        self.assertEqual(result['status'], 'failed')
        self.assertEqual(result['error_type'], 'FloodWaitError')
        self.assertEqual(result['wait_seconds'], 12)

    async def test_independent_download_parallel_mode_stays_bounded(self):
        result = await probe.download_check(self.telegram, None, 7, 600000, 524288, workers=3)
        self.assertEqual(result['status'], 'ok')
        self.assertEqual(result['received_bytes'], 600000)
        self.assertEqual(self.telegram.offsets, [0, 524288])
        self.assertEqual(self.telegram.closed, 2)

    async def test_timeout_records_waiting_function_without_locals(self):
        async def slow_file_request():
            secret = 'must-not-appear'
            await asyncio.Event().wait()
            return secret
        with self.assertRaises(probe.VideoReadTimeout) as raised:
            await probe.bounded_read(slow_file_request(), 0.01, 'test')
        self.assertIn('slow_file_request', raised.exception.waiting)
        self.assertNotIn('must-not-appear', str(raised.exception))

    async def test_browser_missing_ffmpeg_is_explained(self):
        with patch.object(probe.shutil, 'which', return_value=None):
            response = await self.http.get('/browser/7')
            self.assertEqual(response.status, 503)
            self.assertIn('ffmpeg', await response.text())

    async def test_converter_shutdown_drains_full_stdout_pipe(self):
        process = await asyncio.create_subprocess_exec(sys.executable, '-c',
            'import os\nwhile True: os.write(1, b"x" * 65536)',
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        await asyncio.sleep(0.05)
        await asyncio.wait_for(probe.stop_converter(process), 2)
        self.assertIsNotNone(process.returncode)


@unittest.skipUnless(os.environ.get('TELEGRAM_SAMPLE'), 'optional real media conversion smoke test')
class BrowserConversionTest(unittest.IsolatedAsyncioTestCase):
    async def test_real_mkv_through_browser_endpoint(self):
        source = probe.Probe(None, None, [SimpleNamespace(id=7)], 'test')
        app = web.Application()
        app.router.add_get('/browser/{id:\\d+}', source.browser)
        async def original(request):
            return web.FileResponse(os.environ['TELEGRAM_SAMPLE'])
        app.router.add_get('/test/media/7', original)
        async with TestClient(TestServer(app)) as client:
            response = await client.get('/browser/7')
            self.assertEqual(response.status, 200)
            data = await response.read()
            self.assertEqual(data[4:8], b'ftyp')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'converted.mp4'
            path.write_bytes(data)
            process = await asyncio.create_subprocess_exec('ffprobe', '-v', 'error', '-show_streams', '-of', 'json', str(path), stdout=asyncio.subprocess.PIPE)
            output, _ = await process.communicate()
            self.assertEqual(process.returncode, 0)
            streams = json.loads(output)['streams']
            self.assertIn('h264', [s['codec_name'] for s in streams])
            self.assertIn('aac', [s['codec_name'] for s in streams])


class InputTests(unittest.TestCase):
    def test_container_signature_overrides_incorrect_mime(self):
        self.assertEqual(probe.media_format(b'\x1a\x45\xdf\xa3more', 'video/mp4'), 'video/x-matroska')
        self.assertEqual(probe.media_format(b'\x00\x00\x00\x18ftypisom'), 'video/mp4')
        self.assertEqual(probe.media_format(b'other', 'video/webm'), 'video/webm')
    def test_public_source_types_and_optional_username(self):
        for flags, expected in [({'broadcast': True}, '频道'), ({'megagroup': True}, '超级群组')]:
            channel = types.Channel(id=123, title='Test', photo=types.ChatPhotoEmpty(), date=None, **flags)
            self.assertEqual(probe.source_kind(channel), expected)
        with self.assertRaises(ValueError):
            probe.source_kind(types.User(id=123))

    def test_service_message_has_no_video(self):
        self.assertIsNone(probe.video_document(SimpleNamespace()))

    def test_channel_and_proxy(self):
        self.assertEqual(probe.channel_name('https://t.me/s/guomantg'), 'guomantg')
        self.assertEqual(probe.channel_name('@guomantg'), 'guomantg')
        with self.assertRaises(ValueError):
            probe.channel_name('https://example.com/guomantg')
        self.assertEqual(probe.proxy_config('socks5://127.0.0.1:7890')['port'], 7890)

    def test_video_document_attribute(self):
        doc = SimpleNamespace(mime_type='application/octet-stream',
                              attributes=[types.DocumentAttributeFilename('episode.mkv')])
        self.assertIs(probe.video_document(SimpleNamespace(document=doc)), doc)


if __name__ == '__main__':
    unittest.main()
