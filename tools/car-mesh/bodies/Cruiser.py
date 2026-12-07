"""Cruiser: a full-size police sedan (Speed Trap, Undercover): a tall nose with slim lamp clusters and a
black mesh grille behind a push bar carrying red and accent lamps, two-tone doors (the accent colour
between the arches), a white stripe along the sides, blacked-out pillars, a roof light bar (red, white
and the accent colour), a spotlight on the driver's pillar, an aerial on the boot, wide tail lamps on a
black panel and dished steel wheels."""
import math
import numpy as np
from kit import join, car_profile
import Taxi as T

PAINT, ACCENT = (20, 24, 38), (70, 140, 255)
L, YF = 9.0, 4.5
UF, UR = 0.1667, 0.8278
R, W, X = 0.8, 0.72, 2.08
WS0, WS1, RW0, RW1 = 0.355, 0.475, 0.655, 0.775
DOOR = (0.345, 0.535, 0.7)

prof = car_profile(L, 2.58, UF, UR, R, R, belt=1.56, nose_z=1.36, hood_z=1.56, deck_z=1.62, tail_z=1.54,
	roof_z=2.84, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.33, roof_x=1.98, zb=0.42, nose_hw=2.44,
	tail_hw=2.46, waist=0.03, crown=0.08, hood_crown=0.04, fender_skin=0.14, xs=0.96,
	xi_f=X - W / 2 - 0.08, xi_r=X - W / 2 - 0.08, ws_shape=(0.4, 0.82), rw_shape=(0.3, 0.7))


def c_pillar(s):
	return 0.735 - (0.735 - (RW0 - 0.012)) * (s - 7.08) / 0.68


def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.014 <= u <= c_pillar(s):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 6.95 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	("bpillar", DOOR[1] - 0.009, DOOR[1] + 0.009, 6.95, 7.9),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	seam,
	("doors", DOOR[0] + 0.003, DOOR[2] - 0.003, 2.3, 6.7),
	("tailpanel", 0.982, 2.0, 4.1, 6.1),
]
MATS = {"bpillar": "trim", "seam": "trim", "doors": "accent", "tailpanel": "trim"}


def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]


def front(k):
	yf = k.shell_info["front"][0][1]
	gz = 1.06
	k.box("Trim_Grille", (2.1, 0.08, 0.42), (0, yf - 0.01, gz), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (2.0, 0.04, 0.03), (0, yf + 0.03, gz + dz), "chrome") for dz in (-0.1, 0.0, 0.1)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	# slim lamp clusters: a lamp, a white daytime strip under it, an amber corner
	lamps, drl, bl = [], [], []
	for side in (-1, 1):
		cx = side * 1.62
		lamps.append(k.box("l", (0.92, 0.06, 0.2), (cx, yf + 0.0, gz + 0.12), "head", bevel=0.03, segments=1))
		drl.append(k.box("d", (0.9, 0.05, 0.05), (cx, yf + 0.01, gz - 0.06), "white", bevel=0.015, segments=1))
		u = 0.02
		bl.append(k.box("a", (0.04, 0.3, 0.14), (side * (k.side_x(u, gz + 0.1) + 0.004), k.y_of(u), gz + 0.1), "amber", bevel=0.015, segments=1))
	join(lamps[1:], lamps[0], "Headlight"); join(drl[1:], drl[0], "White_Daytime"); join(bl[1:], bl[0], "Blinker_Front")
	k.pod("Trim_BumperFront", [-0.012, -0.004, 0.02, 0.045], lambda u: k.side_x(max(u, 0.0), 0.62) + 0.035, lambda u: 0.14, lambda u: 0.54, "trim", ex=4.0, ring=14)
	# push bar: two uprights, a top rail and a low rail, with a red and an accent lamp on top
	yb = yf + 0.42
	bar = [k.box("u", (0.16, 0.14, 1.0), (side * 0.95, yb, 0.95), "trim", bevel=0.03, segments=1) for side in (-1, 1)]
	bar.append(k.box("t", (2.5, 0.14, 0.14), (0, yb, 1.42), "trim", bevel=0.04, segments=1))
	bar.append(k.box("b", (2.5, 0.14, 0.12), (0, yb, 0.62), "trim", bevel=0.04, segments=1))
	bar += [k.box("s", (0.12, 0.42, 0.1), (side * 0.95, yb - 0.22, 0.75), "trim") for side in (-1, 1)]
	join(bar[1:], bar[0], "Trim_PushBar")
	k.box("BrakeLight_PushBar", (0.34, 0.08, 0.12), (0.5, yb + 0.06, 1.42), "tail", bevel=0.02, segments=1)
	k.box("Glow_PushBar", (0.34, 0.08, 0.12), (-0.5, yb + 0.06, 1.42), "glow", bevel=0.02, segments=1)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	tl = []
	for side in (-1, 1):
		tl.append(k.box("t", (0.9, 0.05, 0.26), (side * 1.55, yr - 0.02, 1.3), "tail", bevel=0.03, segments=1))
		u = 0.985
		tl.append(k.box("ts", (0.04, 0.3, 0.22), (side * (k.side_x(u, 1.3) + 0.005), k.y_of(u), 1.3), "tail", bevel=0.015, segments=1))
	join(tl[1:], tl[0], "BrakeLight")
	rv = [k.box("r", (0.22, 0.05, 0.12), (side * 0.85, yr - 0.03, 1.3), "white", bevel=0.02, segments=1) for side in (-1, 1)]
	join(rv[1:], rv[0], "White_Reverse")
	k.box("White_Plate", (0.95, 0.04, 0.32), (0, yr - 0.02, 0.98), "white", bevel=0.02, segments=1)
	k.pod("Trim_BumperRear", [0.955, 0.98, 1.004, 1.012], lambda u: k.side_x(min(u, 1.0), 0.62) + 0.035, lambda u: 0.14, lambda u: 0.54, "trim", ex=4.0, ring=14)
	k.lathe("Chrome_Tailpipe", [(0.0, 0.0), (0.0, 0.08), (0.02, 0.09), (0.3, 0.09), (0.3, 0.065), (0.03, 0.065), (0.03, 0.0)], 10, (-1.3, yr + 0.05, 0.42), "chrome", axis="Y", side=-1, closed=True)
	# a tall aerial on the boot lid
	ua = 0.93
	k.cyl("Trim_Aerial", 0.025, 1.3, (0.75, k.y_of(ua), prof["z10"](ua) + 0.62), "trim", axis="Z", verts=6)


def roof(k):
	u = 0.56
	y = k.y_of(u)
	z0 = prof["z10"](u) - 0.01
	k.box("Trim_LightBarBase", (2.9, 0.5, 0.1), (0, y, z0 + 0.04), "trim", bevel=0.03, segments=1)
	k.box("BrakeLight_LightBar", (1.2, 0.4, 0.24), (0.78, y, z0 + 0.2), "tail", bevel=0.05, segments=1)
	k.box("Glow_LightBar", (1.2, 0.4, 0.24), (-0.78, y, z0 + 0.2), "glow", bevel=0.05, segments=1)
	k.box("White_LightBar", (0.3, 0.36, 0.2), (0, y, z0 + 0.18), "white", bevel=0.04, segments=1)


def sides(k):
	stripe = []
	for (u0, u1) in ((0.025, 0.068), (0.265, 0.728), (0.927, 0.985)):  # broken by the arches
		stripe.append(T.side_strip(k, "s", u0, u1, 1.0, 1.08, "white", off=0.004, depth=0.008, n=max(2, int((u1 - u0) * 20))))
	join(stripe[1:], stripe[0], "White_Stripe")
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def mirror(side):
		mb = k.pod("m", [u - 0.012, u + 0.016], lambda v: 0.2, lambda v: 0.16, lambda v: z7 + 0.12, "trim", ex=2.6, ring=10, x0=side * (x7 + 0.36))
		return join([k.box("stalk", (0.26, 0.06, 0.05), (side * (x7 + 0.12), y, z7 + 0.16), "trim")], mb)
	k.pair(mirror, "Trim_Mirror_L", "Trim_Mirror_R")
	# the spotlight on the driver's (left) pillar
	us = WS0 + 0.02
	xs = -(prof["x7"](us) + 0.16)
	zs = prof["z7"](us) + 0.32
	k.cyl("Chrome_Spotlight", 0.15, 0.34, (xs, k.y_of(us) + 0.02, zs), "chrome", axis="Y", verts=10)
	k.cyl("Headlight_Spot", 0.12, 0.03, (xs, k.y_of(us) + 0.2, zs), "head", axis="Y", verts=10)
	hz = 1.3
	handles = []
	for d in (DOOR[1] - 0.035, DOOR[2] - 0.035):
		for side in (-1, 1):
			handles.append(k.box("h", (0.05, 0.26, 0.06), (side * (k.side_x(d, hz) + 0.01), k.y_of(d), hz), "chrome", bevel=0.02, segments=1))
	join(handles[1:], handles[0], "Chrome_Handles")


def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.012, "bpillar": 0.006},
		cap_front=0.08, cap_rear=0.08, stations=20,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)], samples=[1, 2, 2, 2, 2, 2, 2, 3, 2, 2])
	k.split_shell({"accent": "Accent_Doors", "trim": "Trim_Body"})
	k.wheels(style="disc", caliper=False, dish=0.05, segs=16, tire_profile=0.36)
	front(k)
	rear(k)
	roof(k)
	sides(k)
