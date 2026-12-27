#!/usr/bin/env python3
"""How many want what the store doesn't sell yet ("I Want One", App/StoreView.swift), counted once per install.

Usage: Scripts/store-wishes.py
"""
import collections
import json
import pathlib
import subprocess

root = pathlib.Path(__file__).resolve().parents[1]
wrangler = next((path for path in (root / "website/node_modules/.bin/wrangler", root / "../../website/node_modules/.bin/wrangler") if path.exists()), "wrangler")
query = "SELECT item, platform, country, COUNT(*) AS n, SUM(created > unixepoch() - 86400) AS today FROM wishes GROUP BY item, platform, country"
out = subprocess.run([wrangler, "d1", "execute", "yingxia-reports", "--remote", "--json", "--command", query],
                     cwd=root / "Services/error-reports", capture_output=True, text=True)
if out.returncode:
    raise SystemExit(out.stderr or out.stdout)
rows = json.loads(out.stdout)[0]["results"]
if not rows:
    print("No wishes yet.")
for item in sorted({row["item"] for row in rows}, reverse=True):
    mine = [row for row in rows if row["item"] == item]
    print(f"{ {'shirt': 'T-shirt', 'bundle': 'T-shirt + Pro'}.get(item, item)}: {sum(row['n'] for row in mine)} ({sum(row['today'] for row in mine)} in the last 24 hours)")
    for field in ("country", "platform"):
        counts = collections.Counter()
        for row in mine:
            counts[row[field]] += row["n"]
        print("  " + ", ".join(f"{name} {count}" for name, count in counts.most_common(12)))
