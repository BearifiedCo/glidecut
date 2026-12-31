#!/bin/bash
# Give the calibration target its own process, title and audio identity.
set -euo pipefail
cd "$(dirname "$0")/.."
build_only=false
click_test=false
for option in "$@"; do
    case "$option" in
        --build) build_only=true ;;
        --click-test) click_test=true ;;
        *) echo "Usage: ./script/open_sync_target.sh [--click-test] [--build]" >&2; exit 2 ;;
    esac
done
build_dir="$PWD/.build"
mkdir -p "$build_dir"
if "$click_test"; then
    # Keep an open calibration target untouched, even across repeated builds.
    build_dir=$(mktemp -d "$build_dir/click-test.XXXXXXXX")
fi
app="$build_dir/Glidecut Sync Target.app"
mkdir -p "$app/Contents/MacOS"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>GlidecutSyncTarget</string>
<key>CFBundleIdentifier</key><string>studio.glidecut.synctarget</string>
<key>CFBundleName</key><string>Glidecut Sync Target</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
if "$click_test"; then
    # Launching this copy directly from Finder must also stay silent.
    plutil -insert GlidecutClickTest -bool true "$app/Contents/Info.plist"
fi
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" script/sync_target.swift \
  -o "$app/Contents/MacOS/GlidecutSyncTarget"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
if "$build_only"; then
    printf '%s\n' "$app"
elif "$click_test"; then
    open -n "$app" --args --click-test
else
    open "$app"
fi
