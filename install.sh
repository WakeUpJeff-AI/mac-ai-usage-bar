#!/bin/zsh
# Builds AI Usage Bar on this Mac, installs it and starts it.
#
#   ./install.sh                      install to ~/Applications
#   INSTALL_DIR=/Applications ./install.sh
#   NO_LAUNCH=1 ./install.sh          install without starting it
set -euo pipefail
cd "${0:A:h}"

INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
TARGET="$INSTALL_DIR/AI Usage Bar.app"

./build.sh

# Quit a running copy of this app (matched by its full program path, nothing else) before replacing it.
pkill -f "/AI Usage Bar\.app/Contents/MacOS/ai-usage-bar" 2>/dev/null || true
mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET"
ditto "build/AI Usage Bar.app" "$TARGET"
echo "Installed: $TARGET"

if [[ "${NO_LAUNCH:-0}" != "1" ]]; then
  open "$TARGET"
  echo "Started. It first shows a short note about what it reads."
  echo "Then macOS asks for Keychain access (for Claude): enter your Mac password and click \"Always Allow\"."
  echo "After that, look for the small rings in the menu bar."
fi
