#!/bin/bash
# Rebuild the launch film with the same local exporter Glidecut uses.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/GlidecutFilm.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -O -parse-as-library -o "$work/film" \
    Sources/Glidecut/Models.swift \
    Sources/Glidecut/Editing/{Zoom,CameraCompositor,MoviePipeline}.swift \
    script/make_launch_video.swift
"$work/film" "$work"
