---
name: yingxia-private-scripts
description: Encrypt a TVBox Python or JavaScript source into a Yingxia private script (.yxpy, .yxjs) that only the Yingxia app can open, and point a subscription at it. Use when someone wants to protect, hide, encrypt or obfuscate their source (加密、私有脚本、防止被复制) for Yingxia, or asks what a file starting with "YXS1." is.
---

# Yingxia private scripts

A private script is a `.py` or `.js` TVBox source encrypted so that only Yingxia opens it: `name.py` becomes
`name.yxpy`, `name.js` becomes `name.yxjs`. Other players and people reading the file see only letters and numbers.
The format and its limits are in [Docs/PRIVATE_SCRIPTS.md](../../../Docs/PRIVATE_SCRIPTS.md).

You need a shell on the person's computer. If you have none, say so, and point them to the app's own Encrypt a Script
(step 2) or an agent that has one.

## 1. Make sure the source works first

The CLI can't run private scripts, so test the plain file before encrypting it (the `yingxia-cli` skill covers this):

```sh
yingxia check ./tvbox.json --site my_source
```

## 2. Encrypt

With the Yingxia CLI (`yingxia --version`; install or update it as the `yingxia-cli` skill says):

```sh
yingxia encrypt my_source.py            # writes my_source.yxpy next to it
yingxia encrypt a.py b.js               # several at once
yingxia encrypt spider.js -o out/spider.yxjs
yingxia encrypt --check my_source.yxpy  # what a private script holds: language and key
```

If `yingxia encrypt` is an unknown command, run `yingxia update`. Without the CLI, use the standalone tool (Python 3
with the `cryptography` package):

```sh
python3 -m pip install cryptography
curl -fsSLO https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/private-scripts/yingxia-encrypt.py
python3 yingxia-encrypt.py my_source.py
```

On Windows use PowerShell: `Invoke-WebRequest <url> -OutFile yingxia-encrypt.py`, then `python yingxia-encrypt.py ...`.

Don't pass `--key dev` for files people will use: `dev` scripts open only in debug builds of the app.

No computer, or no shell for you? The app encrypts too, on iPhone, iPad and Mac: Sources › Add a Source › **Encrypt a
Script** (shown once a subscription is added), choose the `.py` or `.js` file, then Share or save the `.yxpy` /
`.yxjs`. It makes the same file as `yingxia encrypt` (key `k1`). Not on Apple TV.

## 3. Use it in the subscription

Upload the `.yxpy` / `.yxjs` where the plain file was, and change only the source's `api` to the new address:

```json
{ "key": "my_source", "name": "My Source", "type": 3, "api": "https://example.com/my_source.yxpy", "ext": "" }
```

Then remove the plain file from the public server, or it can still be copied. Tell the person to **keep the
original file somewhere safe**: a private script can't be turned back into it, and every later change means editing
the original and encrypting again.

## 4. Tell them the limits

- Only Yingxia opens private scripts, and only versions that support them; in older versions the source fails.
- It stops copying and casual reading, not a determined reverse engineer: the app has to contain the key. Nothing
  secret (passwords, their own cookies, private servers) belongs in a source, encrypted or not.
- Only the one file is private. Modules it imports by address load as plain files, so keep private code in it.
- CatPaw bundles and JAR spiders can't be private scripts.

## 5. When something goes wrong

- "This is a Yingxia private script: only the Yingxia app opens it": the CLI, another player or an old app tried to
  run it. Test the original file instead.
- "can't be opened by this version of Yingxia": the app is too old for the script's key; update the app.
- "damaged, or was changed after it was encrypted": the file was edited, cut short or re-encoded on upload (some
  hosts add HTML or change line endings in a way that breaks it). Upload the `.yxpy`/`.yxjs` again as plain text and
  check with `yingxia encrypt --check`.
