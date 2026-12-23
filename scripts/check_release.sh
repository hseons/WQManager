#!/usr/bin/env bash
# Checks a signed release build before it is handed out.
#
# Usage:
#   scripts/check_release.sh <path/to.ipa | path/to/Payload | path/to/App.app> [APP_GROUP]
#
# The project builds two apps, WQManager and HD Manager. Which one this is comes
# from the app's bundle identifier; every value below is then that app's own
# (its target and its extension's target), never the other app's.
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
#      HD Manager is the one exception: siriactionsd accepts hotd0g's caller only
#      with an application-identifier of the form <team>.<bundle id>, so
#      scripts/sign_hdmanager_ldid.sh has always signed it with
#      application-identifier, team-identifier and get-task-allow (and its
#      keychain items live under that identifier). Those three are accepted for
#      it, and only with the values that script writes: <team>.<this bundle's
#      identifier>, <team>, false.
#   4. It is not a Debug or timing build: no debug switches, no timing log.
#   5. The app's changelog (CHANGELOG.md; docs/hd/CHANGELOG.md for HD Manager)
#      has a dated section for this version.
#
# APP_GROUP defaults to the group in the app's .entitlements file
# (group.mumu.wqmanager, or group.mumu.wqmanager.hotd0g for HD Manager); pass the
# one the build was signed with when it differs.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INPUT="${1:-}"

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
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist" 2>/dev/null || echo "<missing>"; }
# The application target with this bundle identifier, and the extension targets it
# depends on: one "key<TAB>value" line per setting, one "extension" line per extension.
if ! python3 -I - "$PROJECT" "$(plist "$APP" CFBundleIdentifier)" > "$WORK/project.tsv" <<'PY'
import json, re, sys
text = open(sys.argv[1], encoding='utf-8').read()
project = json.loads(re.sub(r',\s*(?=[}\]])', '', text))
targets = {target['name']: target for target in project['targets']}
apps = [t for t in targets.values() if t.get('product-type') == 'application'
        and t['build-settings'].get('PRODUCT_BUNDLE_IDENTIFIER') == sys.argv[2]]
if len(apps) != 1:
    known = ', '.join(t['build-settings'].get('PRODUCT_BUNDLE_IDENTIFIER', '?') for t in targets.values()
                      if t.get('product-type') == 'application')
    sys.stderr.write(f'bundle id {sys.argv[2]} is not an app of this project ({known})\n')
    sys.exit(1)
app = apps[0]
settings = app['build-settings']
print(f"target\t{app['name']}")
for key in ('MARKETING_VERSION', 'CURRENT_PROJECT_VERSION', 'IPHONEOS_DEPLOYMENT_TARGET',
            'PRODUCT_BUNDLE_IDENTIFIER', 'CODE_SIGN_ENTITLEMENTS'):
    print(f'{key}\t{settings[key]}')
for name in app.get('dependencies', []):
    ext = targets[name]
    if ext.get('product-type') != 'app-extension':
        continue
    ext_settings = ext['build-settings']
    print('extension\t' + '\t'.join([ext['product'].rsplit('/', 1)[-1],
          ext_settings['PRODUCT_BUNDLE_IDENTIFIER'], ext_settings['CODE_SIGN_ENTITLEMENTS']]))
PY
then
  exit 1
fi
setting() { awk -F'\t' -v key="$1" '$1 == key { print $2 }' "$WORK/project.tsv"; }
APP_TARGET="$(setting target)"
VERSION="$(setting MARKETING_VERSION)"
BUILD="$(setting CURRENT_PROJECT_VERSION)"
MINIMUM="$(setting IPHONEOS_DEPLOYMENT_TARGET)"
APP_ID="$(setting PRODUCT_BUNDLE_IDENTIFIER)"
APP_ENTITLEMENTS="$ROOT/WQManager/$(setting CODE_SIGN_ENTITLEMENTS)"

# What differs between the two apps besides their targets.
case "$APP_TARGET" in
  WQManager)
    DEFAULT_GROUP="group.mumu.wqmanager"; CHANGELOG="CHANGELOG.md"
    SIGNER="scripts/sign_ldid.sh"; SIGNER_IDENTITY=0 ;;
  HDManager)
    DEFAULT_GROUP="group.mumu.wqmanager.hotd0g"; CHANGELOG="docs/hd/CHANGELOG.md"
    SIGNER="scripts/sign_hdmanager_ldid.sh"; SIGNER_IDENTITY=1 ;;
  *)
    echo "no release settings for target $APP_TARGET in scripts/check_release.sh" >&2
    exit 1 ;;
esac
GROUP="${2:-$DEFAULT_GROUP}"
echo "==> app: $APP_TARGET ($APP_ID)"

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
# The extension's target line in the project, by its product name.
extension_setting() {   # extension_setting <name.appex> <column: 3 bundle id, 4 entitlements>
  awk -F'\t' -v name="$1" -v column="$2" '$1 == "extension" && $2 == name { print $column }' "$WORK/project.tsv"
}
while IFS=$'\t' read -r _ WANTED_EXT _ _; do
  [[ -d "$APP/PlugIns/$WANTED_EXT" ]] || fail "$WANTED_EXT ($APP_TARGET's extension) is not in PlugIns"
done < <(grep '^extension' "$WORK/project.tsv")
for EXT in "${EXTENSIONS[@]+"${EXTENSIONS[@]}"}"; do
  echo "==> Info.plist ($(basename "$EXT"))"
  EXT_ID="$(plist "$EXT" CFBundleIdentifier)"
  WANTED_ID="$(extension_setting "$(basename "$EXT")" 3)"
  if [[ -z "$WANTED_ID" ]]; then
    fail "$(basename "$EXT") is not an extension of the $APP_TARGET target"
  else
    expect "bundle id" "$EXT_ID" "$WANTED_ID"
  fi
  expect "version" "$(plist "$EXT" CFBundleShortVersionString)" "$VERSION"
  expect "build" "$(plist "$EXT" CFBundleVersion)" "$BUILD"
  expect "minimum iOS" "$(plist "$EXT" MinimumOSVersion)" "$MINIMUM"
done

# ---------------------------------------------------------------- 2b. required resources
echo "==> required resources ($(basename "$APP"))"
REQUIRED_RESOURCES=(
  "DISCLAIMER.md"
  "DISCLAIMER_zh-Hans.md"
  "SAFETY.md"
  "SAFETY_zh-Hans.md"
  "THIRD_PARTY_NOTICES.md"
  "THIRD_PARTY_NOTICES_zh-Hans.md"
  "LICENSE.md"
  "Assets.car"
  "en.lproj/Localizable.strings"
  "zh-Hans.lproj/Localizable.strings"
  "en.lproj/InfoPlist.strings"
  "zh-Hans.lproj/InfoPlist.strings"
)
MISSING_RESOURCES=0
for RES in "${REQUIRED_RESOURCES[@]}"; do
  if [[ -s "$APP/$RES" ]]; then
    :
  else
    fail "missing or empty resource: $RES"
    MISSING_RESOURCES=$((MISSING_RESOURCES + 1))
  fi
done
if [[ $MISSING_RESOURCES -eq 0 ]]; then
  pass "all ${#REQUIRED_RESOURCES[@]} required resources present"
fi
if [[ "$APP_TARGET" == "HDManager" && -f "$APP/DISCLAIMER.md" ]]; then
  if grep -qiE 'HDmanager|HD Manager' "$APP/DISCLAIMER.md"; then
    pass "DISCLAIMER.md matches HDManager"
  else
    fail "DISCLAIMER.md does not identify HDManager (wrong target resources?)"
  fi
elif [[ "$APP_TARGET" == "WQManager" && -f "$APP/DISCLAIMER.md" ]]; then
  if grep -q 'WQManager' "$APP/DISCLAIMER.md"; then
    pass "DISCLAIMER.md matches WQManager"
  else
    fail "DISCLAIMER.md does not identify WQManager (wrong target resources?)"
  fi
fi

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
    fail "$name is not signed with any entitlements (sign it with $SIGNER)"
    return
  fi
  if python3 -I - "$WORK/signed.plist" "$source" "$DEFAULT_GROUP" "$GROUP" \
       "$(plist "$bundle" CFBundleIdentifier)" "$SIGNER_IDENTITY" <<'PY'
import plistlib, re, sys
signed_path, source, default_group, group, bundle_id, signer_identity = sys.argv[1:]
signed = plistlib.load(open(signed_path, 'rb'))
wanted = plistlib.load(open(source, 'rb'))
groups = 'com.apple.security.application-groups'
if groups in wanted:
    wanted[groups] = [group if item == default_group else item for item in wanted[groups]]
ok = True
if signer_identity == '1':
    # Only the identity the signing script writes, with this bundle's identifier.
    team = signed.get('com.apple.developer.team-identifier')
    if not (isinstance(team, str) and re.fullmatch(r'[A-Z0-9]{10}', team)):
        print(f'    signed team-identifier is {team!r}, expected a 10-character team id')
        team = 'TEAM_ID'
    identity = {'application-identifier': f'{team}.{bundle_id}',
                'com.apple.developer.team-identifier': team,
                'get-task-allow': False}
    for key, value in identity.items():
        written = wanted.get(key, value)
        if isinstance(written, str):
            written = written.replace('TEAM_ID', team)
        if written != value:
            print(f'    repository file has {key} = {wanted[key]!r}, the signing script writes {value!r}')
            ok = False
        wanted[key] = value
    if team == 'TEAM_ID':
        ok = False
if signed == wanted and ok:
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
    if [[ "$SIGNER_IDENTITY" == "1" ]]; then
      pass "as in ${source#$ROOT/} (App Group $GROUP), plus $SIGNER's application-identifier"
    else
      pass "as in ${source#$ROOT/} (App Group $GROUP)"
    fi
  else
    fail "$name entitlements differ from ${source#$ROOT/} (listed above)"
  fi
}
check_entitlements "$APP" "$APP_ENTITLEMENTS"
for EXT in "${EXTENSIONS[@]+"${EXTENSIONS[@]}"}"; do
  EXT_ENTITLEMENTS="$(extension_setting "$(basename "$EXT")" 4)"
  [[ -n "$EXT_ENTITLEMENTS" ]] || continue   # reported above: not this app's extension
  check_entitlements "$EXT" "$ROOT/WQManager/$EXT_ENTITLEMENTS"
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
echo "==> $CHANGELOG"
if grep -Eq "^## \[$(printf '%s' "$VERSION" | sed 's/\./\\./g')\] — [0-9]{4}-[0-9]{2}-[0-9]{2}" "$ROOT/$CHANGELOG"; then
  pass "dated section for $VERSION"
else
  fail "no dated section '## [$VERSION] — YYYY-MM-DD'"
fi

echo
if [[ $FAILURES -gt 0 ]]; then
  echo "==> $FAILURES check(s) failed: do not publish this build"
  exit 1
fi
if [[ -f "$INPUT" ]]; then
  echo "==> artifact digest: $(shasum -a 256 "$INPUT" | awk '{print $1}') ($(stat -f%z "$INPUT") bytes)"
fi
echo "==> all checks passed: $(basename "$APP") $VERSION ($BUILD)"
