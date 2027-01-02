#!/bin/bash
# Build a local source candidate only. No capture, signing, network access or publication.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C TZ=UTC COPYFILE_DISABLE=1
unset ZIP ZIPOPT UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
umask 077
cd -P "$(dirname "$0")/.."

fail() {
    printf 'Source package stopped. %s\n' "$1" >&2
    exit 1
}
[[ $# -eq 0 ]] || fail "Run ./script/package_source.sh without arguments."

# Specify paths, never recursively copy a worktree. Review additions individually.
files=(
    .github/ISSUE_TEMPLATE/{01-bug.yml,02-feature.yml,03-contact.yml,config.yml}
    LICENSE README.md CONTRIBUTING.md SECURITY.md docs/Release.md Package.swift
    script/{Info.plist,build_and_run.sh,build_sandbox_app.sh,Glidecut.entitlements,PrivacyInfo.xcprivacy,package_source.sh,open_sync_target.sh,check_mas_binary.sh,check_mas_entitlements.sh}
    script/{make_camera_sample,make_icon,make_sample,sync_target}.swift
    script/check_sync.py
    Tests/ScreenAnalysis/{ClickFixture.swift,make_click_fixture.sh,check_clicks.swift,check_clicks.sh}
    Tests/SyncAnalysis/{test_check_sync.py,README.md,RunExport.swift,fixture.py,verify.py,run.sh}
    Sources/Glidecut/{GlidecutApp,Models,RecordingFiles,Studio}.swift
    Sources/Glidecut/Capture/{AudioLevels,AudioMonitor,CameraRecorder,CaptureSettings,CaptureSources}.swift
    Sources/Glidecut/Capture/{CursorTracker,InputDevices,LiveInputs,ScreenRecorder,SourceBrowser,SystemSourcePicker}.swift
    Sources/Glidecut/Editing/{CameraCompositor,MovieEditor,MoviePipeline,Playback,ProjectFile,Zoom}.swift
    Sources/Glidecut/Monetization/{AccountClient,BuildChannel,ChinaPrivacy,DirectUpdates,EntitlementController}.swift
    Sources/Glidecut/Monetization/{EntitlementToken,ExportPolicy,FeatureGate,KeychainStore,LegacyGrant}.swift
    Sources/Glidecut/Monetization/{NetworkAllowlist,StoreKitPurchases}.swift
    Sources/Glidecut/UI/{AccessGuide,AccountViews,EditorView,InputViews,PaywallView,RecorderView}.swift
    Sources/Glidecut/UI/{RecordingOptions,RecordingPanel,Style,TrimTimeline,Workspace}.swift
    Tests/GlidecutTests/{AudioLevels,AudioMonitor,CameraOverlay,CameraRecorder,CaptureSettings}Tests.swift
    Tests/GlidecutTests/{CaptureSources,CursorTracker,Editor,EntitlementToken,InputDevices,MoviePipeline}Tests.swift
    Tests/GlidecutTests/{Permission,Playback,RecordingFiles,RecordingLimit,Timeline,Zoom}Tests.swift
    Tests/GlidecutTests/SyntheticMovie.swift
)

# Allow only the reviewed synthetic demo, alignment, and original artwork.
# Checking the staged bytes also protects against a recording renamed Example.mov.
assets=$(cat <<'HASHES'
3fa471d87a00ed93ad25130ab79f69368f6233e9f468357a425befe30237eae0  Assets/Coast.png
399021a773529d09df69036f2efc5175708d3f19d70084e1aada22a4322c3cfa  Assets/Example.camera.json
b5e270e59daf8a46f54ad05066b460ec950abc0e25deb4a9d59d4e0fcb18e555  Assets/Example.camera.mov
c9d8f7bf47a35c6a4077c0ed5877bdeb307b88c521464c434d3f308018ac01a0  Assets/Example.cursor.json
ec95a27812fec4ce48389c2ef1d85362137f856f60daedafe1af495ceeab4b98  Assets/Example.mov
249542451b25c6d6b77cb8afd9c62f579611da006236694112f56fc32679d43f  Assets/Glidecut.icns
721c61065c74ebb2956f738f2af143f3e644b4a14603e1f8bf02e1fc2d1bf6c7  Assets/GlidecutMark.png
HASHES
)
while read -r digest path; do files+=("$path"); done <<< "$assets"

for folder in .github .github/ISSUE_TEMPLATE script docs Assets Sources Sources/Glidecut Sources/Glidecut/{Capture,Editing,UI} \
              Tests Tests/GlidecutTests Tests/SyncAnalysis Tests/ScreenAnalysis dist; do
    [[ ! -L "$folder" ]] || fail "Refusing a linked directory ($folder)."
done
for path in "${files[@]}"; do
    [[ -f "$path" && -s "$path" && ! -L "$path" ]] || fail "Missing, empty or linked input ($path)."
done

version=$(plutil -extract CFBundleShortVersionString raw -o - script/Info.plist)
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "Invalid bundle version."
name="Glidecut-$version"
archive="$name-source.zip"
mkdir -p dist
for output in "dist/$archive" "dist/$archive.sha256"; do
    [[ ! -L "$output" && ! -d "$output" ]] || fail "Unsafe output ($output)."
done

stage=$(mktemp -d "$PWD/dist/.source.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$stage/$name"

# Scan for common personal paths, contact addresses and credentials. Stop on
# a match without printing the sensitive line. Manual review is still required.
sensitive='/[U]sers/|/[H]ome/|/[P]rivate/var/|/[V]ar/folders/|/[V]olumes/|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}|-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----|[g]hp_[[:alnum:]]{20,}|[g]ithub_pat_[[:alnum:]_]{20,}|[s]k-[[:alnum:]_-]{20,}|[A]KIA[A-Z0-9]{16}|[B]earer [[:alnum:]_.-]{20,}'
for path in "${files[@]}"; do
    target="$stage/$name/$path"
    mkdir -p "$(dirname "$target")"
    # Copy contents only, dropping resource forks, ACLs and extended attributes.
    cat "$path" > "$target"
    case "$path" in
        Assets/*) ;;
        *)
            iconv -f UTF-8 -t UTF-8 "$target" | tr -d '\000' | cmp -s "$target" - ||
                fail "Invalid text or binary content ($path)."
            scan_target="$target"
            if [[ "$path" == SECURITY.md ]]; then
                # Allow only the designated public security contact in this file.
                scan_target="$stage/.security-scan"
                public_security_user=security
                sed -e "s|\[$public_security_user@glidecut\.app\](mailto:$public_security_user@glidecut\.app)|security contact|g" "$target" > "$scan_target"
            fi
            if grep -aEiq "$sensitive" "$scan_target"; then
                fail "Review a possible private reference in $path."
            else
                [[ $? -eq 1 ]] || fail "Could not scan $path."
            fi
            if [[ "$path" == SECURITY.md ]]; then rm -f "$stage/.security-scan"; fi
            ;;
    esac
    case "$path" in
        script/*.sh|script/check_sync.py|Tests/SyncAnalysis/run.sh|Tests/ScreenAnalysis/*.sh) chmod 755 "$target" ;;
        *) chmod 644 "$target" ;;
    esac
    touch -t 200001010000 "$target"
    printf '%s/%s\n' "$name" "$path" >> "$stage/manifest"
done

(
    cd "$stage/$name"
    shasum -a 256 -c - <<< "$assets" >/dev/null || fail "Original assets changed. Review them before packaging."
)
(
    cd "$stage"
    sort manifest > expected
    zip -q -X "$archive" -@ < expected
    unzip -tqq "$archive"
    unzip -Z1 "$archive" > actual
    cmp -s expected actual || fail "Unexpected ZIP contents."
    shasum -a 256 "$archive" > "$archive.sha256"
)
mv -f "$stage/$archive" "dist/$archive"
mv -f "$stage/$archive.sha256" "dist/$archive.sha256"
printf 'Local source candidate in dist/%s (%s files)\n' "$archive" "${#files[@]}"
(cd dist && shasum -a 256 -c "$archive.sha256")
