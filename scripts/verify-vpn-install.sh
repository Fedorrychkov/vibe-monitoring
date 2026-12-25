#!/bin/bash
# Read-only preflight. Pass the signed app and the JSON from notarytool log.
set -euo pipefail
app="${1:?Pass the prepared VibeMonitoring.app path}"
report="${2:?Pass the notarytool log JSON path}"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
# Gatekeeper assesses the host. A system extension is not a standalone app.
spctl --assess --type execute --verbose=2 "$app"
python3 - "$app" "$report" <<'PY'
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

app, report = map(Path, sys.argv[1:])
log = json.loads(report.read_bytes())
if log.get("status") != "Accepted":
    sys.exit("Apple has not accepted this submission")
extensions = app / "Contents/Library/SystemExtensions"
for bundle in (app, extensions / "dev.vibemonitoring.app.tunnel.systemextension",
               extensions / "dev.vibemonitoring.app.lock.systemextension"):
    subprocess.run(["codesign", "--verify", "--strict", "--check-notarization", bundle], check=True)
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    executable = bundle / "Contents/MacOS" / info["CFBundleExecutable"]
    arches = subprocess.check_output(["lipo", "-archs", executable], text=True).split()
    if not arches:
        sys.exit(f"No executable slices in {bundle.name}")
    for arch in arches:
        details = subprocess.run(["codesign", "-dv", "--arch", arch, "--verbose=4", bundle],
                                 check=True, capture_output=True, text=True).stderr
        digest = re.search(r"^CDHash=([0-9a-f]+)$", details, re.MULTILINE)
        if not digest or not any(item["arch"] == arch and item["cdhash"] == digest[1]
                                 for item in log["ticketContents"]):
            sys.exit(f"Missing from accepted ticket: {bundle.name} ({arch})")
        print(f"Verified in Apple ticket: {bundle.name} ({arch})")
PY
