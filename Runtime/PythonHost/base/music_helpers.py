"""Optional platform helpers imported by individual musicdl clients.

Resolve only the specified upstream Python files. Verify each body (also on a
cache hit) before giving it to the same session-local loader as the main source.
"""
import time
from hashlib import sha256
from pathlib import Path

import requests


REVISION = 'e204b2e2c3592d577b8e8443a407a2819dc07882'
CHECKSUMS = {
    'afkarxyz': 'ae92454532c9ce1fde3e5c6991a38d91273d03f443de346b8ca815702ddc6c6a',
    'deezerutils': 'bc81e15a0054f9376d162674c350904134b4d32a5d1ff84fb5cc98d7bd02353a',
    'kugouutils': '0131ba0c023ceeb150f95f210eef0b119fcd68000ff6034259954650a18747fc',
    'kuwoutils': 'a3489330509ea7a1999c1fcf348b3b33ea82b5b916ce99521df120472ae92d2f',
    'neteaseutils': 'c9a7fe2a2018cd8f6b72913e901a8efa2f1b55cdf27f5d98e03c06c99c8d7389',
    'qobuzutils': '38ffd8ab78723625ff06e4a0e02e1137b7c033a5dda57d86c233651b1b1a5504',
    'qqutils': '101dca8f7fc6393f86b8ca26f5385c0f0242b9e3eaa43cb511c35c615eca5107',
    'sodautils': 'b1e30f829d9b658155d105c1d753e4269d7a77197bf67e44ac80266562e7bde1',
    'spotifyutils': '7137ce766054c86c65f8d5bb8388338d042611a917971978a22de7d9574643e7',
    'zarz': '3d8540e5f658edfbe8a869dbdfa0fc50ce8299ffe95497af3f2ecd83b7e79d93',
}


def helper(name, profile):
    digest = CHECKSUMS.get(name)
    if not digest:
        raise ImportError(f'This Python host does not support the musicdl dependency utils.{name}.')
    path = Path(profile) / (digest + '.py')
    if path.is_file() and path.stat().st_size <= 256 * 1024:
        body = path.read_bytes()
        if sha256(body).hexdigest() == digest:
            return str(path), body.decode('utf-8')

    url = f'https://raw.githubusercontent.com/CharlesPikachu/musicdl/{REVISION}/musicdl/modules/utils/{name}.py'
    # Each read has its own timeout; the whole download also has one, so a trickling answer can't hold the request.
    deadline = time.monotonic() + 20
    with requests.get(url, timeout=10, stream=True) as response:
        response.raise_for_status()
        body = bytearray()
        for chunk in response.iter_content(16384):
            body.extend(chunk)
            if len(body) > 256 * 1024:
                raise ImportError(f'The musicdl helper {name} is too large.')
            if time.monotonic() > deadline:
                raise ImportError(f'The musicdl helper {name} took too long to download.')
    if sha256(body).hexdigest() != digest:
        raise ImportError(f'The musicdl helper {name} failed its checksum.')
    try:
        path.write_bytes(body)
    except OSError:
        pass  # Volatile storage. The verified text can still run for this session.
    return str(path), body.decode('utf-8')
