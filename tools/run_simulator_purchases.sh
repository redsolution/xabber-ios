#!/usr/bin/env bash
# Build the real Services integration for Apple Sandbox purchases (no charges).
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
simulator_id="${1:-booted}"
export XABBER_XCODE_CACHE_ROOT="${XABBER_XCODE_CACHE_ROOT:-$repo_root/.codex-xcode}"
export XABBER_SCHEME='Apple Sandbox'
if [[ "$simulator_id" != booted ]]; then
  export XABBER_DESTINATION="platform=iOS Simulator,id=$simulator_id"
fi
"$repo_root/tools/xcodebuild_cached.sh" build CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
app_path="$XABBER_XCODE_CACHE_ROOT/DerivedData/Build/Products/Debug-iphonesimulator/xabber.app"
xcrun simctl install "$simulator_id" "$app_path"
xcrun simctl terminate "$simulator_id" xabber.ios >/dev/null 2>&1 || true
# Undo the old local StoreKitTest runtime override; account APIs stay real.
xcrun simctl spawn "$simulator_id" launchctl unsetenv DYLD_FRAMEWORK_PATH
xcrun simctl launch "$simulator_id" xabber.ios
