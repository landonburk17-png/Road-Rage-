"""SixWheel: a lifted six-wheel off-road pickup (Six Pack): a tall crew cab with a square nose, a big
dark grille with round lamps, a winch and a chrome bash plate, a snorkel up the windscreen pillar, a light
bar of lamp pods over the windscreen, black flares over all six wheels, an open bed with a roll cage and a
spare wheel, a stripe in the accent colour, and chunky off-road tyres on two rear axles."""
import math
import numpy as np
import bpy
from kit import S, P, join, car_profile, mesh_object

PAINT, ACCENT = (190, 170, 120), (40, 40, 44)
L, YF = 11.4, 5.7
R, W, X = 1.05, 0.95, 2.55
WHEEL_Y = (4.05, -2.25, -4.6)
CAB_L, BED_Y, BED_L = 6.65, -0.95, 4.75
UF = (YF - WHEEL_Y[0]) / CAB_L
WS0, WS1 = (YF - 2.5) / CAB_L, (YF - 1.9) / CAB_L
DOOR = (WS0 + 0.008, 0.745, 0.985)

CAB = car_profile(CAB_L, 2.7, UF, 0.95, R, R, belt=2.6, nose_z=2.42, hood_z=2.74, deck_z=3.98, tail_z=3.98,
	roof_z=4.02, ws0=WS0, ws1=WS1, rw0=0.97, rw1=1.0, sill_x=2.5, roof_x=2.36, zb=1.45, nose_hw=2.58,
	tail_hw=2.66, waist=0.0, crown=0.06, hood_crown=0.05, fender_skin=0.22, xs=0.97,
	xi_f=X - W / 2 - 0.08, xi_r=2.56, tail_roof=0.98, ws_shape=(0.35, 0.8), nose_round=0.04)
BED = {
	"hw": S(2.68), "zb": P([(0, 1.45), (1, 1.45)]), "zs": S(2.55), "xs": S(0.98), "xi": S(2.6), "zi": S(0.0),
	"x7": S(2.56), "z7": S(2.62), "x8": S(2.44), "z8": S(2.63), "z10": S(2.64),
}

def side_glass(u, s):
	if 7.1 <= s <= 7.8 and WS0 + 0.015 <= u <= 0.95:
		if 0.735 <= u <= 0.755:
			return "pillar"
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"

CAB_REGIONS = [("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10), side_glass, seam]

def setup_wheels(k):
	k.bp["wheels"] = [{"x": X, "y": y, "zc": R, "r": R, "w": W, "pair": True} for y in WHEEL_Y]

def flares(k):
	"""Black box-section flares bent round every arch."""
	out = []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			r_in, r_out, x_in, x_out = R + 0.1, R + 0.3, 2.5, 3.06
			verts, faces = [], []
			angles = np.linspace(math.radians(-2), math.radians(182), 14)
			for a in angles:
				c, s_ = math.cos(a), math.sin(a)
				for (r, x) in ((r_in, x_in), (r_out, x_in), (r_out, x_out), (r_in, x_out)):
					verts.append((side * x, wh["y"] + r * c, wh["zc"] + r * s_))
			n = len(angles)
			for i in range(n - 1):
				for j in range(4):
					a, b = i * 4 + j, i * 4 + (j + 1) % 4
					faces.append((a, b, b + 4, a + 4))
			faces.append((0, 1, 2, 3)); last = (n - 1) * 4
			faces.append((last + 3, last + 2, last + 1, last))
			out.append(mesh_object("f", verts, faces, [k.M["trim"]]))
	join(out[1:], out[0], "Trim_Flares")

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (3.1, 0.08, 0.72), (0, yf - 0.02, 2.0), "trim", bevel=0.03, segments=1)
	bars = [k.box("b", (0.07, 0.05, 0.62), (x, yf + 0.02, 2.0), "accent") for x in np.linspace(-1.2, 1.2, 7)]
	join(bars[1:], bars[0], "Accent_GrilleBars")
	rims, lenses = [], []
	for side in (-1, 1):
		x = side * 2.0
		rims.append(k.lathe("r", [(-0.06, 0.28), (0.04, 0.28), (0.06, 0.25), (0.06, 0.21), (-0.06, 0.21)], 14, (x, yf, 2.02), "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.22), (0.04, 0.17), (0.06, 0.0)], 14, (x, yf, 2.02), "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	k.box("Trim_Bumper", (5.6, 0.5, 0.4), (0, yf + 0.18, 1.5), "trim", bevel=0.05, segments=1)
	k.box("Trim_Winch", (1.3, 0.3, 0.3), (0, yf + 0.5, 1.5), "trim", bevel=0.05, segments=1)
	k.flat("Chrome_BashPlate", [(-1.9, yf - 1.1), (1.9, yf - 1.1), (1.6, yf + 0.2), (-1.6, yf + 0.2)], 1.18, 1.26, "chrome")
	hooks = [k.box("h", (0.14, 0.3, 0.2), (side * 1.5, yf + 0.5, 1.52), "accent", bevel=0.03, segments=1) for side in (-1, 1)]
	join(hooks[1:], hooks[0], "Accent_TowHooks")
	bl = [k.box("bl", (0.36, 0.05, 0.12), (side * 2.0, yf + 0.0, 1.66), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")

def cab_bits(k):
	u = WS1 + 0.01
	y = k.y_of(u)
	k.box("Trim_LightBar", (3.8, 0.34, 0.16), (0, y, 4.18), "trim", bevel=0.03, segments=1)
	pods = [k.box("p", (0.52, 0.08, 0.22), (x, y + 0.2, 4.2), "head", bevel=0.03, segments=1) for x in np.linspace(-1.5, 1.5, 6)]
	join(pods[1:], pods[0], "Headlight_RoofPods")
	ua = WS0 + 0.02
	xa = k.side_x(ua, 2.7) + 0.16
	k.tube("Trim_Snorkel", [(xa, k.y_of(ua) + 0.15, 2.0), (xa, k.y_of(ua), 2.7), (xa - 0.05, k.y_of(ua + 0.06), 3.85), (xa - 0.1, k.y_of(ua + 0.05), 4.05)], 0.14, "trim", segs=10)
	mirrors = []
	for side in (-1, 1):
		ym = k.y_of(WS0 + 0.03)
		mirrors.append(k.box("m", (0.12, 0.34, 0.5), (side * 3.05, ym, 3.15), "trim", bevel=0.03, segments=1))
		mirrors.append(k.box("a", (0.45, 0.06, 0.06), (side * 2.8, ym, 3.0), "trim"))
	join(mirrors[1:], mirrors[0], "Trim_Mirrors")
	k.box("Glass_Rear", (3.4, 0.04, 0.62), (0, YF - CAB_L - 0.02, 3.42), "glass", bevel=0.02, segments=1)
	hu = DOOR[1] - 0.025
	handles = [k.box("h", (0.05, 0.3, 0.07), (side * (k.side_x(hu, 2.9) + 0.01), k.y_of(hu), 2.9), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")

def bed_bits(k):
	ys, ye = BED_Y - 0.4, BED_Y - BED_L + 0.6
	cage = []
	for y in (ys, ye):
		cage.append(k.tube("h", [(-2.3, y, 2.6), (-2.3, y, 3.6), (-2.0, y, 3.9), (2.0, y, 3.9), (2.3, y, 3.6), (2.3, y, 2.6)], 0.1, "trim", segs=8))
	for side in (-1, 1):
		cage.append(k.tube("r", [(side * 2.15, ys, 3.86), (side * 2.15, ye, 3.86)], 0.09, "trim", segs=8))
	join(cage[1:], cage[0], "Trim_Cage")
	yb = (ys + ye) / 2
	k.lathe("Tire_Spare", [(-0.42, 0.62), (-0.48, 0.8), (-0.42, 1.0), (0.42, 1.0), (0.48, 0.8), (0.42, 0.62)], 18, (0, yb, 2.3), "tire", axis="Z", closed=True)
	k.lathe("Rim_Spare", [(-0.3, 0.0), (-0.3, 0.64), (0.34, 0.64), (0.36, 0.3), (0.36, 0.0)], 14, (0, yb, 2.3), "rim", axis="Z")
	yr = BED_Y - BED_L - 0.1
	tl = [k.box("t", (0.34, 0.05, 0.62), (side * 2.35, yr - 0.02, 2.2), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("Trim_RearBumper", (5.4, 0.45, 0.36), (0, yr - 0.15, 1.5), "trim", bevel=0.05, segments=1)
	k.box("Chrome_Hitch", (0.3, 0.5, 0.2), (0, yr - 0.45, 1.36), "chrome", bevel=0.03, segments=1)
	k.box("White_Plate", (0.9, 0.04, 0.3), (0, yr - 0.03, 1.95), "white", bevel=0.02, segments=1)

def build(k):
	setup_wheels(k)
	k.shell(CAB, CAB_L, YF, CAB_REGIONS, region_mats={"pillar": "trim", "seam": "trim"}, corners=(1, 5),
		recess={"seam": 0.014, "pillar": 0.008}, cap_front=0.1, cap_rear=0.06, arch_x_in=X - W / 2 - 0.05,
		stations=22, extra_u=[d + o for d in DOOR for o in (-0.003, 0.003)], samples=[2, 2, 2, 2, 2, 2, 2, 3, 2, 2])
	k.decal("Accent_Stripe", [[(0.02, 2.26), (0.99, 2.26), (0.99, 2.4), (0.02, 2.4)]], "accent", off=0.006)  # above the arches
	front(k)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(BED, BED_L, BED_Y, [("bed", 0.02, 0.975, 7.35, 10)], region_mats={"bed": "trim"}, corners=(1, 5),
		recess={"bed": 0.85}, cap_front=0.02, cap_rear=0.08, arch_x_in=X - W / 2 - 0.05, stations=16,
		samples=[2, 2, 2, 2, 2, 2, 2, 3, 2, 2])
	k.decal("Accent_BedStripe", [[(0.02, 2.26), (0.98, 2.26), (0.98, 2.4), (0.02, 2.4)]], "accent", off=0.006)
	k.split_shell({"paint": "Body_Bed", "trim": "Trim_BedLiner"})
	k.wheels(style="offroad", spokes=6, caliper=False, segs=18, tire_profile=0.42)
	flares(k)
	bed_bits(k)
