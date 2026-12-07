"""Pickup: a full-size regular-cab pickup (Haul Boss, Right of Way): a square nose with a two-bar chrome
grille between rectangular lamps in chrome bezels, a flat hood, an upright cab with one long door, an
open bed with wheel tubs and a chrome tool box across its front, a stripe in the accent colour along
the sides, chrome bumpers front and rear, tall tail lamps, a step on the rear bumper and steel wheels.

It is also the traffic's pickup (TrafficBodies), so it stays light. Tow and Monster reuse its cab and
bed (`cab_profile`, `bed_profile`, `front`, `cab_bits`, `rear`) with their own heights."""
import numpy as np
from kit import S, P, join, car_profile

PAINT, ACCENT = (40, 110, 190), (240, 240, 235)
L, YF = 9.2, 4.6
R, W, X = 0.9, 0.85, 2.38
WHEEL_Y = (2.95, -2.7)
CAB_L = 5.2                        # nose to the cab's back wall
BED_Y, BED_L = YF - CAB_L - 0.13, 3.87   # the cab's and bed's end caps stand 0.05 / 0.03 past these: a 0.05 gap
UF = (YF - WHEEL_Y[0]) / CAB_L
WS0, WS1 = (YF - 2.0) / CAB_L, (YF - 1.25) / CAB_L   # windscreen base and top
DOOR = (WS0 + 0.016, 0.942)


def cab_profile(lift=0.0, rf=R, xi_f=None, cab_l=CAB_L, uf=UF, ws0=WS0, ws1=WS1, hw=2.85, fender_skin=0.16):
	"""The cab: hood, windscreen, roof and a full-height back wall (rw1 = 1). `lift` raises it all."""
	z = lambda v: v + lift
	return car_profile(cab_l, hw, uf, 0.95, rf, rf, belt=z(2.04), nose_z=z(1.9), hood_z=z(2.0), deck_z=z(2.96),
		tail_z=z(2.96), roof_z=z(3.04), ws0=ws0, ws1=ws1, rw0=0.978, rw1=1.0, sill_x=hw - 0.24, roof_x=hw - 0.35,
		zb=z(0.55), nose_hw=hw - 0.12, tail_hw=hw - 0.05, waist=0.0, crown=0.03, hood_crown=0.03,
		fender_skin=fender_skin, xs=0.97, xi_f=xi_f if xi_f is not None else X - W / 2 - 0.08,
		xi_r=hw - 0.33, tail_roof=0.98, ws_shape=(0.35, 0.8), nose_round=0.05,
		extra={"zb": P([(0, z(0.62)), (0.06, z(0.55)), (1, z(0.55))])})


def bed_profile(lift=0.0, hw=2.85, rail=2.14):
	z = lambda v: v + lift
	return {
		"hw": S(hw), "zb": P([(0, z(0.55)), (0.94, z(0.55)), (1, z(0.6))]), "zs": S(z(rail - 0.09)), "xs": S(0.98),
		"xi": S(hw - 0.24), "zi": S(0.0), "x7": S(hw - 0.26), "z7": S(z(rail)), "x8": S(hw - 0.36), "z8": S(z(rail + 0.01)),
		"z10": S(z(rail + 0.02)),
	}


def side_glass(u, s):
	if 7.08 <= s <= 7.8 and WS0 + 0.03 <= u <= 0.93:
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.0032 for d in DOOR):
		return "seam"


CREASES = [WS0 - 0.006, WS1 - 0.006, WS1 + 0.006, 0.97]  # tight rows of stations: crisp cowl, roof front and back edges
CAB_REGIONS = [("glass", WS0 + 0.008, WS1 - 0.004, 8.1, 10), side_glass, seam]  # a paint band between them: the A-pillar


def setup_wheels(k, r=R, w=W, x=X, ys=WHEEL_Y, zc=None):
	k.bp["wheels"] = [{"x": x, "y": y, "zc": r if zc is None else zc, "r": r, "w": w, "pair": True} for y in ys]


def front(k, lift=0.0, bumper="chrome"):
	yf = k.shell_info["front"][0][1]
	gz = 1.38 + lift
	k.box("Trim_Grille", (2.5, 0.08, 0.5), (0, yf - 0.02, gz), "trim", bevel=0.03, segments=1)
	bars = [k.box("b", (2.62, 0.08, 0.09), (0, yf + 0.02, gz + dz), "chrome", bevel=0.025, segments=1) for dz in (-0.09, 0.12)]
	bars.append(k.box("c", (0.5, 0.06, 0.2), (0, yf + 0.06, gz + 0.02), "chrome", bevel=0.03, segments=1))
	join(bars[1:], bars[0], "Chrome_Grille")
	bez, lens = [], []
	for side in (-1, 1):
		x = side * 1.9
		bez.append(k.box("bz", (0.86, 0.07, 0.44), (x, yf - 0.01, gz + 0.02), "chrome", bevel=0.03, segments=1))
		lens.append(k.box("l", (0.74, 0.05, 0.32), (x, yf + 0.03, gz + 0.02), "head", bevel=0.03, segments=1))
	join(bez[1:], bez[0], "Chrome_LampBezels"); join(lens[1:], lens[0], "Headlight")
	bl = []
	for side in (-1, 1):
		bl.append(k.box("bf", (0.5, 0.05, 0.14), (side * 1.9, yf - 0.02, gz - 0.3), "amber", bevel=0.02, segments=1))
		u = 0.015
		bl.append(k.box("bs", (0.04, 0.28, 0.14), (side * (k.side_x(u, gz) + 0.004), k.y_of(u), gz), "amber", bevel=0.015, segments=1))
	join(bl[1:], bl[0], "Blinker_Front")
	if bumper:  # None: the body brings its own (the monster truck's chrome tubes)
		name = "Chrome_BumperFront" if bumper == "chrome" else "Trim_BumperFront"
		k.box(name, (5.78, 0.42, 0.36), (0, yf + 0.12, 0.72 + lift), bumper, bevel=0.07, segments=2)


def cab_bits(k, lift=0.0, mirror_mat="trim", ws0=WS0, door=DOOR, hw=2.85):
	"""Mirrors, door handles and the back window. ws0 / door / hw: the cab's own, when it isn't this one."""
	mirrors = []
	ym = k.y_of(ws0 + 0.035)
	for side in (-1, 1):
		mirrors.append(k.box("m", (0.12, 0.3, 0.42), (side * (hw + 0.15), ym, 2.48 + lift), mirror_mat, bevel=0.03, segments=1))
		mirrors.append(k.box("a", (0.3, 0.07, 0.06), (side * (hw - 0.02), ym, 2.36 + lift), mirror_mat))
	join(mirrors[1:], mirrors[0], ("Chrome_Mirrors" if mirror_mat == "chrome" else "Trim_Mirrors"))
	hu = door[1] - 0.04
	hz = 1.86 + lift
	handles = [k.box("h", (0.05, 0.28, 0.07), (side * (k.side_x(hu, hz) + 0.008), k.y_of(hu), hz), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	# the cab's back window, on its back wall (the cab's end cap: call this before building the bed)
	k.box("Glass_Rear", (3.3, 0.04, 0.6), (0, k.shell_info["rear"][0][1] - 0.012, 2.6 + lift), "glass", bevel=0.02, segments=1)


def tubs(k, lift=0.0, ys=None):
	"""Wheel tubs inside the bed: they cover the notch the rear arch cut leaves in the bed floor."""
	out = []
	for y in (ys or [WHEEL_Y[1]]):
		for side in (-1, 1):
			out.append(k.box("t", (0.66, 2.1, 0.5), (side * 2.24, y, 1.72 + lift), "trim", bevel=0.18, segments=2))
	join(out[1:], out[0], "Trim_Tubs")


def rear(k, lift=0.0, bumper="chrome", step=True, pipe=True):
	yr = k.shell_info["rear"][0][1]  # the bed's tail face (its end cap stands a little past BED_Y - BED_L)
	tl, rv = [], []
	for side in (-1, 1):
		tl.append(k.box("t", (0.32, 0.06, 0.68), (side * 2.6, yr - 0.01, 1.62 + lift), "tail", bevel=0.03, segments=1))
		rv.append(k.box("r", (0.24, 0.05, 0.14), (side * 2.6, yr - 0.03, 1.18 + lift), "white", bevel=0.02, segments=1))
	join(tl[1:], tl[0], "BrakeLight"); join(rv[1:], rv[0], "White_Reverse")
	# tailgate: a recessed handle and a seam line under the rail
	k.box("Trim_TailgateHandle", (0.6, 0.04, 0.12), (0, yr - 0.012, 1.86 + lift), "trim", bevel=0.02, segments=1)
	if bumper:
		name = "Chrome_BumperRear" if bumper == "chrome" else "Trim_BumperRear"
		k.box(name, (5.7, 0.4, 0.34), (0, yr - 0.1, 0.72 + lift), bumper, bevel=0.07, segments=2)
	if step and bumper:
		k.box("Trim_Step", (1.1, 0.22, 0.06), (0, yr - 0.12, 0.92 + lift), "trim", bevel=0.02, segments=1)
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 1.2 + lift), "white", bevel=0.02, segments=1)
	if not pipe:  # the monster truck breathes through its stacks
		return
	k.lathe("Chrome_Tailpipe", [(0.0, 0.0), (0.0, 0.08), (0.02, 0.09), (0.3, 0.09), (0.3, 0.065), (0.03, 0.065), (0.03, 0.0)], 10,
		(1.6, yr + 0.05, 0.5 + lift), "chrome", axis="Y", side=-1, closed=True)


def tool_box(k, lift=0.0):
	y = BED_Y - 0.42
	k.box("Chrome_ToolBox", (5.0, 0.62, 0.42), (0, y, 2.2 + lift), "chrome", bevel=0.05, segments=1)
	k.box("Trim_ToolBoxLid", (4.7, 0.04, 0.05), (0, y - 0.32, 2.33 + lift), "trim")


def stripe(spans, z0=1.5, z1=1.62):
	return [[(a, z0), (b, z0), (b, z1), (a, z1)] for (a, b) in spans]


def build(k):
	setup_wheels(k)
	cab = cab_profile()
	k.shell(cab, CAB_L, YF, CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=X - W / 2 - 0.05, stations=14,
		extra_u=[d + o for d in DOOR for o in (-0.0032, 0.0032)] + CREASES, samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	k.decal("Accent_Stripe", stripe([(0.03, 0.175), (0.46, 0.99)]), "accent", off=0.006)  # broken by the front arch
	front(k)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(bed_profile(), BED_L, BED_Y, [("bed", 0.035, 0.965, 7.35, 10)], region_mats={"bed": "trim"}, corners=(1, 5),
		recess={"bed": 0.6}, cap_front=0.03, cap_rear=0.07, arch_x_in=X - W / 2 - 0.05, stations=8,
		samples=[1, 2, 1, 1, 2, 2, 1, 2, 1, 1])
	k.decal("Accent_BedStripe", stripe([(0.01, 0.325), (0.695, 0.97)]), "accent", off=0.006)
	k.split_shell({"paint": "Body_Bed", "trim": "Trim_BedLiner"})
	k.wheels(style="disc", caliper=False, dish=0.05, segs=14, tire_profile=0.36)
	tubs(k)
	tool_box(k)
	rear(k)
