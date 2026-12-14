#!/bin/bash
# Inject the release private-script key vault (Docs/PRIVATE_SCRIPTS.md) as a GIT-IGNORED file,
# Sources/TVCore/BundledScriptVault.generated.swift, before a release/device build.
#
# The generator and the secret pepper live in the PRIVATE yingxia-accounts repo, NOT here, so the release key is
# never exposed in this public repo, and the generated file is git-ignored so it can never be committed. Run this
# before `xcodebuild` in every build that should open private scripts (release packaging, on-device builds).
# Without the private material (contributors, CI) it writes nothing, and that build simply can't open
# release-sealed scripts -- same as before these keys existed.
#
# Usage:
#   generate-script-vault.sh            inject the real vault if the private material is available, else remove it
#   generate-script-vault.sh --check    exit 0 and print REAL if the injected vault is present, else exit 1 / STUB
#   generate-script-vault.sh --stub     remove any injected vault (leaves only the committed empty stub)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VAULT="$ROOT/Sources/TVCore/BundledScriptVault.generated.swift"
MARKER='=== GENERATED: embedded release script-key vault ==='
mode="${1:-generate}"

is_real() { [ -f "$VAULT" ] && grep -q "$MARKER" "$VAULT" 2>/dev/null; }
remove_vault() { rm -f "$VAULT"; }

if [ "$mode" = "--check" ]; then
  if is_real; then echo REAL; exit 0; else echo STUB; exit 1; fi
fi
if [ "$mode" = "--stub" ]; then remove_vault; echo "script vault: none (removed)"; exit 0; fi

# Locate the private generator (yingxia-accounts). Override with YINGXIA_ACCOUNTS / YINGXIA_SCRIPT_KEYS.
ACC="${YINGXIA_ACCOUNTS:-}"
if [ -z "$ACC" ]; then
  MAIN="$(git -C "$ROOT" worktree list --porcelain 2>/dev/null | awk 'NR==1{print $2}')"
  for c in "$ROOT/build/yingxia-accounts" "$MAIN/build/yingxia-accounts" "$HOME/Projects/yingxia-accounts"; do
    [ -f "$c/keys/generate-script-vault.mjs" ] && ACC="$c" && break
  done
fi
KEYS="${YINGXIA_SCRIPT_KEYS:-$HOME/.config/yingxia/script-keys}"
# The pepper is a secret kept raw on the release Mac (like the keys), NOT in any repo. The generator creates it on
# first run; back it up (encrypted) into yingxia-accounts with keys/backup-script-keys.sh.
PEPPER="${YINGXIA_SCRIPT_PEPPER:-$HOME/.config/yingxia/script-pepper.key}"
NODE="$(command -v node || echo "$HOME/.local/node/bin/node")"

if [ -n "$ACC" ] && [ -f "$ACC/keys/generate-script-vault.mjs" ] && ls "$KEYS"/*.key >/dev/null 2>&1 && { [ -x "$NODE" ] || [ -f "$NODE" ]; }; then
  "$NODE" "$ACC/keys/generate-script-vault.mjs" --keys "$KEYS" --pepper "$PEPPER" --out "$VAULT"
  if is_real; then
    echo "script vault: embedded $(ls "$KEYS"/*.key 2>/dev/null | grep -v '/dev.key$' | wc -l | tr -d ' ') key(s)"
  else
    echo "error: generator did not produce a real vault" >&2; exit 1
  fi
else
  remove_vault
  echo "script vault: none (no private material found; this build won't open release private scripts)"
fi
