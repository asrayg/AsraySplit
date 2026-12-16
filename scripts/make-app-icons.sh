#!/bin/sh
# Regenerates every app icon and its Settings → App icon preview from scripts/make-app-icon.swift.
# The crew build's photo icon (AppIcon-Crew) is a photo, not generated, so it isn't touched.
set -eu
cd "$(dirname "$0")/.."
A=AsraySplit/Resources/Assets.xcassets
render() { # style, appiconset name, png name, preview name
  swift scripts/make-app-icon.swift "$A/$2.appiconset/$3" "$1"
  sips -Z 240 "$A/$2.appiconset/$3" --out "$A/IconPreview-$4.imageset/IconPreview-$4.png" >/dev/null
}
render default AppIcon AppIcon-1024.png Default
render classic AppIcon-Classic AppIcon-Classic-1024.png Classic
render sunset AppIcon-Sunset AppIcon-Sunset-1024.png Sunset
render ocean AppIcon-Ocean AppIcon-Ocean-1024.png Ocean
render midnight AppIcon-Midnight AppIcon-Midnight-1024.png Midnight
python3 scripts/make-launch-icon.py
echo "Icons regenerated."
