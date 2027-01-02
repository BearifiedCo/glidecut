#!/bin/bash
# Fail if a Mac App Store binary contains Sparkle, license-key entry, or web checkout copy.
set -euo pipefail
binary="${1:-}"
if [[ -z "$binary" || ! -f "$binary" ]]; then
  echo "Usage: $0 path/to/Glidecut" >&2
  exit 2
fi
fail=0
for needle in SUUpdater Sparkle.framework licenseKey "Buy on the web" "paddle.com" "\$29"; do
  if strings "$binary" | grep -F -q "$needle"; then
    echo "MAS binary contains forbidden string: $needle" >&2
    fail=1
  fi
done
exit "$fail"
