#!/usr/bin/env python3
"""Draws the app icons from the Echo mark: a dot and two arcs spreading to its
right, each fainter than the last (a sound and its echoes), white on black.
The same geometry as EchoLogo in Theme.swift.

No dependencies: PNGs are written with zlib. Run from the repository root:
    python3 tools/make-icons.py
"""
import json
import os
import struct
import zlib

import math

# The mark on a unit square: (centre x, centre y) of the dot and the arcs,
# the dot's radius, each arc's radius and opacity, the stroke width and the
# arcs' half-angle (radians).
CENTER = (0.29, 0.5)
DOT = 0.115
ARCS = [(0.32, 0.6), (0.52, 0.3)]
STROKE = 0.11
HALF_ANGLE = math.radians(48)
BLACK = (10, 10, 10, 255)  # the app's background (Mono.background)
WHITE = (244, 244, 244, 255)  # the mark as the welcome screen draws it
CLEAR = (0, 0, 0, 0)


def png(path, width, height, rows):
    """rows: a list of `height` bytes objects of width*4 RGBA bytes."""
    raw = b"".join(b"\x00" + r for r in rows)

    def chunk(kind, data):
        c = struct.pack(">I", len(data)) + kind + data
        return c + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9))
    data += chunk(b"IEND", b"")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def rounded_mask(width, height, inset, radius, samples=4):
    """Coverage (0..1) of a rounded rectangle, per pixel, antialiased at the corners.
    Returns a function (x, y) -> coverage."""
    left, top = inset, inset
    right, bottom = width - inset, height - inset

    def inside(px, py):
        if px < left or px > right or py < top or py > bottom:
            return False
        cx = min(max(px, left + radius), right - radius)
        cy = min(max(py, top + radius), bottom - radius)
        return (px - cx) ** 2 + (py - cy) ** 2 <= radius ** 2

    def coverage(x, y):
        # Only the corner regions need sampling.
        near_x = x < left + radius + 1 or x > right - radius - 1
        near_y = y < top + radius + 1 or y > bottom - radius - 1
        if not (near_x and near_y):
            if left <= x and x + 1 <= right and top <= y and y + 1 <= bottom:
                return 1.0
            if x + 1 <= left or x >= right or y + 1 <= top or y >= bottom:
                return 0.0
        hits = 0
        for i in range(samples):
            for j in range(samples):
                if inside(x + (i + 0.5) / samples, y + (j + 0.5) / samples):
                    hits += 1
        return hits / (samples * samples)

    return coverage


def mark_alpha(u, v, unit):
    """Opacity of the mark at (u, v), in unit-square coordinates; `unit` is one
    pixel in those coordinates (edges antialiased over about a pixel)."""
    dx, dy = u - CENTER[0], v - CENTER[1]
    r = math.hypot(dx, dy)

    def cover(d):
        return min(1.0, max(0.0, 0.5 - d / unit))

    alpha = cover(r - DOT)
    angle = abs(math.atan2(dy, dx))
    for radius, opacity in ARCS:
        if angle <= HALF_ANGLE:
            d = abs(r - radius) - STROKE / 2
        else:  # past the arc's end: the round cap
            ex = CENTER[0] + radius * math.cos(HALF_ANGLE)
            ey = CENTER[1] + radius * math.sin(HALF_ANGLE) * (1 if dy > 0 else -1)
            d = math.hypot(u - ex, v - ey) - STROKE / 2
        alpha = max(alpha, opacity * cover(d))
    return alpha


def render(width, height, background, mark_size, mark_color=WHITE, shape=None):
    """A canvas filled with `background` (or clipped to `shape`, a coverage
    function), the mark centred, `mark_size` pixels wide."""
    ox = (width - mark_size) / 2
    oy = (height - mark_size) / 2
    unit = 1 / mark_size
    x0, x1 = max(0, int(ox) - 1), min(width, int(ox + mark_size) + 2)
    y0, y1 = max(0, int(oy) - 1), min(height, int(oy + mark_size) + 2)
    bg = bytes(background)
    rows = []
    for y in range(height):
        if shape is None:
            row = bytearray(bg * width)
        else:
            row = bytearray(width * 4)
            for x in range(width):
                c = shape(x, y)
                if c > 0:
                    row[x * 4:x * 4 + 4] = bytes((background[0], background[1], background[2], round(background[3] * c)))
        if y0 <= y < y1:
            v = (y + 0.5 - oy) / mark_size
            for x in range(x0, x1):
                a = mark_alpha((x + 0.5 - ox) / mark_size, v, unit)
                if a <= 0:
                    continue
                under = row[x * 4:x * 4 + 4]
                ua = under[3] / 255
                out_a = a + ua * (1 - a)
                px = [round((mark_color[i] * a + under[i] * ua * (1 - a)) / out_a) if out_a > 0 else 0 for i in range(3)]
                row[x * 4:x * 4 + 4] = bytes(px + [round(out_a * 255)])
        rows.append(bytes(row))
    return width, height, rows


def write(path, canvas):
    png(path, *canvas)


def contents(path, payload):
    os.makedirs(path, exist_ok=True)
    with open(os.path.join(path, "Contents.json"), "w") as f:
        json.dump(payload, f, indent=2)
        f.write("\n")


INFO = {"author": "xcode", "version": 1}


def ios(root):
    catalog = os.path.join(root, "Monochrome/iOS/Assets.xcassets")
    contents(catalog, {"info": INFO})
    icon = os.path.join(catalog, "AppIcon.appiconset")
    write(os.path.join(icon, "AppIcon.png"), render(1024, 1024, BLACK, 640))
    contents(icon, {"images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
                    "info": INFO})


def mac(root):
    catalog = os.path.join(root, "Monochrome/macOS/Assets.xcassets")
    contents(catalog, {"info": INFO})
    icon = os.path.join(catalog, "AppIcon.appiconset")
    images = []
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            # macOS icon grid: the rounded square takes 824/1024 of the canvas.
            inset = px * 100 / 1024
            radius = px * 185 / 1024
            shape = rounded_mask(px, px, inset, radius)
            write(os.path.join(icon, name), render(px, px, BLACK, round(px * 0.52), shape=shape))
            images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
    contents(icon, {"images": images, "info": INFO})


def tvos(root):
    catalog = os.path.join(root, "Monochrome/tvOS/Assets.xcassets")
    contents(catalog, {"info": INFO})
    brand = os.path.join(catalog, "App Icon & Top Shelf Image.brandassets")

    def stack(name, sizes):
        """A layered icon: a black back layer and the mark on a clear front layer."""
        path = os.path.join(brand, f"{name}.imagestack")
        contents(path, {"info": INFO, "layers": [{"filename": "Front.imagestacklayer"},
                                                  {"filename": "Back.imagestacklayer"}]})
        for layer, background, mark in (("Front", CLEAR, True), ("Back", BLACK, False)):
            layer_path = os.path.join(path, f"{layer}.imagestacklayer")
            contents(layer_path, {"info": INFO})
            images_path = os.path.join(layer_path, "Content.imageset")
            images = []
            for (w, h), scale in sizes:
                file = f"{layer.lower()}{'@2x' if scale == 2 else ''}.png"
                color = WHITE if mark else background
                write(os.path.join(images_path, file), render(w, h, background, round(h * 0.62), mark_color=color))
                images.append({"filename": file, "idiom": "tv", "scale": f"{scale}x"})
            contents(images_path, {"images": images, "info": INFO})

    stack("App Icon", [((400, 240), 1), ((800, 480), 2)])
    stack("App Icon - App Store", [((1280, 768), 1)])

    def top_shelf(name, sizes):
        path = os.path.join(brand, f"{name}.imageset")
        images = []
        for (w, h), scale in sizes:
            file = f"{name.lower().replace(' ', '-')}{'@2x' if scale == 2 else ''}.png"
            write(os.path.join(path, file), render(w, h, BLACK, round(h * 0.44)))
            images.append({"filename": file, "idiom": "tv", "scale": f"{scale}x"})
        contents(path, {"images": images, "info": INFO})

    top_shelf("Top Shelf Image", [((1920, 720), 1), ((3840, 1440), 2)])
    top_shelf("Top Shelf Image Wide", [((2320, 720), 1), ((4640, 1440), 2)])

    contents(brand, {"assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ], "info": INFO})


if __name__ == "__main__":
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ios(root)
    mac(root)
    tvos(root)
    print("Icons written.")
