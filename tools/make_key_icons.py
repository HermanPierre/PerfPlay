#!/usr/bin/env python3
"""Draw the remote-key glyphs used by app/components/KeyHint.qml into app/images/ (stdlib only).

White glyphs on transparent, exact display size (KeyHint shows them 1:1), 8x8 supersampled edges.
Run again only to change a glyph: python3 tools/make_key_icons.py
"""
import math
import struct
import zlib
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "app" / "images"
SS = 8  # supersampling per axis


def png(path, w, h, alpha, rgb=(255, 255, 255)):
    rows = b"".join(b"\x00" + b"".join(struct.pack("4B", rgb[0], rgb[1], rgb[2], a) for a in alpha[y * w:(y + 1) * w])
                    for y in range(h))
    chunk = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def tri(a, b, c):
    def inside(x, y):
        d1 = (x - b[0]) * (a[1] - b[1]) - (a[0] - b[0]) * (y - b[1])
        d2 = (x - c[0]) * (b[1] - c[1]) - (b[0] - c[0]) * (y - c[1])
        d3 = (x - a[0]) * (c[1] - a[1]) - (c[0] - a[0]) * (y - a[1])
        return not ((d1 < 0 or d2 < 0 or d3 < 0) and (d1 > 0 or d2 > 0 or d3 > 0))
    return inside


def arc(cx, cy, r, t, a0, a1):
    """Ring of radius r and thickness t between angles a0..a1 (degrees, 0 = right, counter-clockwise, y up)."""
    def inside(x, y):
        dx, dy = x - cx, cy - y
        a = math.degrees(math.atan2(dy, dx)) % 360
        return abs(math.hypot(dx, dy) - r) <= t / 2 and (a0 <= a <= a1)
    return inside


def seg(x0, y0, x1, y1, t):
    """Thick line segment of width t."""
    def inside(x, y):
        dx, dy = x1 - x0, y1 - y0
        k = max(0, min(1, ((x - x0) * dx + (y - y0) * dy) / (dx * dx + dy * dy)))
        return math.hypot(x - x0 - k * dx, y - y0 - k * dy) <= t / 2
    return inside


def render(w, h, shapes):
    alpha = []
    for y in range(h):
        for x in range(w):
            hits = sum(any(s(x + (i + .5) / SS, y + (j + .5) / SS) for s in shapes)
                       for i in range(SS) for j in range(SS))
            alpha.append(round(255 * hits / (SS * SS)))
    return alpha


ICONS = {
    # ◀ ▶
    "leftright": (32, 16, [tri((2, 8), (12, 2), (12, 14)), tri((30, 8), (20, 2), (20, 14))]),
    # ▲ ▼
    "updown": (32, 16, [tri((8, 2), (2, 13), (14, 13)), tri((24, 14), (18, 3), (30, 3))]),
    # ↩ (back): a half ring opening to the left with an arrow head at its lower end
    "back": (20, 16, [arc(11, 8, 5.5, 2.6, 270, 360), arc(11, 8, 5.5, 2.6, 0, 90),
                      lambda x, y: 4 <= x <= 11 and 1.2 <= y <= 3.8,
                      lambda x, y: 4 <= x <= 11 and 12.2 <= y <= 14.8,
                      tri((1, 13.5), (6, 9.5), (6, 17.5))]),
    # ✓ for the watched badge on posters
    "check": (16, 16, [seg(3, 8.5, 6.5, 12, 2.6), seg(6.5, 12, 13, 4, 2.6)]),
    # ⤓ for the blue "copy on the Freebox" badge: arrow down onto a base line
    "download": (16, 16, [seg(8, 1.5, 8, 8, 2.6), tri((3.2, 7), (12.8, 7), (8, 11.8)), seg(3, 14.3, 13, 14.3, 2.2)]),
    # magnifier for the search buttons (Home tile, Library bar); a black copy for focused (yellow) buttons
    "search": (40, 40, [arc(16.5, 16.5, 10.5, 4, 0, 360), seg(24, 24, 36, 36, 5)]),
    # ⌄ under the player timeline: Down opens the episode strip
    "chevron": (32, 14, [seg(4, 3, 16, 11, 3), seg(16, 11, 28, 3, 3)]),
}

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for name, (w, h, shapes) in ICONS.items():
        alpha = render(w, h, shapes)
        assert any(alpha), name  # self-check: every glyph draws something
        out = OUT / (name + ".png" if name in ("check", "download", "search", "chevron") else f"key-{name}.png")
        png(out, w, h, alpha)
        if name == "search":
            png(OUT / "search-dark.png", w, h, alpha, (0, 0, 0))
        print("wrote", out)
    # Avatar mask: page colour (#101014, main.qml backdrop) around a transparent disc, laid over square
    # profile pictures so they look round without a shader effect.
    alpha = render(150, 150, [lambda x, y: math.hypot(x - 75, y - 75) > 75])
    png(OUT / "avatar-mask.png", 150, 150, alpha, (16, 16, 20))
    print("wrote", OUT / "avatar-mask.png")
