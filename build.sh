#!/bin/sh
# Builds Decaffeinate.app into ~/Applications. Re-run after editing Sources/.
set -e
cd "$(dirname "$0")"
APP="$HOME/Applications/Decaffeinate.app"
mkdir -p "$APP/Contents/MacOS"
# Universal (Apple Silicon + Intel), runs on macOS 13 Ventura and later.
MIN=13.0
# The VERSION env var wins (a release tag sets it in CI); otherwise the latest git tag, else 0.0.0.
VERSION=${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}
VERSION=${VERSION:-0.0.0}
TMP=$(mktemp -d)
# Every file in Sources/ is one module; main.swift holds the top-level code.
# The header declares the private CGVirtualDisplay classes, which no SDK header has.
H=Sources/CGVirtualDisplay.h
swiftc -O -target arm64-apple-macos$MIN -import-objc-header "$H" Sources/*.swift -o "$TMP/arm64"
swiftc -O -target x86_64-apple-macos$MIN -import-objc-header "$H" Sources/*.swift -o "$TMP/x86_64"
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$APP/Contents/MacOS/Decaffeinate"
rm -rf "$TMP"
mkdir -p "$APP/Contents/Resources"
swift assets/render-icon.swift "$APP/Contents/Resources/AppIcon.icns"
# MIT (sudolabs) and ISC (Lucide) both require their notice in every copy, the release .dmg included.
cp LICENSE "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp io.github.dstmrk.decaffeinate.watchdog.plist "$APP/Contents/Library/LaunchAgents/"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Decaffeinate</string>
  <key>CFBundleIdentifier</key><string>io.github.dstmrk.decaffeinate</string>
  <key>CFBundleName</key><string>Decaffeinate</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>NSHumanReadableCopyright</key><string>Fork of Pilot Light, © 2026 sudolabs. MIT license.</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>$MIN</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>io.github.dstmrk.decaffeinate</string>
    <key>CFBundleURLSchemes</key><array><string>decaffeinate</string></array>
  </dict></array>
</dict></plist>
EOF
codesign -fs - "$APP"
echo "Built $APP"
