"""Finner: a 1950s cruiser (Jukebox, Tailfin): tall tailfins with twin bullet lamps, a wraparound
windscreen, a two-tone roof, a chrome side spear over a contrasting flash, hooded round headlights, a
toothy chrome grille with bumper bullets, chrome bumpers, a hood ornament and whitewall tyres."""
import math
import numpy as np
from kit import S, P, join, car_profile

PAINT, ACCENT = (80, 220, 230), (255, 90, 170)
L, YF = 10.2, 5.1
UF, UR = 0.167, 0.814
R, W, X = 0.78, 0.72, 2.38
WS0, WS1, RW0, RW1 = 0.405, 0.5, 0.65, 0.73
FIN = 0.72      # where the fins start rising
FIN_H = 0.74    # how far they rise at the tail

base = car_profile(L, 2.75, UF, UR, R, R, belt=1.5, nose_z=1.56, hood_z=1.68, deck_z=1.64, tail_z=1.64,
	roof_z=2.62, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.42, roof_x=2.02, zb=0.44, nose_hw=2.62,
	tail_hw=2.7, waist=0.03, crown=0.08, hood_crown=0.05, fender_skin=0.1, xs=0.93, xi_in=0.2,
	ws_shape=(0.3, 0.7))
prof = dict(base)
ease = lambda t: 0.5 - 0.5 * math.cos(math.pi * min(max(t, 0.0), 1.0))
fin = lambda u: FIN_H * ease((u - FIN) / (1.0 - FIN)) ** 1.3
prof["zs"] = lambda u: base["zs"](u) + fin(u)
prof["xi"] = lambda u: base["xi"](u) + (prof["hw"](u) * 0.93 - 0.16 - base["xi"](u)) * ease((u - FIN + 0.04) / 0.1)
prof["zi"] = lambda u: 0.04 + 0.04 * ease((u - FIN) / 0.2)

def side_glass(u, s):
	if 7.08 <= s <= 7.78 and WS1 + 0.012 <= u <= RW0 + 0.03 - 0.1 * (s - 7.08) / 0.7:
		return "glass"

def flash(u, s):
	if 0.56 <= u <= 0.985 and 2.25 <= s <= 2.25 + 1.25 * ease((u - 0.56) / 0.4):
		return "flash"

REGIONS = [
	("glass", WS0 + 0.006, WS1, 7.12, 10),           # wraparound windscreen
	("pillar", WS1, WS1 + 0.012, 7.0, 8.0),
	side_glass,
	("glass", RW0 + 0.01, RW1 - 0.008, 8.2, 10),
	("roof", WS1, RW0 + 0.01, 8.0, 10),              # two-tone roof
	("spear", 0.05, 0.97, 3.62, 3.88),
	flash,
]
MATS = {"pillar": "paint", "roof": "accent", "spear": "chrome", "flash": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Chrome_Grille", (3.3, 0.08, 0.5), (0, yf + 0.01, 0.98), "chrome", bevel=0.06)
	teeth = [k.box("t", (0.14, 0.07, 0.36), (-1.4 + i * 0.467, yf + 0.04, 0.98), "trim", bevel=0.02) for i in range(7)]
	join(teeth[1:], teeth[0], "Trim_GrilleTeeth")
	hoods, lenses = [], []
	for side in (-1, 1):
		c = (side * 2.0, yf + 0.0, 1.34)
		hoods.append(k.lathe("hood", [(-0.05, 0.36), (0.06, 0.36), (0.12, 0.33), (0.12, 0.27), (0.04, 0.27)], 24, c, "chrome", axis="Y"))
		lenses.append(k.lathe("lens", [(0.02, 0.0), (0.02, 0.27), (0.07, 0.2), (0.09, 0.0)], 20, c, "head", axis="Y"))
	join(hoods[1:], hoods[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	k.pod("Chrome_BumperFront", [-0.035, 0.004], lambda u: 2.72, lambda u: 0.26, lambda u: 0.5, "chrome", ex=3.0)
	bullets = [k.lathe("b", [(0.0, 0.17), (0.12, 0.17), (0.3, 0.12), (0.42, 0.04), (0.45, 0.0)], 18, (side * 0.95, yf + 0.08, 0.66), "chrome", axis="Y") for side in (-1, 1)]
	join(bullets[1:], bullets[0], "Chrome_Bullets")
	u = 0.06
	k.box("Chrome_Ornament", (0.08, 0.42, 0.12), (0, k.y_of(u), k.surface_z(u, 0) + 0.06), "chrome", rot=(0.15, 0, 0), bevel=0.03)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	z10 = prof["zs"]
	lamps = []
	for side in (-1, 1):
		xf = prof["hw"](1.0) * 0.93 - 0.1
		for z in (prof["zs"](1.0) - 0.2, prof["zs"](1.0) - 0.52):
			lamps.append(k.lathe("bl", [(0.0, 0.13), (0.1, 0.13), (0.2, 0.08), (0.25, 0.0)], 16, (side * xf, yr + 0.02, z), "tail", axis="Y", side=-1))
	join(lamps[1:], lamps[0], "BrakeLight_Bullets")
	k.pod("Chrome_BumperRear", [0.996, 1.035], lambda u: 2.74, lambda u: 0.26, lambda u: 0.5, "chrome", ex=3.0)
	k.box("Chrome_Trunk", (1.6, 0.04, 0.1), (0, yr - 0.01, 1.3), "chrome", bevel=0.02)
	pipes = [k.cyl("p", 0.1, 0.3, (x, yr - 0.06, 0.44), "chrome", axis="Y", verts=14, bevel=0.02) for x in (-1.2, 1.2)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")

def mirrors(k):
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), base["z7"](u)
	def one(side):
		mb = k.lathe("m", [(0.0, 0.0), (0.0, 0.12), (0.06, 0.12), (0.06, 0.0)], 16, (side * (x7 + 0.3), y, z7 + 0.2), "chrome", axis="Y")
		return join([k.box("stalk", (0.05, 0.05, 0.18), (side * (x7 + 0.3), y, z7 + 0.1), "chrome")], mb)
	k.pair(one, "Chrome_Mirror_L", "Chrome_Mirror_R")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		cap_front=0.14, cap_rear=0.1, arch_x_in=X - W / 2 - 0.05, stations=71)
	k.split_shell({"accent": "Accent_TwoTone", "chrome": "Chrome_Spear"})
	k.wheels(style="classic", caliper=False, whitewall=True)
	front(k)
	rear(k)
	mirrors(k)
