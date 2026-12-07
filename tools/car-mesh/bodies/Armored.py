"""Armored: an armoured cash truck (Fort Knocks, Piggy Bank): a short-nosed cab, a tall armoured box with
a rounded armour roof, raised armour panels and rivets, gun-slit windows, a roof hatch and amber
beacons, a heavy push bar, rear vault doors with a wheel and dial, and steel wheels."""
import math
import numpy as np
from kit import S, P, join

PAINT, ACCENT = (255, 200, 60), (40, 36, 30)
L, YF = 9.6, 4.8
UF, UR = 0.156, 0.8125
R, W, X = 0.88, 0.74, 2.58
WS0, WS1, CAB = 0.145, 0.212, 0.357

prof = {
	"hw": S([(0, 2.82), (0.05, 2.93), (0.12, 2.95), (0.9, 2.95), (1.0, 2.93)]),
	"zb": S([(0, 0.52), (0.06, 0.47), (0.94, 0.47), (1.0, 0.52)]),
	"zs": P([(0, 1.7), (0.08, 1.9), (UF, 2.0), (0.25, 2.02), (1.0, 2.02)]),
	"xs": S(0.99),
	"k3": S(0.45),
	"xi": P([(0, 2.6), (0.12, 2.82), (0.2, 2.87), (1.0, 2.86)]),
	"zi": S(0.03),
	"x7": P([(0, 2.35), (0.13, 2.5), (WS0, 2.8), (0.2, 2.84), (1.0, 2.84)]),
	"z7": P([(0, 1.72), (0.13, 1.84), (WS0, 1.92), (0.18, 2.04), (1.0, 2.05)]),
	"x8": P([(0, 1.5), (0.13, 2.0), (WS0, 2.6), (WS1, 2.74), (1.0, 2.76)]),
	"z8": P([(0, 1.73), (0.13, 1.85), (WS0, 1.9), (0.18, 3.0), (WS1, 3.92), (0.25, 3.98), (0.345, 3.99), (0.372, 4.2), (0.95, 4.2), (1.0, 4.14)]),
	"z10": P([(0, 1.76), (0.13, 1.88), (WS0, 1.93), (0.18, 3.05), (WS1, 3.99), (0.25, 4.06), (0.345, 4.07), (0.372, 4.32), (0.95, 4.33), (1.0, 4.26)]),
	"x9f": S(0.62),
}

def seam(u, s):
	if 2.2 <= s <= 7.95 and abs(u - WS1 - 0.006) < 0.0024:
		return "seam"
	if 2.0 <= s <= 10 and abs(u - CAB) < 0.0028:
		return "seam"  # the box is its own unit behind the cab

REGIONS = [
	("glass", WS0 + 0.004, WS1 - 0.002, 8.0, 10),
	("glass", WS1 + 0.012, CAB - 0.016, 7.1, 7.8),
	seam,
	("armour", 0.4, 0.93, 7.12, 7.62),
	("head", 0.008, 0.04, 4.55, 6.0),
]
MATS = {"seam": "trim", "armour": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def box_details(k):
	rivets, slits = [], []
	for side in (-1, 1):
		for z in (2.12, 3.72):
			for u in np.linspace(0.41, 0.92, 6):
				x = k.side_x(u, z)
				rivets.append(k.sphere("rv", 0.065, (side * (x + 0.01), k.y_of(u), z), "chrome", scale=(0.6, 1, 1), segs=6, rings=4))
		for u0, u1 in ((0.45, 0.57), (0.64, 0.76)):
			y0, y1 = k.y_of(u0), k.y_of(u1)
			x = k.side_x((u0 + u1) / 2, 3.5)
			slits.append(k.box("sl", (0.05, y0 - y1, 0.18), (side * (x + 0.005), (y0 + y1) / 2, 3.5), "glass", bevel=0.02))
	join(rivets[1:], rivets[0], "Chrome_Rivets")
	join(slits[1:], slits[0], "Glass_Slits")
	u0, u1 = 0.52, 0.66
	z = prof["z10"](0.6)
	k.box("Trim_Hatch", (1.2, k.y_of(u0) - k.y_of(u1), 0.16), (0, (k.y_of(u0) + k.y_of(u1)) / 2, z + 0.04), "trim", bevel=0.04)
	bc = [k.sphere("bc", 0.2, (side * 1.9, k.y_of(0.4), prof["z10"](0.4) - 0.02), "amber", scale=(1, 1, 1.2), segs=14, rings=8) for side in (-1, 1)]
	join(bc[1:], bc[0], "Blinker_Beacons")

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (2.6, 0.06, 0.62), (0, yf + 0.0, 1.22), "trim", bevel=0.04)
	slats = [k.box("s", (2.4, 0.03, 0.05), (0, yf + 0.035, 1.02 + i * 0.13), "chrome") for i in range(4)]
	join(slats[1:], slats[0], "Chrome_GrilleSlats")
	lamps = [k.box("l", (0.7, 0.06, 0.32), (side * 2.15, yf + 0.0, 1.3), "head", bevel=0.04) for side in (-1, 1)]
	join(lamps[1:], lamps[0], "Headlight_Low")
	k.box("Trim_Bumper", (5.9, 0.4, 0.36), (0, yf - 0.1, 0.62), "trim", bevel=0.05)
	# push bar: two rails on posts
	bar = [k.cyl("r", 0.09, 5.0, (0, yf + 0.42, z), "trim", axis="X", verts=12, bevel=0.0) for z in (0.62, 1.32)]
	bar += [k.box("p", (0.2, 0.58, 1.05), (side * 1.25, yf + 0.18, 0.98), "trim", bevel=0.04) for side in (-1, 1)]
	join(bar[1:], bar[0], "Trim_PushBar")

def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Trim_DoorSeam", (0.04, 0.03, 2.6), (0, yr - 0.005, 2.62), "trim")
	k.box("Chrome_DoorBar", (4.4, 0.08, 0.14), (0, yr - 0.04, 2.6), "chrome", bevel=0.03)
	k.lathe("Chrome_VaultWheel", [(0.0, 0.3), (0.06, 0.3), (0.06, 0.38), (0.0, 0.38)], 24, (0, yr - 0.06, 3.2), "chrome", axis="Y", side=-1)
	k.cyl("Chrome_Dial", 0.16, 0.1, (0, yr - 0.06, 3.2), "chrome", axis="Y", verts=20)
	tl = [k.box("t", (0.3, 0.06, 0.6), (side * 2.6, yr - 0.01, 1.5), "tail", bevel=0.03) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("Trim_RearBumper", (5.8, 0.36, 0.32), (0, yr + 0.08, 0.6), "trim", bevel=0.05)

def mirrors(k):
	u = WS1 + 0.02
	y = k.y_of(u)
	def one(side):
		mb = k.box("m", (0.16, 0.12, 0.62), (side * 3.28, y, 2.75), "trim", bevel=0.04)
		return join([k.box("arm", (0.4, 0.07, 0.07), (side * 3.08, y, z), "trim") for z in (2.55, 2.95)], mb)
	k.pair(one, "Trim_Mirror_L", "Trim_Mirror_R")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5, 8), samples=[3, 2, 3, 3, 2, 2, 3, 8, 3, 3],
		recess={"seam": 0.014, "head": 0.02}, cap_front=0.14, cap_rear=0.1, arch_x_in=X - W / 2 - 0.05,
		stations=53, extra_u=[WS1 + 0.006 - 0.0024, WS1 + 0.006 + 0.0024, CAB - 0.0028, CAB + 0.0028])
	k.split_shell({"accent": "Accent_Armour"})
	k.wheels(style="steel", caliper=False, tire_profile=0.36)
	box_details(k)
	front(k)
	rear(k)
	mirrors(k)
