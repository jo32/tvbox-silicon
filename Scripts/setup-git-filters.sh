#!/bin/bash
# One-time per clone: enable the clean filter that keeps the build-injected private-script key vault
# (Sources/TVCore/BundledScriptVault.swift) out of this public repo. See Docs/PRIVATE_SCRIPTS.md.
set -euo pipefail
cd "$(dirname "$0")/.."
git config filter.scriptvault.clean "$PWD/Scripts/vault-clean.sh"
git config filter.scriptvault.smudge cat
git config filter.scriptvault.required false
echo "git clean filter 'scriptvault' enabled for this clone."
