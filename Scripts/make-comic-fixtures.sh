#!/bin/bash
# Makes the RAR and 7z comic fixtures for ComicFilesTests (Tests/TVCoreTests/Fixtures/comics): a comic of three
# chapters, named so natural order matters. Needs RARLAB's rar 6 (rar 7 no longer writes RAR 4 archives; RAR=<path>)
# and 7zz. Usage: Scripts/make-comic-fixtures.sh [out folder]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mkdir -p "${1:-$root/Tests/TVCoreTests/Fixtures/comics}" && cd "${1:-$root/Tests/TVCoreTests/Fixtures/comics}" && pwd)"
rar="${RAR:-rar}"
src="$(mktemp -d)"
trap 'rm -rf "$src"' EXIT
python3 - "$src" <<'PY'
import os, sys
root = sys.argv[1]
for chapter, pages in [("第1话", 3), ("第2话", 2), ("第10话", 1)]:
    os.makedirs(os.path.join(root, "漫画", chapter), exist_ok=True)
    for page in range(1, pages + 1):
        path = f"漫画/{chapter}/{page:03d}.jpg"
        with open(os.path.join(root, path), "w") as f:
            f.write((path + "\n") * 300)
PY
mkdir -p "$out"
cd "$src"
rm -f "$out"/*.cbr "$out"/*.cb7
"$rar" a -idq -ma5 -m0 -r "$out/rar5-stored.cbr" 漫画
"$rar" a -idq -ma5 -m3 -s- -r "$out/rar5-compressed.cbr" 漫画
"$rar" a -idq -ma5 -m3 -s -r "$out/rar5-solid.cbr" 漫画
"$rar" a -idq -ma4 -m0 -r "$out/rar4-stored.cbr" 漫画
"$rar" a -idq -ma4 -m3 -s- -r "$out/rar4-compressed.cbr" 漫画
"$rar" a -idq -ma4 -m3 -s -r "$out/rar4-solid.cbr" 漫画
"$rar" a -idq -ma4 -m0 -s -r "$out/rar4-solid-stored.cbr" 漫画
"$rar" a -idq -ma5 -m3 -psecret -r "$out/rar5-password.cbr" 漫画
7zz a -bso0 -t7z -mx=5 "$out/comic.cb7" 漫画
ls -la "$out"
