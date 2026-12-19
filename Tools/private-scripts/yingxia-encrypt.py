#!/usr/bin/env python3
"""Encrypt Python or JavaScript sources into Yingxia private scripts (.yxpy, .yxjs).

    pip install cryptography
    python3 yingxia-encrypt.py my_source.py               # writes my_source.yxpy
    python3 yingxia-encrypt.py spider.js -o spider.yxjs

Only the Yingxia app opens the result, so it can't be read or run in other players. Keep the original file: it
can't be recovered from the private script. This does what `yingxia encrypt` (Tools/yingxia-cli) does, for people
without the CLI; the format is in Docs/PRIVATE_SCRIPTS.md (https://github.com/jo32/tvbox-silicon).
"""
import argparse
import base64
import os
import re
import sys
import zlib

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

# The public halves of the keys the app opens. Releases open k1; dev opens only in debug builds of the app.
PUBLIC_KEYS = {
    'k1': 'H7TNnYRRXL16DbUgifM7N8lKE/kDZd4sGMuZljdMhnw=',
    'dev': 'faWU5dd+mmOvd8Rs7AvL8pAJeNO8OCojGvZR6XW7UGY=',
}
DEFAULT_KEY = 'k1'
HEADER = re.compile(r'^﻿?\s*YXS1\.(py|js)\.([A-Za-z0-9_-]{1,16})\.')


def seal(source, language, key_id=DEFAULT_KEY):
    """The private script for `source` (`language` 'py' or 'js'), sealed to the public key `key_id`."""
    if language not in ('py', 'js'):
        raise ValueError('the language must be py or js')
    recipient = base64.b64decode(PUBLIC_KEYS[key_id])
    ephemeral_key = X25519PrivateKey.generate()
    ephemeral = ephemeral_key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    secret = ephemeral_key.exchange(X25519PublicKey.from_public_bytes(recipient))
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=ephemeral + recipient, info=b'yingxia-script-v1').derive(secret)
    label = f'YXS1.{language}.{key_id}'
    nonce = os.urandom(12)
    body = ChaCha20Poly1305(key).encrypt(nonce, zlib.compress(source.encode('utf-8'), 9), label.encode())
    return label + '.' + base64.urlsafe_b64encode(ephemeral + nonce + body).decode().rstrip('=') + '\n'


def language_of(name):
    name = name.lower()
    if name.endswith('.py'):
        return 'py'
    if name.endswith('.js') or name.endswith('.mjs'):
        return 'js'
    return None


def main():
    parser = argparse.ArgumentParser(description='Encrypt sources into Yingxia private scripts (.yxpy, .yxjs).')
    parser.add_argument('files', nargs='+', help='.py or .js files')
    parser.add_argument('-o', '--output', help='where to write (one input only; default: next to the input)')
    parser.add_argument('--key', default=DEFAULT_KEY, choices=sorted(PUBLIC_KEYS), help=f'default {DEFAULT_KEY}')
    args = parser.parse_args()
    if args.output and len(args.files) > 1:
        parser.error('--output works with one file')
    for file in args.files:
        try:
            with open(file, encoding='utf-8') as handle:
                text = handle.read()
        except UnicodeDecodeError:
            sys.exit(f'{file}: not UTF-8; convert the source to UTF-8 before encrypting')
        if HEADER.match(text):
            sys.exit(f'{file} is already a private script')
        language = language_of(file)
        if not language:
            sys.exit(f'{file}: name a .py or .js file')
        if not text.strip():
            sys.exit(f'{file} is empty')
        target = args.output or re.sub(r'\.(py|m?js)$', '', file, flags=re.I) + ('.yxpy' if language == 'py' else '.yxjs')
        if os.path.abspath(target) == os.path.abspath(file):
            sys.exit('the output would replace the original')
        # Re-sealing over an earlier private script is fine; sealing over a plain file destroys it.
        if os.path.exists(target):
            with open(target, encoding='utf-8', errors='replace') as handle:
                if not HEADER.match(handle.read()):
                    sys.exit(f'{target} already exists and is not a private script; use -o to choose another name')
        result = seal(text, language, args.key)
        with open(target, 'w', encoding='utf-8') as handle:
            handle.write(result)
        print(f'{target}  key {args.key}, {len(result) / 1024:.1f} KB')
    print('Keep the original files: private scripts can\'t be turned back into them.', file=sys.stderr)


if __name__ == '__main__':
    main()
