#!/bin/bash
# Read-only preflight for a local VPN install. Never activate or replace extensions.
set -euo pipefail
app="${1:?Pass the prepared VibeMonitoring.app path}"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
for bundle in "$app" "$app"/Contents/Library/SystemExtensions/dev.vibemonitoring.app.{tunnel,lock}.systemextension; do
    codesign --verify --strict "$bundle"
    spctl --assess --type execute --verbose=2 "$bundle"
done
