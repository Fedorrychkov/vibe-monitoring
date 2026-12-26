#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/version.sh

export VIBE_BUILD_VPN=0
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
APP_DIR="${VIBE_DIST_DIR:-$PWD/dist}/VibeMonitoring.app"
if [[ -e "$APP_DIR/Contents/Library/SystemExtensions" ]]; then
    echo "Use a clean VIBE_DIST_DIR for the monitoring-only app." >&2
    exit 1
fi
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp -R Assets/en.lproj Assets/ru.lproj "$APP_DIR/Contents/Resources/"
cp LICENSE "$APP_DIR/Contents/Resources/VibeMonitoring-LICENSE"
cp Assets/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$BIN_DIR/VibeMonitoring" "$APP_DIR/Contents/MacOS/.VibeMonitoring.new"
mv -f "$APP_DIR/Contents/MacOS/.VibeMonitoring.new" "$APP_DIR/Contents/MacOS/VibeMonitoring"
cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.vibemonitoring.app</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleName</key><string>VibeMonitoring</string>
  <key>CFBundleDisplayName</key><string>VibeMonitoring</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>VibeMonitoring</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VIBE_VERSION</string>
  <key>CFBundleVersion</key><string>$VIBE_BUILD</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe Telegram voice messages on this Mac when you enable dictation.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
printf '\nBuilt: %s\n' "$APP_DIR"
