#!/bin/zsh
# Removes AI Usage Bar: the app, its settings, its saved numbers and its log.
# It never changed anything that belongs to Claude Code or Codex, so there is nothing to undo there.
# If you turned on "Open at Login", turn it off in the menu first
# (or remove it in System Settings > General > Login Items).
set -uo pipefail

pkill -f "/AI Usage Bar\.app/Contents/MacOS/ai-usage-bar" 2>/dev/null
for dir in "${INSTALL_DIR:-$HOME/Applications}" "$HOME/Applications" "/Applications"; do
  if [[ -d "$dir/AI Usage Bar.app" ]]; then
    rm -rf "$dir/AI Usage Bar.app" && echo "Removed: $dir/AI Usage Bar.app"
  fi
done
defaults delete io.github.wakeupjeff-ai.ai-usage-bar 2>/dev/null && echo "Removed settings"
rm -rf "$HOME/Library/Application Support/io.github.wakeupjeff-ai.ai-usage-bar"
rm -f "$HOME/Library/Logs/ai-usage-bar.log"
echo "Done."
