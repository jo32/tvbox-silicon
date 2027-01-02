#!/usr/bin/env python3
"""Check translation completeness, format arguments, and static Swift keys."""
import collections
import json
import pathlib
import re

root = pathlib.Path(__file__).resolve().parents[1]
languages = ("en", "zh-Hans", "zh-Hant", "ja", "ko")
entry = re.compile(r'^("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");$', re.M)
formats = re.compile(r'%(?:\d+\$)?(?:ll)?[@du]')
def arguments(text):
    # Positional placeholders may reorder arguments in a translation.
    result = []
    for index, token in enumerate(formats.findall(text), 1):
        match = re.fullmatch(r"%(?:(\d+)\$)?((?:ll)?[@du])", token)
        result.append((int(match[1]) if match[1] else index, match[2]))
    return collections.Counter(result)

tables = {}
for language in languages:
    path = root / "Sources/TVCore/Resources" / f"{language}.lproj/Localizable.strings"
    rows = [(json.loads(k), json.loads(v)) for k, v in entry.findall(path.read_text())]
    assert len(rows) == len(dict(rows)), f"Duplicate keys: {language}"
    tables[language] = dict(rows)
source = tables["en"]
# Context-specific lookup keys intentionally differ from their visible English labels.
english_labels = {"Visual Preview": "Preview", "Cover Picture": "Cover", "Recently Read by Them": "Recently Read", "Episodes Watched": "Episodes",
                  "Filter Type": "Type", "Filter Genre": "Genre", "Catalog Series": "TV Shows",
                  "Chinese Script": "Script", "Original Text": "Original", "Following Show": "Following",
                  "Following Calendar": "My Shows", "Episode %@ / %@": "Ep %@ of %@", "Unfollowed Show": "Unfollowed",
                  "New episodes show up in Following Calendar": "New episodes show up in My Shows",
                  "Pull request: merged": "Merged", "Pull request: easy": "Easy change",
                  "On Sale Soon": "Coming Soon", "Feedback status: closed": "Closed", "Feedback status: open": "Open",
                  "Pro until %@": "Until %@", "Studio (Player Style)": "Studio",
                  "Lyrics Light": "Light", "Lyrics Medium": "Medium", "Minimal (Menu Bar)": "Minimal"}
for language, table in tables.items():
    assert table.keys() == source.keys(), f"Mismatched keys: {language}"
    for key, value in table.items():
        assert value.strip(), f"Empty translation: {language} {key}"
        assert arguments(key) == arguments(value), f"Format mismatch: {language} {key}"
        if language == "en":
            assert value == english_labels.get(key, key), f"English source drift: {key}"
# App's and TVCore's subfolders too (App/Agent, Sources/TVCore/Agent): a key used only there
# was checked against nothing. TVCore is named folder by folder, not rglobbed, so the script
# assets under it (Sources/TVCore/ScriptAssets) stay out.
for paths in ((root / "App").rglob("*.swift"), (root / "Sources/TVCore").glob("*.swift"),
              (root / "Sources/TVCore/Agent").glob("*.swift")):
    for path in paths:
        for literal in re.findall(r'L10n.text\(("(?:[^"\\]|\\.)*")', path.read_text()):
            # Swift spells Unicode escapes as \u{201C}; normalize them before JSON decodes the quoted literal.
            literal = re.sub(r'\\u\{([0-9a-fA-F]+)\}', lambda match: json.dumps(chr(int(match[1], 16)))[1:-1], literal)
            key = json.loads(literal)
            assert key in source, f"Missing localization: {path.name}: {key}"
# The widgets' own table (Widgets/Resources, Docs/widgets.md): same languages and checks, every key used and none missing.
widget_tables = {}
for language in languages:
    path = root / "Widgets/Resources" / f"{language}.lproj/Widgets.strings"
    rows = [(json.loads(k), json.loads(v)) for k, v in entry.findall(path.read_text())]
    assert len(rows) == len(dict(rows)), f"Duplicate widget keys: {language}"
    widget_tables[language] = dict(rows)
widget_source = widget_tables["en"]
for language, table in widget_tables.items():
    assert table.keys() == widget_source.keys(), f"Mismatched widget keys: {language}"
    for key, value in table.items():
        assert value.strip(), f"Empty widget translation: {language} {key}"
        assert arguments(key) == arguments(value), f"Widget format mismatch: {language} {key}"
        if language == "en":
            assert value == key, f"English widget source drift: {key}"
widget_keys = set()
for path in [*(root / "Widgets").rglob("*.swift"), *(root / "App").glob("Widget*.swift")]:
    text = path.read_text()
    literals = re.findall(r'strings\.text\(("(?:[^"\\]|\\.)*")', text)
    literals += re.findall(r'LocalizedStringResource\(("(?:[^"\\]|\\.)*"), table: "Widgets"', text)
    for literal in literals:
        key = json.loads(literal)
        assert key in widget_source, f"Missing widget localization: {path.name}: {key}"
        widget_keys.add(key)
unused = sorted(set(widget_source) - widget_keys)
assert not unused, f"Unused widget keys: {unused}"
print(f"Verified {len(source)} keys in {len(languages)} languages, including format arguments and Swift references.")
# The app's own InfoPlist table (App/Resources): the permission prompts. Its keys are Info.plist
# keys, not English labels, so there is no English-drift check; the languages must agree on the
# keys, none may be empty, and format arguments must match.
info_tables = {}
for language in languages:
    path = root / "App/Resources" / f"{language}.lproj/InfoPlist.strings"
    rows = [(json.loads(k), json.loads(v)) for k, v in entry.findall(path.read_text())]
    assert len(rows) == len(dict(rows)), f"Duplicate InfoPlist keys: {language}"
    info_tables[language] = dict(rows)
info_source = info_tables["en"]
for language, table in info_tables.items():
    assert table.keys() == info_source.keys(), f"Mismatched InfoPlist keys: {language}"
    for key, value in table.items():
        assert value.strip(), f"Empty InfoPlist translation: {language} {key}"
        assert arguments(info_source[key]) == arguments(value), f"InfoPlist format mismatch: {language} {key}"
print(f"Verified {len(info_source)} InfoPlist keys in {len(languages)} languages.")
print(f"Verified {len(widget_source)} widget keys in {len(languages)} languages.")
