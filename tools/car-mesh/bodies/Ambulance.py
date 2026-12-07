"""Ambulance: a box ambulance (Siren Song): a van cab in the paint colour with a light bar on its roof,
square lamps either side of a dark grille and a dark bumper; behind it a taller, wider white box with
a band in the paint colour and a trim line in the accent colour along its sides, a side window,
chevrons near the tail in the paint and accent colours, warning lamps on its corners and a roof vent;
at the back, split rear doors with windows, hazard stripes, tall tail lamps and a chrome step."""
import math
from kit import P, S, join
from IceCream import van_profile, van_regions

PAINT, ACCENT = (220, 40, 40), (255, 200, 40)
L, YF = 10.0, 5.0
HW_CAB, HW_BOX = 2.75, 2.85
WHEEL_Y = (3.4, -3.1)
CAB_L = 3.75                       # nose to the cab's back wall
WS0, WS1 = 1.3 / CAB_L, 2.1 / CAB_L
DOOR = (WS1 + 0.008, 0.975)
BOX_Y = YF - CAB_L - 0.04          # the box's front face
BOX_L = BOX_Y + YF                 # to the tail
CAB_ROOF, BOX_ROOF = 4.38, 4.66


def box_profile():
	hw = HW_BOX
	return {
		"hw": P([(0, hw - 0.04), (0.02, hw), (0.98, hw), (1, hw - 0.04)]),
		"zb": P([(0, 0.62), (0.04, 0.55), (0.96, 0.55), (1, 0.62)]),
		"zs": S(1.95), "xs": S(0.99), "xi": S(hw * 0.99 - 0.04), "zi": S(0.03),
		"x7": S(hw * 0.99 - 0.06), "z7": S(2.0),
		"x8": S(hw - 0.12), "z8": S(BOX_ROOF - 0.2),
		"z10": S(BOX_ROOF), "x9f": S(0.8),
	}


def cab_front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (1.9, 0.08, 0.4), (0, yf - 0.03, 1.12), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (1.76, 0.05, 0.05), (0, yf + 0.01, 1.0 + i * 0.12), "chrome") for i in range(3)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	lamps, bez, bl = [], [], []
	for side in (-1, 1):
		lamps.append(k.box("l", (0.56, 0.06, 0.3), (side * 1.78, yf - 0.02, 1.2), "head", bevel=0.04, segments=1))
		bez.append(k.box("z", (0.66, 0.05, 0.4), (side * 1.78, yf - 0.045, 1.2), "trim", bevel=0.04, segments=1))
		bl.append(k.box("a", (0.3, 0.05, 0.13), (side * 2.25, yf - 0.03, 0.9), "amber", bevel=0.02, segments=1))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Trim_LampBezels"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Trim_BumperFront", (2 * HW_CAB + 0.06, 0.34, 0.34), (0, yf + 0.05, 0.6), "trim", bevel=0.08, segments=2)


def cab_bits(k):
	ym = k.y_of(WS1 + 0.03)
	m = []
	for side in (-1, 1):
		m.append(k.box("m", (0.12, 0.24, 0.5), (side * (HW_CAB + 0.22), ym, 2.45), "trim", bevel=0.03, segments=1))
		m.append(k.box("a", (0.26, 0.06, 0.06), (side * (HW_CAB + 0.09), ym, 2.3), "trim"))
	join(m[1:], m[0], "Trim_Mirrors")
	hu = DOOR[1] - 0.04
	handles = [k.box("h", (0.05, 0.26, 0.07), (side * (k.side_x(hu, 1.6) + 0.008), k.y_of(hu), 1.6), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	# the light bar across the cab roof: red ends and a white middle
	y = k.y_of(0.82)
	z0 = k.surface_z(0.82, 0.0)
	k.box("Trim_LightBarBase", (3.6, 0.5, 0.1), (0, y, z0 + 0.04), "trim")
	reds = [k.box("r", (1.3, 0.42, 0.24), (side * 1.05, y, z0 + 0.2), "tail", bevel=0.05, segments=1) for side in (-1, 1)]
	join(reds[1:], reds[0], "BrakeLight_LightBar")
	k.box("White_LightBar", (0.7, 0.38, 0.2), (0, y, z0 + 0.18), "white", bevel=0.04, segments=1)


def box_bits(k):
	# a band in the paint colour with a trim line in the accent colour over it, along both sides
	k.decal("Body_SideBand", [[(0.02, 2.2), (0.985, 2.2), (0.985, 2.66), (0.02, 2.66)]], "paint", off=0.01, step=1.2, max_edge=1.4)
	k.decal("Accent_SideTrim", [[(0.02, 2.66), (0.985, 2.66), (0.985, 2.8), (0.02, 2.8)]], "accent", off=0.01, step=1.2, max_edge=1.4)
	# chevrons pointing back, near the tail, alternately accent and paint
	acc, pai = [], []
	w, sl = 0.62 / BOX_L, 0.28 / BOX_L
	for i in range(4):
		u0 = 0.5 + i * 0.105
		shape = [(u0, 3.15), (u0 + w, 3.15), (u0 + w + sl, 3.45), (u0 + w, 3.75), (u0, 3.75), (u0 + sl, 3.45)]
		(acc if i % 2 == 0 else pai).append(shape)
	k.decal("Accent_Chevrons", acc, "accent", off=0.01, step=0.8, max_edge=1.0)
	k.decal("Body_Chevrons", pai, "paint", off=0.01, step=0.8, max_edge=1.0)
	# a side window, warning lamps at the box's top corners and a vent on its roof
	win = []
	for side in (-1, 1):
		x = side * (k.side_x(0.2, 3.5) + 0.012)
		win.append(k.box("w", (0.04, 1.0, 0.9), (x, k.y_of(0.2), 3.5), "glass"))
	join(win[1:], win[0], "Glass_BoxWindows")
	glow = [k.box("g", (0.06, 0.4, 0.3), (side * (k.side_x(0.06, 4.15) + 0.02), k.y_of(0.06), 4.15), "glow", bevel=0.02, segments=1) for side in (-1, 1)]
	join(glow[1:], glow[0], "Glow_CornerLamps")
	k.box("Trim_RoofVent", (1.0, 0.9, 0.16), (0, k.y_of(0.7), BOX_ROOF + 0.05), "trim", bevel=0.03, segments=1)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("White_RearDoors", (2 * HW_BOX - 0.5, 0.04, 2.5), (0, yr - 0.015, 2.85), "white")
	k.box("Trim_RearDoorSeam", (0.05, 0.05, 2.5), (0, yr - 0.03, 2.85), "trim")
	wins = [k.box("w", (0.9, 0.04, 0.75), (side * 0.65, yr - 0.035, 3.45), "glass") for side in (-1, 1)]
	join(wins[1:], wins[0], "Glass_RearDoors")
	# hazard stripes across the doors, accent on dark, leaning
	stripes = []
	z0, z1, xw = 1.95, 2.35, 2 * HW_BOX - 0.7
	k.box("Trim_HazardPanel", (xw, 0.04, z1 - z0), (0, yr - 0.04, (z0 + z1) / 2), "trim")
	n = 7
	step = xw / n
	for i in range(n):
		x = -xw / 2 + (i + 0.25) * step
		pts = [(x, z0), (x + step * 0.5, z0), (x + step * 0.5 + 0.2, z1), (x + 0.2, z1)]
		pts = [(min(max(a, -xw / 2), xw / 2), b) for a, b in pts]
		stripes.append(k.extrude_profile("s", [(a, b) for a, b in pts], yr - 0.07, yr - 0.055, "accent", axis="Y"))
	join(stripes[1:], stripes[0], "Accent_HazardStripes")
	tl = [k.box("t", (0.3, 0.06, 1.0), (side * (HW_BOX - 0.28), yr - 0.02, 1.5), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	tl += [k.box("c", (0.3, 0.06, 0.3), (side * (HW_BOX - 0.28), yr - 0.02, 4.3), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 1.05), "white", bevel=0.02, segments=1)
	k.box("Trim_BumperRear", (2 * HW_BOX + 0.04, 0.32, 0.34), (0, yr - 0.06, 0.6), "trim", bevel=0.08, segments=2)
	k.box("Chrome_RearStep", (2 * HW_BOX - 1.4, 0.45, 0.08), (0, yr - 0.3, 0.42), "chrome", bevel=0.02, segments=1)


def build(k):
	prof = van_profile(hw=HW_CAB, roof_z=CAB_ROOF, belt=1.72, ws0=WS0, ws1=WS1, length=CAB_L, wheel_y=WHEEL_Y, r=0.8, y_front=YF)
	k.shell(prof, CAB_L, YF, van_regions(WS0, WS1, 1.0, DOOR, box=None), region_mats={"seam": "trim"}, corners=(1, 5),
		recess={"seam": 0.012}, cap_front=0.12, cap_rear=0.04, stations=8, arch_verts=24, cap_steps=(2, 1),
		extra_u=[d + o for d in DOOR for o in (-0.0025, 0.0025)] + [WS0 - 0.006, WS1 + 0.006], samples=[1, 1, 1, 2, 1, 1, 1, 2, 2, 1])
	cab_front(k)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(box_profile(), BOX_L, BOX_Y, [], region_mats={"paint": "white"}, corners=(1, 5), cap_front=0.1, cap_rear=0.08, stations=8, arch_verts=24,
		cap_steps=(2, 2), samples=[1, 1, 1, 1, 1, 1, 1, 1, 2, 2])
	box_bits(k)
	rear(k)
	k.split_shell({"white": "White_Box", "trim": "Trim_BoxArches"})
	k.wheels(style="disc", caliper=False, dish=0.06, segs=12, tire_profile=0.36, lite=True)
