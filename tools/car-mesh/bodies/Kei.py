"""Kei: a tall-boy kei car (Lunchbox, Glowstick): a short rounded nose with a glowing strip between
swept lamp clusters, a tall boxy glasshouse with blacked-out pillars and an upright windscreen, two
doors with a round accent sticker, small wheels at the corners, neon underglow along the sills, dark
bumpers and a front lip, tall tail lamps either side of the tailgate glass, a roof rack carrying an
accent cool box with a white lid, and a chrome exhaust tip."""
import math
from kit import P, S, join

PAINT, ACCENT = (240, 236, 220), (60, 200, 255)
L, YF = 6.2, 3.2
R, W, X = 0.64, 0.6, 2.12
WS0, WS1 = 0.153, 0.234          # windscreen base and top
DOOR = (0.335, 0.606)            # the door's leading edge and the B pillar
BELT = 1.86

PROFILE = {
	"hw": P([(0, 2.02), (0.03, 2.16), (0.08, 2.22), (0.15, 2.25), (0.9, 2.25), (0.97, 2.22), (1, 2.15)]),
	"zb": P([(0, 0.6), (0.04, 0.45), (0.96, 0.45), (1, 0.6)]),
	"zs": P([(0, 1.2), (0.05, 1.42), (0.15, 1.5), (0.24, BELT - 0.04), (1, BELT - 0.04)]),
	"xs": S(0.98),
	"xi": P([(0, 1.85), (0.05, 2.02), (0.15, 2.12), (0.2, 2.15), (1, 2.15)]), "zi": S(0.0),
	"x7": P([(0, 1.7), (0.05, 1.9), (0.15, 2.02), (0.22, 2.1), (1, 2.1)]),
	"z7": P([(0, 1.24), (0.05, 1.47), (0.15, 1.55), (0.24, BELT), (1, BELT)]),
	"x8": P([(0, 1.4), (0.05, 1.6), (0.15, 1.75), (0.23, 1.92), (1, 1.92)]),
	"z8": P([(0, 1.26), (0.05, 1.5), (WS0, 1.6), (0.225, 3.38), (0.25, 3.46), (0.975, 3.46), (1, 3.4)]),
	"z10": P([(0, 1.3), (0.05, 1.55), (WS0, 1.64), (0.225, 3.5), (0.26, 3.6), (0.975, 3.6), (1, 3.5)]),
}


def side_glass(u, s):
	if 7.0 <= s <= 8.0 and (0.245 <= u <= DOOR[1] - 0.012 or DOOR[1] + 0.012 <= u <= 0.955):
		return "glass"


def pillar(u, s):
	if 7.0 <= s <= 8.0 and WS0 + 0.004 <= u <= 0.97:
		return "pillar"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"


REGIONS = [("glass", WS0 + 0.006, WS1 - 0.004, 8.0, 10), side_glass, pillar, seam]


def front(k):
	yf = k.shell_info["front"][0][1]
	lamps, bez, bl = [], [], []
	for side in (-1, 1):
		x = side * 1.5
		bez.append(k.box("z", (0.95, 0.06, 0.42), (x, yf - 0.06, 1.17), "trim", rot=(0, side * 0.1, 0), bevel=0.06, segments=1))
		lamps.append(k.box("l", (0.6, 0.06, 0.26), (x - side * 0.08, yf - 0.03, 1.19), "head", rot=(0, side * 0.1, 0), bevel=0.04, segments=1))
		bl.append(k.box("a", (0.18, 0.06, 0.22), (x + side * 0.36, yf - 0.05, 1.17), "amber", rot=(0, side * 0.1, 0)))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Trim_LampClusters"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Glow_GrilleStrip", (1.9, 0.05, 0.08), (0, yf - 0.0, 1.12), "glow")
	k.box("Trim_BumperFront", (4.3, 0.42, 0.42), (0, yf - 0.06, 0.62), "trim", bevel=0.12, segments=2)
	k.box("Trim_FrontLip", (4.4, 0.6, 0.08), (0, yf - 0.2, 0.36), "trim")
	wipers = [k.box("w", (0.85, 0.04, 0.04), (side * 0.6, k.y_of(WS0 + 0.01) + 0.02, 1.7), "trim", rot=(0, side * 0.12, 0)) for side in (-1, 1)]
	join(wipers[1:], wipers[0], "Trim_Wipers")


def sides(k):
	m = []
	um = WS1 + 0.02
	for side in (-1, 1):
		x = side * (k.side_x(um, BELT) + 0.12)
		m.append(k.box("m", (0.16, 0.3, 0.24), (x + side * 0.06, k.y_of(um), BELT + 0.1), "paint", bevel=0.05, segments=1))
	join(m[1:], m[0], "Body_Mirrors")
	h = [k.box("h", (0.05, 0.32, 0.08), (side * (k.side_x(DOOR[1] - 0.04, 1.62) + 0.01), k.y_of(DOOR[1] - 0.04), 1.62), "chrome") for side in (-1, 1)]
	join(h[1:], h[0], "Chrome_Handles")
	k.decal_side("Accent_Stickers", 0.52, 1.05, 0.34, 0.34, "accent", off=0.01, segs=14, rings=1)
	g = [k.box("g", (0.05, 2.0, 0.06), (side * 2.12, 0.0, 0.42), "glow") for side in (-1, 1)]
	join(g[1:], g[0], "Glow_Underglow")


def roof(k):
	z = 3.62
	y0, y1 = 1.4, -2.6
	r = []
	for side in (-1, 1):
		r.append(k.box("s", (0.08, y0 - y1, 0.07), (side * 1.85, (y0 + y1) / 2, z + 0.14), "trim"))
		for y in (y0 - 0.15, y1 + 0.15):
			r.append(k.box("f", (0.12, 0.14, 0.16), (side * 1.85, y, z + 0.04), "trim"))
	for y in (y0 - 0.4, (y0 + y1) / 2, y1 + 0.4):
		r.append(k.box("c", (3.7, 0.08, 0.05), (0, y, z + 0.14), "trim"))
	join(r[1:], r[0], "Trim_RoofRack")
	k.box("Accent_CoolBox", (1.3, 0.9, 0.44), (0.5, 0.8, z + 0.4), "accent", bevel=0.05, segments=1)
	k.box("White_CoolBoxLid", (1.36, 0.96, 0.08), (0.5, 0.8, z + 0.65), "white", bevel=0.03, segments=1)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	h, t = [], []
	for side in (-1, 1):
		h.append(k.box("h", (0.62, 0.06, 0.95), (side * 1.78, yr + 0.0, 2.0), "trim", bevel=0.05, segments=1))
		t.append(k.box("t", (0.44, 0.06, 0.78), (side * 1.74, yr - 0.02, 2.0), "tail", bevel=0.04, segments=1))
		t.append(k.box("l", (0.7, 0.05, 0.2), (side * 1.45, yr - 0.02, 1.12), "tail"))
	join(h[1:], h[0], "Trim_TailHousings"); join(t[1:], t[0], "BrakeLight")
	k.box("Glass_Rear", (2.6, 0.04, 1.05), (0, yr + 0.0, 2.75), "glass", bevel=0.06, segments=1)
	k.box("Chrome_TailgateHandle", (0.5, 0.05, 0.08), (0, yr - 0.01, 2.08), "chrome")
	k.box("White_Plate", (0.9, 0.04, 0.3), (0, yr - 0.01, 1.5), "white")
	k.box("Trim_BumperRear", (4.3, 0.42, 0.42), (0, yr + 0.06, 0.62), "trim", bevel=0.12, segments=2)
	k.cyl("Chrome_Exhaust", 0.12, 0.4, (1.1, yr + 0.05, 0.38), "chrome", axis="Y", verts=10)


def build(k):
	k.shell(PROFILE, L, YF, REGIONS, region_mats={"seam": "trim", "pillar": "trim"}, corners=(1, 5),
		recess={"seam": 0.012}, cap_front=0.12, cap_rear=0.06, arch_x_in=X - W / 2 - 0.05, stations=12,
		arch_verts=24, cap_steps=(2, 2), extra_u=[d + o for d in DOOR for o in (-0.012, -0.003, 0.003, 0.012)] + [WS0, WS1, 0.245, 0.955],
		samples=[1, 1, 1, 1, 1, 1, 1, 1, 2, 1])
	front(k)
	sides(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body"})
	roof(k)
	rear(k)
	k.wheels(style="classic", caliper=False, dish=0.04, segs=12, tire_profile=0.4, lite=True)
