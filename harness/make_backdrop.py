#!/usr/bin/python3
"""Writes harness/backdrop.png: a 2880x1800 'desktop' with what glass must show well:
fine text, a grid, saturated colour bands, a dark half and a bright half."""
from PIL import Image, ImageDraw, ImageFont
import math, os
W, H = 2880, 1800
im = Image.new("RGB", (W, H))
px = im.load()
for y in range(H):
    for x in range(0, W):
        t = x / W
        # dark wallpaper on the left, bright on the right, with soft colour waves
        base = 30 + 200 * (0.5 + 0.5 * math.tanh((t - 0.55) * 8))
        r = base * (0.6 + 0.4 * math.sin(y * 0.004 + t * 3))
        g = base * (0.6 + 0.4 * math.sin(y * 0.003 + 2 + t * 2))
        b = base * (0.7 + 0.3 * math.sin(y * 0.005 + 4))
        px[x, y] = (int(r), int(g), int(b))
d = ImageDraw.Draw(im)
for x in range(0, W, 80):
    d.line([(x, 0), (x, H)], fill=(255, 255, 255) if x < W * 0.55 else (0, 0, 0), width=2)
for y in range(0, H, 80):
    d.line([(0, y), (W, y)], fill=(255, 255, 255) if y % 160 == 0 else (128, 128, 128), width=2)
bands = [(255, 59, 48), (255, 149, 0), (255, 204, 0), (52, 199, 89), (0, 122, 255), (175, 82, 222)]
for i, c in enumerate(bands):
    d.rectangle([200 + i * 400, 1380, 560 + i * 400, 1700], fill=c)
font = None
for f in ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"]:
    if os.path.exists(f):
        font = ImageFont.truetype(f, 34); big = ImageFont.truetype(f, 120); break
text = "The quick brown fox jumps over the lazy dog 0123456789 — Lens glass v2"
for i in range(12):
    col = (255, 255, 255) if i % 2 == 0 else (20, 20, 20)
    d.text((60, 120 + i * 90), text, fill=col, font=font)
d.text((1500, 300), "LIQUID", fill=(0, 0, 0), font=big)
d.text((240, 700), "GLASS", fill=(255, 255, 255), font=big)
im.save(os.path.join(os.path.dirname(__file__), "backdrop.png"))
print("wrote backdrop.png")
