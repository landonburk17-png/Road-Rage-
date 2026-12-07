"""LuxSuv: a big luxury SUV (Overlord, a Showroom pass car): a tall slab-sided body, an upright chrome
grille with dark bars, wide lamp clusters, black pillars with a floating roof, a panorama roof, roof
rails, chrome running boards and belt line, gold lower cladding, a tailgate spoiler and quad pipes."""
import math
import numpy as np
from kit import S, P, join, car_profile

PAINT, ACCENT = (240, 240, 236), (200, 170, 100)
L, YF = 9.8, 4.9
UF, UR = 0.158, 0.816
R, W, X = 0.95, 0.86, 2.6
WS0, WS1, RW0 = 0.30, 0.405, 0.945
DOORS = (0.318, 0.555, 0.785)
PILLARS = ((0.546, 0.566), (0.776, 0.796))

prof = car_profile(L, 2.98, UF, UR, R, R, belt=2.2, nose_z=2.08, hood_z=2.26, deck_z=3.46, tail_z=3.5,
	roof_z=3.56, ws0=WS0, ws1=WS1, rw0=RW0, rw1=1.0, sill_x=2.82, roof_x=2.6, zb=0.66, nose_hw=2.86,
	tail_hw=2.93, waist=0.02, crown=0.07, hood_crown=0.05, fender_skin=0.1, xs=0.985, xi_in=0.14,
	ws_shape=(0.3, 0.75), tail_roof=0.96)

def side_glass(u, s):
	if 7.08 <= s <= 7.78 and WS0 + 0.016 <= u <= 0.9:
		for a, b in PILLARS:
			if a <= u <= b:
				return "pillar"
		return "glass"

def seam(u, s):
	if 2.2 <= s <= 6.8 and any(abs(u - d) < 0.0024 for d in DOORS):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.006, WS1 - 0.004, 8.0, 10),
	side_glass,
	("pillar", WS0, 0.905, 7.78, 8.02),          # black roof edge: the roof floats
	("glass", 0.47, 0.86, 9.25, 10),             # panorama roof
	seam,
	("chromeline", WS0, 0.94, 6.78, 7.0),
	("clad", 0.06, 0.95, 1.05, 2.25),
]
MATS = {"pillar": "trim", "seam": "trim", "chromeline": "chrome", "clad": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Chrome_Grille", (2.7, 0.08, 1.2), (0, yf + 0.01, 1.5), "chrome", bevel=0.05)
	bars = [k.box("b", (0.07, 0.06, 1.04), (-1.08 + i * 0.36, yf + 0.04, 1.5), "trim") for i in range(7)]
	join(bars[1:], bars[0], "Trim_GrilleBars")
	for side in (-1, 1):
		k.box("Trim_LampFrame" + ("L" if side < 0 else "R"), (1.0, 0.07, 0.36), (side * 2.15, yf + 0.0, 1.86), "trim", bevel=0.04)
	lamps = [k.box("l", (0.86, 0.06, 0.2), (side * 2.15, yf + 0.03, 1.88), "head", bevel=0.03) for side in (-1, 1)]
	lamps += [k.box("f", (0.42, 0.05, 0.11), (side * 2.1, yf + 0.03, 0.98), "head", bevel=0.02) for side in (-1, 1)]
	join(lamps[1:], lamps[0], "Headlight")
	k.box("Trim_SkidPlate", (3.6, 0.3, 0.14), (0, yf - 0.05, 0.7), "trim", bevel=0.03)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Glass_Tailgate", (4.5, 0.05, 1.1), (0, yr - 0.01, 2.72), "glass", bevel=0.06)
	k.box("BrakeLight_Bar", (5.0, 0.05, 0.1), (0, yr - 0.015, 2.12), "tail", bevel=0.02)
	tl = [k.box("t", (0.22, 0.06, 0.66), (side * 2.6, yr - 0.01, 1.82), "tail", bevel=0.03) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight_Corners")
	k.box("Body_Spoiler", (4.7, 0.5, 0.1), (0, yr + 0.18, 3.56), "paint", bevel=0.04)
	k.box("Trim_RearSkid", (3.4, 0.25, 0.16), (0, yr + 0.05, 0.72), "trim", bevel=0.03)
	pipes = [k.cyl("p", 0.13, 0.3, (x, yr - 0.02, 0.7), "chrome", axis="Y", verts=16, bevel=0.02) for x in (-1.25, -0.75, 0.75, 1.25)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")

def trim(k):
	rails = []
	for side in (-1, 1):
		x = side * 2.05
		y0, y1 = k.y_of(0.45), k.y_of(0.9)
		z = k.surface_z(0.67, 2.05)
		rails.append(k.box("r", (0.1, y0 - y1, 0.08), (x, (y0 + y1) / 2, z + 0.16), "chrome", bevel=0.03))
		for u in (0.47, 0.88):
			rails.append(k.box("f", (0.1, 0.18, 0.18), (x, k.y_of(u), k.surface_z(u, 2.05) + 0.07), "chrome", bevel=0.03))
	join(rails[1:], rails[0], "Chrome_RoofRails")
	steps = []
	for side in (-1, 1):
		y0, y1 = k.y_of(UF + 0.1), k.y_of(UR - 0.1)
		steps.append(k.box("s", (0.42, y0 - y1, 0.09), (side * 2.86, (y0 + y1) / 2, 0.62), "chrome", bevel=0.03))
	join(steps[1:], steps[0], "Chrome_Steps")
	u = WS0 + 0.03
	y = k.y_of(u)
	def one(side):
		mb = k.pod("m", [u - 0.014, u + 0.016], lambda v: 0.17, lambda v: 0.3, lambda v: 2.34, "trim", ex=2.4, x0=side * 3.12)
		return join([k.box("arm", (0.32, 0.08, 0.08), (side * 2.9, y, 2.41), "trim")], mb)
	k.pair(one, "Trim_Mirror_L", "Trim_Mirror_R")
	hs = [k.box("h", (0.05, 0.3, 0.07), (side * (k.side_x(hu, 1.92) + 0.012), k.y_of(hu), 1.92), "chrome", bevel=0.02) for side in (-1, 1) for hu in (0.5, 0.73)]
	join(hs[1:], hs[0], "Chrome_Handles")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5, 8),
		recess={"seam": 0.012, "pillar": 0.01},
		cap_front=0.14, cap_rear=0.12, arch_x_in=X - W / 2 - 0.05, stations=64,
		extra_u=[d + o for d in DOORS for o in (-0.0024, 0.0024)] + [p for pr in PILLARS for p in pr])
	k.split_shell({"accent": "Accent_Cladding", "chrome": "Chrome_Belt"})
	k.wheels(style="multi", spokes=7, caliper=True)
	front(k)
	rear(k)
	trim(k)
