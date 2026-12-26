#!/usr/bin/env python3
"""Home Grid icons for Hyundai's blue 3D theme (new2.0, -gui:1), 99x99 RGBA PNG:
  control:         slab with two sliders
  control-elantra: Elantra seen from the front left, with a switch
  terminal:        slab with a prompt
Drawn from scratch in the look of that theme: glossy blue solid, one copper detail, teal light on the floor.
Pure Python, no image library. Usage: gen_new2_icons.py <icon> <out.png>
"""
import math
import sys

from _icon_common import clamp01, sd_rounded_rect, sd_segment, write_icon_png

SS = 4
N = 99
RAMP = ((0.0, (4, 30, 112)), (0.28, (10, 74, 196)), (0.5, (24, 128, 236)), (0.7, (74, 190, 250)), (0.86, (160, 230, 255)), (1.0, (240, 252, 255)))
COPPER = ((0.0, (120, 58, 30)), (0.45, (206, 126, 78)), (0.75, (250, 190, 140)), (1.0, (255, 236, 214)))


# colour ramps from shade to highlight: see RAMP (blue) and COPPER above
def ramp(t, R=RAMP):
    t = clamp01(t)
    for (a, c), (b, d) in zip(R, R[1:]):
        if t <= b:
            k = (t - a) / (b - a)
            return tuple((c[i] + (d[i] - c[i]) * k for i in range(3)))
    return R[-1][1]


# picture with SS x SS samples per pixel, averaged at the end
class Canvas:

    def __init__(s):
        s.n = N * SS
        s.c = [(0.0, 0.0, 0.0, 0.0)] * (s.n * s.n)

    def put(s, i, rgb, a=1.0):
        if a <= 0:
            return
        r, g, b, o = s.c[i]
        na = a + o * (1 - a)
        s.c[i] = tuple(((rgb[k] * a + (r, g, b)[k] * o * (1 - a)) / na for k in range(3))) + (na,)

    def shade(s, fn, box=(0, 0, N, N)):
        for y in range(int(box[1] * SS), int(box[3] * SS)):
            for x in range(int(box[0] * SS), int(box[2] * SS)):
                q = fn((x + 0.5) / SS, (y + 0.5) / SS)
                if q:
                    s.put(y * s.n + x, q[0], q[1])

    def out(s):
        b = bytearray(N * N * 4)
        for y in range(N):
            for x in range(N):
                r = g = bl = a = 0.0
                for j in range(SS):
                    for i in range(SS):
                        p = s.c[(y * SS + j) * s.n + x * SS + i]
                        r += p[0] * p[3]
                        g += p[1] * p[3]
                        bl += p[2] * p[3]
                        a += p[3]
                if a > 0:
                    k = (y * N + x) * 4
                    b[k:k + 4] = bytes((int(min(255, round(v))) for v in (r / a, g / a, bl / a, a / (SS * SS) * 255)))
        return b


# teal light on the floor under the object
def pool(cv, cx, cy, rx, ry):

    def f(x, y):
        d = math.hypot((x - cx) / rx, (y - cy) / ry)
        return ((6, 128, 158), 0.62 * clamp01((1 - d) / 0.8) ** 1.3) if d < 1 else None
    cv.shade(f)


def interp(P, x):
    if x <= P[0][0]:
        return P[0][1]
    for i in range(len(P) - 1):
        if x <= P[i + 1][0]:
            t = (x - P[i][0]) / (P[i + 1][0] - P[i][0])
            t = t * t * (3 - 2 * t) * 0.5 + t * 0.5
            return P[i][1] + (P[i + 1][1] - P[i][1]) * t
    return P[-1][1]


# sedan built from cross-sections along its length, drawn with a depth buffer
def car(cv, scale, ox, oy, yaw=34, pitch=33):
    ca, sa = (math.cos(math.radians(yaw)), math.sin(math.radians(yaw)))
    cp, sp = (math.cos(math.radians(pitch)), math.sin(math.radians(pitch)))

    def pr(p):
        x, y, z = p
        a = x * ca + y * sa
        b = -x * sa + y * ca
        return (ox + a * scale, oy + (b * sp - z * cp) * scale, b * cp + z * sp)
    zb = [-1000000000.0] * (cv.n * cv.n)
    L = (-0.5, 0.22, 0.84)
    l = math.sqrt(sum((v * v for v in L)))
    L = [v / l for v in L]

    def tri(P, col):
        A, B, C = [pr(p) for p in P]
        ar = (B[0] - A[0]) * (C[1] - A[1]) - (B[1] - A[1]) * (C[0] - A[0])
        if abs(ar) < 1e-09:
            return
        x0 = max(0, int(min(A[0], B[0], C[0]) * SS) - 1)
        x1 = min(cv.n, int(max(A[0], B[0], C[0]) * SS) + 2)
        y0 = max(0, int(min(A[1], B[1], C[1]) * SS) - 1)
        y1 = min(cv.n, int(max(A[1], B[1], C[1]) * SS) + 2)
        for y in range(y0, y1):
            for x in range(x0, x1):
                px, py = ((x + 0.5) / SS, (y + 0.5) / SS)
                w1 = ((px - A[0]) * (C[1] - A[1]) - (py - A[1]) * (C[0] - A[0])) / ar
                w2 = ((B[0] - A[0]) * (py - A[1]) - (B[1] - A[1]) * (px - A[0])) / ar
                if w1 < -1e-06 or w2 < -1e-06 or w1 + w2 > 1 + 1e-06:
                    continue
                d = A[2] + (B[2] - A[2]) * w1 + (C[2] - A[2]) * w2
                i = y * cv.n + x
                if d > zb[i]:
                    zb[i] = d
                    p = [P[0][k] + (P[1][k] - P[0][k]) * w1 + (P[2][k] - P[0][k]) * w2 for k in range(3)]
                    cv.c[i] = tuple(col(p)) + (1.0,)

    def quad(a, b, c, d, mat):
        u = [b[k] - a[k] for k in range(3)]
        v = [d[k] - a[k] for k in range(3)]
        n = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
        m = math.sqrt(sum((t * t for t in n))) or 1
        n = [t / m for t in n]
        if n[1] * cp + n[2] * sp < 0:
            n = [-t for t in n]
        lam = max(0.0, sum((n[k] * L[k] for k in range(3))))
        col = lambda p: mat(lam, n, p)
        tri((a, b, c), col)
        tri((a, c, d), col)
    paint = lambda lam, n, p: ramp(0.02 + 0.8 * lam ** 1.6 + 0.1 * (p[2] - 0.5) - 0.055 * p[0])
    side = lambda lam, n, p: ramp(0.2 + 0.42 * p[2] + 0.35 * lam - 0.05 * p[0])
    edge = lambda lam, n, p: ramp(0.8 + 0.1 * lam)
    glass = lambda lam, n, p: ramp(0.02 + 0.2 * p[2] * lam)
    wind = lambda lam, n, p: ramp(0.45 + 0.55 * clamp01((p[2] - 0.62) / 0.5))
    top = [(-2.32, 0.5), (-2.18, 0.64), (-1.7, 0.74), (-1.0, 0.82), (-0.6, 0.86), (1.3, 0.92), (1.9, 0.94), (2.3, 0.92)]
    roof = [(-0.98, 0.8), (-0.55, 1.02), (-0.05, 1.25), (0.35, 1.33), (0.8, 1.3), (1.3, 1.13), (1.85, 0.93)]
    bot = lambda x: 0.2 + 0.12 * max(0, abs(x) - 1.9) / 0.4
    wid = lambda x: 0.9 * (1 - 0.2 * (abs(x) / 2.32) ** 5)
    M = 46
    xs = [-2.32 + 4.62 * i / M for i in range(M + 1)]

    def ring(x):
        zt = interp(top, x)
        w = wid(x)
        zbm = bot(x)
        return [(x, w * 0.96, zbm), (x, w, zbm + (zt - zbm) * 0.55), (x, w * 0.97, zbm + (zt - zbm) * 0.86), (x, w * 0.88, zt), (x, -w * 0.88, zt), (x, -w, zbm + (zt - zbm) * 0.55), (x, -w * 0.96, zbm)]
    mats = [side, side, edge, paint, edge, side]
    for a, b in zip(xs, xs[1:]):
        A, B = (ring(a), ring(b))
        for k in range(6):
            quad(A[k], B[k], B[k + 1], A[k + 1], mats[k])
    for e in (xs[0], xs[-1]):
        R = ring(e)
        for k in range(1, 3):
            quad(R[k - 1], R[k], R[6 - k], R[7 - k], side)
        quad(R[2], R[3], R[4], R[5], edge)
    g = [-0.98 + 2.83 * i / 30 for i in range(31)]

    def gr(x):
        zt = interp(roof, x)
        z0 = interp(top, x) - 0.02
        h = max(0.0, (zt - z0) / 0.5)
        return [(x, 0.8, z0), (x, 0.8 - 0.17 * h, zt - 0.06 * min(1, h)), (x, 0.8 - 0.24 * h, zt), (x, -0.8 + 0.24 * h, zt), (x, -0.8, z0)]
    for a, b in zip(g, g[1:]):
        A, B = (gr(a), gr(b))
        m = (a + b) / 2
        up = wind if m < -0.02 else paint if m < 0.98 else glass
        for k, mt in enumerate((glass if abs(m - 0.42) > 0.05 else side, edge, up, side)):
            quad(A[k], B[k], B[k + 1], A[k + 1], mt)
    for cx in (-1.45, 1.42):
        y = wid(cx) * 1.0 + 0.02
        for r0, r1, mt in ((0, 0.1, lambda *q: (200, 240, 255)), (0.1, 0.25, lambda *q: (70, 150, 225)), (0.25, 0.38, lambda *q: (3, 14, 46))):
            for i in range(28):
                a, b = (2 * math.pi * i / 28, 2 * math.pi * (i + 1) / 28)
                P = lambda r, t: (cx + r * math.cos(t), y, 0.33 + r * math.sin(t))
                quad(P(r0, a), P(r1, a), P(r1, b), P(r0, b), mt)
    for yy in (-0.62, 0.62):
        quad((-2.3, yy - 0.17, 0.52), (-2.3, yy + 0.17, 0.52), (-2.24, yy + 0.17, 0.61), (-2.24, yy - 0.17, 0.61), lambda *q: (255, 255, 255))


# copper switch in front of the car
def toggle(cv, x0, y0, w, h):
    r = h / 2

    def f(x, y):
        d = sd_rounded_rect(x, y, x0, y0, w, h, r)
        if d > 1.6:
            return None
        if d > 0:
            return ((2, 14, 44), 0.9)
        t = (y - y0) / h
        c = ramp(0.92 - 0.62 * t - (0.25 if d > -1.3 and t > 0.5 else 0), COPPER)
        k = math.hypot(x - (x0 + w - r), y - (y0 + r))
        if k < r - 2.0:
            c = ramp(1.0 - 0.35 * clamp01((y - y0 - 2) / (h - 4)))
        elif k < r - 1.2:
            c = (110, 52, 28)
        return (c, 1.0)
    cv.shade(f, (x0 - 2, y0 - 2, min(N, x0 + w + 2), min(N, y0 + h + 2)))


def plate(cv, ox, oy, U, V, D, w, h, rad, content):
    """Rounded slab: face = O+u*U+v*V, thickness along D (all in icon pixels)."""
    det = U[0] * V[1] - U[1] * V[0]
    inv = lambda x, y: (((x - ox) * V[1] - (y - oy) * V[0]) / det, ((y - oy) * U[0] - (x - ox) * U[1]) / det)

    def f(x, y):
        u, v = inv(x, y)
        d = sd_rounded_rect(u, v, 0, 0, w, h, rad)
        if d <= 0:
            if d > -1.5:
                return (ramp(0.93 - 0.25 * v / h - 0.12 * u / w), 1.0)
            return (content(u, v) or ramp(0.8 - 0.42 * v / h - 0.16 * u / w), 1.0)
        for i in range(1, 13):
            t = i / 12
            u, v = inv(x - D[0] * t, y - D[1] * t)
            if sd_rounded_rect(u, v, 0, 0, w, h, rad) <= 0:
                return (ramp(0.62 - 0.2 * t) if v < rad * 0.6 else ramp(0.24 - 0.14 * t), 1.0)
    cv.shade(f)


def term(u, v):
    if v < 9:
        return ramp(0.55) if not any((math.hypot(u - 7 - 6 * i, v - 5) < 1.6 for i in range(3))) else ramp(1.0)
    if 5 <= u <= 55 and 11 <= v <= 42:
        d = min(sd_segment(u, v, 12, 18, 20, 26), sd_segment(u, v, 20, 26, 12, 34))
        if d < 2.1:
            return ramp(1.0)
        if sd_segment(u, v, 26, 34.5, 39, 34.5) < 2.1:
            return ramp(0.85 - 0.3 * (u - 26) / 13, COPPER)
        return ramp(0.1 - 0.06 * v / 42)


def panel(u, v):
    for cy, kx in ((15, 40), (32, 20)):
        k = math.hypot(u - kx, v - cy)
        if k < 6:
            return ramp(0.95 - 0.6 * clamp01((v - cy + 6) / 12), COPPER)
        if k < 7.2:
            return ramp(0.05)
        if sd_segment(u, v, 12, cy, 48, cy) < 2.6:
            return ramp(0.06) if u > kx else ramp(1.0)


def elantra():
    c = Canvas()
    pool(c, 48, 68, 46, 22)
    car(c, 19.6, 47.5, 58)
    toggle(c, 59, 71, 35, 18)
    return c.out()


def slab(content):
    c = Canvas()
    pool(c, 49, 74, 44, 19)
    plate(c, 17, 13, (0.97, 0.2), (0, 1.06), (6.5, -3.2), 60, 47, 6, content)
    return c.out()


ICONS = {"control": lambda: slab(panel), "control-elantra": elantra, "terminal": lambda: slab(term)}


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in ICONS:
        raise SystemExit("usage: gen_new2_icons.py %s <out.png>" % "|".join(ICONS))
    write_icon_png(sys.argv[2], ICONS[sys.argv[1]]())
    print("Generated", sys.argv[2])
