#!/bin/sh
# Regenerates every app icon and its Settings → App icon preview.
# Ticket icons come from scripts/make-ticket-icon.py; "Classic" is the earlier split-coin from make-app-icon.swift.
# The crew build's photo icon (AppIcon-Crew) is a photo, not generated, so it isn't touched.
set -eu
cd "$(dirname "$0")/.."
A=AsraySplit/Resources/Assets.xcassets
preview() { sips -Z 240 "$A/$1.appiconset/$2" --out "$A/IconPreview-$3.imageset/IconPreview-$3.png" >/dev/null; }
ticket() { python3 scripts/make-ticket-icon.py "$A/$2.appiconset/$3" "$1"; preview "$2" "$3" "$4"; }
ticket coral AppIcon AppIcon-1024.png Default
ticket ocean AppIcon-Ocean AppIcon-Ocean-1024.png Ocean
ticket forest AppIcon-Forest AppIcon-Forest-1024.png Forest
ticket midnight AppIcon-Midnight AppIcon-Midnight-1024.png Midnight
swift scripts/make-app-icon.swift "$A/AppIcon-Classic.appiconset/AppIcon-Classic-1024.png" default
preview AppIcon-Classic AppIcon-Classic-1024.png Classic
python3 scripts/make-launch-icon.py
echo "Icons regenerated."
