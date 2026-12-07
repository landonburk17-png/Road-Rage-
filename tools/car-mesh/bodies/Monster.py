"""Monster: a monster truck (Mud King): the pickup's square nose and cab lifted high over four huge
off-road tyres with chunky staggered lugs, flames in the accent colour licking back over the hood and
along the beltline, a dark bonnet scoop, chrome tube bumpers braced to the frame, and under the body
what a lifted truck shows off: frame rails, axle tubes, chrome differentials and links, two shocks in
the accent colour at each wheel. A chrome roll bar with lamps stands over the bed, two chrome stacks
in its front corners.

The tyres stand far outside the body (like the part-built one), so CarModels gives it `fit`: scaled
by its footprint, a model this wide would come out smaller than the car it replaces."""
import math
import bmesh
import bpy
from kit import join, ribbon
import Pickup as PK

PAINT, ACCENT = (58, 168, 74), (255, 150, 30)
L, YF = 8.8, 4.4
R, W, X = 1.55, 1.35, 2.875
WHEEL_Y = (2.7, -2.5)
LIFT = 1.6                                     # the body's bottom is 0.6 over the axles: room to see the gear
CAB_L = 5.25                                   # nose to the cab's back wall (the cab sits between the arches)
UF = (YF - WHEEL_Y[0]) / CAB_L
WS0, WS1 = (YF - 1.05) / CAB_L, (YF - 0.45) / CAB_L
DOOR = (WS0 + 0.012, 0.94)
BED_Y = YF - CAB_L - 0.13
BED_L = BED_Y + YF - 0.07
RAIL = 2.14 + LIFT                             # the bed's rail top
FRAME_Z = 1.95                                 # frame rails: over the axle tubes, under the body


def side_glass(u, s):
	if 7.08 <= s <= 7.8 and WS0 + 0.03 <= u <= 0.925:
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.0032 for d in DOOR):
		return "seam"


REGIONS = [("glass", WS0 + 0.008, WS1 - 0.004, 8.1, 10), side_glass, seam]
CREASES = [WS0 - 0.006, WS1 - 0.006, WS1 + 0.006, 0.97]


def tongue(points, w0, w1=0.02):
	"""A flame tongue along points given as (u, v): ribbon() works in studs, so u is scaled by CAB_L."""
	pts = ribbon([(u * CAB_L, v) for (u, v) in points], w0, w1)
	return [(d / CAB_L, v) for (d, v) in pts]


def hood_flames(k):
	"""A band across the nose and fat tongues licking back over the hood either side of the scoop."""
	outlines = [[(0.0, -2.3), (0.07, -2.3), (0.07, 2.3), (0.0, 2.3)]]
	for side in (-1, 1):
		for i, (xc, long) in enumerate(((1.0, 0.36), (1.5, 0.46), (1.95, 0.3))):
			s1 = 1 if i % 2 else -1
			line = [(0.06 + long * t, side * (xc + w * s1)) for (t, w) in ((0, 0), (0.3, 0.1), (0.6, -0.08), (1, 0.05))]
			outlines.append(tongue(line, 0.5, 0.03))
	k.decal_top("Accent_HoodFlames", outlines, "accent", off=0.008)


def side_flames(k):
	"""Flames from the front fender, over the arch, licking back along the beltline across the door.
	Every point stays above the arch cut (its top is 3.18 over the wheel) or behind it, and 0.09 or more
	under the shoulder line, where the side starts to curve (a flat decal's chords would cut into it)."""
	outlines = [[(0.012, 3.22), (0.29, 3.24), (0.29, 3.44), (0.012, 3.36)]]
	for line, w in (
		([(0.27, 3.37), (0.45, 3.4), (0.62, 3.33), (0.78, 3.37), (0.92, 3.3)], 0.2),
		([(0.27, 3.29), (0.42, 3.27), (0.55, 3.12), (0.68, 3.02), (0.8, 2.96)], 0.2),
		([(0.27, 3.33), (0.4, 3.35), (0.52, 3.27), (0.62, 3.24), (0.7, 3.18)], 0.16),
	):
		outlines.append(tongue(line, w))
	k.decal("Accent_SideFlames", outlines, "accent", off=0.012, step=0.4, max_edge=0.7)


def lugs(k, tyres, n=10, h=0.09):
	"""Chunky tread: two staggered rows of n lugs round each tyre, slanted into a V. Each lug is a block
	of 5 faces (its bottom is sunk in the tyre), joined into the tyre so it keeps the tyre role."""
	sh = min(0.1, R * 0.12)
	hw = W / 2
	surf = lambda x: R - sh + sh * math.sqrt(max(0.0, 1 - (x / hw) ** 2))  # the tyre's crown
	half = 0.21 / R          # a lug's half length along the tread, as an angle
	skew = 0.09              # its outer end trails: the V
	for (tire, wh, side) in tyres:
		xc, y, zc = side * wh["x"], wh["y"], wh["zc"]
		bm = bmesh.new()
		for row, (x0, x1) in enumerate(((0.04, 0.62), (-0.04, -0.62))):
			for i in range(n):
				a = 2 * math.pi * (i + 0.5 * row) / n
				corners = []
				for r_off in (-0.06, h):
					for (x, da) in ((x0, -half), (x0, half), (x1, half + skew), (x1, -half + skew)):
						r = surf(x) + r_off
						corners.append(bm.verts.new((xc + side * x, y + r * math.cos(a + da), zc + r * math.sin(a + da))))
				c = corners[0].co.copy()
				for v in corners[1:]:
					c += v.co
				c /= 8
				for idx in ((4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)):
					f = bm.faces.new([corners[j] for j in idx])
					f.normal_update()
					if f.normal.dot(f.calc_center_median() - c) < 0:
						f.normal_flip()
		me = bpy.data.meshes.new("lugs")
		bm.to_mesh(me); bm.free()
		ob = bpy.data.objects.new("lugs", me)
		bpy.context.collection.objects.link(ob)
		me.materials.append(k.M["tire"])
		join([ob], tire)


def tubs(k):
	out = []
	for side in (-1, 1):
		out.append(k.box("t", (0.7, 2.6, 0.3), (side * 2.2, WHEEL_Y[1], RAIL - 0.49), "trim"))
	join(out[1:], out[0], "Trim_Tubs")


def running_gear(k):
	"""What a lifted truck shows under its body: frame rails, axle tubes, differentials, links, shocks."""
	rails = [k.box("r", (0.3, 8.0, 0.3), (x, 0.0, FRAME_Z), "trim") for x in (-1.15, 1.15)]
	rails += [k.box("c", (2.3, 0.3, 0.24), (0, y, FRAME_Z), "trim") for y in (3.5, 0.1, -3.4)]
	join(rails[1:], rails[0], "Trim_Frame")
	axles, diffs, links, shocks = [], [], [], []
	for y in WHEEL_Y:
		axles.append(k.cyl("a", 0.14, 4.5, (0, y, R), "trim", axis="X", verts=8))
		diffs.append(k.sphere("d", 0.42, (0, y, R), "chrome", segs=8, rings=5))
		inward = -1 if y > 0 else 1   # links run from the axle toward the middle of the truck
		for side in (-1, 1):
			links.append(k.tube("l", [(side * 0.95, y, R - 0.05), (side * 1.15, y + inward * 1.7, FRAME_Z - 0.13)], 0.08, "chrome", segs=6))
			for d in (-1, 1):   # a pair of shocks, one each side of the axle, leaning out from it
				shocks.append(k.tube("s", [(side * 1.7, y + d * 0.24, R + 0.06), (side * 1.86, y + d * 0.64, 2.32)], 0.12, "accent", segs=6, caps=False))  # ends buried in the axle and the body
	join(axles[1:], axles[0], "Trim_Axles"); join(diffs[1:], diffs[0], "Chrome_Diffs")
	join(links[1:], links[0], "Chrome_Links"); join(shocks[1:], shocks[0], "Accent_Shocks")


def bumpers(k):
	"""Chrome tube bumpers close to the body: short stubs into its end face, braces down to the frame."""
	f = []
	z = 2.42
	for (y, out) in ((k_front[0], 1), (k_rear[0], -1)):
		yb = y + out * 0.17
		f.append(k.tube("b", [(-2.35, yb - out * 0.12, z), (-2.15, yb, z), (2.15, yb, z), (2.35, yb - out * 0.12, z)], 0.12, "chrome", segs=6))
		for side in (-1, 1):
			f.append(k.tube("k", [(side * 1.15, yb, z), (side * 1.15, y - out * 0.12, z)], 0.08, "chrome", segs=6, caps=False))
			f.append(k.tube("v", [(side * 1.15, yb - out * 0.04, z - 0.05), (side * 1.15, out * 3.95, FRAME_Z)], 0.07, "chrome", segs=6, caps=False))
	join(f[1:], f[0], "Chrome_Bumpers")


def roll_bar(k):
	y = BED_Y - 0.55
	top = RAIL + 1.05
	bar = [(-2.65, y + 0.45, RAIL), (-2.5, y, RAIL + 0.75), (-2.15, y, top), (2.15, y, top), (2.5, y, RAIL + 0.75), (2.65, y + 0.45, RAIL)]
	k.tube("Chrome_RollBar", bar, 0.11, "chrome", segs=8)
	lamps = [k.cyl("l", 0.17, 0.12, (x, y + 0.12, top + 0.22), "head", axis="Y", verts=8) for x in (-0.6, 0.6)]
	join(lamps[1:], lamps[0], "Headlight_RollBar")
	cans = [k.cyl("c", 0.2, 0.26, (x, y, top + 0.22), "trim", axis="Y", verts=8) for x in (-0.6, 0.6)]
	join(cans[1:], cans[0], "Trim_LampCans")
	stacks = [k.cyl("s", 0.15, 2.0, (side * 2.25, BED_Y - 0.25, RAIL - 0.58 + 1.0), "chrome", axis="Z", verts=8) for side in (-1, 1)]
	join(stacks[1:], stacks[0], "Chrome_Stacks")


k_front, k_rear = [0.0], [0.0]


def build(k):
	PK.setup_wheels(k, r=R, w=W, x=X, ys=WHEEL_Y)
	cab = PK.cab_profile(lift=LIFT, rf=R, xi_f=X - W / 2 - 0.08, cab_l=CAB_L, uf=UF, ws0=WS0, ws1=WS1, hw=2.8, fender_skin=0.14)
	k.shell(cab, CAB_L, YF, REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=X - W / 2 - 0.05, stations=12,
		extra_u=[d + o for d in DOOR for o in (-0.0032, 0.0032)] + CREASES, samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	k_front[0] = k.shell_info["front"][0][1]
	hood_flames(k)
	side_flames(k)
	PK.front(k, lift=LIFT, bumper=None)
	k.box("Trim_Scoop", (1.3, 1.1, 0.26), (0, k.y_of(0.3), cab["z10"](0.3) + 0.08), "trim", bevel=0.06, segments=1)
	PK.cab_bits(k, lift=LIFT, mirror_mat="chrome", ws0=WS0, door=DOOR, hw=2.8)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(PK.bed_profile(lift=LIFT, hw=2.8), BED_L, BED_Y, [("bed", 0.035, 0.965, 7.35, 10)], region_mats={"bed": "trim"},
		corners=(1, 5), recess={"bed": 0.6}, cap_front=0.03, cap_rear=0.07, arch_x_in=X - W / 2 - 0.05, stations=8,
		samples=[1, 2, 1, 1, 2, 2, 1, 2, 1, 1])
	k_rear[0] = k.shell_info["rear"][0][1]
	k.split_shell({"paint": "Body_Bed", "trim": "Trim_BedLiner"})
	wheels = k.wheels(style="offroad", spokes=6, caliper=False, dish=0.15, segs=14, tire_profile=0.46)
	sides = [(wh, s) for wh in k.bp["wheels"] for s in ((-1, 1) if wh["pair"] else (0,))]
	lugs(k, [(tire, wh, s) for ((tire, _, _), (wh, s)) in zip(wheels, sides)])
	tubs(k)
	running_gear(k)
	bumpers(k)
	roll_bar(k)
	PK.rear(k, lift=LIFT, bumper=None, pipe=False)
