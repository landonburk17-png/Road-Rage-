"""Limo: a stretched formal sedan (Long Story, Gridlock King): a long cabin with four side windows on black
pillars and a blind rear quarter, a chrome line and a coach stripe the full length, a tall chrome grille
with a bonnet ornament, chrome bumpers, a sunroof, an aerial and chrome hubcaps."""
import math
import numpy as np
from kit import S, P, join, car_profile

PAINT, ACCENT = (246, 246, 250), (200, 170, 90)
L, YF = 11.2, 5.6
UF, UR = 0.134, 0.857
R, W, X = 0.78, 0.72, 2.3
WS0, WS1, RW0, RW1 = 0.29, 0.385, 0.805, 0.875
PILLARS = ((0.486, 0.5), (0.591, 0.605), (0.697, 0.711))
DOORS = (0.3, 0.493, 0.598, 0.79)

prof = car_profile(L, 2.6, UF, UR, R, R, belt=1.55, nose_z=1.58, hood_z=1.74, deck_z=1.72, tail_z=1.66,
	roof_z=2.75, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.36, roof_x=2.02, zb=0.42, nose_hw=2.5,
	tail_hw=2.52, waist=0.02, crown=0.07, hood_crown=0.05, fender_skin=0.12, xs=0.96, xi_in=0.18)

def side_glass(u, s):
	if 7.08 <= s <= 7.78 and WS0 + 0.014 <= u <= RW0 - 0.012:
		for a, b in PILLARS:
			if a <= u <= b:
				return "pillar"
		if u > PILLARS[2][1]:
			return "paint"  # the blind rear quarter: privacy for whoever rides in the back
		return "glass"

def seam(u, s):
	if 2.2 <= s <= 6.5 and any(abs(u - d) < 0.0022 for d in DOORS):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.006, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.01, 8.25, 10),
	("glass", 0.52, 0.64, 9.3, 10),                # sunroof
	seam,
	("chromeline", 0.03, 0.97, 6.62, 6.86),
	("coach", 0.03, 0.97, 2.34, 2.66),
]
MATS = {"pillar": "trim", "seam": "trim", "chromeline": "chrome", "coach": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Chrome_Grille", (1.7, 0.08, 0.86), (0, yf + 0.01, 1.08), "chrome", bevel=0.05)
	bars = [k.box("b", (0.05, 0.05, 0.72), (-0.7 + i * 0.2, yf + 0.04, 1.08), "trim") for i in range(8)]
	join(bars[1:], bars[0], "Trim_GrilleBars")
	lamps = [k.box("l", (0.95, 0.06, 0.28), (side * 1.62, yf + 0.02, 1.22), "head", bevel=0.04) for side in (-1, 1)]
	lamps += [k.box("i", (0.34, 0.05, 0.12), (side * 1.62, yf + 0.02, 0.92), "amber", bevel=0.02) for side in (-1, 1)]
	join([lamps[1]], lamps[0], "Headlight"); join([lamps[3]], lamps[2], "Blinker_Front")
	k.pod("Chrome_BumperFront", [-0.03, 0.006], lambda u: 2.62, lambda u: 0.22, lambda u: 0.52, "chrome", ex=3.2)
	orn = k.box("Chrome_Ornament", (0.08, 0.2, 0.26), (0, k.y_of(0.035), k.surface_z(0.035, 0) + 0.12), "chrome", bevel=0.02)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	tl = [k.box("t", (0.8, 0.06, 0.32), (side * 1.75, yr - 0.015, 1.25), "tail", bevel=0.04) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("Chrome_TrunkStrip", (1.9, 0.04, 0.08), (0, yr - 0.01, 1.3), "chrome", bevel=0.015)
	k.pod("Chrome_BumperRear", [0.994, 1.03], lambda u: 2.62, lambda u: 0.22, lambda u: 0.52, "chrome", ex=3.2)
	pipes = [k.cyl("p", 0.1, 0.3, (x, yr - 0.05, 0.47), "chrome", axis="Y", verts=14, bevel=0.02) for x in (-1.0, 1.0)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")
	z = k.surface_z(0.93, 1.3)
	k.box("Chrome_Aerial", (0.04, 0.04, 1.3), (1.3, k.y_of(0.93), z + 0.62), "chrome", rot=(-0.35, 0, 0))

def side_parts(k):
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def one(side):
		mb = k.pod("m", [u - 0.01, u + 0.012], lambda v: 0.17, lambda v: 0.17, lambda v: z7 + 0.16, "paint", ex=2.4, x0=side * (x7 + 0.36))
		return join([k.box("stalk", (0.28, 0.05, 0.05), (side * (x7 + 0.12), y, z7 + 0.14), "chrome")], mb)
	k.pair(one, "Body_Mirror_L", "Body_Mirror_R")
	hs = [k.box("h", (0.05, 0.28, 0.06), (side * (k.side_x(hu, 1.36) + 0.012), k.y_of(hu), 1.36), "chrome", bevel=0.02) for side in (-1, 1) for hu in (0.47, 0.575)]
	join(hs[1:], hs[0], "Chrome_Handles")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"seam": 0.012, "pillar": 0.008},
		cap_front=0.12, cap_rear=0.12, arch_x_in=X - W / 2 - 0.05, stations=73,
		extra_u=[d + o for d in DOORS for o in (-0.0022, 0.0022)] + [p for pr in PILLARS for p in pr])
	k.split_shell({"accent": "Accent_CoachStripe", "chrome": "Chrome_Line"})
	k.wheels(style="classic", caliper=False)
	front(k)
	rear(k)
	side_parts(k)
