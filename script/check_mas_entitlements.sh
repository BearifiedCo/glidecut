#!/bin/bash
# MAS entitlements must match the CSO allowlist exactly.
set -euo pipefail
file="${1:-script/Glidecut.entitlements}"
python3 - "$file" << 'PY'
import plistlib, sys
allowed = {
    "com.apple.security.app-sandbox",
    "com.apple.security.device.camera",
    "com.apple.security.device.audio-input",
    "com.apple.security.assets.movies.read-write",
    "com.apple.security.files.user-selected.read-write",
    "com.apple.security.network.client",
    "com.apple.developer.applesignin",
}
with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
extra = set(data) - allowed
missing = allowed - set(data)
if extra or missing:
    raise SystemExit(f"entitlement allowlist mismatch extra={sorted(extra)} missing={sorted(missing)}")
if data.get("com.apple.security.network.client") is not True:
    raise SystemExit("network.client must be true")
print("MAS entitlement allowlist ok")
PY
