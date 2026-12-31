#!/bin/bash
# Offline recording fixture. No permissions, live screen or input devices.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
./Tests/ScreenAnalysis/make_click_fixture.sh
stage=$(mktemp -d .build/screen-qa/check.XXXXXXXX)
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" -O -warnings-as-errors -parse-as-library \
    Sources/Glidecut/{Models,RecordingFiles,Capture/CaptureSources,Capture/CaptureSettings,Capture/CursorTracker,Editing/Zoom,Editing/CameraCompositor,Editing/MoviePipeline}.swift \
    Tests/ScreenAnalysis/check_clicks.swift -o "$stage/check"
for zoom in 1.0 1.4 1.8 2.2 2.6; do
    "$stage/check" .build/screen-qa/fixture/ClickTest.mov "$stage/Click-$zoom.mp4" "$zoom"
done
echo "Verified synthetic exports in $stage"
