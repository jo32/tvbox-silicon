#!/usr/bin/env python3
"""Builds the Walnut deck (App/Turntable/turntable-walnut.glb), the Turntable player style's second record player.

The deck's shape follows vinyl-deck's Blender script (tools/assets/deck.py; MIT, see
Design/turntable/README.md): the same plinth, platter, tonearm and controls, built here without Blender and written
straight to a GLB with the node names TurntableStage looks up (`Turntable`, `Platter`, `Tonearm`, `stylus`). It has no
record, sleeve, lid or stylus guard: the stage takes the record and the sleeves from turntable.glb.

    Design/turntable/walnut.py [OUT.glb]

It also prints the numbers TurntableDeck.walnut needs (where the record sits, how the arm swings).
Space here is the source's: X right, Y to the back, Z up, in metres. The file is written Y up, Z to the front.
"""

import json
import math
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent


# ---------------------------------------------------------------- small linear algebra

def matmul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def rotate(m, v):
    return tuple(m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2] for i in range(3))


def euler(rx, ry, rz):
    """Blender's XYZ euler: about X first, then Y, then Z."""
    cx, sx, cy, sy, cz, sz = math.cos(rx), math.sin(rx), math.cos(ry), math.sin(ry), math.cos(rz), math.sin(rz)
    x = [[1, 0, 0], [0, cx, -sx], [0, sx, cx]]
    y = [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]]
    z = [[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]]
    return matmul(z, matmul(y, x))


IDENTITY = ([[1, 0, 0], [0, 1, 0], [0, 0, 1]], (0.0, 0.0, 0.0))


def place(loc=(0, 0, 0), rot=(0, 0, 0), parent=IDENTITY):
    """A transform (rotation, offset) inside a parent's."""
    r = euler(*rot)
    moved = rotate(parent[0], loc)
    return matmul(parent[0], r), tuple(moved[i] + parent[1][i] for i in range(3))


def sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def add(a, b): return (a[0] + b[0], a[1] + b[1], a[2] + b[2])
def scale(a, s): return (a[0] * s, a[1] * s, a[2] * s)
def cross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def length(a): return math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])


def unit(a):
    n = length(a)
    return scale(a, 1 / n) if n > 1e-12 else (0.0, 0.0, 1.0)


# ---------------------------------------------------------------- materials (sRGB hex, metalness, roughness)

MATERIALS = {
    # Names TurntableStage dresses by: the veneer gets its grain, the turned metals their radial sheen.
    "Walnut veneer": ("5A3A22", 0.0, 0.5),
    "Turned platter": ("45464A", 1.0, 0.24),
    "Turned base": ("45464A", 1.0, 0.26),
    "Turned button": ("505155", 1.0, 0.22),
    "Polished steel": ("EDEEF0", 1.0, 0.07),
    "Steel": ("D0D1D3", 1.0, 0.12),
    "Black anodized": ("161618", 0.2, 0.36),
    "Rubber": ("1B1B1B", 0.0, 0.72),
    "Blue cartridge": ("0A62E0", 0.0, 0.34),
    "Stylus housing": ("2A2A2C", 0.0, 0.42),
    "Gold": ("C9A15A", 1.0, 0.25),
    "Speed light": ("0A84FF", 0.0, 0.3),
    "White dot": ("F4F4F2", 0.0, 0.4),
}
EMISSIVE = {"Speed light": "3D9BFF"}


def linear(hex_color):
    out = []
    for i in (0, 2, 4):
        c = int(hex_color[i:i + 2], 16) / 255
        out.append(c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4)
    return out


# ---------------------------------------------------------------- mesh building

class Part:
    """One node's triangles, by material."""

    def __init__(self):
        self.groups = {}

    def group(self, material):
        return self.groups.setdefault(material, {"p": [], "n": [], "uv": [], "i": []})

    def face(self, material, points, normals, uvs, xf):
        """A fan over a flat or smooth polygon, moved by a transform."""
        g = self.group(material)
        base = len(g["p"])
        for p, n, uv in zip(points, normals, uvs):
            moved = rotate(xf[0], p)
            g["p"].append(add(moved, xf[1]))
            g["n"].append(unit(rotate(xf[0], n)))
            g["uv"].append(uv)
        for k in range(1, len(points) - 1):
            g["i"] += [base, base + k, base + k + 1]


def circ(n=192):
    return lambda s: [(s * math.cos(2 * math.pi * i / n), s * math.sin(2 * math.pi * i / n)) for i in range(n)]


def knurl(n=160, d=0.00045):
    return lambda s: [((s - (d if i % 2 else 0)) * math.cos(2 * math.pi * i / n), (s - (d if i % 2 else 0)) * math.sin(2 * math.pi * i / n))
                      for i in range(n)]


def rrect(w_, d_, r_, k=14):
    def loop(s):
        w, d, r = w_ / 2 - s, d_ / 2 - s, max(r_ - s, 0.0004)
        points = []
        for cx, cy, a0 in ((w - r, d - r, 0), (-(w - r), d - r, 90), (-(w - r), -(d - r), 180), (w - r, -(d - r), 270)):
            for j in range(k):
                a = math.radians(a0 + 90 * j / (k - 1))
                points.append((cx + r * math.cos(a), cy + r * math.sin(a)))
        return points
    return loop


def arc(cs, cz, r, a0, a1, n):
    return [(cs + r * math.cos(math.radians(a0 + (a1 - a0) * i / n)), cz + r * math.sin(math.radians(a0 + (a1 - a0) * i / n)))
            for i in range(n + 1)]


def sweep(part, strips, materials, cap0=None, cap1=None, xf=IDENTITY, boards=False):
    """Rings of a loop at (inset, height) pairs, joined by quads. A profile runs bottom, out, up, in, so faces point out.
    strips: [(points [(s, z)], loop, material index, smooth)]; cap0/cap1: the material index of the bottom and top caps."""
    rings_all = [[[(x, y, z) for x, y in loop(s)] for s, z in points] for points, loop, _, _ in strips]
    reach = max(math.hypot(p[0], p[1]) for rings in rings_all for ring in rings for p in ring) or 1.0
    def uv(p, normal=None): return (p[0] / (2 * reach) + 0.5, p[1] / (2 * reach) + 0.5)
    if boards:
        # Wood: each face is laid out flat from the side it looks to, all at one scale (0.6 m across the picture), with
        # the grain (the picture's u) along the deck's width on top and in front, and along its depth on the sides.
        def uv(p, normal=None):
            ax, ay, az = (abs(c) for c in normal)
            if az >= ax and az >= ay: return (p[0] / 0.6 + 0.5, p[1] / 0.6 + 0.5)
            if ay >= ax: return (p[0] / 0.6 + 0.5, p[2] / 0.6 + 0.13)
            return (p[1] / 0.6 + 0.5, p[2] / 0.6 + 0.57)
    for (points, loop, index, smooth), rings in zip(strips, rings_all):
        count = len(rings[0])
        def quad_normal(a, b, i):
            j = (i + 1) % count
            return cross(sub(b[j], a[i]), sub(b[i], a[j]))
        if smooth:
            # Each point's normal: the sum of its quads' (area-weighted), within the strip.
            sums = [[(0.0, 0.0, 0.0)] * count for _ in rings]
            for r in range(len(rings) - 1):
                for i in range(count):
                    n = quad_normal(rings[r], rings[r + 1], i)
                    j = (i + 1) % count
                    for rr, ii in ((r, i), (r, j), (r + 1, j), (r + 1, i)):
                        sums[rr][ii] = add(sums[rr][ii], n)
        for r in range(len(rings) - 1):
            a, b = rings[r], rings[r + 1]
            for i in range(count):
                j = (i + 1) % count
                corners = [a[i], a[j], b[j], b[i]]
                if smooth:
                    normals = [sums[r][i], sums[r][j], sums[r + 1][j], sums[r + 1][i]]
                else:
                    normals = [quad_normal(a, b, i)] * 4
                if length(cross(sub(corners[1], corners[0]), sub(corners[2], corners[0]))) < 1e-14 and \
                   length(cross(sub(corners[2], corners[0]), sub(corners[3], corners[0]))) < 1e-14:
                    continue
                flat = quad_normal(a, b, i)
                part.face(materials[index], corners, normals, [uv(p, flat) for p in corners], xf)
    def cap(ring, index):
        normal = (0.0, 0.0, 0.0)
        for k in range(1, len(ring) - 1):
            normal = add(normal, cross(sub(ring[k], ring[0]), sub(ring[k + 1], ring[0])))
        part.face(materials[index], ring, [normal] * len(ring), [uv(p, normal) for p in ring], xf)
    if cap0 is not None: cap(list(reversed(rings_all[0][0])), cap0)
    if cap1 is not None: cap(rings_all[-1][-1], cap1)


def lathe(part, strips, materials, n=192, **options):
    sweep(part, [(points, circ(n), index, smooth) for points, index, smooth in strips], materials, **options)


def box(part, size, material, xf=IDENTITY):
    hx, hy, hz = size[0] / 2, size[1] / 2, size[2] / 2
    faces = [((1, 0, 0), [(hx, -hy, -hz), (hx, hy, -hz), (hx, hy, hz), (hx, -hy, hz)]),
             ((-1, 0, 0), [(-hx, hy, -hz), (-hx, -hy, -hz), (-hx, -hy, hz), (-hx, hy, hz)]),
             ((0, 1, 0), [(hx, hy, -hz), (-hx, hy, -hz), (-hx, hy, hz), (hx, hy, hz)]),
             ((0, -1, 0), [(-hx, -hy, -hz), (hx, -hy, -hz), (hx, -hy, hz), (-hx, -hy, hz)]),
             ((0, 0, 1), [(-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz)]),
             ((0, 0, -1), [(-hx, hy, -hz), (hx, hy, -hz), (hx, -hy, -hz), (-hx, -hy, -hz)])]
    for normal, corners in faces:
        part.face(material, corners, [normal] * 4, [(0.5, 0.5)] * 4, xf)


def spline(controls, per_span=12):
    """A clamped quadratic B-spline through control points (Blender's NURBS, order 3, endpoints on)."""
    n = len(controls)
    knots = [0, 0] + list(range(n - 1)) + [n - 2, n - 2]
    def point(u):
        span = min(int(u), n - 3) + 2
        d = [controls[span - 2 + k] for k in range(3)]
        for r in (1, 2):
            for k in (2, 1) if r == 1 else (2,):
                lo, hi = knots[span - 2 + k], knots[span + 1 + k - r]
                t = 0.0 if hi == lo else (u - lo) / (hi - lo)
                d[k] = add(scale(d[k - 1], 1 - t), scale(d[k], t))
        return d[2]
    steps = per_span * (n - 2)
    return [point((n - 2) * i / steps) for i in range(steps + 1)]


def wire(part, controls, radius, material, xf=IDENTITY, sides=8):
    """A round rod along a curve, capped."""
    path = spline(controls)
    tangents = [unit(sub(path[min(i + 1, len(path) - 1)], path[max(i - 1, 0)])) for i in range(len(path))]
    seed = (0.0, 0.0, 1.0) if abs(tangents[0][2]) < 0.9 else (1.0, 0.0, 0.0)
    side = unit(cross(tangents[0], seed))
    rings, normals = [], []
    for p, t in zip(path, tangents):
        side = unit(sub(side, scale(t, sum(side[k] * t[k] for k in range(3)))))
        up = cross(t, side)
        ring_n = [add(scale(side, math.cos(2 * math.pi * k / sides)), scale(up, math.sin(2 * math.pi * k / sides))) for k in range(sides)]
        normals.append(ring_n)
        rings.append([add(p, scale(n, radius)) for n in ring_n])
    for r in range(len(rings) - 1):
        for k in range(sides):
            j = (k + 1) % sides
            part.face(material, [rings[r][k], rings[r][j], rings[r + 1][j], rings[r + 1][k]],
                      [normals[r][k], normals[r][j], normals[r + 1][j], normals[r + 1][k]], [(0.5, 0.5)] * 4, xf)
    part.face(material, list(reversed(rings[0])), [scale(tangents[0], -1)] * sides, [(0.5, 0.5)] * sides, xf)
    part.face(material, rings[-1], [tangents[-1]] * sides, [(0.5, 0.5)] * sides, xf)


# ---------------------------------------------------------------- the deck

TOP = 0.06                     # the plinth's top
W, D = 0.46, 0.36
PC = (-0.05, 0.0)              # the platter's axis
PLATTER_TOP = 0.0779
PV = (0.175, 0.085)            # the tonearm's pivot
AZ = 0.0986                    # and its height
HEAD = place((0, -0.2, 0), (0, 0, -0.38))   # the headshell, in the arm's space
TIP = add(rotate(HEAD[0], (0, -0.0368, -0.0186)), HEAD[1])   # the stylus tip, in the arm's space


def build():
    lacquer, platter_m, base_m, button_m = "Walnut veneer", "Turned platter", "Turned base", "Turned button"
    polished, steel, black, rubber = "Polished steel", "Steel", "Black anodized", "Rubber"

    body = Part()
    # The plinth on four feet: a 2 mm round bottom edge, a 4 mm round top edge, 22 mm corners.
    sweep(body, [([(-o, z) for o, z in arc(-0.002, 0.011, 0.002, -90, 0, 4)] + [(0, 0.056)], rrect(W, D, 0.022), 0, True),
                 ([(-o, z) for o, z in arc(-0.004, 0.056, 0.004, 0, 90, 7)], rrect(W, D, 0.022), 0, True)], [lacquer], cap0=0, cap1=0, boards=True)
    for fx in (-1, 1):
        for fy in (-1, 1):
            lathe(body, [([(0.017, 0.0), (0.02, 0.002)], 0, False), ([(0.02, 0.002), (0.02, 0.0095)], 0, True)], [rubber], 48, cap0=0,
                  xf=place((fx * (W / 2 - 0.05), fy * (D / 2 - 0.05), 0)))
    at_platter = place((*PC, 0))
    lathe(body, [([(0.07, TOP), (0.07, 0.0626)], 0, True)], [rubber], 96, cap1=0, xf=at_platter)
    lathe(body, [([(0.0036, PLATTER_TOP), (0.0036, 0.0912)], 0, True), (arc(0.0012, 0.0912, 0.0024, 0, 82, 6), 0, True)], [steel], 32, cap1=0,
          xf=at_platter)

    # The platter floats 2.5 mm over its dark hub. Its own node, on its axis.
    platter = Part()
    lathe(platter, [([(0.149, 0.0625), (0.152, 0.0655)], 1, False), ([(0.152, 0.0655), (0.152, 0.0755)], 0, True),
                    ([(0.152, 0.0755), (0.1496, PLATTER_TOP)], 1, False)], [platter_m, polished], 192, cap0=0, cap1=0)

    # The arm's base, its rest with the open clip, the cue lever and the anti-skate dial stay with the plinth.
    lathe(body, [([(0.029, TOP), (0.029, 0.0655)], 0, True), ([(0.029, 0.0655), (0.0272, 0.0673)], 1, False), ([(0.0272, 0.0673), (0.0105, 0.0673)], 0, True),
                 ([(0.0105, 0.0673), (0.0105, 0.0838)], 1, True), ([(0.0105, 0.0838), (0.0095, 0.0848)], 1, False)], [base_m, polished], 128, cap1=1,
          xf=place((*PV, 0)))
    rest = (PV[0], PV[1] - 0.17)
    lathe(body, [([(0.0075, TOP), (0.0075, 0.0615)], 0, True), ([(0.0075, 0.0615), (0.0036, 0.0632)], 1, False), ([(0.0036, 0.0632), (0.0036, 0.0915)], 1, True)],
          [base_m, polished], 48, cap1=1, xf=place((*rest, 0)))
    # 1.1 mm lower than the source's, so the parked arm lies on the pad instead of in it.
    box(body, (0.015, 0.008, 0.004), rubber, place((*rest, 0.0924)))
    for sx in (-1, 1):
        box(body, (0.003, 0.008, 0.005), rubber, place((rest[0] + sx * 0.006, rest[1], 0.0964)))
    wire(body, [(rest[0] + 0.0075, rest[1], 0.0989), (rest[0] + 0.012, rest[1], 0.1024), (rest[0] + 0.0135, rest[1], 0.1079)], 0.0007, polished)
    cue = (0.207, 0.038)
    lathe(body, [([(0.0065, TOP), (0.0065, 0.0615)], 0, True), ([(0.0065, 0.0615), (0.005, 0.0625)], 0, False), ([(0.005, 0.0625), (0.005, 0.0755)], 1, True),
                 ([(0.005, 0.0755), (0.0042, 0.0763)], 1, False)], [base_m, polished], 48, cap1=1, xf=place((*cue, 0)))
    wire(body, [(cue[0], cue[1], 0.0735), (cue[0], cue[1] - 0.012, 0.0755), (cue[0] + 0.002, cue[1] - 0.024, 0.0795)], 0.0015, polished)
    lathe(body, [(arc(0, 0, 0.0028, -85, 85, 10), 0, True)], [black], 32, cap0=0, cap1=0, xf=place((cue[0] + 0.002, cue[1] - 0.025, 0.08)))
    dial = (0.137, 0.12)
    sweep(body, [([(0.0085, TOP), (0.0085, 0.0655)], knurl(96, 0.0004), 0, False), ([(0.0085, 0.0655), (0.0075, 0.0665)], circ(96), 1, False)],
          [base_m, polished], cap1=1, xf=place((*dial, 0)))
    box(body, (0.0012, 0.0012, 0.0004), "White dot", place((dial[0], dial[1] - 0.0055, 0.0666)))

    # Start and the two speeds, with the light between them.
    for x, y, r in ((-0.19, -0.148, 0.012), (-0.151, -0.152, 0.0085), (-0.125, -0.156, 0.0085)):
        lathe(body, [([(r, TOP), (r, 0.0634)], 0, True), ([(r, 0.0634), (r - 0.0009, 0.0643)], 1, False)], [button_m, polished], 64, cap1=0,
              xf=place((x, y, 0)))
        lathe(body, [([(r + 0.0012, TOP + 0.0001), (r + 0.0012, TOP + 0.0004)], 0, True)], [rubber], 64, cap1=0, xf=place((x, y, 0)))
    lathe(body, [(arc(0, 0, 0.0017, 0, 85, 5), 0, True)], ["Speed light"], 24, cap1=0, xf=place((-0.1705, -0.139, TOP)))

    # The tonearm, in its pivot's space: parked, it points to the front (-Y).
    arm = Part()
    forward = (math.pi / 2, 0, 0)   # a lathe's +Z along the arm
    lathe(arm, [([(0.0125, -0.0146), (0.0125, -0.0088)], 0, True), ([(0.0125, -0.0088), (0.0114, -0.0077)], 1, False)], [base_m, polished], 96, cap1=0)
    for sx in (-1, 1):
        box(arm, (0.003, 0.016, 0.019), base_m, place((sx * 0.0115, 0, -0.0005)))
        lathe(arm, [([(0.0034, 0), (0.0034, 0.0016)], 0, True), ([(0.0034, 0.0016), (0.0026, 0.0024)], 0, False)], [polished], 32, cap1=0,
              xf=place((sx * 0.013, 0, 0), (0, sx * math.pi / 2, 0)))
    lathe(arm, [([(0.0075, -0.0098), (0.0075, 0.0098)], 0, True)], [black], 48, cap0=0, cap1=0, xf=place(rot=(0, math.pi / 2, 0)))
    lathe(arm, [([(0.0042, -0.095), (0.0042, 0.199)], 0, True)], [polished], 32, cap0=0, cap1=0, xf=place(rot=forward))
    ring, ridged = circ(160), knurl()
    sweep(arm, [([(0.0046, -0.087), (0.014, -0.087)], ring, 0, False), ([(0.014, -0.087), (0.0155, -0.0855)], ring, 1, False),
                ([(0.0155, -0.0855), (0.0155, -0.0625)], ridged, 0, False), ([(0.0155, -0.0625), (0.0155, -0.0585)], ring, 1, True),
                ([(0.0155, -0.0585), (0.014, -0.057)], ring, 1, False), ([(0.014, -0.057), (0.0046, -0.057)], ring, 0, False)],
          [black, polished], xf=place(rot=forward))
    lathe(arm, [([(0.0056, -0.004), (0.0056, 0.006)], 0, True)], [polished], 32, cap0=0, cap1=0, xf=place(rot=forward, parent=HEAD))
    box(arm, (0.018, 0.041, 0.003), black, place((0, -0.0215, 0), parent=HEAD))
    for sx in (-1, 1):
        lathe(arm, [(arc(0, 0.0015, 0.0013, 0, 80, 4), 0, True)], [polished], 16, cap1=0, xf=place((sx * 0.0045, -0.025, 0), parent=HEAD))
    wire(arm, [(0.007, -0.036, 0.0008), (0.014, -0.039, 0.0012), (0.021, -0.037, 0.0028), (0.026, -0.031, 0.0058)], 0.0008, polished, HEAD)
    box(arm, (0.0135, 0.021, 0.0095), "Blue cartridge", place((0, -0.0235, -0.0062), parent=HEAD))
    box(arm, (0.0108, 0.0075, 0.0045), "Stylus housing", place((0, -0.0335, -0.0128), parent=HEAD))
    wire(arm, [(0, -0.0335, -0.0148), (0, -0.0352, -0.0165), (0, -0.0368, -0.0182)], 0.00032, "Gold", HEAD, sides=6)

    # The stylus: a speck whose lowest point is the tip (TurntableStage measures the arm's swing from it).
    stylus = Part()
    lathe(stylus, [([(0.00002, 0.0), (0.0003, 0.0005)], 0, True)], ["Gold"], 8, cap1=0, xf=place(TIP))
    return body, platter, arm, stylus


# ---------------------------------------------------------------- GLB

def y_up(v):
    return (v[0], v[2], -v[1])


def write(path, parts):
    names = list(MATERIALS)
    document = {
        "asset": {"version": "2.0", "generator": "Design/turntable/walnut.py"},
        "scene": 0, "scenes": [{"nodes": [0]}],
        "materials": [], "meshes": [], "accessors": [], "bufferViews": [], "buffers": [{"byteLength": 0}],
    }
    for name in names:
        color, metal, rough = MATERIALS[name]
        material = {"name": name, "pbrMetallicRoughness": {"baseColorFactor": linear(color) + [1.0], "metallicFactor": metal, "roughnessFactor": rough}}
        if name in EMISSIVE: material["emissiveFactor"] = linear(EMISSIVE[name])
        document["materials"].append(material)
    binary = bytearray()

    def view(payload, target):
        binary.extend(b"\0" * (-len(binary) % 4))
        document["bufferViews"].append({"buffer": 0, "byteOffset": len(binary), "byteLength": len(payload), "target": target})
        binary.extend(payload)
        return len(document["bufferViews"]) - 1

    def accessor(values, width, kind, bounds=False):
        flat = [c for v in values for c in v]
        entry = {"bufferView": view(struct.pack(f"<{len(flat)}f", *flat), 34962), "componentType": 5126, "count": len(values), "type": kind}
        if bounds:
            entry["min"] = [min(v[k] for v in values) for k in range(width)]
            entry["max"] = [max(v[k] for v in values) for k in range(width)]
        document["accessors"].append(entry)
        return len(document["accessors"]) - 1

    def mesh(name, part, origin):
        primitives = []
        for material in names:
            g = part.groups.get(material)
            if not g: continue
            positions = [y_up(sub(p, origin)) for p in g["p"]]
            wide = len(positions) > 65535
            indices = struct.pack(f"<{len(g['i'])}{'I' if wide else 'H'}", *g["i"])
            document["accessors"].append({"bufferView": view(indices, 34963), "componentType": 5125 if wide else 5123, "count": len(g["i"]), "type": "SCALAR"})
            primitives.append({"attributes": {"POSITION": accessor(positions, 3, "VEC3", True), "NORMAL": accessor([y_up(n) for n in g["n"]], 3, "VEC3"),
                                              "TEXCOORD_0": accessor(g["uv"], 2, "VEC2")},
                               "indices": len(document["accessors"]) - 4, "material": names.index(material), "mode": 4})
        document["meshes"].append({"name": name, "primitives": primitives})
        return len(document["meshes"]) - 1

    body, platter, arm, stylus = parts
    pivot = (*PV, AZ)
    axis = (*PC, 0.0)
    document["nodes"] = [
        {"name": "Turntable", "children": [1, 2, 3]},
        {"name": "Walnut deck", "mesh": mesh("Walnut deck", body, (0, 0, 0))},
        {"name": "Platter", "translation": list(y_up(axis)), "children": [4]},
        {"name": "Tonearm", "translation": list(y_up(pivot)), "children": [5, 6]},
        {"name": "Platter metal", "mesh": mesh("Platter metal", platter, (0, 0, 0))},
        {"name": "Tonearm parts", "mesh": mesh("Tonearm parts", arm, (0, 0, 0))},
        {"name": "stylus", "mesh": mesh("stylus", stylus, (0, 0, 0))},
    ]
    document["buffers"][0]["byteLength"] = len(binary) + (-len(binary) % 4)
    content = json.dumps(document, separators=(",", ":")).encode()
    content += b" " * (-len(content) % 4)
    binary.extend(b"\0" * (-len(binary) % 4))
    with open(path, "wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, 28 + len(content) + len(binary)))
        file.write(struct.pack("<I4s", len(content), b"JSON"))
        file.write(content)
        file.write(struct.pack("<I4s", len(binary), b"BIN\0"))
        file.write(binary)
    return sum(len(g["p"]) for part in parts for g in part.groups.values()), sum(len(g["i"]) // 3 for part in parts for g in part.groups.values())


def numbers():
    """What TurntableDeck.walnut states: where the record sits and how the arm reaches it, in the file's space."""
    # turntable.glb's record: its lower face 1.23 mm under its origin, its upper 0.72 mm over it.
    record_under, record_over = 0.00123, 0.00072
    disc = (PC[0], PC[1], PLATTER_TOP + record_under)
    surface = disc[2] + record_over
    reach = math.hypot(TIP[0], TIP[1])
    # The pitch (about X; positive lowers the arm) that rests the tip on the record.
    lowered = math.degrees(math.asin(max(-1, min(1, (AZ + TIP[2] - surface) / reach))))
    def radius(yaw):
        a = math.radians(yaw)
        x = TIP[0] * math.cos(a) - TIP[1] * math.sin(a) + PV[0] - PC[0]
        y = TIP[0] * math.sin(a) + TIP[1] * math.cos(a) + PV[1] - PC[1]
        return math.hypot(x, y)
    def yaw_at(wanted):
        lo, hi = -66.0, 0.0   # the radius falls from the parked arm to the spindle
        for _ in range(60):
            mid = (lo + hi) / 2
            if radius(mid) > wanted: hi = mid
            else: lo = mid
        return (lo + hi) / 2
    return {
        "disc_center": [round(c, 5) for c in y_up(disc)],
        "arm_lowered_deg": round(lowered, 3),
        "arm_raised_deg": round(lowered - math.degrees(math.asin(0.016 / reach)), 3),
        "lead_in_yaw_deg": round(yaw_at(0.1455), 3),
        "run_out_yaw_deg": round(yaw_at(0.064), 3),
        "parked_radius": round(radius(0), 4),
        "box": {"x": [-W / 2, W / 2], "y": [0, 0.118], "z": [-D / 2, D / 2]},
    }


if __name__ == "__main__":
    out = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT.parent.parent / "App" / "Turntable" / "turntable-walnut.glb"
    points, triangles = write(out, build())
    print(f"{out}: {out.stat().st_size} bytes, {points} points, {triangles} triangles")
    print(json.dumps(numbers(), indent=2))
