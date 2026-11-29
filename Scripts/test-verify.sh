#!/bin/bash
# Exercise verify.sh orchestration without invoking Apple toolchains or modifying their caches.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/tvbox-verify-test.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Scripts" "$work/bin"
cp "$root/Scripts/verify.sh" "$work/Scripts/verify.sh"
for name in build-apple-ffmpeg build-apple-libass test-apple-runtime-bridge check-java-host test-java-host; do
  printf '#!/bin/bash\nprintf "%%s\\n" "%s" >> "$TEST_STATE/events"\n' "$name" > "$work/Scripts/$name.sh"
done
cat > "$work/bin/xcodebuild" <<'MOCK'
#!/bin/bash
set -euo pipefail
phase=build
scheme=
derived=
automatic=1
while (( $# )); do
  case "$1" in
    -resolvePackageDependencies) phase=resolve ;;
    -scheme) shift; scheme=$1 ;;
    -derivedDataPath) shift; derived=$1 ;;
    -disableAutomaticPackageResolution) automatic=0 ;;
  esac
  shift
done
[[ -n "$scheme" && -n "$derived" ]]
if [[ "$phase" == resolve ]]; then
  # A second simultaneous resolver is the original cold-cache failure.
  mkdir "$TEST_STATE/resolving"
  printf 'resolve %s %s\n' "$scheme" "$derived" >> "$TEST_STATE/events"
  if [[ "$scheme" == "${FAIL_RESOLVE:-}" ]]; then exit 42; fi
  sleep 0.02
  printf '%s\n' "$derived" > "$TEST_STATE/resolved-$scheme"
  rmdir "$TEST_STATE/resolving"
else
  [[ ! -d "$TEST_STATE/resolving" && "$automatic" == 0 ]]
  for platform in macOS iOS tvOS; do [[ -f "$TEST_STATE/resolved-TVBox-$platform" ]]; done
  [[ "$(< "$TEST_STATE/resolved-$scheme")" == "$derived" ]]
  touch "$TEST_STATE/started-$scheme"
  # Require all three builds to start together: accidentally serializing builds must fail.
  for (( attempt = 0; attempt < 200; attempt++ )); do
    if [[ -f "$TEST_STATE/started-TVBox-macOS" && -f "$TEST_STATE/started-TVBox-iOS" && -f "$TEST_STATE/started-TVBox-tvOS" ]]; then break; fi
    sleep 0.02
  done
  [[ -f "$TEST_STATE/started-TVBox-macOS" && -f "$TEST_STATE/started-TVBox-iOS" && -f "$TEST_STATE/started-TVBox-tvOS" ]]
  if [[ "$scheme" == "${FAIL_BUILD:-}" ]]; then echo ': error: injected build failure'; exit 43; fi
  touch "$TEST_STATE/finished-$scheme"
  printf 'build %s\n' "$scheme" >> "$TEST_STATE/events"
fi
MOCK
cat > "$work/bin/swift" <<'MOCK'
#!/bin/bash
set -euo pipefail
[[ "$*" == 'test --no-parallel' ]]
for platform in macOS iOS tvOS; do [[ -f "$TEST_STATE/finished-TVBox-$platform" ]]; done
printf 'swift\n' >> "$TEST_STATE/events"
MOCK
chmod +x "$work/bin/"* "$work/Scripts/"*.sh
export PATH="$work/bin:$PATH"
run_case() {
  local name=$1 resolve=$2 build=$3 expected=$4 status=0
  export TEST_STATE="$work/$name" FAIL_RESOLVE="$resolve" FAIL_BUILD="$build"
  mkdir -p "$TEST_STATE"
  (cd "$work" && VERIFY_SLOT=test bash Scripts/verify.sh) > "$TEST_STATE/output" 2>&1 || status=$?
  if [[ "$status" != "$expected" ]]; then cat "$TEST_STATE/output"; echo "$name: unexpected exit $status"; exit 1; fi
  if [[ "$expected" == 0 ]]; then
    [[ $(grep -c '^resolve ' "$TEST_STATE/events") == 3 ]]
    [[ $(grep -c '^build ' "$TEST_STATE/events") == 3 ]]
    grep -q '^swift$' "$TEST_STATE/events"
    [[ "$(tail -1 "$TEST_STATE/events")" == test-java-host ]]
  else
    if grep -Eq '^(swift|test-apple-runtime-bridge|check-java-host|test-java-host)$' "$TEST_STATE/events"; then
      echo "$name: downstream checks ran after a failure"; exit 1
    fi
    if [[ -n "$resolve" ]] && grep -q '^build ' "$TEST_STATE/events"; then
      echo "$name: builds ran after package resolution failed"; exit 1
    fi
  fi
  echo "$name passed"
}
run_case success '' '' 0
run_case resolution-failure TVBox-iOS '' 1
run_case build-failure '' TVBox-iOS 1
