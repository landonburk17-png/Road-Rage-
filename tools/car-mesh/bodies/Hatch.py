"""Hatch: a rounded little three-door hatchback, the bean (Beige Bean, Chrome Bean): round lamps in
chrome rims either side of a smiling grille, a short bonnet, a tall bubble cabin with a contrasting roof
in the accent colour, a steep hatch with a lip spoiler, tall tail lamps, wrap-round plastic bumpers,
black sills and big hubcaps.

It is also the traffic's compact (TrafficBodies), so it stays light; traffic cars take the paint for
the accent, so their roofs simply match."""
import math
import numpy as np
import bpy
from kit import join, car_profile, select_only

PAINT, ACCENT = (214, 196, 160), (150, 92, 60)
L, YF = 6.7, 3.35
UF, UR = 0.194, 0.806
R, W, X = 0.72, 0.66, 1.93
WS0, WS1, RW0 = 0.27, 0.44, 0.72
GLASS0 = 0.87                 # the roof stays up to here, then the hatch glass falls to the tail
DOOR = (0.3, 0.6)

# a tall rounded face and a domed bonnet level with the fenders: a bean, not a sports car. The fender
# tops (xi) widen quickly behind the front arch, so the bonnet meets the windscreen without a groove.
from kit import P
XI = P([(0, 1.42), (UF, X - W / 2 - 0.08), (0.24, 1.62), (WS0, 1.95), (0.45, 1.99), (0.62, 2.0), (0.72, 1.96), (UR - 0.06, 1.62), (UR, X - W / 2 - 0.08), (0.93, 1.6), (1, 1.52)])
prof = car_profile(L, 2.3, UF, UR, R, R, belt=1.58, nose_z=1.48, hood_z=1.68, deck_z=2.05, tail_z=2.05,
	roof_z=2.9, ws0=WS0, ws1=WS1, rw0=RW0, rw1=1.0, sill_x=2.1, roof_x=1.66, zb=0.4, nose_hw=2.08,
	tail_hw=2.18, waist=0.03, crown=0.2, hood_crown=0.09, fender_skin=0.1, xs=0.92, tail_roof=0.94,
	ws_shape=(0.34, 0.78), nose_round=0.12, extra={"xi": XI, "zi": lambda u: -0.02})

def c_edge(s):
	"""The quarter window's rear edge leans forward toward the roof, with the hatch."""
	return 0.8 - 0.04 * (s - 7.08) / 0.68

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.016 <= u <= c_edge(s):
		if DOOR[1] - 0.008 <= u <= DOOR[1] + 0.012:
			return "pillar"
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.95 and any(abs(u - d) < 0.0028 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	("glass", GLASS0 + 0.01, 0.994, 8.3, 10),
	side_glass,
	("roof", WS1 - 0.004, GLASS0 + 0.006, 7.84, 10),
	seam,
	("sill", 0.26, 0.74, 0.9, 1.95),
]
MATS = {"pillar": "trim", "seam": "trim", "roof": "accent", "sill": "trim"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	# round lamps on the corners of the face
	rims, lenses = [], []
	for side in (-1, 1):
		x, cz = side * 1.3, 1.1
		rims.append(k.lathe("hr", [(-0.08, 0.33), (0.03, 0.33), (0.07, 0.3), (0.07, 0.26), (-0.08, 0.26)], 18, (x, yf - 0.02, cz), "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("hl", [(0.0, 0.0), (0.0, 0.27), (0.04, 0.22), (0.075, 0.0)], 18, (x, yf - 0.02, cz), "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	# the smile: a rounded slot with a chrome bar across it
	k.pod("Trim_Grille", [-0.004, 0.012], lambda u: 0.72, lambda u: 0.26, lambda u: 0.72, "trim", ex=2.6, ring=16)
	k.box("Chrome_GrilleBar", (1.38, 0.05, 0.05), (0, yf + 0.035, 0.85), "chrome", bevel=0.012, segments=1)
	bl = [k.box("b", (0.26, 0.05, 0.1), (side * 1.3, yf - 0.02, 0.7), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")
	k.wrap("Trim_BumperFront", "front", 0.085, 0.42, 0.66, "trim", off=0.0, depth=0.08, n_side=3, steps=4)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	tl = [k.box("t", (0.3, 0.05, 0.56), (side * 1.5, yr - 0.02, 1.28), "tail", bevel=0.05, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.86, 0.04, 0.28), (0, yr - 0.02, 1.04), "white", bevel=0.02, segments=1)
	k.box("Chrome_HatchStrip", (2.0, 0.05, 0.08), (0, yr - 0.015, 1.4), "chrome", bevel=0.025, segments=1)
	k.wrap("Trim_BumperRear", "rear", 0.92, 0.42, 0.7, "trim", off=0.0, depth=0.08, n_side=3, steps=4)
	k.lathe("Chrome_Tailpipe", [(0.0, 0.0), (0.0, 0.07), (0.02, 0.08), (0.24, 0.08), (0.24, 0.058), (0.03, 0.058), (0.03, 0.0)], 12, (-1.15, yr + 0.02, 0.4), "chrome", axis="Y", side=-1, closed=True)

def sides(k):
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def mirror(side):
		mb = k.pod("m", [u - 0.01, u + 0.016], lambda v: 0.18, lambda v: 0.15, lambda v: z7 + 0.1, "paint", ex=2.4, ring=12, x0=side * (x7 + 0.32))
		return join([k.box("stalk", (0.22, 0.06, 0.05), (side * (x7 + 0.1), y, z7 + 0.14), "trim")], mb)
	k.pair(mirror, "Body_Mirror_L", "Body_Mirror_R")
	hu, hz = DOOR[1] - 0.03, 1.36
	handles = [k.box("h", (0.05, 0.24, 0.06), (side * (k.side_x(hu, hz) + 0.01), k.y_of(hu), hz), "trim", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Trim_Handles")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"seam": 0.012, "pillar": 0.006},
		cap_front=0.24, cap_rear=0.18, arch_x_in=X - W / 2 - 0.05, stations=28,
		extra_u=[d + o for d in DOOR for o in (-0.0028, 0.0028)], samples=[2, 2, 3, 2, 2, 2, 2, 3, 2, 3])
	k.split_shell({"accent": "Accent_Roof", "chrome": "Chrome_Body"})
	k.wheels(style="classic", caliper=False, segs=18, tire_profile=0.36)
	front(k)
	rear(k)
	sides(k)
