#!/bin/bash
# Builds "Claude Progress.app" (universal: arm64 + x86_64), ad-hoc signs it and zips it with
# Install.command and Uninstall.command into dist/ClaudeProgress-mac.zip.
# Run on a Mac from anywhere: bash mac/build-app.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/.." && pwd)"
pkg="$here/ClaudeProgress"
dist="$repo/dist"
stage="$dist/mac-stage/Claude Progress"
app="$stage/Claude Progress.app"
zip="$dist/ClaudeProgress-mac.zip"

fail() { echo "build-app.sh: ERROR: $*" >&2; exit 1; }

[ -f "$repo/VERSION" ] || fail "VERSION file not found at $repo/VERSION"
version="$(tr -d ' \r\n' < "$repo/VERSION")"
[ -n "$version" ] || fail "VERSION is empty"
for f in hook.js settings-hooks.js demo.js; do
  [ -f "$repo/$f" ] || fail "$f not found in $repo"
done
for f in Install.command Uninstall.command; do
  [ -f "$here/$f" ] || fail "$f not found in $here"
done

echo "==> swift build (release, universal) for version $version"
cd "$pkg"
swift build -c release --arch arm64 --arch x86_64 || fail "swift build failed (see the compiler errors above)"
bin_dir="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
exe="$bin_dir/ClaudeProgress"
[ -x "$exe" ] || fail "built executable not found at $exe"
echo "    executable: $exe"
lipo -info "$exe" || true

echo "==> assembling $app"
rm -rf "$dist/mac-stage" "$zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$exe" "$app/Contents/MacOS/ClaudeProgress"
chmod 755 "$app/Contents/MacOS/ClaudeProgress"
for f in hook.js settings-hooks.js demo.js VERSION; do
  cp "$repo/$f" "$app/Contents/Resources/$f"
done

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Claude Progress</string>
  <key>CFBundleDisplayName</key>
  <string>Claude Progress</string>
  <key>CFBundleExecutable</key>
  <string>ClaudeProgress</string>
  <key>CFBundleIdentifier</key>
  <string>com.nyuwawen.claudeprogress</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleShortVersionString</key>
  <string>$version</string>
  <key>CFBundleVersion</key>
  <string>$version</string>
  <key>LSUIElement</key>
  <true/>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSHumanReadableCopyright</key>
  <string>MIT License</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist" || fail "Info.plist is not valid"

echo "==> ad-hoc signing"
codesign --force --deep -s - "$app" || fail "codesign failed"
codesign --verify --verbose=2 "$app" || fail "codesign --verify failed"

echo "==> zipping"
cp "$here/Install.command" "$here/Uninstall.command" "$stage/"
chmod 755 "$stage/Install.command" "$stage/Uninstall.command"
ditto -c -k --sequesterRsrc --keepParent "$stage" "$zip" || fail "ditto could not create $zip"
echo "==> done: $zip"
unzip -l "$zip" | tail -n 3
