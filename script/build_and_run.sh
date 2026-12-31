#!/bin/bash
set -euo pipefail

cd -P "$(dirname "$0")/.."
MODE="${1:-run}"
BUNDLE_ID=studio.glidecut.mac
BUNDLE="$PWD/dist/Glidecut.app"
CONTENTS="$BUNDLE/Contents"

case "$MODE" in
    run|--open|--verify|--build|--logs|--telemetry|--debug) ;;
    *) echo "Usage: $0 [run|--open|--verify|--build|--logs|--telemetry|--debug]" >&2; exit 2 ;;
esac

# Both app bundles can have an executable named Glidecut. Distinguish the
# exact project copy before activating an existing process or verifying launch.
glidecut_processes() {
    local status
    /usr/bin/pgrep -x '(Glidecut|Glidecut Screen)' || {
        status=$?
        if [[ "$status" == 1 ]]; then return 0; fi
        echo "Cannot check for running Glidecut copies. Stopping." >&2
        return "$status"
    }
}

glidecut_is_project_copy() {
    local executable identifier
    [[ -n "$1" && "$1" != *$'\n'* ]] || return 1
    executable=$(/bin/ps -ww -p "$1" -o comm=) || return 1
    [[ "$executable" == "$CONTENTS/MacOS/Glidecut" ]] || return 1
    identifier=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$CONTENTS/Info.plist") || return 1
    [[ "$identifier" == "$BUNDLE_ID" ]]
}

glidecut_check_running() {
    local pids
    pids=$(glidecut_processes)
    if [[ -z "$pids" ]]; then return 0; fi
    if [[ "$MODE" == --open ]] && glidecut_is_project_copy "$pids"; then return 0; fi
    echo "Glidecut or Glidecut Screen is already running. No app was closed." >&2
    echo "Keep using that copy, or stop and save any recording, export edits you want to keep, and quit before retrying." >&2
    exit 1
}

glidecut_check_running
if [[ "$MODE" == --open ]]; then
    if [[ ! -x "$CONTENTS/MacOS/Glidecut" ]]; then
        echo "No existing app at $BUNDLE. Run ./script/build_and_run.sh --build first." >&2
        exit 1
    fi
    exec /usr/bin/open "$BUNDLE"
fi

swift build --product Glidecut
BIN_PATH=$(swift build --show-bin-path)
# A user may have opened a recording while Swift was compiling.
glidecut_check_running
mkdir -p "$CONTENTS"/{MacOS,Resources}
cp "$BIN_PATH/Glidecut" "$CONTENTS/MacOS/Glidecut"
cp Assets/{Glidecut.icns,GlidecutMark.png,Coast.png,Example.mov,Example.cursor.json,Example.camera.mov,Example.camera.json} "$CONTENTS/Resources/"
cp script/Info.plist "$CONTENTS/Info.plist"
/usr/bin/plutil -lint "$CONTENTS/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$BUNDLE"
/usr/bin/codesign --verify --strict "$BUNDLE"

if [[ "$MODE" != --build ]]; then glidecut_check_running; fi
case "$MODE" in
    --build) echo "Built $BUNDLE" ;;
    --debug) /usr/bin/lldb -- "$CONTENTS/MacOS/Glidecut" ;;
    *)
        /usr/bin/open "$BUNDLE"
        case "$MODE" in
            --verify)
                sleep 2
                pids=$(glidecut_processes)
                if ! glidecut_is_project_copy "$pids"; then
                    echo "Could not verify a single running copy at $BUNDLE." >&2
                    exit 1
                fi
                echo "Launched $BUNDLE" ;;
            --logs) /usr/bin/log stream --info --style compact --predicate 'process == "Glidecut"' ;;
            --telemetry) /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\"" ;;
        esac ;;
esac
