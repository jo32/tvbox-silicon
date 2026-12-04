# Releasing the Yingxia CLI

Releases are GitHub Releases of jo32/tvbox-silicon with tags `cli-v<version>`, separate from the app's releases.

1. Bump `version` in `Tools/yingxia-cli/package.json` and add `release-notes/<version>.md`. Merge to `main`.
2. Tag and push: `git tag cli-v<version> origin/main && git push origin cli-v<version>`.
3. `.github/workflows/yingxia-cli.yml` builds host.jar once, then one bundle per platform on its own runner
   (macOS arm64 and x64 under Rosetta, Linux x64 and arm64, Windows x64). Each bundle passes the smoke test
   (`scripts/smoke.sh`: doctor, a JavaScript and a Python source checked as Mac and as iPhone) before the
   release job publishes the archives, `SHA256SUMS.txt`, `install.sh` and `install.ps1`.
4. On the release Mac, sign and notarize the macOS archives and replace them:
   `Tools/yingxia-cli/scripts/sign-macos.sh <version> --identity <Developer ID sha1> --notary-key <AuthKey.p8> --notary-key-id <id> --notary-issuer <uuid>`
   The installer downloads with curl, which sets no quarantine flag, so unsigned archives also run; the signature
   matters for archives downloaded in a browser.
5. Check: `curl -fsSL https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.sh | sh`
   on a Mac, then `yingxia doctor`.

The hosts in a bundle are the app's at the tagged commit (`manifest.json` records the app version and commit), so
release the CLI after app changes to `Runtime/`, `Vendor/QuickJS` or `Sources/TVCore/ScriptAssets`.
