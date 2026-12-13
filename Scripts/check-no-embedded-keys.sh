#!/bin/bash
# Fail if a real private-script key vault was committed. The real vault is build-injected and must never land in
# this public repo (Docs/PRIVATE_SCRIPTS.md); the committed file must be the stub.
set -eu
cd "$(dirname "$0")/.."
blob="$(git show HEAD:Sources/TVCore/BundledScriptVault.swift 2>/dev/null || true)"
case "$blob" in
  *"=== GENERATED: embedded release script-key vault ==="*)
    echo "error: a real private-script key vault is committed (Docs/PRIVATE_SCRIPTS.md); run Scripts/setup-git-filters.sh" >&2
    exit 1 ;;
esac
echo "ok: committed script vault is the stub"
