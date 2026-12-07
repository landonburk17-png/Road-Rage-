"""Bus: a short school bus (Short Bus): a narrow bonnet between full-width fenders, with a dark grille,
round lamps in dark pods and a dark bumper; an upright split windscreen; a tall box with a long run
of side windows in a band of the accent colour, black rub rails, a white roof and a yellow roof edge;
an emergency door with a window in the tail, round tail lamps and big mirrors on arms. The
collection's bus also carries the school kit: warning lamps (amber and red) and a sign board front
and rear, and the fold-out stop sign on the driver's side.

It is also the traffic's bus (TrafficBodies), so it stays light, and the school kit is props
(`_Prop_`): traffic buses take the paint for the accent, so their window band matches the body."""
from kit import P, S, join

PAINT, ACCENT = (255, 186, 26), (30, 30, 34)
L, YF = 10.6, 5.3
HW = 2.8
WHEEL_Y = (3.7, -2.9)
R, X, W = 0.8, 2.56, 0.72
UF, UR = (YF - WHEEL_Y[0]) / L, (YF - WHEEL_Y[1]) / L
WS0, WS1 = 1.75 / L, 2.25 / L      # windscreen base and top
CAB = (WS1 + 0.012, 3.68 / L)      # the driver's side window
WIN0, WIN1, NWIN = 3.95 / L, 10.0 / L, 5
SILL, TOP, ROOF = 2.13, 3.86, 4.22  # window sill, window top, roof crown
GAP = 0.1 / L                       # half a pillar between two windows


def windows():
	step = (WIN1 - WIN0) / NWIN
	return [CAB] + [(WIN0 + i * step + GAP, WIN0 + (i + 1) * step - GAP) for i in range(NWIN)]


def profile():
	a, b = WS0 - 0.015, WS0 + 0.01   # the bonnet ends, the box begins
	return {
		"hw": P([(0, HW - 0.18), (0.03, HW - 0.06), (0.08, HW), (0.97, HW), (1, HW - 0.04)]),
		"zb": P([(0, 0.62), (0.05, 0.45), (0.95, 0.45), (1, 0.55)]),
		# the fender line at the nose, the window sill along the box
		"zs": P([(0, 1.7), (UF - 0.05, 1.8), (a, 1.84), (b, SILL - 0.05), (1, SILL - 0.05)]),
		"xs": S(0.98),
		"xi": P([(0, 1.98), (UF, 2.12), (a, 2.16), (b, HW * 0.98 - 0.06), (1, HW * 0.98 - 0.08)]),
		"x7": P([(0, 1.94), (UF, 2.07), (a, 2.11), (b, HW * 0.98 - 0.09), (1, HW * 0.98 - 0.11)]),
		"z7": P([(0, 2.02), (a, 2.18), (b, SILL), (1, SILL)]),
		"x8": P([(0, 1.7), (a, 1.88), (WS0 + 0.004, 2.0), (WS1, HW - 0.16), (0.99, HW - 0.16), (1, HW - 0.2)]),
		"z8": P([(0, 2.1), (a, 2.2), (WS0 + 0.004, 2.24), (WS1, TOP), (1, TOP)]),
		"z10": P([(0, 2.16), (a, 2.26), (WS0 + 0.004, 2.3), (WS1, ROOF), (1, ROOF)]),
		"x9f": S(0.6),
	}


def side_glass(u, s):
	if 7.1 <= s <= 7.86 and any(u0 <= u <= u1 for u0, u1 in windows()):
		return "glass"


def band(u, s):
	if 7.0 <= s <= 7.95 and WS1 + 0.004 <= u <= 0.975:
		return "band"


REGIONS = [("glass", WS0 + 0.006, WS1 - 0.004, 8.12, 10), side_glass, band, ("roof", WS1 + 0.006, windows()[-1][1], 8.6, 10)]
MATS = {"band": "accent", "roof": "white"}


def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (1.5, 0.08, 0.8), (0, yf - 0.03, 1.38), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (1.4, 0.05, 0.05), (0, yf + 0.01, 1.08 + i * 0.15), "chrome") for i in range(5)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	pods, lenses, bl = [], [], []
	for side in (-1, 1):
		c = (side * 1.85, yf - 0.02, 1.42)
		pods.append(k.lathe("p", [(-0.08, 0.27), (0.06, 0.27), (0.08, 0.23), (-0.08, 0.23)], 10, c, "trim", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.23), (0.04, 0.17), (0.06, 0.0)], 10, c, "head", axis="Y"))
		bl.append(k.box("a", (0.32, 0.05, 0.14), (side * 1.85, yf - 0.03, 1.0), "amber", bevel=0.02, segments=1))
	join(pods[1:], pods[0], "Trim_LampPods"); join(lenses[1:], lenses[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Trim_BumperFront", (2 * HW + 0.08, 0.36, 0.34), (0, yf + 0.06, 0.62), "trim", bevel=0.08, segments=2)
	# the windscreen's centre post
	y0, y1 = k.y_of(WS0 + 0.008), k.y_of(WS1 - 0.006)
	z0, z1 = 2.3, TOP - 0.1
	import math
	ang = math.atan2(y0 - y1, z1 - z0)
	k.box("Trim_ScreenPost", (0.08, 0.06, math.hypot(y0 - y1, z1 - z0)), (0, (y0 + y1) / 2 + 0.02, (z0 + z1) / 2), "trim", rot=(ang, 0, 0))


def sides(k):
	# big mirrors on arms ahead of the windscreen corners
	ym = k.y_of(WS0) + 0.2
	m = []
	for side in (-1, 1):
		m.append(k.box("m", (0.12, 0.2, 0.62), (side * (HW + 0.12), ym, 2.95), "trim", bevel=0.03, segments=1))
		m.append(k.box("a", (0.06, 0.06, 0.7), (side * (HW + 0.06), ym + 0.02, 2.55), "trim"))
		m.append(k.box("s", (0.3, 0.06, 0.06), (side * (HW - 0.06), ym + 0.02, 2.22), "trim"))
	join(m[1:], m[0], "Trim_Mirrors")
	# black rub rails: one above the arches, the lower one between and behind them
	au = (R + 0.12) / L
	k.decal("Trim_RubRails", [[(UF + au, 1.78), (0.985, 1.78), (0.985, 1.88), (UF + au, 1.88)],
		[(UF + au, 1.08), (UR - au, 1.08), (UR - au, 1.17), (UF + au, 1.17)],
		[(UR + au, 1.08), (0.985, 1.08), (0.985, 1.17), (UR + au, 1.17)]], "trim", off=0.01, step=1.2, max_edge=1.4)


def school_kit(k):
	"""Warning lamps and sign boards front and rear, and the stop sign on the left: props."""
	yf, yr = k.y_of(WS1) + 0.05, k.shell_info["rear"][0][1] - 0.04
	z = TOP + 0.13
	amber, red, boards = [], [], []
	for y, d in ((yf, 1), (yr, -1)):
		boards.append(k.box("s", (1.4, 0.06, 0.24), (0, y, z), "trim"))
		for side in (-1, 1):
			amber.append(k.box("a", (0.36, 0.08, 0.2), (side * 1.12, y, z), "amber"))
			red.append(k.box("r", (0.36, 0.08, 0.2), (side * 1.82, y, z), "red"))
	join(boards[1:], boards[0], "Trim_Prop_SignBoards")
	join(amber[1:], amber[0], "Blinker_Prop_WarningLamps")
	join(red[1:], red[0], "Red_Prop_WarningLamps")
	# the stop sign folded against the left side, behind the driver's window
	ys = k.y_of(CAB[1]) - 0.75
	x = -(k.side_x(k.u_of(ys), 2.85) + 0.05)
	k.cyl("Red_Prop_StopSign", 0.42, 0.05, (x - 0.03, ys, 2.85), "red", axis="X", verts=8)
	k.cyl("White_Prop_StopSignRim", 0.48, 0.03, (x + 0.01, ys, 2.85), "white", axis="X", verts=8)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Body_RearDoor", (2.0, 0.05, 2.5), (0, yr - 0.02, 2.35), "paint", bevel=0.03, segments=1)
	k.box("Glass_RearDoor", (1.5, 0.04, 1.0), (0, yr - 0.05, 2.95), "glass")
	k.box("Chrome_RearHandle", (0.36, 0.06, 0.08), (0.62, yr - 0.06, 2.2), "chrome")
	lamps = []
	for side in (-1, 1):
		for z in (1.25, 1.62):
			lamps.append(k.lathe("t", [(0.0, 0.0), (0.0, 0.15), (0.05, 0.0)], 8, (side * (HW - 0.38), yr - 0.02, z), "tail", axis="Y", side=-1))
	join(lamps[1:], lamps[0], "BrakeLight")
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 0.98), "white", bevel=0.02, segments=1)
	k.box("Trim_BumperRear", (2 * HW + 0.08, 0.34, 0.34), (0, yr - 0.06, 0.62), "trim", bevel=0.08, segments=2)


def build(k):
	k.bp["wheels"] = [{"x": X, "y": y, "zc": R, "r": R, "w": W, "pair": True} for y in WHEEL_Y]
	win_edges = [e for w in windows() for e in w]
	k.shell(profile(), L, YF, REGIONS, region_mats=MATS, corners=(1, 5), cap_front=0.12, cap_rear=0.08,
		stations=8, arch_verts=24, cap_steps=(2, 1),
		extra_u=win_edges + [WS0 - 0.015, WS0 + 0.01, WS0 - 0.006, WS1 + 0.006, WS1 - 0.006],
		samples=[1, 1, 1, 1, 1, 1, 1, 3, 2, 1])
	front(k)
	sides(k)
	school_kit(k)
	rear(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "accent": "Accent_WindowBand", "white": "White_Roof"})
	k.wheels(style="disc", caliper=False, dish=0.06, segs=12, tire_profile=0.36, lite=True)
