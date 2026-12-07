"""Mixer: a long-nose cement mixer (Spin Cycle): a narrow hood with a tall chrome grille between
painted fenders that sweep over the steer wheels, rectangular lamps on the fenders, a deep chrome
bumper, an upright day cab with a split windscreen, a dark sun visor, amber roof markers and air horns,
west-coast mirrors, a stripe in the accent colour along the cab, chrome steps and fuel tank, a stack
and an air intake behind the cab with the water and oil tanks.

On the chassis the drum leans back, rear end up: a pear-shaped lathe in the paint colour with a
double spiral in the accent colour round it, a roller track on rollers at the back, a gearbox on a
pedestal at the front; over its mouth the charge hopper on the rear stand, under it the chute swung
down to the right, a ladder and platform on the left. Tandem drive axles under mudguards, mud flaps,
a lamp bar and an underride bar at the back."""
import math
import bmesh
import numpy as np
from kit import S, P, join, mesh_object

PAINT, ACCENT = (245, 130, 30), (240, 240, 235)
HOOD_Y, HOOD_L = 5.45, 3.15     # grille face to the cowl
CAB_Y, CAB_L = 2.3, 2.9         # windscreen base to the cab's back wall
WS1 = 0.19                      # windscreen top (share of the cab)
DOOR = (0.21, 0.67)
FRONT_Y, RF = 3.95, 0.95        # steer axle

# the drum: its front head's centre, its lean, and its profile (distance back along the axis, radius)
DRUM_O = np.array([0.0, -1.2, 2.75])
DRUM_LEAN = math.radians(10.4)
DRUM_AX = np.array([0.0, -math.cos(DRUM_LEAN), math.sin(DRUM_LEAN)])
DRUM = [(0.0, 0.0), (0.0, 0.55), (0.08, 0.78), (0.3, 1.0), (0.9, 1.32), (1.5, 1.5), (2.2, 1.5), (3.0, 1.22),
	(3.6, 0.9), (4.05, 0.62), (4.2, 0.58), (4.2, 0.0)]
DRUM_LEN = 4.2

HOOD = {
	"hw": P([(0, 1.6), (0.1, 1.7), (1, 1.78)]),
	"zb": S(1.3),
	"zs": P([(0, 2.4), (1, 2.5)]),
	"xs": S(0.975),
	"xi": P([(0, 1.46), (0.1, 1.55), (1, 1.62)]),
	"zi": S(0.02),
	"x7": P([(0, 1.38), (0.1, 1.48), (1, 1.56)]),
	"z7": P([(0, 2.52), (1, 2.62)]),
	"x8": P([(0, 0.95), (1, 1.1)]),
	"z8": P([(0, 2.62), (1, 2.72)]),
	"z10": P([(0, 2.67), (1, 2.78)]),
}

CAB = {
	"hw": P([(0, 2.82), (0.06, 2.88), (1, 2.88)]),
	"zb": S(1.5),                   # the cab floor sits over the steps and the tank
	"zs": S(2.65),
	"xs": S(0.985),
	"xi": S(2.8),
	"zi": S(0.0),
	"x7": S(2.77),
	"z7": S(2.69),
	"x8": P([(0, 2.5), (WS1, 2.68), (1, 2.7)]),
	"z8": P([(0, 2.74), (0.06, 3.3), (WS1 - 0.02, 3.76), (WS1, 3.8), (0.96, 3.82), (1, 3.8)]),
	"z10": P([(0, 2.78), (0.06, 3.35), (WS1 - 0.02, 3.82), (WS1, 3.86), (0.96, 3.88), (1, 3.86)]),
}


def cab_regions():
	def door_glass(u, s):
		if 7.1 <= s <= 7.86 and DOOR[0] + 0.025 <= u <= DOOR[1] - 0.03:
			return "glass"
	def quarter(u, s):
		if 7.16 <= s <= 7.8 and 0.74 <= u <= 0.9:
			return "glass"
	def seam(u, s):
		if 1.6 <= s <= 7.0 and any(abs(u - d) < 0.004 for d in DOOR):
			return "seam"
	return [
		("post", 0.0, WS1, 9.86, 10),           # the split windscreen's centre post
		("glass", 0.01, WS1 - 0.006, 8.0, 10),
		door_glass, quarter, seam,
	]


def drum_point(a, r, ang):
	"""A point on the drum: `a` back along its axis from the front head, `r` out from it, at angle ang
	(0 = the right side, pi / 2 = the top)."""
	side = np.array([1.0, 0.0, 0.0])
	up = np.cross(side, DRUM_AX) * -1   # perpendicular to the axis, leaning back with it
	up /= np.linalg.norm(up)
	return DRUM_O + DRUM_AX * a + r * (math.cos(ang) * side + math.sin(ang) * up)


def drum_r(a):
	"""The drum's radius `a` back from its front head (straight between the profile's points)."""
	pts = DRUM[1:-1]
	for (a0, r0), (a1, r1) in zip(pts, pts[1:]):
		if a0 <= a <= a1:
			return r0 + (r1 - r0) * (a - a0) / max(a1 - a0, 1e-9)
	return pts[-1][1] if a > pts[-1][0] else pts[0][1]


def revolve(name, profile, segs, mat, closed=False):
	"""A lathe round the drum's leaning axis: profile is (distance back from the front head, radius)."""
	verts, faces = [], []
	n = len(profile)
	for k in range(segs):
		ang = 2 * math.pi * k / segs
		for (a, r) in profile:
			verts.append(tuple(drum_point(a, r, ang)))
	for k in range(segs):
		k2 = (k + 1) % segs
		for i in range(n if closed else n - 1):
			i2 = (i + 1) % n
			faces.append((k * n + i, k * n + i2, k2 * n + i2, k2 * n + i))
	ob = mesh_object(name, verts, faces, [mat])
	bm = bmesh.new(); bm.from_mesh(ob.data)
	bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-6)
	bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
	bm.to_mesh(ob.data); bm.free()
	return ob


def drum(k):
	revolve("Body_Drum", DRUM, 20, k.M["paint"])
	# the double spiral: two bands winding 1.25 turns from the front head toward the mouth. They stand 0.028
	# off the skin: a band's straight edge across the profile's bulges would otherwise dip into the drum
	bands = []
	for start in (0.0, math.pi):
		verts, faces = [], []
		n = 44
		for i in range(n + 1):
			t = i / n
			a = 0.35 + (DRUM_LEN - 0.75) * t
			ang = start + 2 * math.pi * 1.25 * t
			for da in (-0.2, 0.2):
				verts.append(tuple(drum_point(a + da, drum_r(a + da) + 0.028, ang)))
		for i in range(n):
			faces.append((2 * i, 2 * i + 1, 2 * i + 3, 2 * i + 2))
		bands.append(mesh_object("s", verts, faces, [k.M["accent"]]))
	join(bands[1:], bands[0], "Accent_DrumSpiral")
	# the roller track: a ring round the drum near its back, on two rollers
	a0, a1 = 3.25, 3.45
	revolve("Trim_RollerTrack", [(a0 - 0.02, drum_r(a0) - 0.03), (a0, drum_r(a0) + 0.07), (a1, drum_r(a1) + 0.07), (a1 + 0.02, drum_r(a1) - 0.03)],
		16, k.M["trim"], closed=True)
	rollers = []
	ring = drum_r(3.35) + 0.07
	for ang in (math.radians(235), math.radians(305)):
		c = drum_point(3.35, ring + 0.15, ang)
		rollers.append(k.cyl("r", 0.15, 0.3, tuple(c), "chrome", axis="Y", verts=10))
	join(rollers[1:], rollers[0], "Chrome_Rollers")
	# the mouth: a dark disc just inside the drum's open end
	revolve("Trim_DrumMouth", [(DRUM_LEN - 0.01, 0.0), (DRUM_LEN - 0.01, 0.5), (DRUM_LEN + 0.02, 0.5), (DRUM_LEN + 0.02, 0.0)], 16, k.M["trim"])
	# the gearbox on the front head
	k.cyl("Trim_Gearbox", 0.42, 0.36, tuple(DRUM_O + DRUM_AX * -0.17), "trim", axis="Y", verts=12)


def fenders(k):
	"""Painted fenders over the steer wheels: a curved band from just behind the bumper to the cab step."""
	out = []
	r = RF + 0.17
	for side in (-1, 1):
		x_in, x_out = 1.7, 3.2
		verts, faces = [], []
		angles = np.linspace(math.radians(-14), math.radians(196), 12)
		for a in angles:
			c, s_ = math.cos(a), math.sin(a)
			for (rr, x) in ((r, x_in), (r + 0.09, x_in), (r + 0.09, x_out), (r, x_out)):
				verts.append((side * x, FRONT_Y + rr * c, RF + rr * s_))
		n = len(angles)
		for i in range(n - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((0, 1, 2, 3)); last = (n - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
		out.append(mesh_object("f", verts, faces, [k.M["paint"]]))
	join(out[1:], out[0], "Body_Fenders")
	plates = [k.box("p", (1.5, 0.5, 0.08), (side * 2.45, 2.62, 0.86), "trim", bevel=0.02, segments=1) for side in (-1, 1)]
	join(plates[1:], plates[0], "Trim_StepPlates")


def front(k):
	yf = HOOD_Y + 0.05
	k.box("Chrome_Grille", (2.9, 0.1, 1.15), (0, yf, 1.95), "chrome", bevel=0.05, segments=1)
	slats = [k.box("s", (2.55, 0.06, 0.08), (0, yf + 0.04, 1.5 + i * 0.15), "trim") for i in range(7)]
	join(slats[1:], slats[0], "Trim_GrilleSlats")
	k.box("Chrome_Bumper", (5.9, 0.5, 0.55), (0, 5.62, 0.72), "chrome", bevel=0.08, segments=2)
	# rectangular lamps in pods on the fenders' fronts
	pods, lenses = [], []
	for side in (-1, 1):
		x = side * 2.45
		pods.append(k.box("p", (0.84, 0.34, 0.4), (x, 4.78, 1.86), "chrome", bevel=0.04, segments=1))
		lenses.append(k.box("l", (0.72, 0.05, 0.28), (x, 4.96, 1.86), "head", bevel=0.02, segments=1))
	join(pods[1:], pods[0], "Chrome_LampPods"); join(lenses[1:], lenses[0], "Headlight")
	bl = [k.box("b", (0.36, 0.05, 0.16), (side * 2.6, 5.88, 0.78), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")


def cab_bits(k):
	yv = CAB_Y - WS1 * CAB_L
	k.box("Trim_Visor", (5.3, 0.6, 0.1), (0, yv + 0.22, 3.9), "trim", rot=(math.radians(-12), 0, 0), bevel=0.03, segments=1)
	marks = [k.box("m", (0.26, 0.1, 0.1), (x, yv + 0.5, 3.98), "amber") for x in np.linspace(-1.8, 1.8, 5)]
	join(marks[1:], marks[0], "Blinker_RoofMarkers")
	horns = []
	for x in (-0.7, 0.7):
		horns.append(k.lathe("h", [(-0.45, 0.0), (-0.45, 0.06), (0.22, 0.07), (0.38, 0.13), (0.45, 0.19), (0.45, 0.0)], 8,
			(x, yv - 0.75, 3.98), "chrome", axis="Y", closed=True))
	join(horns[1:], horns[0], "Chrome_AirHorns")
	mirrors = []
	for side in (-1, 1):
		y = CAB_Y - 0.28
		mirrors.append(k.box("m", (0.12, 0.3, 0.84), (side * 3.0, y, 3.05), "chrome", bevel=0.03, segments=1))
		mirrors.append(k.tube("a", [(side * 2.86, y, 2.62), (side * 2.98, y, 2.64), (side * 2.98, y, 3.48), (side * 2.86, y, 3.5)], 0.03, "chrome", segs=6))
	join(mirrors[1:], mirrors[0], "Chrome_Mirrors")
	steps = [k.box("s", (0.5, 1.1, 0.06), (side * 2.7, 1.05, z), "chrome") for side in (-1, 1) for z in (0.45, 0.98)]
	join(steps[1:], steps[0], "Chrome_Steps")
	k.cyl("Chrome_FuelTank", 0.42, 1.3, (-2.42, -0.25, 0.95), "chrome", axis="Y", verts=14)
	k.box("Trim_BatteryBox", (0.8, 1.2, 0.8), (2.42, -0.25, 0.95), "trim", bevel=0.04, segments=1)
	hz = 2.42
	handles = [k.box("h", (0.05, 0.3, 0.07), (side * 2.89, CAB_Y - (DOOR[1] - 0.04) * CAB_L, hz), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	k.box("Glass_Rear", (2.4, 0.04, 0.6), (0, k.shell_info["rear"][0][1] - 0.012, 3.2), "glass", bevel=0.02, segments=1)


def behind_cab(k):
	"""The stack, the air intake and the two tanks between the cab and the drum."""
	yb = CAB_Y - CAB_L - 0.42
	k.cyl("Chrome_Stack", 0.15, 2.4, (2.45, yb, 3.3), "chrome", axis="Z", verts=10)   # starts over the mudguard
	k.cyl("Trim_HeatShield", 0.19, 1.0, (2.45, yb, 3.2), "trim", axis="Z", verts=10)
	k.cyl("Trim_AirIntake", 0.3, 1.3, (-2.4, yb, 2.85), "trim", axis="Z", verts=12)
	k.cyl("Chrome_WaterTank", 0.42, 1.5, (-1.55, -1.08, 2.15), "chrome", axis="Z", verts=14)
	k.cyl("Trim_OilTank", 0.36, 1.2, (1.55, -1.08, 2.0), "trim", axis="Z", verts=12)


def tandem_fenders(k):
	"""One painted fender per side over both drive axles: it rounds down in front of the first wheel and
	behind the second, flat between them."""
	y1, y2 = -2.1, -4.3
	r, t = 0.95 + 0.17, 0.08
	path = [(y1, a) for a in (15, 40, 65, 90)] + [(y2, a) for a in (90, 115, 140, 165)]
	out = []
	for side in (-1, 1):
		verts, faces = [], []
		for (yc, deg) in path:
			c, s_ = math.cos(math.radians(deg)), math.sin(math.radians(deg))
			for (rr, x) in ((r, 2.1), (r + t, 2.1), (r + t, 3.2), (r, 3.2)):
				verts.append((side * x, yc + rr * c, 0.95 + rr * s_))
		n = len(path)
		for i in range(n - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((0, 1, 2, 3)); last = (n - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
		out.append(mesh_object("g", verts, faces, [k.M["paint"]]))
	join(out[1:], out[0], "Body_Mudguards")


def chassis(k):
	rails = [k.box("r", (0.3, 10.6, 0.4), (x, -0.1, 1.2), "trim") for x in (-0.95, 0.95)]
	# the drum's front pedestal (under the gearbox) and the rear one (under the rollers)
	rails.append(k.box("p", (1.3, 0.32, 1.05), (0, float(DRUM_O[1]) + 0.2, 1.92), "trim"))
	ring = drum_r(3.35) + 0.07
	for ang in (math.radians(235), math.radians(305)):
		c = drum_point(3.35, ring + 0.15, ang)
		h = float(c[2]) - 0.15 - 1.4
		rails.append(k.box("q", (0.24, 0.3, h), (float(c[0]), float(c[1]), 1.4 + h / 2), "trim"))
	join(rails[1:], rails[0], "Trim_Frame")
	tandem_fenders(k)
	flaps = [k.box("f", (0.95, 0.05, 0.85), (side * 2.68, -5.44, 0.9), "trim") for side in (-1, 1)]
	join(flaps[1:], flaps[0], "Trim_MudFlaps")
	k.box("Trim_LampBar", (3.6, 0.12, 0.3), (0, -5.62, 1.05), "trim", bevel=0.02, segments=1)
	tl = [k.box("t", (0.46, 0.06, 0.22), (side * 1.45, -5.69, 1.05), "tail", bevel=0.02, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	rv = [k.box("v", (0.22, 0.05, 0.16), (side * 0.95, -5.69, 1.05), "white", bevel=0.02, segments=1) for side in (-1, 1)]
	join(rv[1:], rv[0], "White_Reverse")
	k.box("White_Plate", (0.8, 0.04, 0.26), (0, -5.69, 1.05), "white", bevel=0.02, segments=1)
	k.box("Trim_Underride", (4.6, 0.2, 0.22), (0, -5.6, 0.62), "trim")


def trough(name, p0, p1, w, h, t, mat):
	"""A U-channel (a chute) from p0 to p1, open on top."""
	p0, p1 = np.array(p0, float), np.array(p1, float)
	d = p1 - p0; d /= np.linalg.norm(d)
	side = np.cross(d, np.array([0.0, 0.0, 1.0])); side /= np.linalg.norm(side)
	up = np.cross(side, d)
	prof = [(-w / 2, h), (-w / 2, 0), (w / 2, 0), (w / 2, h), (w / 2 - t, h), (w / 2 - t, t), (-w / 2 + t, t), (-w / 2 + t, h)]
	verts = [tuple(p + sx * side + uz * up) for p in (p0, p1) for (sx, uz) in prof]
	n = len(prof)
	faces = [(i, (i + 1) % n, n + (i + 1) % n, n + i) for i in range(n)]
	faces += [tuple(range(n - 1, -1, -1)), tuple(range(n, 2 * n))]
	ob = mesh_object(name, verts, faces, [mat])
	bm = bmesh.new(); bm.from_mesh(ob.data)
	bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
	bm.to_mesh(ob.data); bm.free()
	return ob


def rear_stand(k):
	"""The rear stand: posts carrying the charge hopper over the drum's mouth, the chute under it,
	a ladder and platform on the left."""
	yh = -5.3
	posts = [k.box("p", (0.2, 0.2, 2.9), (side * 1.0, -5.3, 1.4 + 1.45), "trim") for side in (-1, 1)]
	posts.append(k.box("c", (2.2, 0.18, 0.16), (0, -5.3, 4.2), "trim"))
	join(posts[1:], posts[0], "Trim_RearStand")
	k.lathe("Trim_Hopper", [(0.0, 0.3), (0.62, 0.62), (0.9, 0.8), (0.9, 0.72), (0.66, 0.55), (0.06, 0.24)], 16, (0, yh, 3.75), "trim", axis="Z", closed=True)
	mouth = drum_point(DRUM_LEN, 0.0, 0.0)
	c0 = (0.0, float(mouth[1]) - 0.05, float(mouth[2]) - 0.5)
	c1 = (0.0, -5.62, 2.72)
	c2 = (1.25, -5.66, 1.62)   # the main chute swung down to the right, its width along the truck
	a = trough("c", c0, c1, 0.7, 0.24, 0.05, k.M["trim"])
	b = trough("m", c1, c2, 0.62, 0.22, 0.05, k.M["trim"])
	join([b], a, "Trim_Chute")
	lad = [k.box("r", (0.06, 0.06, 3.7), (x, -5.5, 0.65 + 1.85), "chrome") for x in (-1.45, -1.05)]
	lad += [k.box("g", (0.4, 0.05, 0.05), (-1.25, -5.5, z), "chrome") for z in np.arange(0.95, 4.2, 0.4)]
	join(lad[1:], lad[0], "Chrome_Ladder")
	k.box("Trim_Platform", (0.9, 0.55, 0.06), (-1.25, -5.18, 3.95), "trim")


def build(k):
	k.shell(HOOD, HOOD_L, HOOD_Y, [("vent", 0.5, 0.86, 3.3, 4.6)], region_mats={"vent": "trim"}, recess={"vent": 0.03},
		corners=(1, 5), cap_front=0.05, cap_rear=0.02, stations=6, samples=[1, 1, 1, 1, 1, 1, 1, 1, 2, 1])
	k.split_shell({"paint": "Body_Hood", "trim": "Trim_HoodVents"})
	k.shell(CAB, CAB_L, CAB_Y, cab_regions(), region_mats={"seam": "trim", "post": "trim"}, recess={"seam": 0.014},
		corners=(1, 5), cap_front=0.04, cap_rear=0.06, stations=12,
		extra_u=[d + o for d in DOOR for o in (-0.004, 0.004)] + [WS1 - 0.006, WS1 + 0.006], samples=[1, 1, 1, 2, 1, 2, 1, 2, 2, 1])
	k.decal("Accent_Stripe", [[(0.02, 2.02), (0.98, 2.02), (0.98, 2.22), (0.02, 2.22)]], "accent", off=0.006)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.wheels(style="truck", spokes=6, caliper=False, dish=0.12, segs=12, tire_profile=0.4)
	fenders(k)
	front(k)
	behind_cab(k)
	drum(k)
	chassis(k)
	rear_stand(k)
