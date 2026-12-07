"""Buggy: an open dune buggy (Sand Flea, Go Getter): a short fibreglass tub with a sloped nose, round
lamps in chrome pods and a chrome nose bar, an open cockpit with two leather buckets and a steering
wheel, side pods in the accent colour with white number panels, a chrome roll cage with an accent roof
panel and spot lamps, cycle mudguards over small front wheels on visible arms and springs, and an
exposed air-cooled engine out the back with a chrome air filter, exhausts and a rear bar, over fat
lugged rear tyres."""
import math
import numpy as np
import bpy
from kit import P, S, join
from Offroad import lugs

PAINT, ACCENT = (255, 155, 36), (45, 214, 203)
TUB_Y, TUB_L = 3.32, 5.87        # the tub: nose to the back of the rear deck (y -2.55)
COCKPIT = (0.395, 0.81)          # the open cockpit (u)
POD = (0.36, 0.86)               # the accent side pods (u)
CAGE_X, CAGE_Z = 1.5, 3.26       # the cage's roof rails
CAGE_F, CAGE_R = 0.15, -1.55     # y of its front and rear hoops at the roof

ZS = [(0, 0.74), (0.1, 0.92), (0.3, 1.32), (0.39, 1.33), (0.82, 1.28), (1, 1.24)]
PROFILE = {
	"hw": P([(0, 1.3), (0.06, 1.48), (0.3, 1.6), (0.39, 1.8), (1, 1.8)]),
	"zb": P([(0, 0.66), (0.08, 0.5), (1, 0.5)]),
	"zs": P(ZS), "xs": S(0.97),
	"xi": P([(0, 1.14), (0.06, 1.32), (0.3, 1.44), (0.39, 1.62), (1, 1.62)]), "zi": S(-0.02),
	"x7": P([(0, 0.95), (0.06, 1.12), (0.3, 1.26), (0.39, 1.44), (1, 1.44)]),
	"z7": P([(u, z + 0.05) for (u, z) in ZS]),
	"x8": P([(0, 0.7), (0.06, 0.85), (0.3, 1.0), (0.39, 1.2), (1, 1.2)]),
	"z8": P([(u, z + 0.1) for (u, z) in ZS]),
	"z10": P([(u, z + 0.15) for (u, z) in ZS]),
}
REGIONS = [("cockpit", COCKPIT[0], COCKPIT[1], 6.0, 10), ("pod", POD[0], POD[1], 1.0, 5.0)]
ONE = [[(0.42, 0.0), (0.66, 0.0), (0.66, 1.0), (0.42, 1.0)], [(0.42, 1.0), (0.42, 0.78), (0.14, 0.66), (0.14, 0.82)],
	[(0.22, 0.0), (0.86, 0.0), (0.86, 0.13), (0.22, 0.13)]]   # a 1 (a right, b up), as convex pieces


def nose(k):
	# round lamps in chrome pods on the nose, a chrome bar round its tip
	pods, lamps = [], []
	u = k.u_of(2.62)
	for side in (-1, 1):
		z = k.surface_z(u, 0.75) + 0.16
		pods.append(k.cyl("p", 0.26, 0.32, (side * 0.75, 2.62, z), "chrome", axis="Y", verts=12))
		lamps.append(k.cyl("l", 0.21, 0.04, (side * 0.75, 2.79, z), "head", axis="Y", verts=12))
	join(pods[1:], pods[0], "Chrome_LampPods"); join(lamps[1:], lamps[0], "Headlight")
	yf = k.shell_info["front"][0][1]
	k.tube("Chrome_NoseBar", [(-1.1, yf - 0.45, 0.62), (-0.95, yf + 0.18, 0.7), (0.95, yf + 0.18, 0.7), (1.1, yf - 0.45, 0.62)], 0.07, "chrome", segs=8)
	k.box("Blinker_Front", (2.2, 0.04, 0.08), (0, yf - 0.02, 0.86), "amber")


def cockpit(k):
	seats = []
	for side in (-1, 1):
		x = side * 0.75
		seats.append(k.box("c", (0.95, 0.95, 0.24), (x, -0.5, 0.98), "seat", bevel=0.06, segments=1))
		seats.append(k.box("b", (0.95, 0.24, 1.0), (x, -1.08, 1.55), "seat", rot=(math.radians(-12), 0, 0), bevel=0.06, segments=1))
		seats.append(k.box("h", (0.6, 0.2, 0.32), (x, -1.2, 2.2), "seat", rot=(math.radians(-12), 0, 0), bevel=0.05, segments=1))
	join(seats[1:], seats[0], "Seat_Buckets")
	# the steering wheel: a ring of square section on a column from the dash, tilted to the driver
	ring = k.lathe("r", [(-0.04, 0.28), (0.04, 0.28), (0.04, 0.35), (-0.04, 0.35)], 12, (0, 0, 0), "trim", axis="Y", closed=True)
	ring.rotation_euler = (math.radians(-28), 0, 0)
	ring.location = (-0.75, 0.42, 1.85)
	bpy.context.view_layer.objects.active = ring
	bpy.ops.object.select_all(action="DESELECT"); ring.select_set(True)
	bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
	col = k.tube("c", [(-0.75, 1.05, 1.42), (-0.75, 0.44, 1.83)], 0.05, "trim", segs=6)
	spoke = k.box("s", (0.62, 0.05, 0.06), (-0.75, 0.43, 1.84), "trim", rot=(math.radians(-28), 0, 0))
	join([col, spoke], ring, "Trim_SteeringWheel")


def numbers(k):
	"""White number panels on the side pods with a dark 1, reading the right way on each side."""
	uc, zc = 0.6, 0.86
	outs = [k.decal("w", [[(uc - 0.075, zc - 0.24), (uc + 0.075, zc - 0.24), (uc + 0.075, zc + 0.24), (uc - 0.075, zc + 0.24)]], "white", off=0.012, step=0.3, max_edge=0.5)]
	join(outs[1:], outs[0], "White_NumberPanels")
	wid, hgt = 0.36, 0.38
	nums = []
	for side in (1, -1):
		pieces = [[(uc - side * (a - 0.5) * wid / TUB_L, zc + (b - 0.5) * hgt) for (a, b) in piece] for piece in ONE]
		nums.append(k.decal("n", pieces, "trim", off=0.02, sides=(side,), step=0.2, max_edge=0.3))
	join(nums[1:], nums[0], "Trim_Numbers")


def cage(k):
	"""The roll cage: a bent hoop down each side, cross tubes at the roof, stays to the back, an accent
	roof panel and four spot lamps along its front."""
	r = 0.09
	t = []
	for side in (-1, 1):
		x0, x1 = side * 1.6, side * CAGE_X
		pts = [(x0, 1.15, 1.4), (x0 + side * -0.04, 0.68, 2.6), (x1, 0.3, 3.15), (x1, CAGE_F - 0.05, CAGE_Z),
			(x1, CAGE_R + 0.1, CAGE_Z), (x1, CAGE_R - 0.12, 3.15), (x0, -1.85, 2.1), (x0, -1.95, 1.2)]
		t.append(k.tube("s", pts, r, "chrome", segs=8))
		t.append(k.tube("b", [(x1, CAGE_R - 0.12, 3.15), (side * 1.3, -2.95, 1.5)], 0.08, "chrome", segs=6))
	for y in (CAGE_F - 0.05, CAGE_R + 0.1):
		t.append(k.tube("c", [(-CAGE_X, y, CAGE_Z), (CAGE_X, y, CAGE_Z)], r, "chrome", segs=8))
	t.append(k.tube("d", [(-1.55, -1.9, 1.5), (1.5, -1.62, 2.95)], 0.07, "chrome", segs=6))   # the hoop's diagonal brace
	join(t[1:], t[0], "Chrome_Cage")
	k.box("Accent_RoofPanel", (2.9, 1.5, 0.08), (0, (CAGE_F + CAGE_R) / 2 - 0.02, CAGE_Z + 0.12), "accent", bevel=0.03, segments=1)
	hs, ls = [], []
	for x in (-1.15, -0.4, 0.4, 1.15):
		hs.append(k.cyl("h", 0.19, 0.22, (x, CAGE_F + 0.06, CAGE_Z + 0.32), "trim", axis="Y", verts=10))
		ls.append(k.cyl("l", 0.15, 0.03, (x, CAGE_F + 0.18, CAGE_Z + 0.32), "glow", axis="Y", verts=10))
		hs.append(k.box("m", (0.06, 0.06, 0.2), (x, CAGE_F + 0.04, CAGE_Z + 0.14), "trim"))
	join(hs[1:], hs[0], "Trim_SpotHousings"); join(ls[1:], ls[0], "Glow_SpotLights")


def running_gear(k):
	wf, wr = k.bp["wheels"][0], k.bp["wheels"][1]
	arms, springs = [], []
	for side in (-1, 1):
		# front: two wishbone arms out to the hub, a coil-over spring from the tub
		for z in (0.68, 1.0):
			arms.append(k.tube("a", [(side * 1.3, wf["y"] - 0.25, z), (side * (wf["x"] - 0.3), wf["y"], z + 0.02)], 0.06, "trim", segs=6))
		springs.append(k.tube("s", [(side * 1.05, wf["y"] - 0.35, 1.45), (side * (wf["x"] - 0.42), wf["y"] - 0.05, 0.95)], 0.12, "accent", segs=8))
		# rear: a trailing arm from the tub and an axle tube out to the hub
		arms.append(k.tube("t", [(side * 1.7, -0.9, 0.78), (side * (wr["x"] - 0.4), wr["y"], wr["zc"] - 0.1)], 0.08, "trim", segs=6))
		arms.append(k.tube("x", [(side * 0.7, wr["y"], wr["zc"] - 0.05), (side * (wr["x"] - 0.42), wr["y"], wr["zc"] - 0.05)], 0.09, "trim", segs=6))
	join(arms[1:], arms[0], "Trim_Suspension"); join(springs[1:], springs[0], "Accent_Springs")
	# cycle mudguards over the front wheels on stays from the tub
	g = []
	for side in (-1, 1):
		r_in, r_out, x0, x1 = wf["r"] + 0.1, wf["r"] + 0.16, wf["x"] - 0.4, wf["x"] + 0.4
		verts, faces = [], []
		angles = np.linspace(math.radians(20), math.radians(165), 7)
		for a in angles:
			c, s_ = math.cos(a), math.sin(a)
			for (rr, x) in ((r_in, x0), (r_out, x0), (r_out, x1), (r_in, x1)):
				verts.append((side * x, wf["y"] + rr * c, wf["zc"] + rr * s_))
		n = len(angles)
		for i in range(n - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4) if side > 0 else (a, a + 4, b + 4, b))
		last = (n - 1) * 4
		faces += [(0, 1, 2, 3), (last + 3, last + 2, last + 1, last)] if side > 0 else [(3, 2, 1, 0), (last, last + 1, last + 2, last + 3)]
		from kit import mesh_object
		g.append(mesh_object("g", verts, faces, [k.M["paint"]]))
		g.append(k.tube("st", [(side * 1.45, wf["y"] - 0.05, 1.3), (side * (wf["x"] - 0.1), wf["y"] - 0.1, wf["zc"] + r_in - 0.02)], 0.04, "trim", segs=6))
	body = [o for o in g if o.data.materials[0] == k.M["paint"]]
	stays = [o for o in g if o not in body]
	join(body[1:], body[0], "Body_Mudguards"); join(stays[1:], stays[0], "Trim_MudguardStays")


def engine(k):
	y0, y1 = -1.98, -3.12
	ym = (y0 + y1) / 2
	parts = [k.box("c", (1.3, y0 - y1, 0.55), (0, ym, 1.08), "trim", bevel=0.06, segments=1),     # crankcase
		k.box("f", (1.2, 0.75, 0.5), (0, ym + 0.12, 1.62), "trim", bevel=0.12, segments=1)]       # fan shroud
	for side in (-1, 1):
		parts.append(k.box("h", (0.32, 0.8, 0.5), (side * 0.82, ym, 1.08), "trim"))               # cylinder heads
		for i in range(4):
			parts.append(k.box("n", (0.4, 0.04, 0.58), (side * 0.82, ym - 0.3 + i * 0.2, 1.08), "trim"))  # fins
	join(parts[1:], parts[0], "Trim_Engine")
	k.cyl("Chrome_AirFilter", 0.36, 0.2, (0, ym - 0.05, 2.05), "chrome", axis="Z", verts=12)
	k.cyl("Trim_FilterStalk", 0.08, 0.3, (0, ym - 0.05, 1.85), "trim", axis="Z", verts=6)
	ex = [k.tube("e", [(side * 0.62, y1 + 0.1, 0.85), (side * 0.66, y1 - 0.15, 0.95), (side * 0.72, y1 - 0.45, 1.45)], 0.08, "chrome", segs=8) for side in (-1, 1)]
	join(ex[1:], ex[0], "Chrome_Exhausts")
	fr = [k.tube("f", [(side * 0.9, -1.6, 0.7), (side * 0.9, -3.2, 0.72)], 0.07, "trim", segs=6) for side in (-1, 1)]
	join(fr[1:], fr[0], "Trim_Frame")
	k.tube("Chrome_RearBar", [(-1.65, -3.0, 0.8), (-1.5, -3.29, 0.8), (1.5, -3.29, 0.8), (1.65, -3.0, 0.8)], 0.09, "chrome", segs=8)
	tl = [k.box("t", (0.36, 0.06, 0.2), (side * 1.0, -3.4, 0.8), "tail") for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.7, 0.03, 0.26), (0, -3.39, 1.02), "white")


def build(k):
	k.shell(PROFILE, TUB_L, TUB_Y, REGIONS, region_mats={"cockpit": "paint", "pod": "accent"}, recess={"cockpit": 0.62},
		corners=(1, 5), cap_front=0.1, cap_rear=0.05, stations=9, arch_verts=24, cap_steps=(2, 1),
		extra_u=[COCKPIT[0] - 0.006, COCKPIT[0], COCKPIT[1], COCKPIT[1] + 0.006, POD[0], POD[1]],
		samples=[1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	nose(k)
	numbers(k)
	k.split_shell({"paint": "Body", "accent": "Accent_SidePods", "trim": "Trim_Tub"})
	cockpit(k)
	cage(k)
	running_gear(k)
	engine(k)
	wheels = k.wheels(style="offroad", spokes=5, caliper=False, dish=0.14, segs=14, tire_profile=0.42, lite=True)
	tyres = [(wh, s) for wh in k.bp["wheels"] for s in ((-1, 1) if wh["pair"] else (0,))]
	lugs(k, [(t, wh, s) for ((t, _, _), (wh, s)) in zip(wheels, tyres) if wh["y"] < 0], n=8)
