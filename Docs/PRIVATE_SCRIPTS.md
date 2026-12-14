# Private scripts (`.yxpy`, `.yxjs`)

A private script is a Python or JavaScript TVBox source encrypted so that only Yingxia opens it. Other players, and
people reading the file, see a line of letters and numbers. Authors encrypt with a public key, which anyone may have;
only Yingxia builds hold the private key that opens the scripts.

## For source authors

1. Write and test the source as usual (`yingxia run`, `yingxia check`, or the app).
2. Encrypt it:

   ```sh
   yingxia encrypt my_source.py        # writes my_source.yxpy
   yingxia encrypt spider.js           # writes spider.yxjs
   ```

   Without the CLI: `pip install cryptography`, then
   `python3 Tools/private-scripts/yingxia-encrypt.py my_source.py`.

   Without a computer: in the app on iPhone, iPad or Mac, open Sources › Add a Source › **Encrypt a Script**
   (shown once a subscription is added), choose the `.py` or `.js` file, then Share it or save it (Save to Files on
   iPhone and iPad, Save… on the Mac). It makes the same file as `yingxia encrypt`, sealed to `k1`, and adds
   nothing to your library. Apple TV has no files to choose, so it has no such page.

   For a whole subscription, `yingxia encrypt --subscription tvbox.json` does the work in one pass: it seals each
   Python or JavaScript source (local files and remote script addresses), writes the encrypted files, and writes
   `tvbox.private.json` with every source's `api` changed to the matching `.yxpy`/`.yxjs`. Native, JAR, CatPaw,
   Venera and already-private sources are left as they are. Use `-o` and `--out-dir` to choose where the new
   subscription and scripts go.
3. Point the source's `api` at the new file. Nothing else changes: `ext`, `key`, `name` and the rest stay as they
   were. A short link with no file name works too: the app recognizes a private script by its content.

   ```json
   { "key": "my_source", "name": "My Source", "type": 3, "api": "https://example.com/my_source.yxpy", "ext": "" }
   ```

4. Keep the original file. A private script can't be turned back into it, by you or by anyone else's tools.

What works: Python spiders (`base.spider`) and JavaScript spiders, on every platform the app runs them (Mac, iPhone,
iPad, Apple TV), with everything a plain script has (`ENV`, sign-ins, local storage, the proxy). What doesn't:

- Only the source file itself is private. Modules it imports by address (other `.py` or `.js` files) load as
  plain files; put what must stay private in the one file.
- CatPaw bundles and JAR spiders can't be private scripts.
- The CLI can't run private scripts (it has no private key). Test the plain file, then encrypt.
- `--key dev` makes scripts that open only in debug builds of the app, for testing. Its private key is public.

## How private it is

Private scripts stop people copying a source into other players and reading it in a text editor or a browser. They
can't stop someone determined: the app has to hold the key that opens them, and anyone who takes the app apart can
find it. Every player that offers encrypted sources has the same limit. Don't put anything in a source that would do
harm if it were read: passwords, your own accounts' cookies, private servers.

The app never keeps an opened script on disk: caches keep the encrypted file; iOS and tvOS pass the source to Python
in memory; on the Mac the host deletes the session's copy as it reads it. Python caches no bytecode for it, and
error reports carry line numbers but no lines of it.

## Format

One line of ASCII text (line breaks and a leading byte order mark are ignored):

```
YXS1.<language>.<key id>.<payload>
```

- `YXS1`: format version 1.
- `<language>`: `py` or `js`.
- `<key id>`: 1–16 characters of `A-Z a-z 0-9 _ -`; the key the script was sealed to (`k1` for releases, `dev` for
  debug builds).
- `<payload>`: base64url (padding optional) of
  `ephemeral public key (32 bytes) | nonce (12) | ciphertext | tag (16)`.

Sealing, for a recipient X25519 public key `R`:

1. Make an ephemeral X25519 key pair `(e, E)`; `secret = X25519(e, R)`.
2. `key = HKDF-SHA256(secret, salt = E | R, info = "yingxia-script-v1", 32 bytes)`.
3. `plaintext = zlib(UTF-8 source)` (RFC 1950, with its header).
4. `ciphertext | tag = ChaCha20-Poly1305(key, nonce, plaintext, associated data = "YXS1.<language>.<key id>")`.

Opening reverses it with the private key of `R`; a changed header or payload fails the tag check.

Public keys (base64 of the raw 32 bytes):

| key id | public key | opens in |
| --- | --- | --- |
| `k1` | `H7TNnYRRXL16DbUgifM7N8lKE/kDZd4sGMuZljdMhnw=` | Yingxia releases and TestFlight builds |
| `dev` | `faWU5dd+mmOvd8Rs7AvL8pAJeNO8OCojGvZR6XW7UGY=` | debug builds (private key `uMtYJqOdl1Csrau3GJ+Gtb19UTvqhLwDIKEMmFMT2FI=`) |

Implementations: `Tools/yingxia-cli/src/private-script.mjs` (Node, seals and opens), `Tools/private-scripts/
yingxia-encrypt.py` (Python, seals), `Sources/TVCore/PrivateScript.swift` (the app, opens, and seals for Encrypt a
Script, always to `k1`; `App/PrivateScriptMaker.swift` is the page).

## For maintainers

- Release keys live on the release Mac as `~/.config/yingxia/script-keys/<key id>.key` (base64 of the raw private
  key, mode 600). They are **not** part of this (public) repository. Before each release/device build,
  `Scripts/generate-script-vault.sh` runs the private generator in the `yingxia-accounts` repo
  (`keys/generate-script-vault.mjs`), which writes `Sources/TVCore/BundledScriptVault.generated.swift` with each key
  sealed (ChaCha20-Poly1305) under a secret 32-byte pepper (`~/.config/yingxia/script-pepper.key`), the pepper split
  and masked across byte arrays and the masks randomised every build. There is no named key resource in the app
  bundle; the sealed bytes end up in `__const`. The injected vault is an `@objc` class the app finds by name at
  runtime, so no tracked source refers to it. A plain checkout has no generated file and compiles only the committed
  empty stub (`BundledScriptVault.swift`), opening just `dev` scripts in debug builds.
  `Scripts/package-mac-release.sh` and `Scripts/testflight-upload.sh` run the generator and then stop the build if
  no real vault was produced.
- **The generated vault is git-ignored and can never be committed.** `BundledScriptVault.generated.swift` is listed
  in `.gitignore`, so the key never enters the public repo and `git status` stays clean on the release Mac. A
  pre-build phase on the three app targets fails any **Release** build whose vault is missing
  (`Scripts/generate-script-vault.sh --check`), so a release can never silently ship without the key. The pepper and
  the generator live only in the private `yingxia-accounts` repo.
- Any build off the release Mac (contributors, CI, `build/release-apple`) must run `Scripts/generate-script-vault.sh`
  before `xcodebuild` to open release scripts; without the private material it builds fine but opens only `dev`.
- What this buys: the key is no longer a findable constant or a named resource, so it can't be pulled from the IPA
  with a plain search + a known transform. It is **not** unbreakable — the app must reconstruct the key to decrypt,
  so a debugger on a jailbroken device can still recover it. For a key that never ships, open scripts server-side.
- A passphrase-encrypted backup of the release keys **and** the pepper is kept in the private `yingxia-accounts`
  repo: `keys/backup-script-keys.sh` writes it, `keys/restore-script-keys.sh` restores the keys to
  `~/.config/yingxia/script-keys/` and the pepper to `~/.config/yingxia/script-pepper.key`.
- If a key leaks: make `k2`, add its public half to the CLI, the Python tool and this page, and ship builds with both.
  Old scripts keep opening; new ones use `k2`.
