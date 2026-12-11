#!/bin/zsh
# Rebuilds AppIcon.icns from scripts/make-icon.swift. Not needed for a normal build.
set -euo pipefail
cd "${0:A:h}/.."
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ai-usage-bar-icon.XXXXXX")"
swift scripts/make-icon.swift "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o AppIcon.icns
rm -rf "$WORK"
echo "Wrote AppIcon.icns"
