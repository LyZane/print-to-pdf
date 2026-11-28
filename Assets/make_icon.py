#!/usr/bin/env python3
from pathlib import Path
import subprocess
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "Assets"
SOURCE = ASSETS / "icon.svg"
ICON = ASSETS / "icon-1024.png"
ICONSET = ASSETS / "AppIcon.iconset"
ICONSET.mkdir(parents=True, exist_ok=True)

subprocess.run(
    ["sips", "-s", "format", "png", str(SOURCE), "--out", str(ICON)],
    check=True,
    stdout=subprocess.DEVNULL,
)
entries = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
with Image.open(ICON) as image:
    for name, pixels in entries:
        image.resize((pixels, pixels), Image.Resampling.LANCZOS).save(ICONSET / name)
subprocess.run(["iconutil", "-c", "icns", str(ICONSET), "-o", str(ROOT / "Resources" / "AppIcon.icns")], check=True)
print(ICON)
