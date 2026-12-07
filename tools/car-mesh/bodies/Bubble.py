"""Bubble: a 1950s bubble car (Bubble Trouble): a little egg-shaped body with a glass bubble canopy on
a chrome belt line, thin painted pillars and an accent roof cap, big round frog-eye lamps in chrome
pods on the nose, round mirrors, slim chrome bumpers that follow the curve of the nose and tail, a
spare wheel standing on the tail above round tail lamps, and whitewall tyres with chrome hubcaps."""
import math
import numpy as np
import bpy
from kit import P, S, join

PAINT, ACCENT = (120, 200, 230), (250, 248, 240)
L, YF = 5.4, 2.7
R, W, X = 0.56, 0.45, 1.875
WS0, WS1, RW0, RW1 = 0.12, 0.222, 0.796, 0.9       # canopy's front ramp base/top, back ramp top/base
PILLARS = (0.278, 0.778)
CAP = (0.3, 0.76)                                    # the accent roof cap
DOOR = (0.3, 0.68)

HW = [(0, 1.5), (0.04, 1.85), (0.12, 2.0), (0.25, 2.05), (0.75, 2.05), (0.88, 2.0), (0.96, 1.85), (1, 1.55)]
ZS = [(0, 1.1), (0.06, 1.35), (0.15, 1.45), (0.85, 1.45), (0.94, 1.35), (1, 1.12)]
PROFILE = {
	"hw": P(HW),
	"zb": P([(0, 0.82), (0.05, 0.56), (0.95, 0.56), (1, 0.82)]),
	"zs": P(ZS), "xs": S(0.97),
	"xi": P([(u, h * 0.97 - 0.06) for (u, h) in HW]), "zi": S(-0.03),
	"x7": P([(u, h * 0.97 - 0.15) for (u, h) in HW]),
	"z7": P([(u, z + 0.06) for (u, z) in ZS]),
	"x8": P([(0, 1.05), (0.06, 1.35), (WS0, 1.45), (WS1, 1.62), (0.3, 1.68), (0.7, 1.68), (RW0, 1.6), (RW1, 1.42), (1, 1.1)]),
	"z8": P([(0, 1.2), (0.06, 1.46), (WS0, 1.56), (0.18, 2.28), (WS1, 2.5), (0.3, 2.6), (0.7, 2.6), (RW0, 2.45), (0.86, 2.0), (RW1, 1.56), (1, 1.26)]),
	"z10": P([(0, 1.24), (0.06, 1.5), (WS0, 1.6), (0.18, 2.5), (WS1, 2.82), (0.3, 3.0), (0.7, 3.0), (RW0, 2.8), (0.86, 2.2), (RW1, 1.6), (1, 1.3)]),
	"x9f": S(0.62),
}


def bubble(u, s):
	"""The canopy: glass all round above the belt, but for the pillars and the roof cap."""
	if WS0 <= u <= RW1 and 7.0 <= s <= 10:
		if any(abs(u - p) < 0.014 for p in PILLARS) and s <= 9.0:
			return None
		if CAP[0] <= u <= CAP[1] and s >= 9.0:
			return "cap"
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 6.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"


REGIONS = [("belt", 0.03, 0.97, 6.0, 7.0), bubble, seam]


def nose(k):
	pods, lamps, bl = [], [], []
	u = k.u_of(2.32)
	for side in (-1, 1):
		x = side * 1.22
		z = k.surface_z(u, abs(x)) + 0.18
		pods.append(k.cyl("p", 0.33, 0.36, (x, 2.32, z), "chrome", axis="Y", verts=14))
		lamps.append(k.cyl("l", 0.27, 0.04, (x, 2.51, z), "head", axis="Y", verts=14))
		bl.append(k.cyl("a", 0.08, 0.05, (side * 1.55, k.y_of(0.02) + 0.02, 1.05), "amber", axis="Y", verts=8))
	join(pods[1:], pods[0], "Chrome_LampPods"); join(lamps[1:], lamps[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	m = []
	um = WS0 + 0.04
	for side in (-1, 1):
		x = side * (k.side_x(um, 1.5) - 0.05)
		m.append(k.tube("s", [(x, k.y_of(um), 1.48), (x + side * 0.12, k.y_of(um), 1.78)], 0.03, "chrome", segs=6))
		m.append(k.cyl("h", 0.12, 0.05, (x + side * 0.14, k.y_of(um) - 0.01, 1.84), "chrome", axis="Y", verts=10))
	join(m[1:], m[0], "Chrome_Mirrors")
	h = [k.box("h", (0.05, 0.22, 0.06), (side * (k.side_x(DOOR[1] - 0.04, 1.25) + 0.01), k.y_of(DOOR[1] - 0.04), 1.25), "chrome") for side in (-1, 1)]
	join(h[1:], h[0], "Chrome_Handles")


def bumper(k, name, z, front=True):
	"""A slim chrome bar round the nose (or the tail), following the body's curve."""
	us = np.linspace(0.12, 0.0, 6) if front else np.linspace(0.88, 1.0, 6)
	end = k.shell_info["front" if front else "rear"][0][1]
	side_pts = [(k.side_x(u, z) + 0.06, k.y_of(u)) for u in us]
	tip = end + (0.07 if front else -0.07)
	xe = side_pts[-1][0] * 0.8
	pts = [(-x, y, z) for (x, y) in side_pts] + [(-xe, tip, z), (xe, tip, z)] + [(x, y, z) for (x, y) in reversed(side_pts)]
	return k.tube(name, pts, 0.08, "chrome", segs=6)


def tail(k):
	yr = k.shell_info["rear"][0][1]
	tl = [k.cyl("t", 0.17, 0.06, (side * 1.05, yr + 0.02, 1.16), "tail", axis="Y", verts=10) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.8, 0.03, 0.26), (0, yr - 0.08, 0.86), "white")
	# the spare stands on the tail: built facing +x at the origin like the road wheels, then turned to face back
	wh = {"x": 0.0, "y": 0.0, "zc": 0.0, "r": 0.55, "w": 0.32, "pair": False}
	parts = k.wheel("SP", wh, 0, "classic", 5, False, 0.04, 0.4, 1.0, True, 12, True)
	objs = [o for o in parts if o is not None]
	wall = bpy.data.objects.get("White_Wall_SP")
	if wall:
		objs.append(wall)
	names = {"Tire_SP": "Tire_Spare", "Rim_SP": "Rim_Spare", "White_Wall_SP": "White_WallSpare"}
	for ob in objs:
		ob.name = names.get(ob.name, ob.name)
		ob.rotation_euler = (0, 0, -math.pi / 2)
		ob.location = (0, yr - 0.2, 1.55)
		bpy.context.view_layer.objects.active = ob
		bpy.ops.object.select_all(action="DESELECT"); ob.select_set(True)
		bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
	k.box("Chrome_SpareMount", (0.3, 0.12, 0.3), (0, yr - 0.03, 1.55), "chrome")


def build(k):
	k.shell(PROFILE, L, YF, REGIONS, region_mats={"belt": "chrome", "cap": "accent", "seam": "trim"}, corners=(1,),
		recess={"seam": 0.012}, cap_front=0.06, cap_rear=0.06, arch_x_in=X - W / 2 - 0.05, stations=14,
		arch_verts=24, cap_steps=(2, 2), extra_u=[WS0, WS1, RW0, RW1] + [p + o for p in PILLARS for o in (-0.014, 0.014)] + list(CAP) + [d + o for d in DOOR for o in (-0.003, 0.003)],
		samples=[1, 1, 2, 1, 1, 1, 1, 1, 2, 2])
	nose(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "chrome": "Chrome_BeltTrim", "accent": "Accent_RoofCap", "trim": "Trim_Body"})
	bumper(k, "Chrome_BumperFront", 0.92)
	bumper(k, "Chrome_BumperRear", 0.92, front=False)
	tail(k)
	k.wheels(style="classic", caliper=False, dish=0.04, segs=12, tire_profile=0.38, whitewall=True, lite=True)
