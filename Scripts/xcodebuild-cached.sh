#!/bin/bash
# xcodebuild for development builds, with one compile cache shared by every worktree on this Mac. Takes the same
# arguments as xcodebuild. Each worktree keeps its own DerivedData (only one build may write to it at a time), but a
# new one gets what another worktree already compiled from the cache, which many builds can use at once.
#
# The cache key contains file paths, so prefix mapping replaces the worktree's folder with /^wt. Without it the same
# source in another worktree is a miss. Needs Xcode 27.
#
# Debug info has the mapped paths too. For breakpoints and source in lldb, run this in the worktree's root:
#   settings set target.source-map /^wt <worktree root>
#
# COMPILE_CACHE=0 builds without the cache. COMPILE_CACHE_DIR moves it (it is safe to delete when nothing is building).
# Xcode drops old entries once it passes COMPILE_CACHE_LIMIT (40G).
# Don't use this for release or TestFlight builds: those compile everything themselves.
set -euo pipefail
if [[ "${COMPILE_CACHE:-1}" == 0 ]]; then exec xcodebuild "$@"; fi

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cache="${COMPILE_CACHE_DIR:-$HOME/Library/Caches/tvbox-compile-cache}"
mkdir -p "$cache"
mappings="$root=/^wt"
# DerivedData folders have different names (Verify-ios, Device-ios...), so the folder gets its own prefix.
previous=
for argument in "$@"; do
  if [[ "$previous" == -derivedDataPath ]]; then
    mkdir -p "$argument"
    mappings="$(cd "$argument" && pwd -P)=/^dd $mappings"
  fi
  previous="$argument"
done
exec xcodebuild "$@" \
  COMPILATION_CACHE_ENABLE_CACHING=YES \
  COMPILATION_CACHE_CAS_PATH="$cache" \
  COMPILATION_CACHE_LIMIT_SIZE="${COMPILE_CACHE_LIMIT:-40G}" \
  SWIFT_ENABLE_PREFIX_MAPPING=YES SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
  CLANG_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
  SWIFT_OTHER_PREFIX_MAPPINGS="$mappings" CLANG_OTHER_PREFIX_MAPPINGS="$mappings" \
  COMPILER_INDEX_STORE_ENABLE=NO INDEX_ENABLE_DATA_STORE=NO
