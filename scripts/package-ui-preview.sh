#!/bin/bash
# Package the existing local candidate for a separate, in-memory demo.
set -euo pipefail
cd "$(dirname "$0")/.."
base="${VIBE_DIST_DIR:-$PWD/dist}"
source_app="$base/VibeMonitoring-VPN.app"
preview="$base/VibeMonitoring Preview.app"
codesign --verify --deep --strict "$source_app"
if [[ -e "$preview" ]]; then
    echo "Choose a clean output folder for the preview." >&2
    exit 1
fi

work="$(mktemp -d "$base/.preview.XXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/VibeMonitoring Preview.app"
mkdir -p "$app/Contents/MacOS"
cp "$source_app/Contents/MacOS/VibeMonitoring" "$app/Contents/MacOS/VibeMonitoringPreview"
cp -R "$source_app/Contents/Resources" "$app/Contents/"
python3 - "$source_app/Contents/Info.plist" "$app/Contents/Info.plist" <<'PY'
from pathlib import Path
import plistlib
import sys
info = plistlib.loads(Path(sys.argv[1]).read_bytes())
info.update(CFBundleIdentifier="dev.vibemonitoring.preview",
            CFBundleName="VibeMonitoring Preview",
            CFBundleDisplayName="VibeMonitoring Preview",
            CFBundleExecutable="VibeMonitoringPreview",
            LSUIElement=False)
for key in ["NSSystemExtensionUsageDescription", "NSAppleEventsUsageDescription"]:
    info.pop(key, None)
Path(sys.argv[2]).write_bytes(plistlib.dumps(info))
PY
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
mv "$app" "$preview"
printf 'Local UI preview: %s\n' "$preview"
