#!/usr/bin/env python3

import json
import shutil
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
ARTWORK = ROOT / "artwork/Sleepy.svg"
ASSETS = ROOT / "Sleepy/Support/Assets.xcassets"
SVG_NAMESPACE = {"svg": "http://www.w3.org/2000/svg"}


def logo_path(artwork, name):
    path = artwork.find(f"./svg:defs/svg:path[@id='{name}']", SVG_NAMESPACE)
    if path is None or not path.get("d"):
        raise SystemExit(f"Missing {name} path in {ARTWORK.name}.")
    return path.attrib["d"]


def menu_bar_icon(crescent, spark, crescent_style):
    return f'''\
<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">
  <!-- Generated from artwork/Sleepy.svg by scripts/generate-logo-assets.py. -->
  <path {crescent_style}
        d="{crescent}"/>
  <path fill="#000"
        d="{spark}"/>
</svg>
'''.encode("utf-8")


def main():
    renderer = shutil.which("rsvg-convert")
    if renderer is None:
        raise SystemExit("Install librsvg to make rsvg-convert available on PATH.")

    artwork = ET.parse(ARTWORK).getroot()
    crescent = logo_path(artwork, "crescent")
    spark = logo_path(artwork, "spark")
    generated = {
        ASSETS / "MenuBarIcon.imageset/MoonOutline.svg": menu_bar_icon(
            crescent, spark, 'fill="none" stroke="#000" stroke-width="1.15" stroke-linejoin="round"'
        ),
        ASSETS / "MenuBarActiveIcon.imageset/MoonFilled.svg": menu_bar_icon(crescent, spark, 'fill="#000"'),
    }

    app_icons = ASSETS / "AppIcon.appiconset"
    catalog = json.loads((app_icons / "Contents.json").read_text(encoding="utf-8"))
    for image in catalog["images"]:
        output = app_icons / image["filename"]
        if output in generated:
            continue
        width, height = map(int, image["size"].split("x"))
        scale = int(image["scale"].removesuffix("x"))
        generated[output] = subprocess.check_output(
            [renderer, "--width", str(width * scale), "--height", str(height * scale), str(ARTWORK)]
        )

    for output, contents in generated.items():
        if not output.exists() or output.read_bytes() != contents:
            output.write_bytes(contents)


if __name__ == "__main__":
    main()
