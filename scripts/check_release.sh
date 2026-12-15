#!/usr/bin/env bash
# Checks a signed release build before it is handed out.
#
# Usage:
#   scripts/check_release.sh <path/to.ipa | path/to/Payload | path/to/WQManager.app> [APP_GROUP]
#
# What it checks, and fails on:
#   1. The repository tests (tests/check_project.py, tests/run_tests.sh) pass.
#      WQM_SKIP_TESTS=1 skips them, with a warning; the build is then not checked
#      against its code, only against its packaging.
#   2. Info.plist of the app and of every extension: bundle identifier, version,
#      build and minimum iOS are those of the project file; the extensions carry
#      the app's version and build (iOS refuses to install them otherwise).
#   3. The entitlements each binary was signed with are exactly those of the
#      repository's .entitlements files: nothing missing (an App Group the sandbox
#      drops leaves the recycle bin, share inbox and backup keys without their
#      container) and nothing added (an application-identifier or keychain group a
#      re-signing tool adds moves the keychain items, and the backup key with them).
#   4. It is not a Debug or timing build: no debug switches, no timing log.
#   5. CHANGELOG.md has a dated section for this version.
#
# APP_GROUP defaults to group.mumu.wqmanager, as in scripts/sign_ldid.sh; pass the
# one the build was signed with when it differs.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INPUT="${1:-}"
GROUP="${2:-group.mumu.wqmanager}"

if [[ -z "$INPUT" ]]; then
  echo "usage: scripts/check_release.sh <ipa|Payload dir|.app> [app group]" >&2
  exit 2
fi
[[ -e "$INPUT" ]] || { echo "not found: $INPUT" >&2; exit 2; }

FAILURES=0
fail() { echo "  FAIL: $*"; FAILURES=$((FAILURES + 1)); }
pass() { echo "  ok: $*"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wqm-check-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------- 1. tests
echo "==> tests"
if [[ "${WQM_SKIP_TESTS:-}" == "1" ]]; then
  echo "  ******************************************************************"
  echo "  WARNING: WQM_SKIP_TESTS=1 — the tests were NOT run."
  echo "  Only the packaging is checked below. Do not publish on this alone."
  echo "  ******************************************************************"
else
  if ( cd "$ROOT" && python3 tests/check_project.py >"$WORK/check_project.log" 2>&1 ); then
    pass "tests/check_project.py"
  else
    tail -20 "$WORK/check_project.log"
    fail "tests/check_project.py (output above)"
  fi
  # Its own output folder, so a run in another worktree is not disturbed.
  if ( cd "$ROOT" && TMPDIR="$WORK/" bash tests/run_tests.sh >"$WORK/run_tests.log" 2>&1 ); then
    pass "tests/run_tests.sh"
  else
    tail -20 "$WORK/run_tests.log"
    fail "tests/run_tests.sh (output above)"
  fi
fi

# ---------------------------------------------------------------- unpack
if [[ -d "$INPUT" && "$INPUT" == *.app ]]; then
  APP="$(cd "$INPUT" && pwd)"
elif [[ -d "$INPUT" ]]; then
  APP="$(/usr/bin/find "$INPUT" -maxdepth 1 -name '*.app' -print -quit)"
else
  ( cd "$WORK" && unzip -q "$(cd "$(dirname "$INPUT")" && pwd)/$(basename "$INPUT")" )
  APP="$(/usr/bin/find "$WORK/Payload" -maxdepth 1 -name '*.app' -print -quit)"
fi
[[ -n "${APP:-}" && -d "$APP" ]] || { echo "no .app inside $INPUT" >&2; exit 1; }

# ---------------------------------------------------------------- project values
PROJECT="$ROOT/WQManager/WQManager.xcodeproj/project.xcproj"
# Every value a setting has in the project file; a release needs one per setting.
project_values() {
  sed -n "s/.*\"$1\": \"\\([^\"]*\\)\".*/\\1/p" "$PROJECT" | sort -u
}
one_value() {
  local values count
  values="$(project_values "$1")"
  count="$(printf '%s\n' "$values" | grep -c . || true)"
  if [[ "$count" != "1" ]]; then
    echo "project.xcproj has $count values for $1: $(echo $values)" >&2
    exit 1
  fi
  printf '%s' "$values"
}
VERSION="$(one_value MARKETING_VERSION)"
BUILD="$(one_value CURRENT_PROJECT_VERSION)"
MINIMUM="$(one_value IPHONEOS_DEPLOYMENT_TARGET)"
# The app's identifier is the shortest; the extensions' extend it.
APP_ID="$(project_values PRODUCT_BUNDLE_IDENTIFIER | awk '{ print length, $0 }' | sort -n | head -1 | cut -d' ' -f2-)"

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null || echo "<missing>"; }
expect() {   # expect <what> <actual> <wanted>
  if [[ "$2" == "$3" ]]; then pass "$1 $2"; else fail "$1 is $2, expected $3"; fi
}

# ---------------------------------------------------------------- 2. Info.plist
echo "==> Info.plist ($(basename "$APP"))"
expect "bundle id" "$(plist "$APP" CFBundleIdentifier)" "$APP_ID"
expect "version" "$(plist "$APP" CFBundleShortVersionString)" "$VERSION"
expect "release revision" "$(plist "$APP" WQMReleaseVersion)" "$VERSION"
expect "build" "$(plist "$APP" CFBundleVersion)" "$BUILD"
expect "minimum iOS" "$(plist "$APP" MinimumOSVersion)" "$MINIMUM"

EXTENSIONS=()
while IFS= read -r -d '' EXT; do EXTENSIONS+=("$EXT"); done \
  < <(/usr/bin/find "$APP/PlugIns" -maxdepth 1 -name '*.appex' -print0 2>/dev/null)
[[ ${#EXTENSIONS[@]} -gt 0 ]] || fail "no extension in PlugIns (the share extension is missing)"
for EXT in "${EXTENSIONS[@]+"${EXTENSIONS[@]}"}"; do
  echo "==> Info.plist ($(basename "$EXT"))"
  EXT_ID="$(plist "$EXT" CFBundleIdentifier)"
  if [[ "$EXT_ID" == "$APP_ID".* ]]; then pass "bundle id $EXT_ID"; else fail "bundle id $EXT_ID is not under $APP_ID"; fi
  expect "version" "$(plist "$EXT" CFBundleShortVersionString)" "$VERSION"
  expect "build" "$(plist "$EXT" CFBundleVersion)" "$BUILD"
  expect "minimum iOS" "$(plist "$EXT" MinimumOSVersion)" "$MINIMUM"
done

# ---------------------------------------------------------------- 3. entitlements
signed_entitlements() {   # the XML a binary was signed with, or nothing
  if command -v ldid >/dev/null && ldid -e "$1" > "$WORK/ldid.plist" 2>/dev/null && grep -q '<plist' "$WORK/ldid.plist"; then
    cat "$WORK/ldid.plist"
  else
    codesign -d --entitlements - --xml "$1" 2>/dev/null || true
  fi
}
check_entitlements() {   # check_entitlements <bundle> <repository .entitlements>
  local bundle="$1" source="$2" name executable
  name="$(basename "$bundle")"
  executable="$bundle/$(plist "$bundle" CFBundleExecutable)"
  echo "==> entitlements ($name)"
  if [[ ! -f "$source" ]]; then fail "no ${source#$ROOT/} in the repository"; return; fi
  signed_entitlements "$executable" > "$WORK/signed.plist"
  if ! grep -q '<plist' "$WORK/signed.plist"; then
    fail "$name is not signed with any entitlements (sign it with scripts/sign_ldid.sh)"
    return
  fi
  sed "s|group\\.mumu\\.wqmanager|$GROUP|g" "$source" > "$WORK/wanted.plist"
  if python3 -I - "$WORK/signed.plist" "$WORK/wanted.plist" <<'PY'
import plistlib, sys
signed = plistlib.load(open(sys.argv[1], 'rb'))
wanted = plistlib.load(open(sys.argv[2], 'rb'))
if signed == wanted:
    sys.exit(0)
for key in sorted(set(signed) | set(wanted)):
    if key not in signed:
        print(f'    missing: {key} = {wanted[key]!r}')
    elif key not in wanted:
        print(f'    added:   {key} = {signed[key]!r}')
    elif signed[key] != wanted[key]:
        print(f'    differs: {key} = {signed[key]!r}, expected {wanted[key]!r}')
sys.exit(1)
PY
  then
    pass "as in ${source#$ROOT/} (App Group $GROUP)"
  else
    fail "$name entitlements differ from ${source#$ROOT/} (listed above)"
  fi
}
check_entitlements "$APP" "$ROOT/WQManager/WQManager/WQManager.entitlements"
for EXT in "${EXTENSIONS[@]+"${EXTENSIONS[@]}"}"; do
  BASE="$(basename "$EXT" .appex)"
  check_entitlements "$EXT" "$ROOT/WQManager/$BASE/$BASE.entitlements"
done

# ---------------------------------------------------------------- 4. build kind
echo "==> build kind"
# The app's code: the executable, and the .debug.dylib Xcode splits it into for Debug.
CODE=("$APP/$(plist "$APP" CFBundleExecutable)")
for DYLIB in "$APP"/*.dylib; do [[ -f "$DYLIB" ]] && CODE+=("$DYLIB"); done
# Debug switches (WQM_UI_*) are compiled only in Debug; the timing writer (WQMPerf.m,
# which logs "perf <line>") only in Debug and timing (WQM_PERF) builds.
# Into a file first: under pipefail, grep -q ending the pipe early would fail it.
strings -a "${CODE[@]}" > "$WORK/strings.txt"
if grep -q 'WQM_UI_' "$WORK/strings.txt"; then fail "debug switches (WQM_UI_*) are in the binary: a Debug build"; else pass "no debug switches"; fi
if grep -qx 'perf %@' "$WORK/strings.txt"; then fail "the timing code is in the binary: a Debug or WQM_PERF build"; else pass "no timing code"; fi

# ---------------------------------------------------------------- 5. changelog
echo "==> CHANGELOG.md"
if grep -Eq "^## \[$(printf '%s' "$VERSION" | sed 's/\./\\./g')\] — [0-9]{4}-[0-9]{2}-[0-9]{2}" "$ROOT/CHANGELOG.md"; then
  pass "dated section for $VERSION"
else
  fail "no dated section '## [$VERSION] — YYYY-MM-DD'"
fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "==> $FAILURES check(s) failed: do not publish this build"
  exit 1
fi
echo "==> all checks passed: $(basename "$APP") $VERSION ($BUILD)"
