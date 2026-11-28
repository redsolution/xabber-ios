#!/usr/bin/env bash
# Build and run the isolated, no-charge simulator purchase environment.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
simulator_id="${1:-booted}"
export XABBER_XCODE_CACHE_ROOT="${XABBER_XCODE_CACHE_ROOT:-$repo_root/.codex-xcode}"
export XABBER_SCHEME='Simulator Purchases'
if [[ "$simulator_id" != booted ]]; then
  export XABBER_DESTINATION="platform=iOS Simulator,id=$simulator_id"
fi
"$repo_root/tools/xcodebuild_cached.sh" build CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
app_path="$XABBER_XCODE_CACHE_ROOT/DerivedData/Build/Products/Debug-iphonesimulator/xabber.app"
xcrun simctl install "$simulator_id" "$app_path"
xcrun simctl terminate "$simulator_id" xabber.ios >/dev/null 2>&1 || true
developer_frameworks="$(xcode-select -p)/Platforms/iPhoneSimulator.platform/Developer/Library/Frameworks"
# StoreKitTest soft-links XCTest by an absolute system path. This per-simulator,
# per-boot search path also covers ordinary launches from the app icon.
xcrun simctl spawn "$simulator_id" launchctl setenv DYLD_FRAMEWORK_PATH "$developer_frameworks"
SIMCTL_CHILD_XABBER_SIMULATOR_SERVICES=1 \
SIMCTL_CHILD_XABBER_SIMULATOR_DIALOGS="${XABBER_SIMULATOR_DIALOGS:-1}" \
SIMCTL_CHILD_DYLD_FRAMEWORK_PATH="$developer_frameworks" \
xcrun simctl launch "$simulator_id" xabber.ios
