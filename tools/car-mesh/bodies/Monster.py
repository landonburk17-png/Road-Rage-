"""Monster: a monster truck (Mud King): the pickup's square nose and cab lifted high over four huge
off-road tyres in big arches, flames in the accent colour licking back over the hood and along the
doors, a dark bonnet scoop, chrome tube bumpers, the bare frame under the body with axle tubes, chrome
differentials and links and shocks in the accent colour, a chrome roll bar with lamps over the bed and
two chrome stacks at the bed's front corners.

The tyres stand far outside the body (like the part-built one), so CarModels gives it `fit = 8.8`:
scaled by its footprint, a model this wide would come out smaller than the car it replaces."""
from kit import join, ribbon
import Pickup as PK

PAINT, ACCENT = (58, 168, 74), (255, 150, 30)
L, YF = 8.8, 4.4
R, W, X = 1.55, 1.35, 2.875
WHEEL_Y = (2.7, -2.5)
LIFT = 1.25
CAB_L = 5.25                                   # nose to the cab's back wall (the cab sits between the arches)
UF = (YF - WHEEL_Y[0]) / CAB_L
WS0, WS1 = (YF - 1.05) / CAB_L, (YF - 0.45) / CAB_L
DOOR = (WS0 + 0.012, 0.94)
BED_Y = YF - CAB_L - 0.13
BED_L = BED_Y + YF - 0.07


def side_glass(u, s):
	if 7.08 <= s <= 7.8 and WS0 + 0.03 <= u <= 0.925:
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.0032 for d in DOOR):
		return "seam"


REGIONS = [("glass", WS0 + 0.008, WS1 - 0.004, 8.1, 10), side_glass, seam]
CREASES = [WS0 - 0.006, WS1 - 0.006, WS1 + 0.006, 0.97]


def hood_flames(k):
	"""Flame tongues from a band across the nose, licking back over the hood either side of the scoop."""
	outlines = [[(0.0, -2.3), (0.06, -2.3), (0.06, 2.3), (0.0, 2.3)]]
	for side in (-1, 1):
		for i, (xc, long) in enumerate(((1.05, 0.62), (1.55, 0.85), (2.0, 0.55))):
			s1 = 1 if i % 2 else -1
			d = 0.5 * long
			line = [(0.06, xc), (0.06 + d * 0.3, xc + 0.1 * s1), (0.06 + d * 0.65, xc - 0.08 * s1), (0.06 + d, xc + 0.06 * s1)]
			pts = ribbon([(u * CAB_L, x) for (u, x) in line], 0.34, 0.02)
			outlines.append([(dd / CAB_L, side * x) for (dd, x) in pts])
	k.decal_top("Accent_HoodFlames", outlines, "accent", off=0.008)


def door_flames(k):
	outlines = [[(WS0 + 0.02, 2.05), (WS0 + 0.045, 2.05), (WS0 + 0.045, 2.95), (WS0 + 0.02, 2.95)]]
	for i, (zc, long) in enumerate(((2.25, 0.8), (2.5, 1.0), (2.75, 0.7))):
		s1 = 1 if i % 2 else -1
		d = 1.2 * long
		u0 = (WS0 + 0.045) * CAB_L
		line = [(u0, zc), (u0 + d * 0.3, zc + 0.07 * s1), (u0 + d * 0.65, zc - 0.05 * s1), (u0 + d, zc + 0.05 * s1)]
		pts = ribbon(line, 0.2, 0.02)
		outlines.append([(dd / CAB_L, z) for (dd, z) in pts])
	k.decal("Accent_DoorFlames", outlines, "accent", off=0.006)


def tubs(k):
	out = []
	for side in (-1, 1):
		out.append(k.box("t", (0.78, 2.7, 0.62), (side * 2.2, WHEEL_Y[1], 1.72 + LIFT + 0.05), "trim", bevel=0.2, segments=2))
	join(out[1:], out[0], "Trim_Tubs")


def running_gear(k):
	"""What a lifted truck shows under its body: frame rails, axle tubes, differentials, links, shocks."""
	# the rails run between the axles (an axle tube passes under a frame, never through it)
	y0, y1 = WHEEL_Y[1] + 0.32, WHEEL_Y[0] - 0.32
	rails = [k.box("r", (0.34, y1 - y0, 0.3), (x, (y0 + y1) / 2, 1.62), "trim") for x in (-1.15, 1.15)]
	rails += [k.box("c", (2.3, 0.3, 0.24), (0, y, 1.62), "trim") for y in (y0 + 0.15, y1 - 0.15, 0.1)]
	join(rails[1:], rails[0], "Trim_Frame")
	axles, diffs, links, shocks = [], [], [], []
	for y in WHEEL_Y:
		axles.append(k.cyl("a", 0.14, 4.5, (0, y, R), "trim", axis="X", verts=8))
		diffs.append(k.sphere("d", 0.42, (0, y, R), "chrome", segs=12, rings=8))
		inward = -1 if y > 0 else 1   # links run from the axle toward the middle of the truck
		for side in (-1, 1):
			links.append(k.tube("l", [(side * 1.15, y, R), (side * 1.15, y + inward * 1.6, 1.6)], 0.08, "chrome", segs=6))
			shocks.append(k.tube("s", [(side * 1.75, y + 0.25 * inward, R + 0.1), (side * 1.95, y + 0.75 * inward, 1.75 + LIFT * 0.5)], 0.13, "accent", segs=8))
	join(axles[1:], axles[0], "Trim_Axles"); join(diffs[1:], diffs[0], "Chrome_Diffs")
	join(links[1:], links[0], "Chrome_Links"); join(shocks[1:], shocks[0], "Accent_Shocks")


def bumpers(k):
	"""Chrome tube bumpers close to the body, each on two brackets into the body's end face."""
	f = []
	for (y, out) in ((k_front[0], 1), (k_rear[0], -1)):
		yb = y + out * 0.17
		f.append(k.tube("b", [(-2.35, yb - out * 0.12, 2.05), (-2.15, yb, 2.05), (2.15, yb, 2.05), (2.35, yb - out * 0.12, 2.05)], 0.12, "chrome", segs=8))
		f += [k.tube("k", [(side * 1.25, yb, 2.05), (side * 1.25, y - out * 0.12, 2.05)], 0.08, "chrome", segs=6, caps=False) for side in (-1, 1)]
	join(f[1:], f[0], "Chrome_Bumpers")


def roll_bar(k):
	y = BED_Y - 0.55
	zb = 2.14 + LIFT
	bar = k.tube("Chrome_RollBar", [(-2.3, y + 0.5, zb), (-2.15, y, zb + 1.0), (-1.8, y, zb + 1.3), (1.8, y, zb + 1.3), (2.15, y, zb + 1.0), (2.3, y + 0.5, zb)], 0.11, "chrome", segs=8)
	lamps = [k.cyl("l", 0.17, 0.12, (x, y + 0.12, zb + 1.5), "head", axis="Y", verts=10) for x in (-0.6, 0.6)]
	join(lamps[1:], lamps[0], "Headlight_RollBar")
	cans = [k.cyl("c", 0.2, 0.26, (x, y, zb + 1.5), "trim", axis="Y", verts=10) for x in (-0.6, 0.6)]
	join(cans[1:], cans[0], "Trim_LampCans")
	stacks = [k.cyl("s", 0.15, 1.9, (side * 2.25, BED_Y - 0.25, zb + 0.6), "chrome", axis="Z", verts=10) for side in (-1, 1)]
	join(stacks[1:], stacks[0], "Chrome_Stacks")


k_front, k_rear = [0.0], [0.0]


def build(k):
	PK.setup_wheels(k, r=R, w=W, x=X, ys=WHEEL_Y)
	cab = PK.cab_profile(lift=LIFT, rf=R, xi_f=X - W / 2 - 0.08, cab_l=CAB_L, uf=UF, ws0=WS0, ws1=WS1, hw=2.8, fender_skin=0.14)
	k.shell(cab, CAB_L, YF, REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=X - W / 2 - 0.05, stations=14,
		extra_u=[d + o for d in DOOR for o in (-0.0032, 0.0032)] + CREASES, samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	k_front[0] = k.shell_info["front"][0][1]
	hood_flames(k)
	door_flames(k)
	PK.front(k, lift=LIFT, bumper=None)
	k.box("Trim_Scoop", (1.3, 1.1, 0.26), (0, k.y_of(0.3), cab["z10"](0.3) + 0.08), "trim", bevel=0.06, segments=1)
	PK.cab_bits(k, lift=LIFT, mirror_mat="chrome", ws0=WS0, door=DOOR, hw=2.8)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(PK.bed_profile(lift=LIFT, hw=2.8), BED_L, BED_Y, [("bed", 0.035, 0.965, 7.35, 10)], region_mats={"bed": "trim"},
		corners=(1, 5), recess={"bed": 0.6}, cap_front=0.03, cap_rear=0.07, arch_x_in=X - W / 2 - 0.05, stations=8,
		samples=[1, 2, 1, 1, 2, 2, 1, 2, 1, 1])
	k_rear[0] = k.shell_info["rear"][0][1]
	k.split_shell({"paint": "Body_Bed", "trim": "Trim_BedLiner"})
	k.wheels(style="offroad", spokes=6, caliper=False, dish=0.15, segs=18, tire_profile=0.46)
	tubs(k)
	running_gear(k)
	bumpers(k)
	roll_bar(k)
	PK.rear(k, lift=LIFT, bumper=None, pipe=False)
