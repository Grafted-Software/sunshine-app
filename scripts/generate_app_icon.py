#!/usr/bin/env python3
"""Generates the placeholder ScreenLens app icon (1024x1024 PNG) using only the
Python standard library. Draws an indigo gradient with a white lens/eye motif.
Replace AppIcon.png with a real icon before release.
"""
import math
import os
import struct
import zlib

SIZE = 1024
SS = 2  # supersampling factor (2x2 box filter on the way down)

OUT = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "App", "Assets.xcassets",
                 "AppIcon.appiconset", "AppIcon.png")
)

TOP = (79, 70, 229)       # indigo   #4F46E5
BOTTOM = (30, 27, 75)     # navy     #1E1B4B
WHITE = (255, 255, 255)

RING_R = 0.30   # lens ring radius, fraction of canvas
RING_W = 0.055  # lens ring stroke half-width, fraction of canvas
DOT_R = 0.085   # inner dot radius, fraction of canvas


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def chunk(typ, data):
    return (struct.pack(">I", len(data)) + typ + data
            + struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF))


def write_png(path, width, height, rgba):
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)  # 8-bit RGBA
    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter: none
        raw += rgba[y * width * 4:(y + 1) * width * 4]
    data = (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
            + chunk(b"IEND", b""))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def main():
    big = SIZE * SS
    center = big / 2.0
    ring_r = RING_R * big
    ring_w = RING_W * big
    dot_r = DOT_R * big

    pixels = bytearray(big * big * 4)
    for y in range(big):
        base = lerp(TOP, BOTTOM, y / (big - 1))
        for x in range(big):
            d = math.hypot(x + 0.5 - center, y + 0.5 - center)
            if abs(d - ring_r) <= ring_w or d <= dot_r:
                r, g, b = WHITE
            else:
                r, g, b = base
            i = (y * big + x) * 4
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255

    # Downsample with a 2x2 box filter.
    out = bytearray(SIZE * SIZE * 4)
    for y in range(SIZE):
        for x in range(SIZE):
            acc = [0, 0, 0, 0]
            for sy in (0, 1):
                for sx in (0, 1):
                    i = ((y * 2 + sy) * big + (x * 2 + sx)) * 4
                    for c in range(4):
                        acc[c] += pixels[i + c]
            o = (y * SIZE + x) * 4
            for c in range(4):
                out[o + c] = acc[c] // 4

    write_png(OUT, SIZE, SIZE, out)
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
