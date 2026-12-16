"""Renders the launch-screen icon (LaunchIcon.imageset) from the primary app icon, with rounded corners.
Usage: python3 scripts/make-launch-icon.py   (run after scripts/make-app-icons.sh)"""
from pathlib import Path
from PIL import Image, ImageDraw

root = Path(__file__).resolve().parent.parent / "AsraySplit/Resources/Assets.xcassets"
icon = Image.open(root / "AppIcon.appiconset/AppIcon-1024.png").convert("RGBA")
big = 1024 * 4  # supersample the mask for smooth corners
mask = Image.new("L", (big, big), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=int(big * 0.2237), fill=255)
mask = mask.resize((1024, 1024), Image.LANCZOS)
icon.putalpha(mask)
for scale, name in [(1, "LaunchIcon.png"), (2, "LaunchIcon@2x.png"), (3, "LaunchIcon@3x.png")]:
    icon.resize((120 * scale, 120 * scale), Image.LANCZOS).save(root / "LaunchIcon.imageset" / name)
print("Launch icon regenerated.")
