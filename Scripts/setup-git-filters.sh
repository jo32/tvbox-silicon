#!/bin/bash
# Enable the clean filter that keeps the build-injected private-script key vault
# (Sources/TVCore/BundledScriptVault.swift) out of this public repo. See Docs/PRIVATE_SCRIPTS.md.
# Scripts/generate-script-vault.sh runs this itself before it writes a real vault; it is safe to run again.
# The path is relative (git runs filters from each worktree's top), so it works in every worktree, and the filter is
# required: if it can't run, git refuses to stage the file instead of staging the real key.
set -euo pipefail
cd "$(dirname "$0")/.."
git config filter.scriptvault.clean 'Scripts/vault-clean.sh'
git config filter.scriptvault.smudge cat
git config filter.scriptvault.required true
echo "git clean filter 'scriptvault' enabled."
