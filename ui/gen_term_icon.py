#!/usr/bin/env python3
"""Generate crisp 99x99 transparent RGBA PNG Terminal Home Grid icons for both brands:
  --brand hyundai (default): Hyundai Gen5W eco3.0 teal->cyan glyph
  --brand kia:               Kia Gen5W low-bloom neon purple/magenta line-art glyph
Zero external dependencies (shared helpers live in ui/_icon_common.py).
"""
import sys

from _icon_common import (
    draw_line,
    draw_rounded_stroke,
    parse_icon_args,
    render_kia_sdf,
    sd_round_rect_outline,
    sd_segment,
    write_icon_png,
)


def render_hyundai(w, h):
    buf = bytearray(w * h * 4)
    draw_rounded_stroke(buf, w, h, 14, 18, 71, 63, 12, stroke=4.6)
    draw_line(buf, w, h, 16, 33, 83, 33, stroke=3.2)
    draw_line(buf, w, h, 28, 46, 44, 56, stroke=5.0)
    draw_line(buf, w, h, 44, 56, 28, 66, stroke=5.0)
    draw_line(buf, w, h, 52, 66, 70, 66, stroke=5.0)
    return buf


def dist_terminal_icon(x, y):
    return min(
        sd_round_rect_outline(x, y, 49.5, 49.5, 30.5, 25.5, 10.0),
        sd_segment(x, y, 19.5, 36.5, 79.5, 36.5),
        sd_segment(x, y, 31.0, 47.0, 43.5, 55.5),
        sd_segment(x, y, 43.5, 55.5, 31.0, 64.0),
        sd_segment(x, y, 49.5, 64.0, 64.5, 64.0),
    )


def generate_icon(out_path, brand="hyundai"):
    w = h = 99
    if brand == "kia":
        buf = render_kia_sdf(
            w, h, dist_terminal_icon,
            lambda x, y: 0.22 if (27 < x < 68 and 43 < y < 68) else 0.0,
        )
    else:
        buf = render_hyundai(w, h)
    write_icon_png(out_path, buf, w, h)


if __name__ == "__main__":
    brand, out = parse_icon_args(sys.argv[1:], "build/icon_ioniq_terminal.png")
    generate_icon(out, brand=brand)
    print("Generated", out, f"({brand})")
