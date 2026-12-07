"""Rig: a long-nose American tractor unit (Air Horn): a tall chrome grille with dark slats on a narrow
hood with vents, round lamps in chrome bezels, painted fenders sweeping over the steer wheels, a deep
chrome bumper, an upright cab with a split windscreen and a sun visor in the accent colour, a roof
fairing up to a tall sleeper with a bunk window and a stripe, amber marker lights, twin air horns on
the roof, chrome stacks with heat shields behind the sleeper, chrome fuel tanks and steps, the bare
chassis behind with a fifth wheel, tandem drive axles under painted mudguards, mud flaps and a lamp bar.

It is also the traffic's semi (TrafficBodies, Truck: NpcCarBody hangs a trailer behind it), so it
stays light, and nothing stands behind 1.9 studs back from the model's centre: the trailer's front
wall is there (NpcCarBody's TRAILER_START, 1.95)."""
import math
import numpy as np
from kit import S, P, join, mesh_object

PAINT, ACCENT = (30, 90, 160), (240, 200, 60)
RF, WF, XF = 0.95, 0.8, 2.42
RR, WR, XR = 0.95, 1.2, 2.3
WHEEL_Y = (3.35, -2.75, -4.1)
HOOD_Y, HOOD_L = 4.82, 2.79     # grille face to the cowl
CAB_Y, CAB_L = 2.05, 3.6        # windscreen base to the sleeper's back wall
WS1 = 0.125                     # windscreen top (share of the cab)
DOOR = (0.135, 0.43)

HOOD = {
	"hw": P([(0, 1.5), (0.12, 1.6), (1, 1.68)]),
	"zb": S(1.05),
	"zs": P([(0, 2.3), (1, 2.38)]),
	"xs": S(0.975),
	"xi": P([(0, 1.36), (0.12, 1.45), (1, 1.52)]),
	"zi": S(0.02),
	"x7": P([(0, 1.28), (0.12, 1.38), (1, 1.46)]),
	"z7": P([(0, 2.42), (1, 2.5)]),
	"x8": P([(0, 0.9), (1, 1.05)]),
	"z8": P([(0, 2.52), (1, 2.6)]),
	"z10": P([(0, 2.57), (1, 2.66)]),
}

CAB = {
	"hw": P([(0, 2.82), (0.06, 2.88), (1, 2.88)]),
	"zb": S(1.45),                  # the cab floor sits over the tanks and steps
	"zs": S(2.6),
	"xs": S(0.985),
	"xi": S(2.8),
	"zi": S(0.0),
	"x7": S(2.77),
	"z7": S(2.64),
	"x8": P([(0, 2.5), (WS1, 2.68), (1, 2.7)]),
	"z8": P([(0, 2.68), (0.04, 3.1), (0.1, 3.68), (WS1, 3.78), (0.42, 3.8), (0.5, 3.98), (0.58, 4.22), (0.62, 4.27), (1, 4.28)]),
	"z10": P([(0, 2.72), (0.04, 3.15), (0.1, 3.74), (WS1, 3.84), (0.42, 3.86), (0.5, 4.04), (0.58, 4.28), (0.62, 4.33), (1, 4.34)]),
}


def cab_regions():
	def door_glass(u, s):
		if 7.1 <= s <= 7.86 and 0.15 <= u <= 0.405:
			return "glass"
	def bunk(u, s):
		if 7.32 <= s <= 7.7 and 0.7 <= u <= 0.84:
			return "glass"
	def seam(u, s):
		if 1.6 <= s <= 7.0 and any(abs(u - d) < 0.004 for d in DOOR):
			return "seam"
	return [
		("post", 0.0, WS1, 9.86, 10),           # the split windscreen's centre post
		("glass", 0.01, WS1 - 0.006, 8.0, 10),
		door_glass, bunk, seam,
	]


def setup_wheels(k):
	k.bp["wheels"] = [{"x": XF, "y": WHEEL_Y[0], "zc": RF, "r": RF, "w": WF, "pair": True}] + \
		[{"x": XR, "y": y, "zc": RR, "r": RR, "w": WR, "pair": True} for y in WHEEL_Y[1:]]


def fenders(k):
	"""Painted fenders over the steer wheels: a curved top from just behind the bumper to the cab step,
	with an inner wall down to the hood side."""
	out = []
	wy, wz = WHEEL_Y[0], RF
	r = RF + 0.17
	for side in (-1, 1):
		x_in, x_out = 1.5, 2.98
		verts, faces = [], []
		angles = np.linspace(math.radians(-14), math.radians(196), 16)
		for a in angles:
			c, s_ = math.cos(a), math.sin(a)
			for (rr, x) in ((r, x_in), (r + 0.09, x_in), (r + 0.09, x_out), (r, x_out)):
				verts.append((side * x, wy + rr * c, wz + rr * s_))
		n = len(angles)
		for i in range(n - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((0, 1, 2, 3)); last = (n - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
		out.append(mesh_object("f", verts, faces, [k.M["paint"]]))
	join(out[1:], out[0], "Body_Fenders")
	# the step plates between the fenders' rear ends and the cab
	plates = [k.box("p", (1.4, 0.5, 0.08), (side * 2.24, 2.12, 0.86), "trim", bevel=0.02, segments=1) for side in (-1, 1)]
	join(plates[1:], plates[0], "Trim_StepPlates")


def front(k):
	yf = HOOD_Y + 0.05
	k.box("Chrome_Grille", (2.86, 0.1, 1.42), (0, yf, 1.74), "chrome", bevel=0.05, segments=1)
	slats = [k.box("s", (2.5, 0.06, 0.09), (0, yf + 0.04, 1.2 + i * 0.18), "trim") for i in range(7)]
	join(slats[1:], slats[0], "Trim_GrilleSlats")
	k.box("Chrome_Bumper", (5.9, 0.56, 0.62), (0, 4.84, 0.6), "chrome", bevel=0.08, segments=2)
	rims, lenses = [], []
	for side in (-1, 1):
		for dx in (0.0, 0.55):
			x = side * (2.0 + dx)
			c = (x, 4.15, 2.12)  # on the fenders' tops, either side of the hood
			rims.append(k.lathe("r", [(-0.06, 0.25), (0.04, 0.25), (0.06, 0.22), (0.06, 0.19), (-0.06, 0.19)], 10, c, "chrome", axis="Y", closed=True))
			lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.2), (0.04, 0.15), (0.06, 0.0)], 10, c, "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	bl = [k.box("b", (0.36, 0.05, 0.16), (side * 2.55, 5.13, 0.66), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")


def cab_bits(k):
	# sun visor over the windscreen, marker lights on its top edge, air horns on the roof
	yv = CAB_Y - WS1 * CAB_L
	k.box("Accent_Visor", (5.3, 0.62, 0.1), (0, yv + 0.22, 3.9), "accent", rot=(math.radians(-12), 0, 0), bevel=0.03, segments=1)
	marks = [k.box("m", (0.26, 0.1, 0.1), (x, yv + 0.5, 3.98), "glow") for x in np.linspace(-1.8, 1.8, 5)]
	join(marks[1:], marks[0], "Glow_RoofMarkers")
	horns = []
	for x in (-0.75, 0.75):
		horns.append(k.lathe("h", [(-0.5, 0.0), (-0.5, 0.06), (0.25, 0.07), (0.42, 0.14), (0.5, 0.2), (0.5, 0.0)], 10,
			(x, yv - 0.6, 3.98), "chrome", axis="Y", closed=True))
	join(horns[1:], horns[0], "Chrome_AirHorns")
	# west-coast mirrors on the doors
	mirrors = []
	for side in (-1, 1):
		y = CAB_Y - 0.25
		mirrors.append(k.box("m", (0.12, 0.3, 0.86), (side * 3.12, y, 3.05), "chrome", bevel=0.03, segments=1))
		mirrors.append(k.tube("a", [(side * 2.86, y, 2.6), (side * 3.1, y, 2.62), (side * 3.1, y, 3.5), (side * 2.86, y, 3.52)], 0.03, "chrome", segs=6))
	join(mirrors[1:], mirrors[0], "Chrome_Mirrors")
	# fuel tanks and steps under the doors
	tanks = []
	for side in (-1, 1):
		tanks.append(k.cyl("t", 0.42, 1.55, (side * 2.42, -0.55, 0.92), "chrome", axis="Y", verts=14))
	join(tanks[1:], tanks[0], "Chrome_FuelTanks")
	steps = [k.box("s", (0.5, 1.3, 0.06), (side * 2.7, 1.1, 0.42), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(steps[1:], steps[0], "Chrome_Steps")
	hz = 2.42
	handles = [k.box("h", (0.05, 0.3, 0.07), (side * 2.89, CAB_Y - (DOOR[1] - 0.04) * CAB_L, hz), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")


def stacks(k):
	"""Chrome stacks just behind the sleeper's back corners, clear of the traffic trailer."""
	yb = CAB_Y - CAB_L - 0.23
	pipes, shields = [], []
	for side in (-1, 1):
		x = side * 2.5
		pipes.append(k.cyl("p", 0.15, 3.7, (x, yb, 2.85), "chrome", axis="Z", verts=10))
		shields.append(k.cyl("s", 0.18, 1.1, (x, yb, 3.0), "trim", axis="Z", verts=10))
	join(pipes[1:], pipes[0], "Chrome_Stacks"); join(shields[1:], shields[0], "Trim_HeatShields")


def chassis(k):
	rails = [k.box("r", (0.3, 7.2, 0.42), (x, -1.4, 0.82), "trim") for x in (-0.95, 0.95)]
	join(rails[1:], rails[0], "Trim_Frame")
	k.cyl("Trim_FifthWheel", 1.0, 0.16, (0, -3.35, 1.16), "trim", axis="Z", verts=16)
	guards = []
	for side in (-1, 1):
		guards.append(k.box("g", (1.4, 3.05, 0.08), (side * 2.28, -3.43, 1.98), "paint", bevel=0.025, segments=1))  # under the traffic trailer's rail (1.97 up)
	join(guards[1:], guards[0], "Body_Mudguards")
	flaps = [k.box("f", (1.2, 0.05, 1.5), (side * 2.28, -4.98, 1.22), "trim") for side in (-1, 1)]
	join(flaps[1:], flaps[0], "Trim_MudFlaps")
	k.box("Trim_LampBar", (3.4, 0.12, 0.28), (0, -5.02, 0.84), "trim", bevel=0.02, segments=1)
	tl = [k.box("t", (0.44, 0.06, 0.2), (side * 1.25, -5.09, 0.84), "tail", bevel=0.02, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.8, 0.04, 0.26), (0, -5.09, 0.84), "white", bevel=0.02, segments=1)


def build(k):
	setup_wheels(k)
	k.shell(HOOD, HOOD_L, HOOD_Y, [("vent", 0.5, 0.86, 3.3, 4.6)], region_mats={"vent": "trim"}, recess={"vent": 0.03},
		corners=(1, 5), cap_front=0.05, cap_rear=0.02, stations=8, samples=[1, 1, 1, 1, 1, 2, 1, 1, 2, 1])
	k.split_shell({"paint": "Body_Hood", "trim": "Trim_HoodVents"})
	k.shell(CAB, CAB_L, CAB_Y, cab_regions(), region_mats={"seam": "trim", "post": "trim"}, recess={"seam": 0.014},
		corners=(1, 5), cap_front=0.04, cap_rear=0.06, stations=14,
		extra_u=[d + o for d in DOOR for o in (-0.004, 0.004)] + [WS1 - 0.006, WS1 + 0.006], samples=[1, 1, 1, 2, 1, 2, 1, 2, 2, 1])
	k.decal("Accent_SleeperStripe", [[(0.46, 2.86), (0.99, 2.86), (0.99, 3.06), (0.46, 3.06)]], "accent", off=0.006)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.wheels(style="truck", spokes=8, caliper=False, dish=0.12, segs=12, tire_profile=0.4)
	fenders(k)
	front(k)
	cab_bits(k)
	stacks(k)
	chassis(k)
