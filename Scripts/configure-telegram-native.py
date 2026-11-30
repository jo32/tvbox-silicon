#!/usr/bin/env python3
"""Prepare local Xcode application credentials without printing them or committing them."""
import json
import os
from pathlib import Path
import re

root = Path(__file__).resolve().parent.parent
source = root / '.telegram-dev/config.json'
config = json.loads(source.read_text()) if source.exists() else {}
api_id = os.environ.get('TELEGRAM_API_ID', str(config.get('api_id', '')))
api_hash = os.environ.get('TELEGRAM_API_HASH', config.get('api_hash', ''))
if not api_id.isdecimal() or int(api_id) <= 0 or not re.fullmatch('[0-9a-fA-F]{32}', api_hash):
    raise SystemExit('Set TELEGRAM_API_ID and TELEGRAM_API_HASH locally, or configure the existing local probe first.')
target = root / 'Config/Telegram.local.xcconfig'
fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.chmod(target, 0o600)
with os.fdopen(fd, 'w') as output:
    output.write(f'TELEGRAM_API_ID = {api_id}\nTELEGRAM_API_HASH = {api_hash}\n')
print('Prepared Config/Telegram.local.xcconfig (Git ignored). No credentials were printed.')
