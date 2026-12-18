#!/usr/bin/env python3
"""Draws the Midas app icon.

The brand variants sit on the near-black ground, in the gold ramp of Gold.swift:
  touch   the marble hand, its gold fingertip touching down on the spark (the default)
  serif   the wordmark's own M with its spark
  bust    the crowned head and halo from the gold engraving
  brand   the spark alone
The older variants (monogram, spark, pointer) press a dark symbol into a gold tile.

Usage: python3 tools/make_icon.py [touch|serif|bust|brand|monogram|spark|pointer]   (needs Pillow and numpy)
Writes Resources/AppIcon.png (1024 px) and Resources/AppIcon.icns.
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 4                 # supersampling factor for crisp edges
N = 1024 * S
OUT = Path(__file__).resolve().parent.parent / "Resources"
# Art the brand variants are cut from: the wordmark rasterised white-on-clear (3296 x 1144, from
# Resources/Brand/wordmark.svg) and the engraving from the launch site.
ASSETS = Path(__file__).resolve().parent / "assets"
INK = (26, 18, 8)     # deep espresso, not pure black, so it sits in the gold


def px(v):
    return v * S


def squircle(size, center, half, power=5.0):
    """macOS-style rounded square as an 8-bit mask."""
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32)
    d = np.abs((xs - center) / half) ** power + np.abs((ys - center) / half) ** power
    edge = np.clip((1.0 - d) * half / (power * 0.5), 0, 1)
    return Image.fromarray((edge * 255).astype(np.uint8), "L")


def gold_background(size):
    """Diagonal gold gradient with two soft light pools, like a lit sheet of metal."""
    ys, xs = np.mgrid[0:size, 0:size].astype(np.float32) / size
    t = np.clip((xs * 0.55 + ys * 0.85) / 1.4, 0, 1)
    stops = [(0.00, (255, 236, 160)), (0.30, (253, 204, 84)), (0.62, (240, 160, 34)), (1.00, (190, 98, 10))]
    pos = [p for p, _ in stops]
    img = np.stack([np.interp(t, pos, [c[i] for _, c in stops]) for i in range(3)], axis=-1)

    def pool(cx, cy, radius, color, strength):
        d = np.sqrt((xs - cx) ** 2 + (ys - cy) ** 2) / radius
        a = (np.clip(1 - d, 0, 1) ** 2 * strength)[..., None]
        return img * (1 - a) + np.array(color, np.float32) * a

    img = pool(0.26, 0.20, 0.55, (255, 250, 214), 0.55)   # highlight, upper left
    img = pool(0.86, 0.90, 0.60, (168, 70, 6), 0.45)      # warm shadow, lower right
    return img


def star(center, radius, pinch=0.5, steps=720):
    pts = []
    for i in range(steps):
        th = 2 * np.pi * i / steps
        c, s = abs(np.cos(th)), abs(np.sin(th))
        r = radius / (c ** pinch + s ** pinch) ** (1 / pinch)
        pts.append((center[0] + r * np.cos(th), center[1] + r * np.sin(th)))
    return pts


def scaled(points):
    return [(px(x), px(y)) for x, y in points]


def symbol_mask(variant):
    mask = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(mask)
    if variant == "monogram":
        # A block M: two pillars and a V. Also reads as a two-point crown.
        d.rectangle(scaled([(292, 322), (410, 702)]), fill=255)
        d.rectangle(scaled([(614, 322), (732, 702)]), fill=255)
        d.polygon(scaled([(292, 322), (422, 322), (512, 452), (602, 322), (732, 322), (512, 640)]), fill=255)
    elif variant == "spark":
        # The touch: one large four-point spark and a small companion.
        d.polygon(scaled(star((492, 532), 270, pinch=0.64)), fill=255)
        d.polygon(scaled(star((722, 312), 92, pinch=0.64)), fill=255)
    elif variant == "pointer":
        # A cursor arrow: "point at any window".
        unit = 23.5
        origin = (366, 262)
        shape = [(0, 0), (0, 17), (4.4, 13.2), (7.6, 20.4), (10.9, 19), (7.8, 11.9), (13.4, 11.9)]
        d.polygon(scaled([(origin[0] + x * unit, origin[1] + y * unit) for x, y in shape]), fill=255)
    else:
        sys.exit(f"unknown variant: {variant}")
    return mask


def render(variant, seed=7):
    # 1. Symbol, drawn large and reduced for smooth edges.
    symbol = symbol_mask(variant).resize((1024, 1024), Image.LANCZOS)
    alpha = np.asarray(symbol, np.float32)[..., None] / 255

    # 2. Gold field with the symbol pressed into it.
    img = gold_background(1024)
    # A hairline of light along the symbol's lower-right edge gives a stamped look.
    lip = np.asarray(symbol.filter(ImageFilter.GaussianBlur(2.2)), np.float32) / 255
    lip = np.roll(lip, (3, 3), axis=(0, 1))[..., None]
    img = img + (255 - img) * np.clip(lip - alpha, 0, 1) * 0.35
    img = img * (1 - alpha) + np.array(INK, np.float32) * alpha

    # 3. Film grain over everything: fine noise plus a little coarser clumping.
    rng = np.random.default_rng(seed)
    fine = rng.normal(0, 1, (1024, 1024))
    coarse = np.asarray(
        Image.fromarray(rng.normal(0, 1, (512, 512)).astype(np.float32)).resize((1024, 1024), Image.BILINEAR))
    grain = (fine * 0.75 + coarse * 0.55)[..., None]
    img = np.clip(img + grain * 13.0, 0, 255)

    # 4. Cut to the icon tile and add a soft shadow, per the macOS icon grid (824 pt tile).
    tile = squircle(1024, 512, 412)
    rgba = np.dstack([img, np.asarray(tile, np.float32)]).astype(np.uint8)
    icon = Image.fromarray(rgba, "RGBA")

    shadow_mask = squircle(1024, 512, 412)
    shadow_mask = Image.fromarray(np.roll(np.asarray(shadow_mask), 12, axis=0)).filter(ImageFilter.GaussianBlur(14))
    shadow = Image.new("RGBA", (1024, 1024), (60, 30, 0, 0))
    shadow.putalpha(shadow_mask.point(lambda v: int(v * 0.36)))
    return Image.alpha_composite(shadow, icon)


# The ramp across a piece of metal, as in Gold.stops.
GOLD_RAMP = [(0.00, (120, 89, 38)), (0.20, (201, 161, 82)), (0.40, (255, 242, 199)), (0.54, (209, 168, 87)),
             (0.74, (140, 107, 48)), (0.90, (237, 209, 138)), (1.00, (189, 148, 71))]
BRAND_INK = (7, 7, 7)


def spark_points(center, half, steps=48):
    """The wordmark's spark: four cubic curves, as in Brand.spark."""
    quarter = [((0, -12), (0.9, -5.4), (3.8, -1.8), (12, 0)), ((12, 0), (3.8, 1.8), (0.9, 5.4), (0, 12)),
               ((0, 12), (-0.9, 5.4), (-3.8, 1.8), (-12, 0)), ((-12, 0), (-3.8, -1.8), (-0.9, -5.4), (0, -12))]
    pts = []
    for p0, p1, p2, p3 in quarter:
        for i in range(steps):
            t = i / steps
            u = 1 - t
            x = u ** 3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t ** 3 * p3[0]
            y = u ** 3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t ** 3 * p3[1]
            pts.append((center[0] + x * half / 12, center[1] + y * half / 12))
    return pts


def render_brand(seed=7):
    # 1. The spark, drawn large and reduced for smooth edges.
    mask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(mask).polygon(scaled(spark_points((512, 512), 262)), fill=255)
    symbol = mask.resize((1024, 1024), Image.LANCZOS)
    alpha = np.asarray(symbol, np.float32)[..., None] / 255

    # 2. The ground: near-black, lifted a little behind the spark so the tile is not a flat hole.
    ys, xs = np.mgrid[0:1024, 0:1024].astype(np.float32) / 1024
    d = np.sqrt((xs - 0.5) ** 2 + (ys - 0.5) ** 2)
    lift = (np.clip(1 - d / 0.62, 0, 1) ** 2)[..., None]
    img = np.array(BRAND_INK, np.float32) + lift * np.array((30, 23, 11), np.float32)
    # A warm glow that the spark throws on the ground.
    halo = np.asarray(symbol.filter(ImageFilter.GaussianBlur(46)), np.float32)[..., None] / 255
    img = img + halo * np.array((120, 88, 34), np.float32) * 0.55

    # 3. The spark in the gold ramp, laid diagonally across it like the frame in the app.
    t = np.clip((xs - 0.24) * 0.55 + (ys - 0.24) * 0.45, 0, 0.52) / 0.52
    pos = [p for p, _ in GOLD_RAMP]
    gold = np.stack([np.interp(t, pos, [c[i] for _, c in GOLD_RAMP]) for i in range(3)], axis=-1)
    img = img * (1 - alpha) + gold * alpha

    # 4. Fine grain, as in the engraving and the dithered glows.
    rng = np.random.default_rng(seed)
    img = np.clip(img + rng.normal(0, 1, (1024, 1024))[..., None] * 4.5, 0, 255)

    # 5. Cut to the icon tile, with a hairline of gold just inside its edge and a soft shadow.
    tile = np.asarray(squircle(1024, 512, 412), np.float32) / 255
    inner = np.asarray(squircle(1024, 512, 405), np.float32) / 255
    rim = np.clip(tile - inner, 0, 1)[..., None]
    img = img * (1 - rim * 0.5) + gold * rim * 0.5
    rgba = np.dstack([img, tile * 255]).astype(np.uint8)
    icon = Image.fromarray(rgba, "RGBA")

    shadow_mask = Image.fromarray(np.roll((tile * 255).astype(np.uint8), 12, axis=0)).filter(ImageFilter.GaussianBlur(14))
    shadow = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    shadow.putalpha(shadow_mask.point(lambda v: int(v * 0.4)))
    return Image.alpha_composite(shadow, icon)


def gold_ramp(t):
    pos = [p for p, _ in GOLD_RAMP]
    return np.stack([np.interp(t, pos, [c[i] for _, c in GOLD_RAMP]) for i in range(3)], axis=-1)


def brand_ground(glow_mask=None, strength=0.55):
    """Near-black, lifted a little in the middle, with a warm glow under whatever shines."""
    ys, xs = np.mgrid[0:1024, 0:1024].astype(np.float32) / 1024
    d = np.sqrt((xs - 0.5) ** 2 + (ys - 0.5) ** 2)
    lift = (np.clip(1 - d / 0.62, 0, 1) ** 2)[..., None]
    img = np.array(BRAND_INK, np.float32) + lift * np.array((30, 23, 11), np.float32)
    if glow_mask is not None:
        halo = np.asarray(glow_mask.filter(ImageFilter.GaussianBlur(46)), np.float32)[..., None] / 255
        img = img + halo * np.array((120, 88, 34), np.float32) * strength
    return img


def brand_finish(img, seed=7):
    """Grain, the tile's shape with a hairline of gold inside its edge, and a soft shadow."""
    ys, xs = np.mgrid[0:1024, 0:1024].astype(np.float32) / 1024
    rng = np.random.default_rng(seed)
    img = np.clip(img + rng.normal(0, 1, (1024, 1024))[..., None] * 4.0, 0, 255)
    tile = np.asarray(squircle(1024, 512, 412), np.float32) / 255
    inner = np.asarray(squircle(1024, 512, 405), np.float32) / 255
    rim = np.clip(tile - inner, 0, 1)[..., None]
    gold = gold_ramp(np.clip((xs - 0.1) * 0.6 + (ys - 0.1) * 0.6, 0, 1))
    img = img * (1 - rim * 0.55) + gold * rim * 0.55
    icon = Image.fromarray(np.dstack([img, tile * 255]).astype(np.uint8), "RGBA")
    shadow_mask = Image.fromarray(np.roll((tile * 255).astype(np.uint8), 12, axis=0)).filter(ImageFilter.GaussianBlur(14))
    shadow = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    shadow.putalpha(shadow_mask.point(lambda v: int(v * 0.4)))
    return Image.alpha_composite(shadow, icon)


def paste_art(img, layer):
    """Lays an RGBA layer over the picture so far."""
    art = np.asarray(layer).astype(np.float32)
    alpha = art[..., 3:4] / 255
    return img * (1 - alpha) + art[..., :3] * alpha


def render_touch():
    """The golden touch: the marble hand comes in from the top right and its gold fingertip
    lands on the spark."""
    ys, xs = np.mgrid[0:1024, 0:1024].astype(np.float32) / 1024
    hand = Image.open(OUT / "Brand" / "hand.png").convert("RGBA")
    a = np.asarray(hand).astype(np.float32)
    # The gold fingertip is the only saturated warm part of the hand; its lowest point is the tip.
    goldish = (a[..., 3] > 200) & (a[..., 0] > 150) & (a[..., 0] - a[..., 2] > 70) & (a[..., 1] > 90)
    gy, gx = np.where(goldish)
    tip = (float(np.percentile(gx, 20)), float(gy.max()))
    scale = 0.86
    hand = hand.resize((int(hand.width * scale), int(hand.height * scale)), Image.LANCZOS)
    touch_at = (372, 668)
    at = (int(touch_at[0] - tip[0] * scale), int(touch_at[1] - tip[1] * scale) - 6)

    spark = Image.new("L", (N, N), 0)
    ImageDraw.Draw(spark).polygon(scaled(spark_points((touch_at[0] - 10, touch_at[1] + 34), 108)), fill=255)
    spark = spark.resize((1024, 1024), Image.LANCZOS)

    img = brand_ground(spark, 1.25)
    lit = np.asarray(spark, np.float32)[..., None] / 255
    # The spark sits in the bright part of the ramp: it is where the light comes from.
    img = img * (1 - lit) + gold_ramp(np.clip(0.3 + (xs - 0.36) * 0.9 + (ys - 0.68) * 0.9, 0.22, 0.44)) * lit
    layer = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    layer.paste(hand, at, hand)
    return brand_finish(paste_art(img, layer))


def wordmark_parts():
    """The M and the spark, cut out of the wordmark as two masks that keep their places in it."""
    alpha = Image.open(ASSETS / "wordmark-mask.png").convert("RGBA").split()[3]
    small = alpha.resize((alpha.width // 4, alpha.height // 4), Image.LANCZOS).point(lambda v: 255 if v > 128 else 0)
    shapes = small.copy()
    found = []
    while True:
        yy, xx = np.where(np.asarray(shapes) == 255)
        if len(xx) == 0:
            break
        label = len(found) + 1
        ImageDraw.floodfill(shapes, (int(xx[0]), int(yy[0])), label)
        yy, xx = np.where(np.asarray(shapes) == label)
        found.append((label, xx.min(), xx.max(), yy.min(), yy.max()))
    m_label = min(found, key=lambda f: f[1])[0]                                   # leftmost: the M
    spark_label = min(found, key=lambda f: (f[2] - f[1]) * (f[4] - f[3]))[0]      # smallest: the spark
    labelled = np.asarray(shapes)
    parts = []
    for which in (m_label, spark_label):
        chosen = Image.fromarray(((labelled == which) * 255).astype(np.uint8)).filter(ImageFilter.MaxFilter(5))
        parts.append(ImageChops.multiply(alpha, chosen.resize(alpha.size, Image.NEAREST)))
    return parts


def render_serif():
    """The wordmark's M with the spark at its shoulder, exactly as they stand in the wordmark."""
    ys, xs = np.mgrid[0:1024, 0:1024].astype(np.float32) / 1024
    m, spark = wordmark_parts()
    box = ImageChops.lighter(m, spark).getbbox()
    scale = 640 / (box[2] - box[0])
    size = (int((box[2] - box[0]) * scale), int((box[3] - box[1]) * scale))
    at = ((1024 - size[0]) // 2, (1024 - size[1]) // 2 + 6)

    def place(mask):
        layer = Image.new("L", (1024, 1024), 0)
        layer.paste(mask.crop(box).resize(size, Image.LANCZOS), at)
        return layer

    m_mask, spark_mask = place(m), place(spark)
    img = brand_ground(spark_mask, 0.9)
    m_a = np.asarray(m_mask, np.float32)[..., None] / 255
    s_a = np.asarray(spark_mask, np.float32)[..., None] / 255
    img = img * (1 - m_a) + gold_ramp(np.clip((xs - 0.2) * 0.62 + (ys - 0.24) * 0.38, 0, 0.6) / 0.6) * m_a
    img = img * (1 - s_a) + gold_ramp(np.clip(0.26 + (xs - 0.5) * 0.5 + (ys - 0.3) * 0.5, 0.2, 0.46)) * s_a
    return brand_finish(img)


def render_bust():
    """The crowned head and its halo, from the engraving."""
    art = Image.open(ASSETS / "bust.webp").convert("RGBA")
    side, cx, cy = 600, 560, 300
    crop = art.crop((cx - side // 2, cy - side // 2, cx + side // 2, cy + side // 2)).resize((824, 824), Image.LANCZOS)
    layer = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    layer.paste(crop, (100, 100), crop)
    return brand_finish(paste_art(brand_ground(), layer))


BRAND_VARIANTS = {"touch": render_touch, "serif": render_serif, "bust": render_bust, "brand": render_brand}


if __name__ == "__main__":
    variant = sys.argv[1] if len(sys.argv) > 1 else "touch"
    icon = BRAND_VARIANTS[variant]() if variant in BRAND_VARIANTS else render(variant)
    OUT.mkdir(parents=True, exist_ok=True)
    icon.save(OUT / "AppIcon.png")
    icon.save(OUT / "AppIcon.icns", format="ICNS")
    print(f"wrote {variant} icon to", OUT)
