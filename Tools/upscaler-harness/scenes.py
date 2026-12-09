"""Synthetic ground-truth corpus for the upscaler harness.

Each scene is rendered once at a high reference resolution. The
"captured source" fed to every upscaler is that reference box-downscaled
by the test factor (Image.BOX = area averaging). That degradation model
is a stand-in for a real capture pipeline's antialiasing, NOT a
measurement of one; plan.md §8.1's real-recording corpus remains the
supervisor/hardware slot. Synthetic scenes here exist to (a) verify the
harness machinery, (b) rank algorithm shapes, (c) give human reviewers
crops to look at. They earn no "elite" claim by themselves (§8.2).
"""
import math
import random

from PIL import Image, ImageDraw, ImageFont

W, H = 384, 256


def _font(size):
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def _text_block():
    img = Image.new("RGB", (W, H), (248, 248, 246))
    d = ImageDraw.Draw(img)
    phrase = "The quick brown fox jumps over 13 lazy dogs. "
    y = 14
    for size, lines in ((26, 3), (19, 4), (14, 5)):
        f = _font(size)
        for _ in range(lines):
            d.text((14, y), phrase * 2, font=f, fill=(18, 18, 20))
            y += size + 8
    return img


def _code_editor():
    img = Image.new("RGB", (W, H), (28, 30, 38))
    d = ImageDraw.Draw(img)
    f = _font(15)
    rng = random.Random(1234)
    colours = [(235, 120, 130), (150, 210, 140), (240, 200, 120), (130, 180, 240), (220, 220, 225)]
    snippets = [
        "func render(frame:) -> Texture {",
        "    let scale = zoom * baseMagnification",
        "    guard factor <= pixelLimit else { throw }",
        "    return lattice.sample(q, level: lod)",
        "}",
        "if m.isFinite && m > 1 { engage() }",
    ]
    y = 16
    for ln in snippets:
        for _ in range(rng.randint(1, 3)):
            cw = rng.randint(18, 90)
            d.rounded_rectangle([14, y + 2, 14 + cw, y + 16], radius=3,
                                fill=rng.choice(colours))
            x = 22 + cw
            d.text((x, y), ln, font=f, fill=(215, 218, 228))
        y += 30
    # gutter numbers + 1px rule
    for i in range(0, H, 30):
        d.text((2, i + 2), str(i // 30 + 1), font=_font(10), fill=(110, 115, 130))
    d.line([(0, 150), (W, 150)], fill=(90, 95, 110), width=1)
    return img


def _ui_window():
    img = Image.new("RGB", (W, H), (90, 96, 110))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([24, 20, W - 24, H - 20], radius=10, fill=(243, 244, 247))
    d.rounded_rectangle([24, 20, W - 24, 52], radius=10, fill=(222, 225, 232))
    d.rectangle([24, 40, W - 24, 52], fill=(222, 225, 232))
    for i, col in enumerate([(240, 95, 90), (245, 190, 70), (60, 200, 110)]):
        cx, cy = 44 + i * 20, 36
        d.ellipse([cx - 6, cy - 6, cx + 6, cy + 6], fill=col)
    f = _font(16)
    d.text((120, 27), "Settings — Upscaler", font=f, fill=(40, 42, 50))
    # sidebar rows with 1px right rules
    for r in range(6):
        y0 = 66 + r * 26
        if r == 1:
            d.rounded_rectangle([36, y0, 150, y0 + 20], radius=5, fill=(205, 216, 240))
        d.text((44, y0 + 3), ["General", "Camera", "Sound", "Cursor", "Export", "About"][r],
               font=_font(14), fill=(50, 52, 60))
    d.line([(160, 60), (160, H - 32)], fill=(190, 193, 202), width=1)
    # toggle + slider (sharp small geometry)
    d.rounded_rectangle([188, 76, 230, 96], radius=10, fill=(60, 180, 90))
    d.ellipse([212, 78, 228, 94], fill=(255, 255, 255))
    d.rounded_rectangle([188, 118, 330, 126], radius=4, fill=(200, 204, 214))
    d.rounded_rectangle([188, 118, 288, 126], radius=4, fill=(80, 130, 230))
    d.text((188, 136), "Sharpness 0.85x", font=_font(13), fill=(60, 62, 70))
    for r in range(3):
        y0 = 170 + r * 24
        d.rounded_rectangle([188, y0, 350, y0 + 16], radius=4, outline=(180, 184, 196), width=1)
        d.text((196, y0 + 2), "row %d" % r, font=_font(12), fill=(80, 82, 92))
    return img


def _stripes():
    img = Image.new("RGB", (W, H), (235, 235, 235))
    d = ImageDraw.Draw(img)
    # 1px vertical stripes (text-stem Nyquist) / horizontal / 2px checker
    for x in range(0, W // 3):
        if x % 2 == 0:
            d.line([(x, 10), (x, 110)], fill=(20, 20, 20), width=1)
    for y in range(10, 110):
        if y % 2 == 0:
            d.line([(W // 3, y + 10), (2 * W // 3, y + 10)], fill=(20, 20, 60), width=1)
    for yy in range(10, 110, 4):
        for xx in range(2 * W // 3, W - 6, 4):
            if ((xx // 2) + (yy // 2)) % 2 == 0:
                d.rectangle([xx, yy, xx + 1, yy + 1], fill=(20, 20, 20))
    # single 1px stroke + 2px stroke on black band
    d.rectangle([10, 140, W - 10, 200], fill=(10, 10, 10))
    d.line([(W // 2, 145), (W // 2, 195)], fill=(255, 255, 255), width=1)
    d.line([(W // 2 + 24, 145), (W // 2 + 24, 195)], fill=(255, 255, 255), width=2)
    # grey antialiased-ish ramp columns (stepped, like subpixel text edges)
    for i in range(12):
        v = 30 + i * 18
        d.rectangle([12 + i * 30, 216, 12 + i * 30 + 14, 244], fill=(v, v, v))
    return img


def _diagonals():
    img = Image.new("RGB", (W, H), (210, 212, 216))
    d = ImageDraw.Draw(img)
    for k in range(9):
        x0 = k * 40
        d.line([(x0, 20), (x0 + 120, 130)], fill=(25, 25, 30), width=1)
        d.line([(x0, 140), (x0 + 120, 240)], fill=(120, 40, 40), width=2)
    d.ellipse([140, 60, 250, 170], outline=(30, 30, 120), width=2)
    d.ellipse([160, 80, 230, 150], outline=(30, 30, 120), width=1)
    d.polygon([(300, 40), (360, 120), (260, 120)], outline=(20, 90, 30), width=2)
    return img


def _mixed():
    img = Image.new("RGB", (W, H), (128, 128, 128))
    d = ImageDraw.Draw(img)
    # horizontal gradient (smooth region must stay smooth, no banding)
    for x in range(W):
        v = int(255 * x / (W - 1))
        d.line([(x, 0), (x, H)], fill=(v, 255 - v, 128))
    # sharp shapes over the gradient
    d.rectangle([30, 30, 150, 110], fill=(240, 240, 240))
    d.ellipse([200, 40, 320, 160], fill=(15, 15, 15))
    d.text((36, 50), "AaBbCc 0123", font=_font(22), fill=(10, 10, 10))
    d.text((206, 80), "edge", font=_font(20), fill=(245, 245, 245))
    for yy in (190, 205, 220):
        d.line([(20, yy), (W - 20, yy)], fill=(255, 255, 255) if yy == 205 else (0, 0, 0), width=1)
    # one shallow diagonal edge (subpixel phase stress)
    for x in range(20, 200):
        y = int(150 + (x - 20) * 0.25)
        d.point((x, y), fill=(0, 0, 0))
        d.point((x, y + 1), fill=(0, 0, 0))
    return img


SCENES = {
    "text_block": _text_block,
    "code_editor": _code_editor,
    "ui_window": _ui_window,
    "stripes_nyquist": _stripes,
    "diagonal_edges": _diagonals,
    "mixed_gradient": _mixed,
}


def ground_truth(name):
    """Reference image (PIL RGB, W x H) for a scene name."""
    return SCENES[name]()


def captured(gt, factor):
    """Simulated capture at 1/factor resolution (BOX/area downscale)."""
    sw, sh = max(1, gt.width // factor), max(1, gt.height // factor)
    return gt.resize((sw, sh), Image.BOX)
