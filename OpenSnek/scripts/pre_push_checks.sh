#!/usr/bin/env bash
# Adapted from OpenSnek for the MoveSnek source distribution by CLOUDUH, 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
export OPEN_SNEK_HW=0
git diff --cached --check
./OpenSnek/scripts/check_swift_format.sh
plutil -lint OpenSnek/App/Info.plist

# Use the same pinned tools and dependency cache as the packaged SwiftPM app.
work="$PWD/OpenSnek/.dist/.derived-data"
export CLANG_MODULE_CACHE_PATH="$work/ModuleCache"
args=(--disable-keychain --package-path OpenSnek --scratch-path "$work/SwiftPM"
      --cache-path "$work/SwiftPMCache" --config-path "$work/SwiftPMConfig"
      --security-path "$work/SwiftPMSecurity")
if xcodebuild -version >/dev/null 2>&1; then
    swift test "${args[@]}"
else
    echo "Command Line Tools only. Building the app and probe without XCTest."
    developer_dir="$(xcode-select -p)"
    if [[ -d "$developer_dir/usr/lib/sourcekitdInProc.framework" ]]; then
        export XCODE_DEFAULT_TOOLCHAIN_OVERRIDE="$developer_dir"
    fi
    swift build "${args[@]}" --configuration release
fi
swift package "${args[@]}" plugin --allow-writing-to-package-directory swiftlint
