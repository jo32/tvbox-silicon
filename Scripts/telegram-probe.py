#!/usr/bin/env python3
"""Local account-based Telegram video probe; no messages are sent or channels joined."""
import argparse
import asyncio
import getpass
import html
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import time
from collections import deque
from urllib.parse import unquote, urlsplit

from aiohttp import web
from telethon import TelegramClient, types

ROOT = Path(__file__).resolve().parent.parent
STATE = ROOT / '.telegram-dev'


class DownloadClient(TelegramClient):
    """Log RPC method names and timings, never request payloads or authorization data."""
    trace_files = False

    async def _call(self, sender, request, ordered=False, flood_sleep_threshold=None):
        name = type(request).__name__
        traced = self.trace_files and name in ('GetFileRequest', 'GetCdnFileRequest')
        began = time.monotonic()
        if traced:
            print(f'RPC {name} offset={getattr(request, "offset", None)} limit={getattr(request, "limit", None)}', flush=True)
        try:
            result = await super()._call(sender, request, ordered=ordered, flood_sleep_threshold=flood_sleep_threshold)
            if traced:
                print(f'RPC {name}: {type(result).__name__}，{time.monotonic()-began:.2f} 秒', flush=True)
            return result
        except BaseException as exc:
            if traced:
                print(f'RPC {name}: {type(exc).__name__}，{time.monotonic()-began:.2f} 秒，等待秒数={getattr(exc, "seconds", None)}', flush=True)
            raise


async def download_check(client, entity, message_id, byte_limit, block_size, workers=1):
    """Finite serial transport measurement without HTTP, FFmpeg or media files."""
    message = await bounded_read(client.get_messages(entity, ids=message_id), 20, '读取消息')
    doc = video_document(message) if message else None
    if not doc:
        raise ValueError('指定消息没有视频文件')
    target = min(byte_limit, doc.size)
    result = {'message_id': message_id, 'file_dc': getattr(doc, 'dc_id', None),
              'block_size': block_size, 'workers': workers,
              'target_bytes': target, 'received_bytes': 0, 'blocks': []}
    duration = getattr(getattr(message, 'file', None), 'duration', None)
    if duration:
        result['required_MiB_per_second'] = round(doc.size / duration / 1048576, 3)
    print(f'独立下载：目标 {target} 字节，块大小 {block_size}，并发 {workers}，文件 DC={result["file_dc"]}', flush=True)
    began = time.monotonic()
    stream = (client.iter_download(message.media, offset=0, request_size=block_size) if workers == 1 else
              prefetched_chunks(client, message.media, 0, target-1, window=workers))
    iterator = stream.__aiter__()
    try:
        while result['received_bytes'] < target:
            started = time.monotonic()
            chunk = await bounded_read(anext(iterator), 25, '独立文件请求')
            count = min(len(chunk), target - result['received_bytes'])
            if not count:
                raise IOError('文件提前结束')
            result['received_bytes'] += count
            result['blocks'].append({'bytes': count, 'seconds': round(time.monotonic()-started, 3)})
            print(f'已读取 {result["received_bytes"]}/{target} 字节，本块 {time.monotonic()-started:.2f} 秒', flush=True)
        result['status'] = 'ok'
    except Exception as exc:
        result.update(status='failed', error_type=type(exc).__name__,
                      waiting_functions=getattr(exc, 'waiting', []), wait_seconds=getattr(exc, 'seconds', None))
    finally:
        from telethon.requestiter import RequestIter
        if hasattr(stream, 'aclose'):
            await stream.aclose()
        elif not isinstance(stream, RequestIter) or hasattr(stream, '_sender'):
            await stream.close()
    result['seconds'] = round(time.monotonic()-began, 3)
    result['MiB_per_second'] = round(result['received_bytes']/1048576/max(result['seconds'], 0.001), 3)
    print(json.dumps(result, ensure_ascii=False, indent=2), flush=True)
    return result


def media_format(data, fallback='application/octet-stream'):
    if data.startswith(b'\x1a\x45\xdf\xa3'):
        return 'video/x-matroska'
    if len(data) >= 12 and data[4:8] == b'ftyp':
        return 'video/mp4'
    return fallback


def browser_command(executable, source):
    return [executable, '-nostdin', '-hide_banner', '-loglevel', 'error',
            '-http_proxy', '', '-rw_timeout', '60000000', '-i', source,
            '-map', '0:v:0', '-map', '0:a:0?', '-sn', '-dn',
            '-c:v', 'libx264', '-preset', 'ultrafast', '-tune', 'zerolatency', '-crf', '23',
            '-pix_fmt', 'yuv420p', '-g', '48', '-c:a', 'aac', '-b:a', '128k',
            '-movflags', '+frag_keyframe+empty_moov+default_base_moof', '-flush_packets', '1', '-f', 'mp4', 'pipe:1']


async def stop_converter(process):
    # A subprocess with a full stdout PIPE can deadlock wait(), even after SIGTERM.
    # Keep draining its output during shutdown so the pipe transport can reach EOF.
    async def discard_stdout():
        while await process.stdout.read(64 * 1024):
            pass
    if process.returncode is None:
        try:
            process.terminate()
        except ProcessLookupError:
            pass
    try:
        await asyncio.wait_for(asyncio.gather(discard_stdout(), process.wait()), 5)
    except TimeoutError:
        if process.returncode is None:
            try:
                process.kill()
            except ProcessLookupError:
                pass
        await asyncio.wait_for(asyncio.gather(discard_stdout(), process.wait()), 3)


class VideoReadTimeout(TimeoutError):
    def __init__(self, phase, waiting):
        super().__init__(f'{phase}: {" → ".join(waiting)}')
        self.phase, self.waiting = phase, waiting


def waiting_functions(task):
    """Coroutine names only: never capture locals, credentials or MTProto payloads."""
    current = task.get_coro()
    names = []
    for _ in range(32):
        code = getattr(current, 'cr_code', None) or getattr(current, 'gi_code', None)
        if code:
            names.append(code.co_name)
        current = getattr(current, 'cr_await', None) or getattr(current, 'gi_yieldfrom', None)
        if current is None:
            break
    return names


async def bounded_read(awaitable, seconds, phase):
    task = asyncio.ensure_future(awaitable)
    try:
        done, _ = await asyncio.wait({task}, timeout=seconds)
        if not done:
            waiting = waiting_functions(task)
            print(f'{phase}超时，等待位置：{" → ".join(waiting)}', flush=True)
            raise VideoReadTimeout(phase, waiting)
        return task.result()
    finally:
        if not task.done():
            task.cancel()
        await asyncio.gather(task, return_exceptions=True)


def byte_range(value, size):
    """Return an inclusive byte range, rejecting malformed/unsatisfiable ranges."""
    if size <= 0:
        raise ValueError('Empty file')
    if value is None:
        return 0, size - 1
    match = re.fullmatch(r'bytes=(\d*)-(\d*)', value)
    if not match or not any(match.groups()):
        raise ValueError('Invalid range')
    first, last = match.groups()
    if not first:
        count = int(last)
        if count <= 0:
            raise ValueError('Invalid suffix')
        return max(0, size - count), size - 1
    start = int(first)
    end = min(int(last), size - 1) if last else size - 1
    if start >= size or start > end:
        raise ValueError('Unsatisfiable range')
    return start, end


def channel_name(value):
    value = value.strip().lstrip('@')
    if '://' in value:
        url = urlsplit(value)
        if url.hostname not in ('t.me', 'telegram.me'):
            raise ValueError('请输入公开 Telegram 频道名或 t.me 链接')
        parts = url.path.strip('/').split('/')
        value = parts[1] if parts[0] == 's' and len(parts) > 1 else parts[0]
    if not re.fullmatch(r'[A-Za-z][A-Za-z0-9_]{4,31}', value):
        raise ValueError('无效的公开频道名')
    return value


def proxy_config(value):
    if not value:
        return None
    url = urlsplit(value)
    if url.scheme not in ('socks5', 'socks4', 'http') or not url.hostname or not url.port:
        raise ValueError('代理格式：socks5://127.0.0.1:7890 或 http://127.0.0.1:7890')
    return dict(proxy_type=url.scheme, addr=url.hostname, port=url.port, rdns=True,
                username=unquote(url.username) if url.username else None,
                password=unquote(url.password) if url.password else None)


def credentials():
    STATE.mkdir(mode=0o700, exist_ok=True)
    STATE.chmod(0o700)
    path = STATE / 'config.json'
    if path.exists():
        config = json.loads(path.read_text())
    else:
        config = {'api_id': int(input('应用 api_id（数字）：').strip()),
                  'api_hash': getpass.getpass('应用 api_hash（隐藏输入）：').strip()}
        if config['api_id'] <= 0 or not re.fullmatch(r'[0-9a-fA-F]{32}', config['api_hash']):
            raise ValueError('api_id 或 api_hash 格式不正确')
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, 'w') as output:
            json.dump(config, output)
    return config


def video_document(message):
    doc = getattr(message, 'document', None)
    if not doc:
        return None
    filename = next((a.file_name for a in doc.attributes if isinstance(a, types.DocumentAttributeFilename)), '')
    is_video = any(isinstance(a, types.DocumentAttributeVideo) for a in doc.attributes)
    if is_video or (doc.mime_type or '').startswith('video/') or Path(filename).suffix.lower() in ('.mp4', '.mkv', '.mov', '.avi', '.webm', '.m4v'):
        return doc
    return None


def source_kind(entity):
    # A public username is resolved before this check. Telegram represents both
    # broadcast channels and public supergroups as Channel; username may instead
    # be carried in Channel.usernames. Do not require the optional legacy field.
    if not isinstance(entity, types.Channel):
        raise ValueError(f'该用户名解析为 {type(entity).__name__}，需要频道或超级群组，而非个人账号')
    return '超级群组' if entity.megagroup else '频道'


async def timed_chunks(stream, timeout=45):
    iterator = stream.__aiter__()
    while True:
        try:
            chunk = await bounded_read(anext(iterator), timeout, '读取视频分块')
        except StopAsyncIteration:
            return
        yield chunk


BLOCK_SIZE = 512 * 1024


async def prefetched_chunks(client, media, offset, end, window=3):
    """Bounded parallel reads, yielded in file order; cancelled consumers close all readers."""
    pending = deque()
    all_tasks = set()
    next_offset = offset

    async def read_block(position):
        stream = client.iter_download(media, offset=position, request_size=BLOCK_SIZE)
        try:
            return bytes(await bounded_read(anext(stream.__aiter__()), 45, '读取视频分块'))
        finally:
            # Telethon initializes _sender lazily; cancellation can occur before it exists.
            from telethon.requestiter import RequestIter
            if not isinstance(stream, RequestIter) or hasattr(stream, '_sender'):
                await stream.close()

    try:
        while next_offset <= end or pending:
            while next_offset <= end and len(pending) < window:
                task = asyncio.create_task(read_block(next_offset))
                all_tasks.add(task)
                pending.append(task)
                next_offset += BLOCK_SIZE
            task = pending.popleft()
            block = await task
            all_tasks.discard(task)
            if not block:
                raise IOError('Telegram 返回了空视频分块')
            yield block
    finally:
        for task in all_tasks:
            if not task.done():
                task.cancel()
        await asyncio.gather(*all_tasks, return_exceptions=True)


class Probe:
    def __init__(self, client, entity, messages, token):
        self.client, self.entity = client, entity
        self.messages = {m.id: m for m in messages}
        self.token = token
        self.slots = asyncio.Semaphore(3)
        self.encoder_slot = asyncio.Semaphore(1)

    async def index(self, request):
        rows = []
        for message in self.messages.values():
            filename = message.file.name or f'视频 {message.id}'
            title = (message.raw_text or filename).splitlines()[0][:160]
            duration = message.file.duration or 0
            size = message.file.size / 1024 / 1024
            rows.append(f'<li><a href="/{self.token}/watch/{message.id}">{html.escape(title)}</a>'
                        f'<small>消息 {message.id} · {size:.1f} MB · {duration:.0f} 秒</small></li>')
        return self.page('<h1>Telegram 频道视频</h1><p>按时间从新到旧；仅显示本次扫描找到的视频。</p><ul>' + ''.join(rows) + '</ul>')

    @staticmethod
    def page(body):
        return web.Response(text='<!doctype html><html lang="zh-CN"><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width"><title>Telegram 视频验证</title>'
            '<style>body{font:17px system-ui;max-width:960px;margin:40px auto;padding:0 20px;background:#10151d;color:#eee}'
            'a{color:#83caff}li{margin:20px 0}small{display:block;color:#aaa}video{width:100%;max-height:75vh}</style>'
            + body + '</html>', content_type='text/html', headers={'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer'})

    def message_id(self, request):
        value = int(request.match_info['id'])
        if value not in self.messages:
            raise web.HTTPNotFound()
        return value

    async def watch(self, request):
        mid = self.message_id(request)
        address = f'/{self.token}/media/{mid}'
        browser = f'/{self.token}/browser/{mid}'
        return self.page(f'<a href="/{self.token}/">返回列表</a><h1>视频 {mid}</h1>'
                         f'<video controls preload="none" src="{browser}"></video>'
                         '<p>浏览器兼容模式：实时转为 H.264/AAC MP4。此验证入口暂不支持任意拖动进度。</p>'
                         f'<p><a href="{address}">原始视频流（供原生播放器使用）</a></p>'
                         f'<p><a href="/{self.token}/check/{mid}" target="_blank">检测视频数据（读取少量数据）</a></p>'
                         '<p>如果浏览器不支持此编码，可复制下面的地址到 IINA / VLC 的“打开网络流”。</p>'
                         f'<p><code>http://{html.escape(request.host)}{address}</code></p>')

    async def browser(self, request):
        mid = self.message_id(request)
        executable = shutil.which('ffmpeg')
        if not executable:
            raise web.HTTPServiceUnavailable(text='浏览器兼容播放需要 ffmpeg；原始视频流仍可用于原生播放器。')
        if request.method == 'HEAD':
            return web.Response(headers={'Content-Type': 'video/mp4', 'Cache-Control': 'no-store'})
        if self.encoder_slot.locked():
            raise web.HTTPServiceUnavailable(text='请先停止另一个浏览器兼容播放，再重试。')
        async with self.encoder_slot:
            # Use the actual listening port, never the untrusted HTTP Host header.
            port = request.transport.get_extra_info('sockname')[1]
            source = f'http://127.0.0.1:{port}/{self.token}/media/{mid}'
            process = await asyncio.create_subprocess_exec(*browser_command(executable, source),
                stdin=asyncio.subprocess.DEVNULL, stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.PIPE)
            async def drain_errors():
                tail = b''
                while block := await process.stderr.read(4096):
                    tail = (tail + block)[-8192:]
                return tail.decode(errors='replace').replace(self.token, '[local-link]')
            errors = asyncio.create_task(drain_errors())
            response = web.StreamResponse(headers={'Content-Type': 'video/mp4', 'Cache-Control': 'no-store'})
            print(f'视频 {mid}: 启动浏览器兼容转换', flush=True)
            try:
                first = await asyncio.wait_for(process.stdout.read(64 * 1024), 65)
                if not first:
                    print(await errors, flush=True)
                    raise web.HTTPBadGateway(text='视频转换未产生输出，请查看终端错误。')
                await response.prepare(request)
                await response.write(first)
                while block := await asyncio.wait_for(process.stdout.read(64 * 1024), 65):
                    await response.write(block)
                status = await process.wait()
                if status:
                    print(f'视频 {mid}: 转换失败：{await errors}', flush=True)
                    raise IOError('FFmpeg 转换失败')
                await response.write_eof()
                return response
            except TimeoutError:
                if response.prepared:
                    response.force_close()
                    raise
                raise web.HTTPGatewayTimeout(text='等待视频转换超时，请查看终端日志。')
            finally:
                try:
                    await stop_converter(process)
                finally:
                    await asyncio.wait_for(errors, 3)
                    print(f'视频 {mid}: 转换进程已释放', flush=True)

    async def check(self, request):
        mid = self.message_id(request)
        started = time.monotonic()
        stream = None
        try:
            # Independent of playback slots so a stalled player cannot hide diagnostics.
            message = await bounded_read(self.client.get_messages(self.entity, ids=mid), 20, '读取消息')
            doc = video_document(message) if message else None
            if not doc:
                raise ValueError('消息没有视频文件')
            print(f'视频 {mid}: 开始读取首块，文件 DC={getattr(doc, "dc_id", None)}，账号 DC={getattr(self.client.session, "dc_id", None) if hasattr(self.client, "session") else None}', flush=True)
            stream = self.client.iter_download(message.media, offset=0, request_size=64 * 1024)
            chunk = await bounded_read(anext(stream.__aiter__()), 30, '读取视频首块')
            if not chunk:
                raise IOError('没有收到视频字节')
            result = {'result': '已收到 Telegram 视频数据', 'message_id': mid,
                      'mime_type': doc.mime_type, 'file_size': doc.size,
                      'detected_mime_type': media_format(bytes(chunk), doc.mime_type),
                      'received_bytes': len(chunk), 'file_dc': getattr(doc, 'dc_id', None),
                      'seconds': round(time.monotonic() - started, 2),
                      'next': '播放页使用浏览器兼容转换；检测格式与 mime_type 不同表示 Telegram 文件类型标注不准确。'}
        except Exception as exc:
            result = {'result': '视频数据读取失败', 'message_id': mid, 'error_type': type(exc).__name__,
                      'phase': getattr(exc, 'phase', 'Telegram 文件请求'),
                      'waiting_functions': getattr(exc, 'waiting', []),
                      'seconds': round(time.monotonic() - started, 2),
                      'next': '把检测结果和终端最后几行发给开发者。TimeoutError 表示读取超时。'}
        finally:
            if stream is not None:
                await stream.close()
        print(f'视频检测 {mid}: {result["result"]}，耗时 {result["seconds"]} 秒', flush=True)
        return web.json_response(result, dumps=lambda value: json.dumps(value, ensure_ascii=False, indent=2),
                                 headers={'Cache-Control': 'no-store'})

    async def media(self, request):
        mid = self.message_id(request)
        print(f'视频 {mid}: {request.method} Range={request.headers.get("Range", "完整文件")}', flush=True)
        # Refresh the message/file reference for each new playback or seek request.
        async with self.slots:
            try:
                message = await asyncio.wait_for(self.client.get_messages(self.entity, ids=mid), 20)
            except TimeoutError:
                raise web.HTTPGatewayTimeout(text='Telegram 消息读取超时，请检查代理或网络')
            doc = video_document(message) if message else None
            if not doc:
                raise web.HTTPNotFound(text='视频已不存在')
            size = doc.size
            try:
                start, end = byte_range(request.headers.get('Range'), size)
            except ValueError:
                return web.Response(status=416, headers={'Content-Range': f'bytes */{size}'})
            headers = {'Content-Type': doc.mime_type or 'application/octet-stream',
                       'Content-Length': str(end - start + 1), 'Accept-Ranges': 'bytes',
                       'Cache-Control': 'no-store'}
            partial = 'Range' in request.headers
            if partial:
                headers['Content-Range'] = f'bytes {start}-{end}/{size}'
            response = web.StreamResponse(status=206 if partial else 200, headers=headers)
            if request.method == 'HEAD':
                await response.prepare(request)
                return response
            # Align to 512 KiB for efficient full-size Telegram reads, then trim for HTTP.
            offset = start // BLOCK_SIZE * BLOCK_SIZE
            skip, remaining = start - offset, end - start + 1
            chunks = prefetched_chunks(self.client, message.media, offset, end)
            received = 0
            began = time.monotonic()
            last_report = began
            try:
                # Do not advertise a successful video response before Telegram sends bytes.
                try:
                    first = await anext(chunks)
                except VideoReadTimeout:
                    raise web.HTTPGatewayTimeout(text='Telegram 视频首块读取超时；请点击检测视频数据查看等待位置。')
                except StopAsyncIteration:
                    raise web.HTTPBadGateway(text='Telegram 返回了空视频数据')
                if offset == 0:
                    response.headers['Content-Type'] = media_format(bytes(first), doc.mime_type)
                await response.prepare(request)
                async def with_first():
                    yield first
                    async for item in chunks:
                        yield item
                async for chunk in with_first():
                    if not received:
                        print(f'视频 {mid}: 首块 {len(chunk)} 字节，耗时 {time.monotonic()-began:.1f} 秒，类型 {doc.mime_type}', flush=True)
                    data = bytes(chunk)[skip:]
                    skip = 0
                    data = data[:remaining]
                    await response.write(data)
                    remaining -= len(data)
                    received += len(data)
                    if time.monotonic() - last_report >= 5:
                        elapsed = time.monotonic() - began
                        print(f'视频 {mid}: 已传输 {received/1048576:.1f} MiB，平均 {received/1048576/elapsed:.2f} MiB/s', flush=True)
                        last_report = time.monotonic()
                    if remaining == 0:
                        break
                if remaining:
                    raise IOError('Telegram 文件提前结束')
                await response.write_eof()
            except (ConnectionError, asyncio.CancelledError):
                print(f'视频 {mid}: 播放器取消请求，已传输 {received} 字节', flush=True)
                raise
            except Exception as exc:
                # Headers are already sent: close rather than present a truncated file as complete.
                response.force_close()
                print(f'视频 {mid}: 传输失败 {type(exc).__name__}，已传输 {received} 字节；可点击“检测视频数据”。', flush=True)
                raise
            finally:
                await chunks.aclose()
            return response


async def run(args):
    os.umask(0o077)
    config = credentials()
    proxy = proxy_config(args.proxy)
    client = DownloadClient(str(STATE / 'account'), config['api_id'], config['api_hash'],
                            proxy=proxy, receive_updates=not args.no_updates,
                            request_retries=1, flood_sleep_threshold=0, raise_last_call_error=True)
    client.trace_files = bool(args.download_check)
    try:
        if args.download_check:
            await bounded_read(client.connect(), 20, '连接 Telegram')
            if not await client.is_user_authorized():
                raise ValueError('请先用普通模式在本机登录，再运行独立下载测试')
            entity = await bounded_read(client.get_entity(channel_name(args.channel)), 20, '解析频道')
            source_kind(entity)
            await download_check(client, entity, args.download_check, args.check_mib * 1048576, args.block_kib * 1024, args.workers)
            return
        await client.start(phone=lambda: input('Telegram 手机号（含国家区号）：'),
                           code_callback=lambda: getpass.getpass('Telegram 验证码（隐藏输入）：'),
                           password=lambda: getpass.getpass('Telegram 两步验证密码：'))
        if args.logout:
            await client.log_out()
            print('已撤销此工具的账号会话。应用凭据仍保留在本机。')
            return
        channel = channel_name(args.channel)
        print(f'账号已登录；正在解析频道 @{channel}……', flush=True)
        entity = await client.get_entity(channel)
        kind = source_kind(entity)
        print(f'目标类型：{kind}（broadcast={bool(entity.broadcast)}, megagroup={bool(entity.megagroup)}）', flush=True)
        print(f'读取 @{channel}：扫描最近 {args.limit} 条消息……', flush=True)
        messages = [m async for m in client.iter_messages(entity, limit=args.limit) if video_document(m)]
        print(f'找到 {len(messages)} 条视频消息。')
        if not messages:
            print('本次扫描范围内没有视频，可增大 --limit；也可能该频道主要发布外链或目录。')
            return
        token = secrets.token_urlsafe(24)
        probe = Probe(client, entity, messages, token)
        app = web.Application()
        app.router.add_get('/' + token + '/', probe.index)
        app.router.add_get('/' + token + '/watch/{id:\\d+}', probe.watch)
        app.router.add_get('/' + token + '/check/{id:\\d+}', probe.check)
        app.router.add_get('/' + token + '/media/{id:\\d+}', probe.media)
        app.router.add_get('/' + token + '/browser/{id:\\d+}', probe.browser)
        runner = web.AppRunner(app, access_log=None, handler_cancellation=True)
        print(f'正在启动本地播放服务，端口 {args.port}……', flush=True)
        await runner.setup()
        try:
            site = web.TCPSite(runner, '127.0.0.1', args.port)
            await site.start()
            print(f'在浏览器打开：http://127.0.0.1:{args.port}/{token}/', flush=True)
            print('保持终端运行；按 Ctrl+C 停止。链接仅在本次运行有效。', flush=True)
            await asyncio.Event().wait()
        finally:
            await runner.cleanup()
    finally:
        await client.disconnect()


def main():
    parser = argparse.ArgumentParser(description='本机 Telegram 公开频道视频验证（个人账号登录）')
    parser.add_argument('--channel', default='guomantg')
    parser.add_argument('--limit', type=int, default=200, help='扫描的消息数量，不是视频数量')
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--proxy', default=os.environ.get('TG_PROXY'), help='例如 socks5://127.0.0.1:7890')
    parser.add_argument('--logout', action='store_true')
    parser.add_argument('--download-check', type=int, metavar='MESSAGE_ID', help='只测指定视频的连续下载，不启动网页或转换')
    parser.add_argument('--check-mib', type=int, default=2, help='独立下载最多读取多少 MiB')
    parser.add_argument('--block-kib', type=int, choices=[64, 128, 256, 512], default=512)
    parser.add_argument('--workers', type=int, choices=[1, 2, 3], default=1, help='独立下载诊断的并发数')
    parser.add_argument('--no-updates', action='store_true', help='用于对比旧版 InvokeWithoutUpdates 请求路径')
    args = parser.parse_args()
    if not 1 <= args.limit <= 10000 or not 1 <= args.port <= 65535:
        parser.error('limit 应为 1–10000，port 应为 1–65535')
    if not 1 <= args.check_mib <= 32 or (args.download_check is not None and args.download_check <= 0):
        parser.error('check-mib 应为 1–32，消息 ID 必须为正数')
    if args.workers > 1 and args.block_kib != 512:
        parser.error('并发诊断使用固定 512 KiB 分块')
    try:
        asyncio.run(run(args))
    except KeyboardInterrupt:
        print('\n已停止。')


if __name__ == '__main__':
    main()
