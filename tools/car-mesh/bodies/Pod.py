"""Pod: a little electric city pod (Smart Pill, Static): an egg of a body with a wraparound glass
canopy from a low windscreen over a slim roof with an accent blade down its middle, thin pillars, a
light blade across the nose and a tail-lamp blade across the back that follow the body's curve, glowing
strips along the sills and a glowing charge port, camera stalks for mirrors, and small wheels behind
accent aero covers."""
import math
import numpy as np
from kit import P, S, join

PAINT, ACCENT = (245, 245, 250), (60, 220, 180)
L, YF = 6.35, 3.15
R, W, X = 0.68, 0.55, 2.175
WS0, WS1, RW0, RW1 = 0.06, 0.212, 0.812, 0.928     # windscreen base/top, rear glass top/base
PILLARS = (0.212, 0.48, 0.812)
DOOR = (0.235, 0.66)

HW = [(0, 1.72), (0.03, 2.08), (0.08, 2.3), (0.2, 2.4), (0.8, 2.4), (0.92, 2.3), (0.97, 2.1), (1, 1.78)]
PROFILE = {
	"hw": P(HW),
	"zb": P([(0, 0.78), (0.05, 0.5), (0.95, 0.5), (1, 0.78)]),
	"zs": P([(0, 1.12), (0.05, 1.38), (0.15, 1.56), (0.25, 1.66), (0.78, 1.66), (0.9, 1.56), (0.96, 1.4), (1, 1.18)]),
	"xs": S(0.97),
	"xi": P([(u, h * 0.97 - 0.07) for (u, h) in HW]), "zi": S(-0.04),
	"x7": P([(u, h * 0.97 - 0.16) for (u, h) in HW]),
	"z7": P([(0, 1.22), (0.05, 1.46), (0.15, 1.66), (0.25, 1.86), (0.78, 1.86), (0.9, 1.68), (0.96, 1.5), (1, 1.28)]),
	"x8": P([(0, 1.25), (0.05, 1.6), (0.15, 1.85), (0.25, 1.95), (0.78, 1.95), (0.9, 1.8), (1, 1.3)]),
	"z8": P([(0, 1.28), (WS0, 1.52), (0.16, 2.42), (WS1, 2.66), (0.26, 2.74), (0.76, 2.74), (RW0, 2.62), (0.88, 2.1), (RW1, 1.62), (1, 1.36)]),
	"z10": P([(0, 1.32), (WS0, 1.56), (0.16, 2.52), (WS1, 2.8), (0.27, 2.9), (0.75, 2.9), (RW0, 2.76), (0.88, 2.2), (RW1, 1.68), (1, 1.4)]),
	"x9f": S(0.6),
}


def canopy(u, s):
	"""The side glass runs up past the roof's edge, broken only by thin pillars."""
	if 7.0 <= s <= 8.5 and PILLARS[0] - 0.01 <= u <= PILLARS[2] + 0.01:
		if any(abs(u - p) < 0.012 for p in PILLARS):
			return None
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.004, WS1 + 0.006, 8.0, 10),
	("glass", RW0 - 0.006, RW1 - 0.004, 8.0, 10),
	canopy,
	("blade", WS1 + 0.03, RW0 - 0.03, 9.5, 10),
	seam,
]


def blade(k, name, z, mat, front=True, r=0.05):
	"""A light strip round the nose (or the tail) at height z, following the body's curve."""
	us = np.linspace(0.075, 0.0, 6) if front else np.linspace(0.925, 1.0, 6)
	end = k.shell_info["front" if front else "rear"][0][1]
	side_pts = [(k.side_x(u, z) + 0.03, k.y_of(u)) for u in us]
	tip = end + (0.03 if front else -0.03)
	xe = side_pts[-1][0] * 0.82
	pts = [(-x, y, z) for (x, y) in side_pts] + [(-xe, tip, z), (xe, tip, z)] + [(x, y, z) for (x, y) in reversed(side_pts)]
	return k.tube(name, pts, r, mat, segs=6)


def details(k):
	blade(k, "Headlight", 1.4, "head")
	blade(k, "BrakeLight", 1.42, "tail", front=False)
	g = [k.box("g", (0.04, 3.4, 0.06), (side * (k.side_x(0.5, 0.58) + 0.01), 0.0, 0.58), "glow") for side in (-1, 1)]
	join(g[1:], g[0], "Glow_SideStrips")
	u = k.u_of(-2.35)
	k.box("Glow_ChargePort", (0.05, 0.3, 0.2), (k.side_x(u, 1.23) + 0.01, -2.35, 1.23), "glow")
	# camera stalks for mirrors, at the foot of the windscreen pillars
	m = []
	um = WS1 - 0.02
	for side in (-1, 1):
		x = side * (k.side_x(um, 1.9) + 0.02)
		m.append(k.tube("s", [(x, k.y_of(um), 1.9), (x + side * 0.24, k.y_of(um) - 0.05, 1.96)], 0.035, "trim", segs=6))
		m.append(k.box("c", (0.1, 0.2, 0.1), (x + side * 0.27, k.y_of(um) - 0.06, 1.97), "trim", bevel=0.03, segments=1))
	join(m[1:], m[0], "Trim_CameraStalks")
	k.box("White_Plate", (0.8, 0.03, 0.26), (0, k.shell_info["rear"][0][1] - 0.01, 0.95), "white")


def aero(k):
	covers, hubs = [], []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			x = side * (wh["x"] + wh["w"] / 2 + 0.01)
			covers.append(k.cyl("c", wh["r"] * 0.66, 0.04, (x, wh["y"], wh["zc"]), "accent", axis="X", verts=14))
			hubs.append(k.cyl("h", wh["r"] * 0.2, 0.05, (x + side * 0.01, wh["y"], wh["zc"]), "trim", axis="X", verts=8))
	join(covers[1:], covers[0], "Accent_AeroCovers"); join(hubs[1:], hubs[0], "Trim_AeroHubs")


def build(k):
	k.shell(PROFILE, L, YF, REGIONS, region_mats={"seam": "trim", "blade": "accent"}, corners=(1,),
		recess={"seam": 0.012}, cap_front=0.06, cap_rear=0.06, arch_x_in=X - W / 2 - 0.05, stations=14,
		arch_verts=24, cap_steps=(2, 2), extra_u=[d + o for d in DOOR for o in (-0.003, 0.003)] + [p + o for p in PILLARS for o in (-0.012, 0.012)],
		samples=[1, 1, 2, 1, 1, 1, 1, 1, 2, 2])
	details(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body", "accent": "Accent_RoofBlade"})
	aero(k)
	k.wheels(style="disc", caliper=False, dish=0.02, segs=12, tire_profile=0.36, lite=True)
