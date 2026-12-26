#!/usr/bin/env python3
"""Generate crisp 99x99 transparent RGBA PNG Home Grid icons for both brands:
  --brand hyundai (default): Hyundai Gen5W eco3.0 teal->cyan filled/outlined glyph
  --brand kia:               Kia Gen5W low-bloom neon purple/magenta line-art glyph
Zero external dependencies (shared helpers live in ui/_icon_common.py).
"""
import math
import sys

from _icon_common import (
    blend,
    clamp01,
    draw_circle,
    draw_rounded_fill,
    draw_rounded_stroke,
    hyundai_grad,
    parse_icon_args,
    render_kia_sdf,
    sd_circle_outline,
    sd_round_rect_outline,
    sd_segment,
    sd_top_arc,
    write_icon_png,
)

_HALF_ANG = math.radians(44.0)
_SIN_A = math.sin(_HALF_ANG)
_COS_A = math.cos(_HALF_ANG)


def render_hyundai(w, h):
    buf = bytearray(w * h * 4)
    cx, cy = 49.5, 42.0
    for y in range(10, 44):
        for x in range(18, 82):
            dx = x + 0.5 - cx
            dy = y + 0.5 - cy
            if dy > -2.0:
                continue
            ang = math.atan2(-dy, dx)
            if ang < math.radians(40) or ang > math.radians(140):
                continue
            dist = math.hypot(dx, dy)
            for ring_r in (14.5, 25.0):
                d = abs(dist - ring_r) - 2.3
                if d < 0.8:
                    cov = clamp01(0.8 - d)
                    r, g, b = hyundai_grad(x, y, w, h)
                    blend(buf, w, h, x, y, r, g, b, int(255 * cov))

    # Top toggle pill: filled teal->cyan with white knob on right (Active)
    draw_rounded_fill(buf, w, h, 20, 44, 59, 19, 9.5, alpha=255)
    draw_circle(buf, w, h, 69.5, 53.5, 6.2, alpha=255, override_rgb=(255, 255, 255))

    # Bottom toggle pill: outlined teal->cyan with filled knob on left (Control)
    draw_rounded_stroke(buf, w, h, 20, 69, 59, 19, 9.5, stroke=3.4, alpha=255)
    draw_circle(buf, w, h, 29.5, 78.5, 5.5, alpha=255)
    return buf


def dist_control_icon(x, y):
    return min(
        sd_top_arc(x, y, 49.5, 39.5, 22.0, _SIN_A, _COS_A),
        sd_top_arc(x, y, 49.5, 39.5, 13.2, _SIN_A, _COS_A),
        sd_round_rect_outline(x, y, 49.5, 49.5, 25.5, 8.6, 8.6),
        sd_circle_outline(x, y, 66.0, 49.5, 4.6),
        sd_segment(x, y, 31.5, 49.5, 53.0, 49.5),
        sd_round_rect_outline(x, y, 49.5, 74.5, 25.5, 8.6, 8.6),
        sd_circle_outline(x, y, 33.0, 74.5, 4.6),
    )


def generate_icon(out_path, brand="hyundai"):
    w = h = 99
    if brand == "kia":
        buf = render_kia_sdf(w, h, dist_control_icon, lambda x, y: 0.20 if 40 < y < 59 else 0.0)
    else:
        buf = render_hyundai(w, h)
    write_icon_png(out_path, buf, w, h)


if __name__ == "__main__":
    brand, out = parse_icon_args(sys.argv[1:], "build/icon_ioniq_control.png")
    generate_icon(out, brand=brand)
    print("Generated", out, f"({brand})")
