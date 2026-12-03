#!/usr/bin/env python3
"""Render Jester's icon PNGs from the SVG sources in this directory.

Usage: python3 branding/render-icons.py [--check]

Needs rsvg-convert (librsvg). Every output is an opaque 8-bit RGB PNG with
an sRGB chunk, which the iOS AppIcon requires. --check renders nothing and
only verifies that every committed output has the right size and is opaque
RGB.
"""

import struct
import subprocess
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRANDING = ROOT / "branding"

# (source SVG, output PNG, pixel size)
OUTPUTS = [
    ("icon.svg", "app/icon.png", 32),
    ("icon.svg", "app/apple-icon.png", 180),
    ("icon.svg", "public/icons/icon-192.png", 192),
    ("icon.svg", "public/icons/icon-512.png", 512),
    ("icon-maskable.svg", "public/icons/icon-maskable-512.png", 512),
    ("icon.svg", "ios/Jester/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png", 1024),
    ("icon.svg", "extension/firefox/icons/icon-48.png", 48),
    ("icon.svg", "extension/firefox/icons/icon-96.png", 96),
    ("icon.svg", "extension/firefox/icons/icon-128.png", 128),
]

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def read_chunks(data):
    if not data.startswith(PNG_SIGNATURE):
        raise ValueError("not a PNG")
    pos = len(PNG_SIGNATURE)
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        kind = data[pos + 4 : pos + 8]
        yield kind, data[pos + 8 : pos + 8 + length]
        pos += 12 + length


def header(data):
    for kind, body in read_chunks(data):
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
            return width, height, depth, color, interlace
    raise ValueError("PNG has no IHDR")


def unfilter(raw, width, height, bpp):
    stride = width * bpp
    rows, prev, pos = [], bytearray(stride), 0
    for _ in range(height):
        kind = raw[pos]
        line = bytearray(raw[pos + 1 : pos + 1 + stride])
        pos += 1 + stride
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if kind == 1:
                line[i] = (line[i] + a) & 0xFF
            elif kind == 2:
                line[i] = (line[i] + b) & 0xFF
            elif kind == 3:
                line[i] = (line[i] + ((a + b) >> 1)) & 0xFF
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 0xFF
            elif kind != 0:
                raise ValueError(f"unknown PNG filter {kind}")
        rows.append(bytes(line))
        prev = line
    return rows


def chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


def to_opaque_rgb(data):
    width, height, depth, color, interlace = header(data)
    if depth != 8 or color not in (2, 6) or interlace != 0:
        raise ValueError("expected an 8-bit, non-interlaced RGB or RGBA PNG from rsvg-convert")
    bpp = 4 if color == 6 else 3
    raw = zlib.decompress(b"".join(body for kind, body in read_chunks(data) if kind == b"IDAT"))
    out = bytearray()
    for row in unfilter(raw, width, height, bpp):
        if bpp == 4 and any(alpha != 255 for alpha in row[3::4]):
            raise ValueError("icon has transparent pixels; give the SVG a full-bleed background")
        out.append(0)
        for i in range(0, len(row), bpp):
            out += row[i : i + 3]
    return (
        PNG_SIGNATURE
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"sRGB", b"\x00")
        + chunk(b"IDAT", zlib.compress(bytes(out), 9))
        + chunk(b"IEND", b"")
    )


def render(source, size):
    svg = BRANDING / source
    png = subprocess.run(
        ["rsvg-convert", "--width", str(size), "--height", str(size), str(svg)],
        check=True,
        capture_output=True,
    ).stdout
    return to_opaque_rgb(png)


def check():
    failures = []
    for _, output, size in OUTPUTS:
        path = ROOT / output
        if not path.exists():
            failures.append(f"{output}: missing")
            continue
        width, height, depth, color, _ = header(path.read_bytes())
        if (width, height) != (size, size) or (depth, color) != (8, 2):
            failures.append(f"{output}: expected {size}x{size} 8-bit RGB, got {width}x{height} depth {depth} color {color}")
    for failure in failures:
        print(failure, file=sys.stderr)
    return 1 if failures else 0


def main(argv):
    if argv == ["--check"]:
        return check()
    if argv:
        print(__doc__, file=sys.stderr)
        return 2
    for source, output, size in OUTPUTS:
        (ROOT / output).write_bytes(render(source, size))
        print(f"{output} ({size}px) from branding/{source}")
    return check()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
