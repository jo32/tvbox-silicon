#!/bin/bash
# git clean filter for Sources/TVCore/BundledScriptVault.swift (Docs/PRIVATE_SCRIPTS.md).
# If the working copy is the build-injected real vault, stage the canonical stub (Scripts/vault-stub.swift) instead,
# so the secret key material is never committed to this public repo. Otherwise pass the content through unchanged.
# Enable once per clone with Scripts/setup-git-filters.sh. git runs this from the repo top-level.
# Reads stdin to a temp file and greps the file: avoids $(cat) variable mangling and grep-in-pipe SIGPIPE.
set -eu
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
cat > "$tmp"
if grep -q '=== GENERATED: embedded release script-key vault ===' "$tmp"; then
  cat Scripts/vault-stub.swift
else
  cat "$tmp"
fi
