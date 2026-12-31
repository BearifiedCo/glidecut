#!/bin/bash
# Build just the silent canvas and the movie generator. The target's application
# entry point, audio test and device access are excluded from this executable.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
mkdir -p .build/screen-qa
work=$(mktemp -d .build/screen-qa/render.XXXXXXXX)
trap 'rm -rf "$work"' EXIT

# Keep drawing state and its offline extension in the same Swift file.
awk '
    /^import / { print }
    /^class TargetCanvas: NSView |^final class ClickTargetView: TargetCanvas / {
        print "@MainActor"
        inside=1
        count++
    }
    inside { print }
    inside && /^}/ { inside=0 }
    END { if (inside || count != 2) exit 1 }
' script/sync_target.swift > "$work/ClickScene.swift"
cat Tests/ScreenAnalysis/ClickFixture.swift >> "$work/ClickScene.swift"
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" -O -warnings-as-errors -parse-as-library \
    Sources/Glidecut/Models.swift "$work/ClickScene.swift" -o "$work/render"
"$work/render" "$work"
