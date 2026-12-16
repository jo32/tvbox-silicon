#!/usr/bin/env bash
# Runs a packaged bundle the way a user would: doctor, a new JavaScript and Python source, checked as on the Mac and as
# on iPhone, a Venera comic source, and the sandbox-free warning where there is none.   scripts/smoke.sh <stage-folder>
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
STAGE=$(cd "$1" && pwd)
if [ -x "$STAGE/runtime/node/node.exe" ] || [ -f "$STAGE/runtime/node/node.exe" ]; then Y() { "$STAGE/runtime/node/node.exe" "$STAGE/cli/bin/yingxia.mjs" "$@"; }
else Y() { "$STAGE/yingxia" "$@"; }; fi
WORK=$(mktemp -d); cd "$WORK"
Y --version
Y doctor
Y init js-demo --type js
Y init py-demo --type py
Y lint js-demo/tvbox.json
Y check js-demo/tvbox.json
Y check js-demo/tvbox.json --device iphone
Y check py-demo/tvbox.json
Y check py-demo/tvbox.json --device iphone
Y run js-demo/tvbox.json js-demo detail demo-1 --device tv --raw > detail.json
grep -q 'bipbop' detail.json
cp "$HERE/test/fixtures/demo-comic.js" comic.js
Y run comic.js info c1 --raw > comic.json
grep -q 'Comic One' comic.json
echo "smoke test passed"
