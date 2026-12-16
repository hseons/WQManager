#!/usr/bin/env bash
# Sign the built app with ldid and produce a distributable IPA.
#
#   ./scripts/sign_hdmanager_ldid.sh [TEAM_ID]
#
# TEAM_ID is required. This script embeds it in the app and extension
# application-identifier entitlements; it does not add a provisioning profile.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BUILD_DIR="${HDMANAGER_BUILD_DIR:-$ROOT/WQManager/build/Release-iphoneos}"
SOURCE_APP="$BUILD_DIR/HDManager.app"
TEAM="${1:-}"
if [[ -z "$TEAM" ]]; then
  echo "usage: $0 <TEAM_ID>   # Apple team id, 10 chars, e.g. ABCDE12345" >&2
  exit 2
fi
ENT="$ROOT/WQManager/WQManager/HD/HDManager.entitlements"

command -v ldid >/dev/null || { echo "ldid not found" >&2; exit 1; }
[[ -d "$SOURCE_APP" ]] || { echo "build first: $SOURCE_APP missing" >&2; exit 1; }

MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SOURCE_APP/Info.plist")"
OUT="$ROOT/dist/HDmanager-${MARKETING}.ipa"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hdmgr-sign.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/Payload"
APP="$TMP/Payload/HDManager.app"
ditto "$SOURCE_APP" "$APP"

sed "s/TEAM_ID/$TEAM/g" "$ENT" > "$TMP/ent-app.plist"
# The extension carries its own app id.
sed "s/TEAM_ID/$TEAM/g; s|mumu.pduola.HDManager</string>|mumu.pduola.HDManager.Share</string>|" \
  "$ENT" > "$TMP/ent-share.plist"

ldid -S"$TMP/ent-app.plist" "$APP/HDManager"
if [[ -f "$APP/PlugIns/HDManagerShare.appex/HDManagerShare" ]]; then
  ldid -S"$TMP/ent-share.plist" "$APP/PlugIns/HDManagerShare.appex/HDManagerShare"
fi

echo "signed with team $TEAM"
ldid -e "$APP/HDManager" | grep -E "application-identifier|team-identifier|get-task-allow" || true

( cd "$TMP" && zip -qry out.ipa Payload )
mkdir -p "$ROOT/dist"
rm -f "$OUT" "$OUT.sha256"
cp "$TMP/out.ipa" "$OUT"
shasum -a 256 "$OUT" | awk '{print $1}' > "$OUT.sha256"

# dSYM bundle, same layout as the GitHub release assets.
DSYM_OUT="$ROOT/dist/HDmanager-${MARKETING}-dSYM.zip"
DSYMS=""
[[ -d "$BUILD_DIR/HDManager.app.dSYM" ]] && DSYMS="HDManager.app.dSYM"
[[ -d "$BUILD_DIR/HDManagerShare.appex.dSYM" ]] && DSYMS="$DSYMS HDManagerShare.appex.dSYM"
if [[ -n "$DSYMS" ]]; then
  rm -f "$DSYM_OUT"
  ( cd "$BUILD_DIR" && zip -qry "$DSYM_OUT" $DSYMS )
  echo "dSYM: $DSYM_OUT"
fi

echo "IPA: $OUT"
cat "$OUT.sha256"
