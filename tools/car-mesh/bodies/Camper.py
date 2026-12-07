"""Camper: a sixties camper van (Peace Wagon): a rounded cab-forward loaf in two tones, white above the
shoulder and the paint below, with a white V on its flat face, round lamps on the lower corners, a
split windscreen, three side windows behind the cab door, chrome bumpers and whitewall tyres. Up top
a pop-up tent in the accent colour under a white lid, and a chrome rack over the cab with a tan and a
red suitcase; a rolled awning in the accent colour along the left side, louvres behind the rear
windows, a rear window over the engine lid and its vents."""
import math
from kit import P, S, join

PAINT, ACCENT = (80, 170, 150), (255, 140, 60)
L, YF = 8.8, 4.4
HW = 2.7
WS0, WS1 = 0.05, 0.125
DOOR = (WS1 + 0.01, 0.27)
WINDOWS = [(WS1 + 0.014, 0.255), (0.29, 0.49), (0.505, 0.705), (0.72, 0.93)]
ROOF = 3.95


def profile():
	return {
		"hw": P([(0, HW - 0.25), (0.03, HW - 0.08), (0.08, HW), (0.95, HW), (1, HW - 0.1)]),
		"zb": P([(0, 0.6), (0.05, 0.45), (0.95, 0.45), (1, 0.6)]),
		"zs": P([(0, 1.5), (0.04, 1.85), (0.1, 2.0), (1, 2.0)]),
		"xs": S(0.98),
		"xi": P([(0, 2.32), (0.08, HW * 0.98 - 0.06), (1, HW * 0.98 - 0.06)]),
		"x7": P([(0, 2.25), (0.05, 2.45), (0.1, HW * 0.98 - 0.09), (0.95, HW * 0.98 - 0.09), (1, 2.45)]),
		"z7": P([(0, 1.55), (0.05, 1.8), (0.1, 2.05), (1, 2.05)]),
		"x8": P([(0, 1.9), (WS0, 2.2), (WS1, HW - 0.4), (0.97, HW - 0.4), (1, HW - 0.55)]),
		"z8": P([(0, 1.6), (WS0, 1.82), (WS1, ROOF - 0.2), (0.975, ROOF - 0.2), (1, ROOF - 0.33)]),
		"z10": P([(0, 1.64), (WS0, 1.86), (WS1, ROOF), (0.975, ROOF), (1, ROOF - 0.15)]),
		"x9f": S(0.72),
	}


def side_glass(u, s):
	if 7.2 <= s <= 7.78 and any(a <= u <= b for a, b in WINDOWS):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.15 and any(abs(u - d) < 0.0025 for d in DOOR):
		return "seam"


REGIONS = [("glass", WS0 + 0.006, WS1 - 0.004, 8.12, 10), side_glass, seam, ("upper", WS0 + 0.006, 1.0, 5.0, 10)]
MATS = {"seam": "trim", "upper": "white"}


def front(k):
	yf = k.shell_info["front"][0][1]
	k.extrude_profile("White_NoseV", [(-2.2, 1.58), (-2.2, 1.34), (0, 0.98), (2.2, 1.34), (2.2, 1.58)], yf - 0.01, yf + 0.012, "white", axis="Y")
	rims, lenses, bl = [], [], []
	for side in (-1, 1):
		c = (side * 1.85, yf + 0.0, 0.98)
		rims.append(k.lathe("r", [(-0.06, 0.25), (0.05, 0.25), (0.06, 0.2), (-0.06, 0.2)], 12, c, "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.2), (0.04, 0.14), (0.06, 0.0)], 12, c, "head", axis="Y"))
		bl.append(k.box("a", (0.22, 0.05, 0.12), (side * 1.95, yf + 0.01, 1.48), "amber", bevel=0.02, segments=1))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Chrome_BumperFront", (2 * HW - 0.1, 0.22, 0.2), (0, yf + 0.12, 0.6), "chrome", bevel=0.06, segments=2)
	# the windscreen's split
	y0, y1 = k.y_of(WS0 + 0.006), k.y_of(WS1 - 0.004)
	z0, z1 = 1.86, ROOF - 0.06
	ang = math.atan2(y0 - y1, z1 - z0)
	k.box("White_ScreenSplit", (0.14, 0.05, math.hypot(y0 - y1, z1 - z0)), (0, (y0 + y1) / 2 + 0.02, (z0 + z1) / 2), "white", rot=(ang, 0, 0))


def sides(k):
	ym = k.y_of(WS1 + 0.02)
	m = []
	for side in (-1, 1):
		m.append(k.cyl("m", 0.17, 0.06, (side * (HW + 0.3), ym, 2.5), "chrome", axis="X", verts=10))
		m.append(k.box("a", (0.34, 0.04, 0.04), (side * (HW + 0.13), ym, 2.4), "chrome"))
	join(m[1:], m[0], "Chrome_Mirrors")
	hu = DOOR[1] - 0.03
	handles = [k.box("h", (0.05, 0.24, 0.07), (side * (k.side_x(hu, 1.75) + 0.01), k.y_of(hu), 1.75), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	# louvres behind the last window
	lv = []
	for side in (-1, 1):
		for i in range(4):
			z = 2.45 + i * 0.16
			lv.append(k.box("v", (0.04, 0.55, 0.06), (side * (k.side_x(0.955, z) + 0.01), k.y_of(0.955), z), "chrome"))
	join(lv[1:], lv[0], "Chrome_Louvres")
	# the awning rolled up along the left side, under the roof edge
	k.cyl("Accent_Awning", 0.13, (0.88 - 0.3) * L, (-(HW + 0.08), k.y_of(0.59), ROOF - 0.32), "accent", axis="Y", verts=8)


def roof(k):
	# the pop-up tent: a box with a sloped front in the accent colour, a white lid, little windows
	ya, yb = k.y_of(0.3), k.y_of(0.88)
	z0, z1 = ROOF - 0.04, ROOF + 0.64
	k.extrude_profile("Accent_Tent", [(ya + 0.6, z0), (yb, z0), (yb, z1), (ya, z1)], -2.05, 2.05, "accent", axis="X")
	k.box("White_TentLid", (4.3, ya - yb + 0.25, 0.12), (0, (ya + yb) / 2, z1 + 0.05), "white", bevel=0.04, segments=1)
	tw = [k.box("w", (0.03, 1.4, 0.3), (side * 2.065, (ya + yb) / 2 - 0.3, z0 + 0.38), "glass") for side in (-1, 1)]
	join(tw[1:], tw[0], "Glass_Tent")
	# a rack over the cab with two suitcases
	yr0, yr1 = k.y_of(WS1 + 0.01), k.y_of(0.27)
	zr = ROOF + 0.12
	rack = [k.box("r", (4.0, 0.06, 0.06), (0, y, zr), "chrome") for y in (yr0, yr1)]
	rack += [k.box("s", (0.06, yr0 - yr1, 0.06), (x, (yr0 + yr1) / 2, zr), "chrome") for x in (-2.0, 2.0)]
	rack += [k.box("f", (0.06, 0.06, 0.14), (x, y, zr - 0.08), "chrome") for x in (-1.9, 1.9) for y in (yr0, yr1)]
	join(rack[1:], rack[0], "Chrome_RoofRack")
	k.box("Tan_Suitcase", (1.4, 0.8, 0.54), (-0.8, (yr0 + yr1) / 2 + 0.05, zr + 0.3), "tan", bevel=0.05, segments=1)
	k.box("Red_Suitcase", (1.0, 0.7, 0.36), (0.85, (yr0 + yr1) / 2 - 0.05, zr + 0.21), "red", bevel=0.05, segments=1)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("White_RearPanel", (2 * HW - 0.7, 0.03, 1.45), (0, yr - 0.01, 2.85), "white")
	k.box("Glass_Rear", (2.6, 0.03, 0.75), (0, yr - 0.03, 3.0), "glass")
	vents = [k.box("v", (1.6, 0.04, 0.05), (0, yr - 0.02, 1.55 + i * 0.12), "trim") for i in range(4)]
	join(vents[1:], vents[0], "Trim_EngineVents")
	tl = [k.lathe("t", [(0.0, 0.0), (0.0, 0.16), (0.05, 0.11), (0.07, 0.0)], 10, (side * 2.05, yr - 0.01, 1.45), "tail", axis="Y", side=-1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.9, 0.04, 0.3), (0, yr - 0.02, 1.0), "white", bevel=0.02, segments=1)
	k.box("Chrome_BumperRear", (2 * HW - 0.1, 0.22, 0.2), (0, yr - 0.12, 0.6), "chrome", bevel=0.06, segments=2)


def build(k):
	k.shell(profile(), L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.22, cap_rear=0.2, stations=12, arch_verts=24, cap_steps=(2, 2),
		extra_u=[e for w in WINDOWS for e in w] + [d + o for d in DOOR for o in (-0.0025, 0.0025)] + [WS0 + 0.006, WS1 - 0.004, WS1 + 0.006],
		samples=[1, 1, 1, 1, 1, 1, 1, 5, 2, 2])
	front(k)
	sides(k)
	roof(k)
	rear(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body", "white": "White_Upper"})
	k.wheels(style="classic", caliper=False, dish=0.04, segs=12, tire_profile=0.38, whitewall=True, lite=True)
