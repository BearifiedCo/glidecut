#!/bin/bash
# Ad-hoc sign a built MAS app and check the entitlements embedded in the signature.
set -euo pipefail
app="${1:-}"
if [[ -z "$app" || ! -d "$app" ]]; then
  echo "Usage: $0 path/to/Glidecut.app" >&2
  exit 2
fi
if [[ "$(basename "$app")" != "Glidecut.app" ]]; then
  echo "Expected a Glidecut.app bundle, got $app" >&2
  exit 2
fi
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
/usr/bin/codesign --force --sign - --entitlements script/Glidecut.entitlements "$app"
/usr/bin/codesign -d --entitlements :- "$app" > "$tmpdir/signed.entitlements"
bash script/check_mas_entitlements.sh "$tmpdir/signed.entitlements"
