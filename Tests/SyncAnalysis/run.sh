#!/bin/bash
# Offline regression. All generated media stays in this run's private folder.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
ROOT=$PWD
TESTS="$ROOT/Tests/SyncAnalysis"

for tool in swiftc python3 ffmpeg ffprobe; do
    if ! command -v "$tool" >/dev/null; then
        printf 'Missing %s. See Tests/SyncAnalysis/README.md.\n' "$tool" >&2
        exit 2
    fi
done
export PYTHONDONTWRITEBYTECODE=1
mkdir -p .build
work=$(mktemp -d .build/syncqa.XXXXXXXX)
printf 'Synthetic QA files in %s\n' "$work"
cd "$work"

# Compile only the sync target's pure waveform and cue definitions. Its window,
# player and app entry point never become part of the test program.
awk '
    /^enum Cues \{/ { print "import Foundation"; inside=1 }
    inside { print }
    inside && /^\}/ { exit }
' "$ROOT/script/sync_target.swift" > TargetCues.swift

swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" -parse-as-library \
    "$ROOT"/Sources/Glidecut/{Models,RecordingFiles,Editing/Zoom,Editing/CameraCompositor,Editing/MoviePipeline}.swift \
    TargetCues.swift "$TESTS/RunExport.swift" -o SyncExport

{
    echo 'Glidecut synthetic sync regression'
    echo 'These measurements cover file rendering only. No live capture or playback.'
    echo
    python3 "$TESTS/fixture.py"
    ./SyncExport
    echo
    python3 "$ROOT/script/check_sync.py" export.mp4 --limit-ms 40
    echo
    python3 "$TESTS/verify.py"
} 2>&1 | tee report.txt
