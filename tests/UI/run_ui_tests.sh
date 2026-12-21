#!/bin/bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "$0")/../.." && pwd)"
DEVICE="${1:?Usage: run_ui_tests.sh SIMULATOR_UDID BUILT_APP_PATH}"
APP="${2:?Supply a Debug simulator .app path}"
: "${WQM_UI_DERIVED_DATA:=${TMPDIR:-/tmp}/WQManager-UITests}"
# The same flows run against either app; they find it by the built bundle's own identity.
BUNDLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
export TEST_RUNNER_WQM_UI_TARGET_BUNDLE="$BUNDLE"
export TEST_RUNNER_WQM_UI_TARGET_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$APP/Info.plist")"
xcrun simctl install "$DEVICE" "$APP"
python3 "$ROOT/tests/UI/prepare_fixtures.py" "$DEVICE" "$BUNDLE"
result_args=()
if [[ -n "${WQM_UI_RESULT_BUNDLE:-}" ]]; then
  result_args=(-resultBundlePath "$WQM_UI_RESULT_BUNDLE")
fi
xcodebuild -project "$ROOT/tests/UI/WQMUITests.xcodeproj" -scheme WQMUITests \
  -destination "platform=iOS Simulator,id=$DEVICE" \
  -derivedDataPath "$WQM_UI_DERIVED_DATA" -parallel-testing-enabled NO \
  ${result_args[@]+"${result_args[@]}"} CODE_SIGNING_ALLOWED=NO test
