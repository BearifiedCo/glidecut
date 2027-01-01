#!/bin/bash
# Build a sandboxed Glidecut.app for local App Sandbox testing.
# Signs ad hoc with script/Glidecut.entitlements. Does not use distribution
# certificates, provisioning profiles, or the keychain, and does not upload.
# The existing ad hoc development build stays in script/build_and_run.sh.
set -euo pipefail
cd -P "$(dirname "$0")/.."

OUT="${1:-dist/sandbox/Glidecut.app}"
ENTITLEMENTS="$PWD/script/Glidecut.entitlements"

if [[ ! -f "$ENTITLEMENTS" ]]; then
    echo "Missing $ENTITLEMENTS" >&2
    exit 1
fi

swift build -c release --product Glidecut
BIN_PATH=$(swift build -c release --show-bin-path)

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_PATH/Glidecut" "$OUT/Contents/MacOS/Glidecut"
cp Assets/{Glidecut.icns,GlidecutMark.png,Coast.png,Example.mov,Example.cursor.json,Example.camera.mov,Example.camera.json} "$OUT/Contents/Resources/"
cp script/Info.plist "$OUT/Contents/Info.plist"
cp script/PrivacyInfo.xcprivacy "$OUT/Contents/Resources/PrivacyInfo.xcprivacy"
/usr/bin/plutil -lint "$OUT/Contents/Info.plist" "$ENTITLEMENTS"

/usr/bin/codesign --force --sign - --timestamp=none --options runtime --entitlements "$ENTITLEMENTS" "$OUT"
/usr/bin/codesign --verify --strict "$OUT"
echo "Built sandboxed app at $OUT"
/usr/bin/codesign -d --entitlements - "$OUT"
