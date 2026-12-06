#!/usr/bin/env python3
"""Writes print files for the four shop stickers, at PRINT_PX square.

The ring stickers are drawn from vectors: typeme.it six times round the
ring in DM Mono, a square in each meeting hue between them (read from
TypeMeIt/CloudColor.swift) and the puff from TypeMeIt/Support/Icon/puff.svg,
laid out to match web/stickers/ring-*.png. Each also gets an .svg. The cloud
stickers are photos, so they are scaled up from web/stickers/cloud-*.png.

Every file is a full square in the sticker's background colour, so a cut a
little off the circle leaves no white edge.

Usage: Scripts/sticker-print.py <output dir>
Needs rsvg-convert, Pillow and fontTools.
"""
import math
import pathlib
import re
import subprocess
import sys

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent
STICKERS = ROOT / "web" / "stickers"
# 600 dpi at the shop's 5 cm sticker; print shops ask for 300.
PRINT_PX = 1200
STICKER_CM = 5
# Hues between the words, clockwise from twelve o'clock, as the puff loader lights.
HUE_ORDER = ["coral", "amber", "lemon", "mint", "sky", "lavender"]
WORD = "typeme.it"

# Layout in the 480-unit space of web/stickers/ring-*.png, fitted to those files.
CANVAS = 480
FONT_SIZE = 26.75
BASELINE_RADIUS = 192.25
LETTER_PITCH_DEGREES = 5.0
SEPARATOR_RADIUS = 201.5
SEPARATOR_SIZE = 6
PUFF_SCALE = 5.276
PUFF_CENTRE = (237.62, 242.83)
PUFF_STROKE = 15.75
# Inset that covers the anti-aliased rim of the 480 px cloud discs.
CLOUD_RIM_PX = 12

LIGHT = "#f0f0f0"
DARK = "#141414"
RINGS = {"ring-white": (LIGHT, DARK), "ring-black": (DARK, LIGHT)}
CLOUDS = ["cloud-white", "cloud-black"]


def hues():
    swift = (ROOT / "TypeMeIt" / "CloudColor.swift").read_text()
    by_name = {
        name: "#%02x%02x%02x" % tuple(round(float(v) * 255) for v in rgb)
        for name, *rgb in re.findall(r"case \.(\w+): NSColor\(srgbRed: ([\d.]+), green: ([\d.]+), blue: ([\d.]+)", swift)
    }
    return [by_name[name] for name in HUE_ORDER]


def ring_svg(background, ink):
    font = TTFont(ROOT / "Scripts" / "store" / "fonts" / "DMMono-Regular.ttf")
    glyphs = font.getGlyphSet()
    cmap = font.getBestCmap()
    scale = FONT_SIZE / font["head"].unitsPerEm
    puff = re.findall(r'd="([^"]+)"', (ROOT / "TypeMeIt" / "Support" / "Icon" / "puff.svg").read_text())
    words = len(HUE_ORDER)
    step = 360 / words
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{PRINT_PX}" height="{PRINT_PX}" viewBox="0 0 {CANVAS} {CANVAS}">',
        f'<rect width="{CANVAS}" height="{CANVAS}" fill="{background}"/>',
    ]
    middle = CANVAS / 2
    for index, hue in enumerate(hues()):
        word_centre = step * (index + 0.5)
        for position, letter in enumerate(WORD):
            glyph = cmap[ord(letter)]
            pen = SVGPathPen(glyphs)
            advance = glyphs[glyph].width * scale
            glyphs[glyph].draw(TransformPen(pen, (scale, 0, 0, -scale, -advance / 2, 0)))
            angle = word_centre + (position - (len(WORD) - 1) / 2) * LETTER_PITCH_DEGREES
            if pen.getCommands():
                parts.append(
                    f'<path fill="{ink}" transform="translate({middle} {middle}) rotate({angle:.4f}) '
                    f'translate(0 {-BASELINE_RADIUS})" d="{pen.getCommands()}"/>'
                )
        separator = math.radians(step * index)
        x = middle + SEPARATOR_RADIUS * math.sin(separator) - SEPARATOR_SIZE / 2
        y = middle - SEPARATOR_RADIUS * math.cos(separator) - SEPARATOR_SIZE / 2
        parts.append(f'<rect x="{x:.3f}" y="{y:.3f}" width="{SEPARATOR_SIZE}" height="{SEPARATOR_SIZE}" fill="{hue}"/>')
    view = re.search(r'viewBox="0 0 (\S+) ', (ROOT / "TypeMeIt" / "Support" / "Icon" / "puff.svg").read_text())
    half = float(view.group(1)) / 2
    parts.append(
        f'<g transform="translate({PUFF_CENTRE[0]} {PUFF_CENTRE[1]}) scale({PUFF_SCALE}) translate(-{half} -{half})" '
        f'fill="none" stroke="{ink}" stroke-width="{PUFF_STROKE / PUFF_SCALE}" stroke-linecap="round" stroke-linejoin="round">'
    )
    parts += [f'<path d="{d}"/>' for d in puff]
    parts.append("</g></svg>")
    return "\n".join(parts)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    dpi = PRINT_PX / (STICKER_CM / 2.54)
    for name, (background, ink) in RINGS.items():
        (out / f"{name}.svg").write_text(ring_svg(background, ink))
        subprocess.run(["rsvg-convert", out / f"{name}.svg", "-o", out / f"{name}.png"], check=True)
        Image.open(out / f"{name}.png").convert("RGB").save(out / f"{name}.png", dpi=(dpi, dpi))
    for name in CLOUDS:
        source = Image.open(STICKERS / f"{name}.png").convert("RGBA")
        background = source.getpixel((source.width // 2, CLOUD_RIM_PX))
        sticker = Image.new("RGBA", (PRINT_PX, PRINT_PX), background)
        sticker.alpha_composite(source.resize((PRINT_PX, PRINT_PX), Image.LANCZOS))
        outside = Image.new("L", sticker.size, 255)
        ImageDraw.Draw(outside).ellipse((CLOUD_RIM_PX, CLOUD_RIM_PX, PRINT_PX - CLOUD_RIM_PX, PRINT_PX - CLOUD_RIM_PX), fill=0)
        sticker.paste(background, (0, 0, PRINT_PX, PRINT_PX), outside)
        sticker.convert("RGB").save(out / f"{name}.png", dpi=(dpi, dpi))
    print(f"wrote {', '.join(sorted(p.name for p in out.iterdir()))} to {out}")


if __name__ == "__main__":
    main()
