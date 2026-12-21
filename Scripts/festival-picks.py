#!/usr/bin/env python3
"""Looks holiday picks up on TMDB (through the app's TMDB Worker) for website/public/festivals.json.

Usage: Scripts/festival-picks.py <list> > picks.json
Each line of <list> is `English title|year|movie or tv`. Prints the picks as festivals.json takes them: TMDB ID, names
in en, zh-Hans, zh-Hant, ja and ko, year, poster and backdrop. Check the names: TMDB has no Chinese name for some
titles and falls back to English.
"""
import json
import sys
import urllib.parse
import urllib.request

SEARCH = "https://yingxia-tmdb.getmegaportal.com/v1/search"
LANGUAGES = {"en": "en-US", "zh-Hans": "zh-CN", "zh-Hant": "zh-TW", "ja": "ja-JP", "ko": "ko-KR"}


def search(query, language):
    url = SEARCH + "?" + urllib.parse.urlencode({"q": query, "language": language})
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "Yingxia-festival-picks"}), timeout=30) as response:
        return json.load(response)


picks = []
for line in open(sys.argv[1], encoding="utf-8"):
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    query, year, kind = [part.strip() for part in line.split("|")]
    year = int(year)
    hits = [hit for hit in search(query, "en-US") if hit["mediaType"] == kind and hit.get("year") in (year - 1, year, year + 1)]
    if not hits:
        print(f"not found: {query} ({year})", file=sys.stderr)
        continue
    hit = hits[0]
    names = {}
    for key, language in LANGUAGES.items():
        same = [other for other in search(query, language) if other["id"] == hit["id"] and other["mediaType"] == kind]
        names[key] = same[0]["name"] if same else hit["name"]
    pick = {"tmdb": hit["id"], "type": kind, "title": names, "year": hit.get("year")}
    for field in ("poster", "backdrop"):
        if hit.get(field):
            pick[field] = hit[field]
    picks.append(pick)
    print(f"{hit['id']}: {names['en']} / {names['zh-Hans']}", file=sys.stderr)
json.dump(picks, sys.stdout, ensure_ascii=False, indent=2)
print()
