#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/version.sh

python3 scripts/fetch-xray.py
VIBE_BUILD_VPN=1 swift build -c release --product VibeMonitoring
VIBE_BUILD_VPN=1 swift build -c release --product VibeTunnel
VIBE_BUILD_VPN=1 swift build -c release --product VibeLock
VIBE_BUILD_VPN=1 swift run -c release vibe-vpn-check
python3 scripts/check-packet-path.py
VPN_BIN_DIR="$(VIBE_BUILD_VPN=1 swift build -c release --show-bin-path)"
VPN_APP_DIR="${VIBE_DIST_DIR:-$PWD/dist}/VibeMonitoring-VPN.app"
VPN_EXTENSION_DIR="$VPN_APP_DIR/Contents/Library/SystemExtensions/dev.vibemonitoring.app.tunnel.systemextension"
VPN_LOCK_DIR="$VPN_APP_DIR/Contents/Library/SystemExtensions/dev.vibemonitoring.app.lock.systemextension"
mkdir -p "$VPN_LOCK_DIR/Contents/MacOS"
mkdir -p "$VPN_APP_DIR/Contents/MacOS" "$VPN_APP_DIR/Contents/Resources" "$VPN_EXTENSION_DIR/Contents/MacOS"
cp "$VPN_BIN_DIR/VibeMonitoring" "$VPN_APP_DIR/Contents/MacOS/.VibeMonitoring.new"
mv -f "$VPN_APP_DIR/Contents/MacOS/.VibeMonitoring.new" "$VPN_APP_DIR/Contents/MacOS/VibeMonitoring"
cp "$VPN_BIN_DIR/VibeTunnel" "$VPN_EXTENSION_DIR/Contents/MacOS/.VibeTunnel.new"
mv -f "$VPN_EXTENSION_DIR/Contents/MacOS/.VibeTunnel.new" "$VPN_EXTENSION_DIR/Contents/MacOS/VibeTunnel"
cp "$VPN_BIN_DIR/VibeLock" "$VPN_LOCK_DIR/Contents/MacOS/.VibeLock.new"
mv -f "$VPN_LOCK_DIR/Contents/MacOS/.VibeLock.new" "$VPN_LOCK_DIR/Contents/MacOS/VibeLock"

python3 - "$VPN_APP_DIR" "$VIBE_VERSION" "$VIBE_BUILD" <<'PY'
import plistlib,sys
from pathlib import Path
app=Path(sys.argv[1])
version,build=sys.argv[2:]
base={
    'CFBundleIdentifier':'dev.vibemonitoring.app', 'CFBundleDevelopmentRegion':'en', 'CFBundleName':'VibeMonitoring',
    'CFBundleDisplayName':'VibeMonitoring', 'CFBundleExecutable':'VibeMonitoring', 'CFBundleIconFile':'AppIcon',
    'CFBundlePackageType':'APPL', 'CFBundleShortVersionString':version, 'CFBundleVersion':build,
    'LSMinimumSystemVersion':'13.0','LSUIElement':True,'NSHighResolutionCapable':True,
    'NSSpeechRecognitionUsageDescription':'Transcribe Telegram voice messages on this Mac when you enable dictation.',
    'NSPrincipalClass':'NSApplication','NSAppTransportSecurity':{'NSAllowsLocalNetworking':True},
    'NSSystemExtensionUsageDescription':'VibeMonitoring uses a separate VPN component to tunnel network traffic independently of the menu app.',
    'NSAppleEventsUsageDescription':'When routing suggestions are on, VibeMonitoring reads the address of the active browser tab to suggest which domains belong to that site. Nothing leaves this Mac.',
}
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(base))
extension=app/'Contents/Library/SystemExtensions/dev.vibemonitoring.app.tunnel.systemextension/Contents/Info.plist'
extension.write_bytes(plistlib.dumps({
    'CFBundleIdentifier':'dev.vibemonitoring.app.tunnel','CFBundleName':'VibeMonitoring Tunnel',
    'CFBundleExecutable':'VibeTunnel','CFBundlePackageType':'SYSX',
    'CFBundleShortVersionString':version,'CFBundleVersion':build,'LSMinimumSystemVersion':'13.0',
    'NSSystemExtensionUsageDescription':'VibeMonitoring tunnels network traffic through the VPN server you select.',
    'NetworkExtension':{
        'NEMachServiceName':'$(TeamIdentifierPrefix)dev.vibemonitoring.app.tunnel.'+build,
        'NEProviderClasses':{'com.apple.networkextension.packet-tunnel':'VibePacketTunnelProvider'},
    },
}))
lock=app/'Contents/Library/SystemExtensions/dev.vibemonitoring.app.lock.systemextension/Contents/Info.plist'
lock.write_bytes(plistlib.dumps({
    'CFBundleIdentifier':'dev.vibemonitoring.app.lock','CFBundleName':'VibeMonitoring Network Lock',
    'CFBundleExecutable':'VibeLock','CFBundlePackageType':'SYSX',
    'CFBundleShortVersionString':version,'CFBundleVersion':build,'LSMinimumSystemVersion':'13.0',
    'NSSystemExtensionUsageDescription':'VibeMonitoring blocks direct network traffic until you explicitly allow it.',
    'NetworkExtension':{
        'NEMachServiceName':'$(TeamIdentifierPrefix)dev.vibemonitoring.app.lock.'+build,
        'NEProviderClasses':{'com.apple.networkextension.filter-packet':'VibePacketLockProvider'},
    },
}))
PY
cp -R Assets/en.lproj Assets/ru.lproj "$VPN_APP_DIR/Contents/Resources/"
cp LICENSE "$VPN_APP_DIR/Contents/Resources/VibeMonitoring-LICENSE"
cp Assets/AppIcon.icns "$VPN_APP_DIR/Contents/Resources/AppIcon.icns"
cp THIRD_PARTY_NOTICES.md "$VPN_APP_DIR/Contents/Resources/THIRD_PARTY_NOTICES.md"
codesign --force --sign - "$VPN_LOCK_DIR"
codesign --force --sign - "$VPN_EXTENSION_DIR"
codesign --force --sign - "$VPN_APP_DIR"
codesign --verify --deep --strict "$VPN_APP_DIR"
printf '\nBuilt VPN candidate: %s\n' "$VPN_APP_DIR"
printf 'Ad-hoc build only: installation/connection is gated until proper signing and provisioning. No network settings were changed.\n'
