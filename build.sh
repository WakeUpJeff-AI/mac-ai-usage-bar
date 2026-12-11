#!/bin/zsh
# Builds "AI Usage Bar.app" into ./build. Needs only Apple's command line tools
# (run `xcode-select --install` once if `swiftc` is missing). No Xcode, no packages, no downloads.
#
#   ./build.sh              build for this Mac
#   UNIVERSAL=1 ./build.sh  build for both Apple Silicon and Intel Macs
set -euo pipefail
cd "${0:A:h}"

VERSION="1.0.0"
MIN_MACOS="13.0"
APP="build/AI Usage Bar.app"
BIN="$APP/Contents/MacOS/ai-usage-bar"
SOURCES=(Sources/*.swift)
FLAGS=(-O -swift-version 5 -framework AppKit -framework CoreServices -framework Security -framework ServiceManagement -framework UserNotifications)

if ! command -v swiftc >/dev/null; then
  echo "swiftc not found. Run this once, then try again:  xcode-select --install" >&2
  exit 1
fi

rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  swiftc $FLAGS $SOURCES -target "arm64-apple-macos$MIN_MACOS" -o build/arm64
  swiftc $FLAGS $SOURCES -target "x86_64-apple-macos$MIN_MACOS" -o build/x86_64
  lipo -create build/arm64 build/x86_64 -output "$BIN"
  rm build/arm64 build/x86_64
else
  swiftc $FLAGS $SOURCES -target "$(uname -m)-apple-macos$MIN_MACOS" -o "$BIN"
fi
# Leave no local symbols (and no source paths) in the program file.
strip -x "$BIN" 2>/dev/null || true

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>AI Usage Bar</string>
  <key>CFBundleDisplayName</key><string>AI Usage Bar</string>
  <key>CFBundleIdentifier</key><string>io.github.wakeupjeff-ai.ai-usage-bar</string>
  <key>CFBundleExecutable</key><string>ai-usage-bar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run on the Mac that built it. There is no Apple Developer ID.
codesign --force --sign - "$APP"
echo "Built: $APP"
