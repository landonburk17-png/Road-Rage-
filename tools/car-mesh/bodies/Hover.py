"""Hover: a hover car with no wheels (Float Pool, Zero Hour): a low lifting body, a bubble canopy, four
capsule floats in the accent colour with glowing lift pads under them, twin swept tail fins, twin
thrusters glowing at the back, a light strip across the nose and a brake bar across the tail."""
import math
import numpy as np
from kit import S, P, join

PAINT, ACCENT = (240, 240, 248), (255, 90, 60)
L, YF = 9.0, 4.5

prof = {
	"hw": S([(0, 1.3), (0.06, 1.8), (0.2, 2.1), (0.5, 2.25), (0.8, 2.25), (1.0, 2.1)]),
	"zb": S([(0, 0.66), (0.1, 0.6), (0.5, 0.56), (0.9, 0.6), (1.0, 0.66)]),
	"zs": P([(0, 0.8), (0.1, 0.94), (0.3, 1.06), (0.6, 1.12), (0.9, 1.12), (1.0, 1.08)]),
	"xs": S(0.95),
	"k3": S(0.4),
	"zi": S(0.03),
	"xi": S([(0, 1.05), (0.2, 1.75), (0.5, 1.92), (0.9, 1.92), (1.0, 1.82)]),
	"x7": S([(0, 0.95), (0.2, 1.55), (0.5, 1.72), (0.9, 1.72), (1.0, 1.62)]),
	"z7": P([(0, 0.82), (0.1, 0.97), (0.3, 1.11), (0.6, 1.18), (0.9, 1.18), (1.0, 1.12)]),
	"x8": S([(0, 0.55), (0.3, 1.0), (0.6, 1.1), (1.0, 1.0)]),
	"z8": P([(0, 0.84), (0.1, 1.0), (0.3, 1.15), (0.6, 1.22), (0.9, 1.22), (1.0, 1.15)]),
	"z10": P([(0, 0.85), (0.1, 1.02), (0.3, 1.18), (0.6, 1.25), (0.9, 1.25), (1.0, 1.17)]),
}
CAN0, CAN1 = 0.3, 0.74

REGIONS = [
	("stripe", 0.06, 0.97, 3.3, 3.62),
	("vent", 0.12, 0.24, 8.6, 9.6),
]
MATS = {"stripe": "accent", "vent": "trim"}

def canopy(k):
	ease = lambda t: math.sin(math.pi * min(max(t, 0.0), 1.0)) ** 0.6
	us = list(np.linspace(CAN0, CAN1, 14))
	span = CAN1 - CAN0
	z10 = prof["z10"]
	k.pod("Glass", us, lambda u: 0.25 + 0.95 * ease((u - CAN0) / span), lambda u: 0.08 + 0.72 * ease((u - CAN0) / span) ** 1.2,
		lambda u: z10(u) - 0.06, "glass", ex=2.2, ring=20)
	k.pod("Trim_CanopyRim", [CAN0 + 0.01, CAN0 + 0.02, CAN1 - 0.02, CAN1 - 0.01], lambda u: 1.0, lambda u: 0.07,
		lambda u: z10(u) - 0.03, "trim", ex=2.6, ring=16)

def floats(k):
	prof_f = [(-1.36, 0.0), (-1.3, 0.2), (-1.18, 0.33), (-0.95, 0.41), (0.9, 0.41), (1.15, 0.34), (1.3, 0.22), (1.38, 0.0)]
	fl, rings, glows = [], [], []
	for u in (0.19, 0.8):
		for side in (-1, 1):
			x, y, z = side * 2.32, k.y_of(u), 0.76
			fl.append(k.lathe("f", prof_f, 22, (x, y, z), "accent", axis="Y"))
			for dy in (-0.62, 0.62):
				rings.append(k.cyl("pr", 0.3, 0.07, (x, y + dy, 0.33), "trim", axis="Z", verts=16))
				glows.append(k.cyl("pg", 0.23, 0.04, (x, y + dy, 0.285), "glow", axis="Z", verts=16))
	join(fl[1:], fl[0], "Accent_Floats")
	join(rings[1:], rings[0], "Trim_PadRings")
	join(glows[1:], glows[0], "Glow_Pads")

def tail(k):
	yr = k.shell_info["rear"][0][1]
	thr, glow = [], []
	for x in (-0.62, 0.62):
		thr.append(k.lathe("t", [(0.0, 0.27), (0.5, 0.27), (0.58, 0.24), (0.58, 0.19), (0.08, 0.19)], 20, (x, yr + 0.18, 0.9), "chrome", axis="Y", side=-1, closed=True))
		glow.append(k.cyl("g", 0.19, 0.04, (x, yr - 0.3, 0.9), "glow", axis="Y", verts=16))
	join(thr[1:], thr[0], "Chrome_Thrusters")
	join(glow[1:], glow[0], "Glow_Thrusters")
	fins = []
	for x in (-1.45, 1.45):
		y0, y1 = k.y_of(0.76), k.y_of(1.0)
		zb = prof["z10"](0.9) - 0.05
		pts = [(y0, zb), (y1, zb), (y1 - 0.25, zb + 0.95), (y1 + 0.35, zb + 0.95)]
		fins.append(k.extrude_profile("fin", pts, x - 0.04, x + 0.04, "accent", axis="X"))
	join(fins[1:], fins[0], "Accent_Fins")
	k.box("BrakeLight_Bar", (3.0, 0.05, 0.08), (0, yr - 0.015, 1.02), "tail", bevel=0.02, segments=1)

def nose(k):
	yf = k.shell_info["front"][0][1]
	k.box("Headlight", (2.2, 0.05, 0.08), (0, yf + 0.0, 0.8), "head", bevel=0.02, segments=1)
	k.box("Trim_Chin", (2.4, 0.3, 0.1), (0, yf - 0.1, 0.62), "trim", bevel=0.03, segments=1)

def build(k):
	k.bp["wheels"] = []
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"vent": 0.03},
		cap_front=0.1, cap_rear=0.1, stations=40)
	k.split_shell({"accent": "Accent_Stripe", "trim": "Trim_Body"})
	canopy(k)
	floats(k)
	tail(k)
	nose(k)
