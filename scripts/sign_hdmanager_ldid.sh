#!/usr/bin/env bash
# Sign the built app with ldid and produce a distributable IPA.
#
#   ./scripts/sign_hdmanager_ldid.sh [TEAM_ID]
#
# TEAM_ID only needs the shape <10 chars>.<bundle id>: siriactionsd checks that
# application-identifier is present, not that the team is real. Defaults to the
# team used during the 27.0.1 validation.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
APP="$ROOT/build/Release-iphoneos/HDManager.app"
TEAM="${1:-}"
if [[ -z "$TEAM" ]]; then
  echo "usage: $0 <TEAM_ID>   # Apple team id, 10 chars, e.g. ABCDE12345" >&2
  exit 2
fi
ENT="$ROOT/HDManager/HDManager.entitlements"

command -v ldid >/dev/null || { echo "ldid not found" >&2; exit 1; }
[[ -d "$APP" ]] || { echo "build first: $APP missing" >&2; exit 1; }

MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist")"
OUT="$ROOT/dist/HDManager-${MARKETING}.ipa"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hdmgr-sign.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

sed "s/TEAM_ID/$TEAM/g" "$ENT" > "$TMP/ent-app.plist"
# The extension carries its own app id.
sed "s/TEAM_ID/$TEAM/g; s|mumu.pduola.HDManager</string>|mumu.pduola.HDManager.Share</string>|" \
  "$ENT" > "$TMP/ent-share.plist"

ldid -S"$TMP/ent-app.plist" "$APP/HDManager"
if [[ -f "$APP/PlugIns/WQManagerShare.appex/WQManagerShare" ]]; then
  ldid -S"$TMP/ent-share.plist" "$APP/PlugIns/WQManagerShare.appex/WQManagerShare"
fi

echo "signed with team $TEAM"
ldid -e "$APP/HDManager" | grep -E "application-identifier|team-identifier|get-task-allow" || true

mkdir -p "$TMP/Payload"
ditto "$APP" "$TMP/Payload/HDManager.app"
( cd "$TMP" && zip -qry out.ipa Payload )
mkdir -p "$ROOT/dist"
rm -f "$OUT" "$OUT.sha256"
cp "$TMP/out.ipa" "$OUT"
shasum -a 256 "$OUT" | awk '{print $1}' > "$OUT.sha256"

# dSYM bundle, same layout as the GitHub release assets.
BUILD_DIR="$ROOT/build/Release-iphoneos"
DSYM_OUT="$ROOT/dist/HDManager-${MARKETING}-dSYM.zip"
DSYMS=""
[[ -d "$BUILD_DIR/HDManager.app.dSYM" ]] && DSYMS="HDManager.app.dSYM"
[[ -d "$BUILD_DIR/WQManagerShare.appex.dSYM" ]] && DSYMS="$DSYMS WQManagerShare.appex.dSYM"
if [[ -n "$DSYMS" ]]; then
  rm -f "$DSYM_OUT"
  ( cd "$BUILD_DIR" && zip -qry "$DSYM_OUT" $DSYMS )
  echo "dSYM: $DSYM_OUT"
fi

echo "IPA: $OUT"
cat "$OUT.sha256"
