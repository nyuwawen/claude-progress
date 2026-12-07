#!/bin/bash
# Claude Progress for Mac - uninstaller. Removes the hook from Claude Code's settings, the app,
# and ~/.claude-progress (moved to the Trash, so it can be restored).
set -uo pipefail
data="$HOME/.claude-progress"
dest="$data/app"
echo "This removes Claude Progress: its hook in ~/.claude/settings.json, the app, and $data (moved to the Trash)."
if [ -t 0 ]; then read -r -p "Remove it? Type Y and press Enter: " answer; else read -r answer || answer=""; fi
if [ "$answer" != "Y" ] && [ "$answer" != "y" ]; then echo "Cancelled. Nothing was changed."; exit 0; fi

osascript -e 'tell application "Claude Progress" to quit' >/dev/null 2>&1 || true
node_bin="$(command -v node || true)"
for c in /opt/homebrew/bin/node /usr/local/bin/node; do [ -z "$node_bin" ] && [ -x "$c" ] && node_bin="$c"; done
if [ -n "$node_bin" ] && [ -f "$dest/settings-hooks.js" ]; then
  "$node_bin" "$dest/settings-hooks.js" remove || echo "Couldn't update ~/.claude/settings.json; remove the entries ending in #claude-progress-hook by hand."
fi
trash() { osascript -e "tell application \"Finder\" to delete POSIX file \"$1\"" >/dev/null 2>&1 || true; }
for a in "$HOME/Applications/Claude Progress.app" "/Applications/Claude Progress.app"; do [ -d "$a" ] && trash "$a"; done
[ -d "$data" ] && trash "$data"
echo "Removed. Restart Claude so it stops calling the hook."
