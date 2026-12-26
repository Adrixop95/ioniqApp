#!/usr/bin/env python3
"""Shared pure-Python PNG encoder, SDF primitives, and dual-brand renderers
used by ui/gen_icon.py and ui/gen_term_icon.py (zero external dependencies).

Tweak the constants below to adjust brand colors, stroke weight, or neon glow
for both Home Grid icons in one place.
"""
import math
import os
import struct
import zlib

# ---- Editable brand style constants ----
HYUNDAI_TEAL = (0, 207, 162)    # #00CFA2
HYUNDAI_CYAN = (0, 164, 235)    # #00A4EB

KIA_HALF_STROKE = 1.25          # ~2.5px tube line weight
KIA_GLOW_TIGHT_SIGMA = 1.30
KIA_GLOW_SOFT_SIGMA = 2.65
KIA_GLOW_TIGHT_W = 0.30
KIA_GLOW_SOFT_W = 0.11
KIA_GLOW_VIOLET = (122.0, 34.0, 248.0)
KIA_GLOW_PINK = (236.0, 34.0, 184.0)
KIA_CORE_VIOLET = (188.0, 84.0, 255.0)
KIA_CORE_PINK = (248.0, 78.0, 214.0)
KIA_SPINE_RGB = (253.0, 232.0, 255.0)


def clamp01(v):
    return 0.0 if v < 0.0 else (1.0 if v > 1.0 else v)


def lerp(a, b, t):
    return a + (b - a) * t


def make_png(width, height, rgba_bytes):
    def chunk(tag, data):
        return (
            struct.pack("!I", len(data))
            + tag
            + data
            + struct.pack("!I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    raw = bytearray()
    stride = width * 4
    for y in range(height):
        raw.append(0)
        raw.extend(rgba_bytes[y * stride : (y + 1) * stride])

    ihdr = struct.pack("!IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )


def write_icon_png(out_path, buf, w=99, h=99):
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(make_png(w, h, buf))


def parse_icon_args(argv, default_out):
    brand = "hyundai"
    args = list(argv)
    if len(args) >= 2 and args[0] == "--brand":
        brand = args[1].lower()
        args = args[2:]
    if brand not in ("hyundai", "kia"):
        raise SystemExit(f"Unsupported brand: {brand} (expected hyundai or kia)")
    out = args[0] if args else default_out
    return brand, out


# ---- Shared distance primitives ----
def sd_segment(px, py, ax, ay, bx, by):
    vx, vy = bx - ax, by - ay
    wx, wy = px - ax, py - ay
    len2 = vx * vx + vy * vy
    t = clamp01((wx * vx + wy * vy) / len2) if len2 > 1e-9 else 0.0
    return math.hypot(px - (ax + t * vx), py - (ay + t * vy))


def sd_rounded_rect(px, py, x0, y0, rw, rh, rad):
    cx = min(max(px, x0 + rad), x0 + rw - rad)
    cy = min(max(py, y0 + rad), y0 + rh - rad)
    return math.hypot(px - cx, py - cy) - rad


def sd_round_rect_outline(px, py, cx, cy, hx, hy, r):
    qx = abs(px - cx) - (hx - r)
    qy = abs(py - cy) - (hy - r)
    out_d = math.hypot(max(qx, 0.0), max(qy, 0.0))
    in_d = min(max(qx, qy), 0.0)
    return abs(out_d + in_d - r)


def sd_circle_outline(px, py, cx, cy, r):
    return abs(math.hypot(px - cx, py - cy) - r)


def sd_top_arc(px, py, cx, cy, r, sin_a, cos_a):
    dx = abs(px - cx)
    dy = cy - py
    if dy * sin_a > dx * cos_a:
        return abs(math.hypot(dx, dy) - r)
    return math.hypot(dx - r * sin_a, dy - r * cos_a)


# ---- Hyundai Gen5W eco3.0 helpers ----
def hyundai_grad(x, y, w=99, h=99):
    t = clamp01((x * 0.65 + y * 0.35) / float(w))
    return (
        int(HYUNDAI_TEAL[0] + (HYUNDAI_CYAN[0] - HYUNDAI_TEAL[0]) * t),
        int(HYUNDAI_TEAL[1] + (HYUNDAI_CYAN[1] - HYUNDAI_TEAL[1]) * t),
        int(HYUNDAI_TEAL[2] + (HYUNDAI_CYAN[2] - HYUNDAI_TEAL[2]) * t),
    )


def blend(buf, w, h, x, y, r, g, b, a):
    if x < 0 or y < 0 or x >= w or y >= h or a <= 0:
        return
    idx = (y * w + x) * 4
    da = buf[idx + 3] / 255.0
    sa = a / 255.0
    oa = sa + da * (1.0 - sa)
    if oa <= 0:
        return
    buf[idx] = int((r * sa + buf[idx] * da * (1.0 - sa)) / oa)
    buf[idx + 1] = int((g * sa + buf[idx + 1] * da * (1.0 - sa)) / oa)
    buf[idx + 2] = int((b * sa + buf[idx + 2] * da * (1.0 - sa)) / oa)
    buf[idx + 3] = int(oa * 255)


def draw_rounded_stroke(buf, w, h, x0, y0, rw, rh, rad, stroke, alpha=255):
    half = stroke / 2.0
    for y in range(max(0, int(y0 - stroke - 2)), min(h, int(y0 + rh + stroke + 3))):
        for x in range(max(0, int(x0 - stroke - 2)), min(w, int(x0 + rw + stroke + 3))):
            d = abs(sd_rounded_rect(x + 0.5, y + 0.5, x0, y0, rw, rh, rad)) - half
            if d < 0.8:
                cov = clamp01(0.8 - d)
                r, g, b = hyundai_grad(x, y, w, h)
                blend(buf, w, h, x, y, r, g, b, int(alpha * cov))


def draw_rounded_fill(buf, w, h, x0, y0, rw, rh, rad, alpha=255, override_rgb=None):
    for y in range(max(0, int(y0 - 2)), min(h, int(y0 + rh + 3))):
        for x in range(max(0, int(x0 - 2)), min(w, int(x0 + rw + 3))):
            d = sd_rounded_rect(x + 0.5, y + 0.5, x0, y0, rw, rh, rad)
            if d < 0.8:
                cov = clamp01(0.8 - d)
                r, g, b = override_rgb if override_rgb else hyundai_grad(x, y, w, h)
                blend(buf, w, h, x, y, r, g, b, int(alpha * cov))


def draw_circle(buf, w, h, cx, cy, rad, alpha=255, override_rgb=None):
    for y in range(max(0, int(cy - rad - 2)), min(h, int(cy + rad + 3))):
        for x in range(max(0, int(cx - rad - 2)), min(w, int(cx + rad + 3))):
            d = math.hypot(x + 0.5 - cx, y + 0.5 - cy) - rad
            if d < 0.8:
                cov = clamp01(0.8 - d)
                r, g, b = override_rgb if override_rgb else hyundai_grad(x, y, w, h)
                blend(buf, w, h, x, y, r, g, b, int(alpha * cov))


def draw_line(buf, w, h, ax, ay, bx, by, stroke):
    half = stroke / 2.0
    x0 = max(0, int(min(ax, bx) - stroke - 2))
    x1 = min(w, int(max(ax, bx) + stroke + 3))
    y0 = max(0, int(min(ay, by) - stroke - 2))
    y1 = min(h, int(max(ay, by) + stroke + 3))
    for y in range(y0, y1):
        for x in range(x0, x1):
            d = sd_segment(x + 0.5, y + 0.5, ax, ay, bx, by) - half
            if d < 0.8:
                cov = clamp01(0.8 - d)
                r, g, b = hyundai_grad(x, y, w, h)
                blend(buf, w, h, x, y, r, g, b, int(255 * cov))


# ---- Kia Gen5W crisp low-bloom neon purple/magenta SDF renderer ----
def render_kia_sdf(w, h, dist_fn, pink_boost_fn):
    """Render any single-SDF icon with 4x4 supersampled tube core, filament spine,
    and restrained two-layer Gaussian neon halo (low bloom for automotive LCDs).
    """
    buf = bytearray(w * h * 4)
    half_stroke = KIA_HALF_STROKE
    tight_denom = 2.0 * KIA_GLOW_TIGHT_SIGMA * KIA_GLOW_TIGHT_SIGMA
    soft_denom = 2.0 * KIA_GLOW_SOFT_SIGMA * KIA_GLOW_SOFT_SIGMA

    for y in range(h):
        for x in range(w):
            cd = dist_fn(x + 0.5, y + 0.5)
            # Fast-skip: by triangle inequality, cd > 2.4px guarantees zero core coverage
            if cd <= 2.4:
                core_acc = 0.0
                hot_center_acc = 0.0
                for sy in range(4):
                    py = y + (sy + 0.5) * 0.25
                    for sx in range(4):
                        px = x + (sx + 0.5) * 0.25
                        dist = dist_fn(px, py)
                        core_acc += clamp01(half_stroke + 0.52 - dist)
                        spine = clamp01(1.02 - dist / 0.88)
                        hot_center_acc += spine * spine
                core_a = core_acc / 16.0
                hot_spine = hot_center_acc / 16.0
            else:
                core_a = 0.0
                hot_spine = 0.0

            gd = max(0.0, cd - half_stroke * 0.7)
            tx = clamp01((x - 18.0) / 63.0)
            ty = clamp01((y - 16.0) / 66.0)
            t_pink = clamp01(0.35 * tx + 0.65 * ty + pink_boost_fn(x, y))

            glow_a = clamp01(
                math.exp(-(gd * gd) / tight_denom) * KIA_GLOW_TIGHT_W
                + math.exp(-(gd * gd) / soft_denom) * KIA_GLOW_SOFT_W
            )

            gl_r = lerp(KIA_GLOW_VIOLET[0], KIA_GLOW_PINK[0], t_pink)
            gl_g = lerp(KIA_GLOW_VIOLET[1], KIA_GLOW_PINK[1], t_pink)
            gl_b = lerp(KIA_GLOW_VIOLET[2], KIA_GLOW_PINK[2], t_pink)

            cr_r = lerp(KIA_CORE_VIOLET[0], KIA_CORE_PINK[0], t_pink)
            cr_g = lerp(KIA_CORE_VIOLET[1], KIA_CORE_PINK[1], t_pink)
            cr_b = lerp(KIA_CORE_VIOLET[2], KIA_CORE_PINK[2], t_pink)

            sp = clamp01(hot_spine * 0.80)
            cr_r = lerp(cr_r, KIA_SPINE_RGB[0], sp)
            cr_g = lerp(cr_g, KIA_SPINE_RGB[1], sp)
            cr_b = lerp(cr_b, KIA_SPINE_RGB[2], sp)

            out_a = core_a + glow_a * (1.0 - core_a)
            f_a = int(round(clamp01(out_a) * 255.0))
            if f_a > 1:
                idx = (y * w + x) * 4
                inv_a = 1.0 / out_a
                out_r = (cr_r * core_a + gl_r * glow_a * (1.0 - core_a)) * inv_a
                out_g = (cr_g * core_a + gl_g * glow_a * (1.0 - core_a)) * inv_a
                out_b = (cr_b * core_a + gl_b * glow_a * (1.0 - core_a)) * inv_a
                buf[idx] = int(round(clamp01(out_r / 255.0) * 255.0))
                buf[idx + 1] = int(round(clamp01(out_g / 255.0) * 255.0))
                buf[idx + 2] = int(round(clamp01(out_b / 255.0) * 255.0))
                buf[idx + 3] = f_a
    return buf
