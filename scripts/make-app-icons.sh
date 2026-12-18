#!/bin/sh
# Regenerates every app icon and its Settings → App icon preview.
# Alternates: the cat-with-a-mimosa icons are drawn in scripts/icons/cat_mimosa.py and rendered with headless Chrome.
# "Classic" is the earlier coral ticket (scripts/make-ticket-icon.py). AppIcon-Crew is a photo, not generated.
set -eu
cd "$(dirname "$0")/.."
A=AsraySplit/Resources/Assets.xcassets
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
T=$(mktemp -d)
python3 scripts/icons/cat_mimosa.py "$T"
render() { # svg-name appiconset file preview-name
  "$CHROME" --headless=new --disable-gpu --hide-scrollbars --window-size=1024,1024 --screenshot="$T/$1.png" "file://$T/$1.svg" 2>/dev/null
  python3 -c "from PIL import Image; Image.open('$T/$1.png').convert('RGB').save('$A/$2.appiconset/$3')"
  preview "$2" "$3" "$4"
}
preview() { sips -Z 240 "$A/$1.appiconset/$2" --out "$A/IconPreview-$3.imageset/IconPreview-$3.png" >/dev/null; }
# The main icon is the crew group photo (AppIcon-Crew), the same as the TestFlight build.
python3 -c "from PIL import Image; Image.open('$A/AppIcon-Crew.appiconset/AppIcon-Crew-1024.png').convert('RGB').save('$A/AppIcon.appiconset/AppIcon-1024.png')"
preview AppIcon AppIcon-1024.png Default
render midnight AppIcon-Midnight AppIcon-Midnight-1024.png Midnight
render brunch AppIcon-Brunch AppIcon-Brunch-1024.png Brunch
render sunset AppIcon-Sunset AppIcon-Sunset-1024.png Sunset
render line AppIcon-Line AppIcon-Line-1024.png Line
python3 scripts/make-ticket-icon.py "$A/AppIcon-Classic.appiconset/AppIcon-Classic-1024.png" coral
preview AppIcon-Classic AppIcon-Classic-1024.png Classic
python3 scripts/make-launch-icon.py
rm -rf "$T"
echo "Icons regenerated."
