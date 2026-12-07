#!/bin/bash
# Claude Progress for Mac - installer. Double-click it in Finder (or run: bash Install.command).
# It copies "Claude Progress.app" to ~/Applications, puts the hook in ~/.claude-progress/app,
# adds the hook to Claude Code's settings (~/.claude/settings.json, a backup is kept) and opens the app.
# It never asks for an admin password and sends nothing over the network.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app_src="$here/Claude Progress.app"
data="$HOME/.claude-progress"
dest="$data/app"
apps="$HOME/Applications"

echo "Claude Progress for Mac"
echo "This will:"
echo "  1. Copy Claude Progress.app to $apps"
echo "  2. Copy the Claude Code hook to $dest"
echo "  3. Add the hook to ~/.claude/settings.json (a backup is saved next to it)"
echo "  4. Open the window"
if [ ! -d "$app_src" ]; then echo "Claude Progress.app isn't next to this installer. Unzip the whole download first."; exit 1; fi

node_bin="$(command -v node || true)"
for c in /opt/homebrew/bin/node /usr/local/bin/node; do [ -z "$node_bin" ] && [ -x "$c" ] && node_bin="$c"; done
if [ -z "$node_bin" ]; then
  echo "Node.js wasn't found. Install it from https://nodejs.org (or: brew install node), then run this again."
  exit 1
fi
echo "Node.js: $node_bin"

if [ -t 0 ]; then
  read -r -p "Install? Type Y and press Enter (anything else cancels): " answer
else
  read -r answer || answer=""
fi
if [ "$answer" != "Y" ] && [ "$answer" != "y" ]; then echo "Cancelled. Nothing was changed."; exit 0; fi

# Quit a running copy so the new one replaces it.
osascript -e 'tell application "Claude Progress" to quit' >/dev/null 2>&1 || true

mkdir -p "$apps" "$dest"
rm -rf "$apps/Claude Progress.app"
cp -R "$app_src" "$apps/"
# Downloaded apps are quarantined; this copy was installed on purpose, so let it open without the warning.
xattr -dr com.apple.quarantine "$apps/Claude Progress.app" 2>/dev/null || true

res="$apps/Claude Progress.app/Contents/Resources"
for f in hook.js settings-hooks.js demo.js VERSION; do
  if [ -f "$res/$f" ]; then cp "$res/$f" "$dest/$f"; fi
done
cp "$here/Uninstall.command" "$dest/Uninstall.command" 2>/dev/null || true

"$node_bin" "$dest/settings-hooks.js" add "$node_bin" "$dest/hook.js"

open -a "$apps/Claude Progress.app"
echo ""
echo "Done. Claude Progress is in the bottom-right corner and in the menu bar."
echo "Restart Claude (or start a new session) so it picks up the new hooks."
echo "To remove it later: run $dest/Uninstall.command"
