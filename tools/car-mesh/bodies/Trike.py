"""Trike: a three-wheeler economy car (Tri-Hard): one wheel at the front in a well under a short narrow
nose with chrome-ringed lamps sitting up on it, flanks that widen into the body over the two rear
wheels, a chrome belt line, a narrower cabin with a raked windscreen, two side windows a side and an
accent roof, slim chrome bumpers that follow the nose and the round tail, round tail lamps, little
round mirrors and chrome hubcaps."""
import math
import numpy as np
import bpy
from kit import P, S, join, apply_mods
from Bubble import bumper

PAINT, ACCENT = (250, 200, 60), (250, 248, 240)
L, YF = 6.14, 2.72
WS0, WS1, RW0, RW1 = 0.199, 0.337, 0.785, 0.834
DOOR = (0.3, 0.53)
GLASS = ((0.345, 0.52), (0.545, 0.755))

PROFILE = {
	"hw": P([(0, 1.3), (0.04, 1.48), (0.14, 1.52), (0.2, 1.9), (0.25, 2.18), (0.3, 2.2), (0.9, 2.2), (0.96, 2.1), (1, 1.85)]),
	"zb": P([(0, 0.95), (0.06, 0.86), (0.18, 0.78), (0.24, 0.55), (0.3, 0.5), (0.95, 0.5), (1, 0.75)]),
	"zs": P([(0, 1.05), (0.05, 1.18), (0.2, 1.42), (0.25, 1.5), (0.95, 1.5), (1, 1.2)]),
	"xs": S(0.97),
	"xi": P([(0, 1.18), (0.04, 1.35), (0.14, 1.4), (0.2, 1.62), (0.25, 1.88), (0.85, 1.88), (0.92, 1.85), (1, 1.6)]), "zi": S(0.0),
	"x7": P([(0, 1.05), (0.04, 1.22), (0.14, 1.28), (0.2, 1.5), (0.25, 1.8), (0.85, 1.8), (0.92, 1.76), (1, 1.5)]),
	"z7": P([(0, 1.1), (0.05, 1.23), (WS0, 1.48), (0.24, 1.6), (WS1, 1.98), (RW0, 1.98), (RW1, 1.9), (0.9, 1.55), (1, 1.24)]),
	"x8": P([(0, 0.9), (0.04, 1.05), (0.14, 1.12), (WS0, 1.3), (0.3, 1.6), (WS1, 1.68), (RW0, 1.68), (0.88, 1.5), (1, 1.3)]),
	"z8": P([(0, 1.12), (0.05, 1.26), (WS0, 1.52), (0.3, 2.5), (WS1, 2.72), (RW0, 2.72), (RW1, 2.0), (0.86, 1.56), (1, 1.28)]),
	"z10": P([(0, 1.16), (0.05, 1.3), (WS0, 1.56), (0.3, 2.62), (0.345, 2.92), (0.78, 2.92), (RW1, 2.1), (0.86, 1.6), (1, 1.32)]),
}


def side_glass(u, s):
	if 7.0 <= s <= 8.0 and any(a <= u <= b for a, b in GLASS):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.006, WS1 - 0.006, 8.0, 10),
	("glass", RW0 + 0.005, RW1 - 0.004, 8.0, 10),
	side_glass,
	("roof", WS1 + 0.004, RW0 - 0.004, 8.5, 10),
	("belt", 0.25, 0.96, 4.0, 5.0),
	seam,
]


def front_well(k):
	"""The single front wheel's well under the nose (the kit cuts arches for pairs only)."""
	wh = next(w for w in k.bp["wheels"] if not w["pair"])
	ob = k.shell_obj
	bpy.ops.mesh.primitive_cylinder_add(vertices=24, radius=wh["r"] + 0.08, depth=wh["w"] + 0.24, location=(0, wh["y"], wh["zc"]), rotation=(0, math.pi / 2, 0))
	c = bpy.context.active_object
	c.data.materials.append(k.M["trim"])
	mod = ob.modifiers.new("well", "BOOLEAN")
	mod.operation = "DIFFERENCE"; mod.solver = "EXACT"; mod.object = c; mod.material_mode = "TRANSFER"
	apply_mods(ob)
	bpy.data.objects.remove(c, do_unlink=True)
	# the fork: two legs from the hub up into the well
	legs = [k.tube("f", [(side * (wh["w"] / 2 + 0.06), wh["y"], wh["zc"]), (side * (wh["w"] / 2 + 0.06), wh["y"] - 0.12, wh["zc"] + wh["r"] + 0.12)], 0.05, "trim", segs=6) for side in (-1, 1)]
	join(legs[1:], legs[0], "Trim_Fork")


def nose(k):
	pods, lamps, bl = [], [], []
	y = 2.42
	u = k.u_of(y)
	for side in (-1, 1):
		x = side * 0.82
		z = k.surface_z(u, abs(x)) + 0.16
		pods.append(k.cyl("p", 0.28, 0.32, (x, y, z), "chrome", axis="Y", verts=12))
		lamps.append(k.cyl("l", 0.22, 0.04, (x, y + 0.17, z), "head", axis="Y", verts=12))
		bl.append(k.box("a", (0.06, 0.2, 0.12), (side * (k.side_x(0.06, 1.08) + 0.01), k.y_of(0.06), 1.08), "amber"))
	join(pods[1:], pods[0], "Chrome_LampPods"); join(lamps[1:], lamps[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	m = []
	um = WS0 + 0.03
	for side in (-1, 1):
		x = side * (k.side_x(um, 1.5) - 0.05)
		m.append(k.tube("s", [(x, k.y_of(um), 1.5), (x + side * 0.14, k.y_of(um), 1.76)], 0.03, "chrome", segs=6))
		m.append(k.cyl("h", 0.11, 0.05, (x + side * 0.16, k.y_of(um) - 0.01, 1.82), "chrome", axis="Y", verts=10))
	join(m[1:], m[0], "Chrome_Mirrors")
	h = [k.box("h", (0.05, 0.28, 0.07), (side * (k.side_x(DOOR[1] - 0.04, 1.9) + 0.01), k.y_of(DOOR[1] - 0.04), 1.9), "chrome") for side in (-1, 1)]
	join(h[1:], h[0], "Chrome_Handles")


def tail(k):
	yr = k.shell_info["rear"][0][1]
	tl = [k.cyl("t", 0.16, 0.08, (side * 1.2, yr - 0.02, 1.12), "tail", axis="Y", verts=10) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.8, 0.03, 0.26), (0, yr - 0.02, 1.12), "white")


def build(k):
	k.shell(PROFILE, L, YF, REGIONS, region_mats={"roof": "accent", "belt": "chrome", "seam": "trim"}, corners=(1, 5),
		recess={"seam": 0.012}, cap_front=0.06, cap_rear=0.08, stations=14, arch_verts=24, cap_steps=(2, 2),
		extra_u=[WS0, WS1, RW0, RW1] + [g for pair in GLASS for g in pair] + [d + o for d in DOOR for o in (-0.003, 0.003)],
		samples=[1, 1, 1, 1, 1, 1, 1, 1, 2, 1])
	front_well(k)
	nose(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "accent": "Accent_Roof", "chrome": "Chrome_BeltLine", "trim": "Trim_Body"})
	bumper(k, "Chrome_BumperFront", 1.0)
	bumper(k, "Chrome_BumperRear", 0.95, front=False)
	tail(k)
	k.wheels(style="classic", caliper=False, dish=0.04, segs=12, tire_profile=0.38, lite=True)
