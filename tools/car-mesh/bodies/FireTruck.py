"""FireTruck: a cab-forward fire engine (Hot Seat): a tall crew cab with a near-upright windscreen, four
doors and a light bar on the roof, a chrome grille and deep chrome bumper with a siren, a long equipment
body with polished roll-up compartment doors, an accent stripe the length of the truck, a chrome ladder
on the roof rack, a hose reel at the back, tandem rear wheels, rear steps and tail lamps."""
import math
import numpy as np
import bpy
from kit import S, P, join

PAINT, ACCENT = (205, 30, 30), (255, 210, 60)
L, YF = 12.6, 6.3
R, W, X = 0.8, 0.76, 2.5
WHEEL_Y = (4.7, -2.4, -4.35)
CAB_Y, CAB_L = 6.3, 3.85        # the cab: its front and its length
BOX_Y, BOX_L = 2.5, 8.85        # the equipment body behind it

CAB = {
	"hw": S([(0, 2.82), (0.05, 2.9), (1, 2.92)]),
	"zb": P([(0, 0.82), (1, 0.82)]),
	"zs": P([(0, 2.25), (1, 2.3)]),
	"xs": S(0.985),
	"xi": P([(0, 2.66), (1, 2.78)]),
	"zi": S(0.0),
	"x7": P([(0, 2.6), (0.06, 2.72), (1, 2.75)]),
	"z7": P([(0, 2.28), (1, 2.32)]),
	"x8": P([(0, 2.42), (0.1, 2.62), (1, 2.66)]),
	"z8": P([(0, 2.34), (0.03, 2.92), (0.08, 3.9), (0.11, 4.12), (0.15, 4.2), (1, 4.2)]),
	"z10": P([(0, 2.38), (0.03, 2.97), (0.08, 3.96), (0.11, 4.18), (0.15, 4.26), (1, 4.26)]),
}
BOX = {
	"hw": S(2.94),
	"zb": P([(0, 0.78), (1, 0.78)]),
	"zs": P([(0, 3.5), (1, 3.5)]),
	"xs": S(0.99),
	"xi": S(2.86),
	"zi": S(0.0),
	"x7": S(2.8),
	"z7": S(3.6),
	"x8": S(2.62),
	"z8": S(3.64),
	"z10": S(3.68),
}

def cab_glass(u, s):
	if 7.1 <= s <= 7.86 and (0.15 <= u <= 0.44 or 0.5 <= u <= 0.84):
		return "glass"

def cab_seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.004 for d in (0.135, 0.47, 0.86)):
		return "seam"

CAB_REGIONS = [
	("glass", 0.012, 0.118, 8.0, 10),
	cab_glass,
	cab_seam,
]

def setup_wheels(k):
	k.bp["wheels"] = [{"x": X, "y": y, "zc": R, "r": R, "w": W, "pair": True} for y in WHEEL_Y]

def shells(k):
	k.shell(CAB, CAB_L, CAB_Y, CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.015},
		cap_front=0.08, cap_rear=0.04, arch_x_in=X - W / 2 - 0.05, stations=14,
		extra_u=[d + o for d in (0.135, 0.47, 0.86) for o in (-0.004, 0.004)], samples=[2, 2, 2, 2, 2, 2, 2, 2, 2, 2])
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(BOX, BOX_L, BOX_Y, [], corners=(1, 5), cap_front=0.03, cap_rear=0.1, arch_x_in=X - W / 2 - 0.05,
		stations=12, samples=[2, 2, 2, 2, 2, 2, 2, 2, 2, 2])
	k.shell_obj.name = "Body_Equipment"

def box_y(u):
	return BOX_Y - u * BOX_L

def front(k):
	yf = CAB_Y + 0.08
	k.box("Chrome_Grille", (2.3, 0.08, 1.0), (0, yf - 0.01, 1.62), "chrome", bevel=0.04, segments=1)
	slats = [k.box("s", (2.1, 0.05, 0.06), (0, yf + 0.03, 1.22 + i * 0.14), "trim") for i in range(6)]
	join(slats[1:], slats[0], "Trim_GrilleSlats")
	lamps, rims = [], []
	for side in (-1, 1):
		for dx in (0.0, 0.5):
			x = side * (1.75 + dx)
			rims.append(k.lathe("r", [(-0.05, 0.21), (0.03, 0.21), (0.05, 0.18), (0.05, 0.15), (-0.05, 0.15)], 12, (x, yf, 1.78), "chrome", axis="Y", closed=True))
			lamps.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.16), (0.03, 0.12), (0.05, 0.0)], 12, (x, yf, 1.78), "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lamps[1:], lamps[0], "Headlight")
	bl = [k.box("b", (0.6, 0.05, 0.16), (side * 2.0, yf, 1.42), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")
	k.box("Chrome_Bumper", (6.0, 0.5, 0.42), (0, yf + 0.2, 0.86), "chrome", bevel=0.06, segments=1)
	k.cyl("Trim_Siren", 0.22, 0.3, (-1.2, yf + 0.5, 0.86), "trim", axis="Y", verts=14)
	# light bar across the front of the roof
	yb = CAB_Y - 0.12 * CAB_L
	k.box("Trim_LightBar", (4.2, 0.4, 0.12), (0, yb - 0.25, 4.32), "trim", bevel=0.03, segments=1)
	lights = [k.box("g", (0.62, 0.36, 0.2), (x, yb - 0.25, 4.47), "glow", bevel=0.04, segments=1) for x in np.linspace(-1.75, 1.75, 5)]
	join(lights[1:], lights[0], "Glow_LightBar")
	mirrors = []
	for side in (-1, 1):
		y = CAB_Y - 0.6
		mirrors.append(k.box("m", (0.12, 0.3, 0.7), (side * 3.32, y, 3.1), "chrome", bevel=0.03, segments=1))
		mirrors.append(k.tube("a", [(side * 2.9, y, 2.75), (side * 3.3, y, 2.8), (side * 3.3, y, 3.45), (side * 2.9, y, 3.5)], 0.03, "chrome", segs=6))
	join(mirrors[1:], mirrors[0], "Chrome_Mirrors")

def body_details(k):
	# polished roll-up doors on both sides, clear of the wheels
	doors = []
	spans = [(0.02, 0.36), (0.36, 0.5), (0.86, 0.98)]
	for (u0, u1) in spans:
		for side in (-1, 1):
			y0, y1 = box_y(u0 + 0.008), box_y(u1 - 0.008)
			doors.append(k.box("d", (0.03, y0 - y1, 1.75), (side * 2.94, (y0 + y1) / 2, 2.45), "chrome", bevel=0.01, segments=1))
	for (u0, u1) in [(0.5, 0.86)]:
		for side in (-1, 1):
			y0, y1 = box_y(u0 + 0.008), box_y(u1 - 0.008)
			doors.append(k.box("d", (0.03, y0 - y1, 1.05), (side * 2.94, (y0 + y1) / 2, 2.8), "chrome", bevel=0.01, segments=1))
	join(doors[1:], doors[0], "Chrome_Doors")
	lines = []
	for (u0, u1) in spans + [(0.5, 0.86)]:
		for u in np.linspace(u0, u1, 4)[1:-1]:
			for side in (-1, 1):
				lines.append(k.box("l", (0.02, 0.04, 1.0 if 0.5 <= u <= 0.86 else 1.7), (side * 2.965, box_y(u), 2.8 if 0.5 <= u <= 0.86 else 2.45), "trim"))
	join(lines[1:], lines[0], "Trim_DoorLines")
	# the stripe: along the cab below the windows and along the body under the doors
	stripe = []
	for side in (-1, 1):
		stripe.append(k.box("s", (0.03, BOX_L - 0.1, 0.22), (side * 2.955, BOX_Y - BOX_L / 2, 1.38), "accent"))
		stripe.append(k.box("s", (0.03, CAB_L - 0.2, 0.22), (side * 2.94, CAB_Y - CAB_L / 2 - 0.05, 1.98), "accent"))
	join(stripe[1:], stripe[0], "Accent_Stripe")

def ladder(k):
	y0, y1, z = 3.9, -6.1, 4.05
	parts = [k.box("r", (0.1, y0 - y1, 0.16), (x, (y0 + y1) / 2, z), "chrome", bevel=0.02, segments=1) for x in (-0.7, 0.7)]
	for y in np.arange(y0 - 0.25, y1, -0.5):
		parts.append(k.box("g", (1.4, 0.06, 0.06), (0, y, z), "chrome"))
	join(parts[1:], parts[0], "Chrome_Ladder")
	racks = [k.box("k", (1.8, 0.14, 0.32), (0, y, 3.84), "trim") for y in (2.0, -1.5, -5.4)]
	join(racks[1:], racks[0], "Trim_LadderRack")
	k.lathe("Trim_HoseReel", [(-1.0, 0.0), (-1.0, 0.42), (-0.9, 0.42), (-0.9, 0.3), (0.9, 0.3), (0.9, 0.42), (1.0, 0.42), (1.0, 0.0)], 16, (0, -5.6, 4.08), "trim", axis="X")
	k.lathe("Accent_Hose", [(-0.88, 0.3), (-0.88, 0.38), (0.88, 0.38), (0.88, 0.3)], 16, (0, -5.6, 4.08), "accent", axis="X", closed=True)

def rear(k):
	yr = BOX_Y - BOX_L - 0.1
	tl = [k.box("t", (0.4, 0.05, 0.7), (side * 2.4, yr - 0.02, 1.6), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("Chrome_RearDoor", (3.6, 0.04, 2.0), (0, yr - 0.02, 2.5), "chrome", bevel=0.01, segments=1)
	steps = [k.box("st", (5.2, 0.5, 0.08), (0, yr - 0.25, z), "trim", bevel=0.02, segments=1) for z in (0.62, 1.05)]
	join(steps[1:], steps[0], "Trim_Steps")

def build(k):
	setup_wheels(k)
	shells(k)
	k.wheels(style="disc", caliper=False, segs=16, tire_profile=0.34)
	front(k)
	body_details(k)
	ladder(k)
	rear(k)
