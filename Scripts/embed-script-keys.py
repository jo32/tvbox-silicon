#!/usr/bin/env python3
"""Bundle the keys that open private scripts (Docs/PRIVATE_SCRIPTS.md) without logging them.

Each <key id>.key in ~/.config/yingxia/script-keys (or $YINGXIA_SCRIPT_KEYS) is a base64 X25519 private key; the
public halves are in Tools/yingxia-cli/src/private-script.mjs. A build without them can't open private scripts
(debug builds still open `dev` ones). Release builds check that ScriptKeys.dat is in the app.
"""
import base64
import hashlib
import os
import re
from pathlib import Path

folder = Path(os.environ.get("YINGXIA_SCRIPT_KEYS", Path.home() / ".config/yingxia/script-keys"))
destination = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["UNLOCALIZED_RESOURCES_FOLDER_PATH"] / "ScriptKeys.dat"
lines = []
for file in sorted(folder.glob("*.key")) if folder.is_dir() else []:
    key_id = file.stem
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,16}", key_id) or key_id == "dev":
        raise SystemExit(f"Invalid private-script key name: {file.name}")
    try:
        key = base64.b64decode(file.read_text().strip(), validate=True)
    except ValueError:
        key = b""
    if len(key) != 32:
        raise SystemExit(f"Invalid private-script key: {file.name}")
    # ScriptKeys.dat keeps each key XORed with SHA-256("yingxia-script-key|<id>") (PrivateScript.unpack).
    mask = hashlib.sha256(b"yingxia-script-key|" + key_id.encode()).digest()
    lines.append(f"{key_id} {base64.b64encode(bytes(a ^ b for a, b in zip(key, mask))).decode()}")
if not lines:
    # Prevent a previous build's keys surviving when they are removed.
    destination.unlink(missing_ok=True)
    print("warning: No private-script keys; this build can't open .yxpy/.yxjs scripts. See Docs/PRIVATE_SCRIPTS.md.")
else:
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text("\n".join(lines) + "\n")
    destination.chmod(0o600)
    print("Private-script keys embedded: " + ", ".join(line.split()[0] for line in lines))
