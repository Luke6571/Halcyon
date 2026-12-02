#!/usr/bin/env python3
"""Builds Halcyon's macOS app icon from the master logo.

The logo (design/logo/bird5/halcyon-logo.svg, a 256x256 transparent mark) is placed unchanged on a light
rounded-square tile on Apple's 1024 icon grid, then rendered at every macOS size into
App/Assets.xcassets/AppIcon.appiconset. The composed icon is also saved as design/logo/halcyon-app-icon.svg.

Usage: python3 scripts/make-icon.py [--renderer path/to/render_png.py]
Rendering uses render_png.py from the logo-design skill (headless Chrome, rsvg-convert or cairosvg).
"""
import json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOGO = os.path.join(ROOT, "design/logo/bird5/halcyon-logo.svg")
OUT = os.path.join(ROOT, "App/Assets.xcassets/AppIcon.appiconset")
RENDER = sys.argv[sys.argv.index("--renderer") + 1] if "--renderer" in sys.argv else \
    os.path.expanduser("~/.claude/skills/logo-design/scripts/render_png.py")

SCALE = 2.9   # logo units -> icon pixels (the mark spans about 63% of the tile)
LIFT = 38     # the mark sits low in its own canvas; raise it to the tile's optical centre


def icon_svg() -> str:
    src = open(LOGO).read()
    inner = re.search(r"<svg[^>]*>(.*)</svg>", src, re.S).group(1)
    inner = re.sub(r"<title>.*?</title>", "", inner, flags=re.S)
    offset = 512 - 128 * SCALE
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<defs>
  <linearGradient id="tile" x1="0" y1="0" x2="0.35" y2="1">
    <stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#E6EAF8"/>
  </linearGradient>
  <filter id="shadow" x="-10%" y="-10%" width="120%" height="125%">
    <feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#0B1433" flood-opacity="0.28"/>
  </filter>
</defs>
<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#tile)" filter="url(#shadow)"/>
<rect x="100.5" y="100.5" width="823" height="823" rx="184.5" fill="none" stroke="#0B1433" stroke-opacity="0.06"/>
<g transform="translate({offset:.1f} {offset - LIFT:.1f}) scale({SCALE})">{inner}</g>
</svg>"""


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    svg = icon_svg()
    with tempfile.TemporaryDirectory() as tmp:
        master = os.path.join(tmp, "halcyon-icon.svg")
        open(master, "w").write(svg)
        images = []
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
                subprocess.run([sys.executable, RENDER, master, "-o", os.path.join(OUT, name),
                                "--size", str(points * scale)], check=True, stdout=subprocess.DEVNULL)
                images.append({"idiom": "mac", "size": f"{points}x{points}", "scale": f"{scale}x",
                               "filename": name})
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2, sort_keys=True)
    open(os.path.join(ROOT, "design/logo/halcyon-app-icon.svg"), "w").write(svg)
    print(f"Wrote {len(images)} icons to {OUT}")


if __name__ == "__main__":
    main()
