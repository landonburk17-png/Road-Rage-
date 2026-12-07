"""Drift: a 90s rear-drive drift coupe (Sideways, Afterburn): a low wedge nose with pop-up headlamps
raised, bolted overfenders in the accent colour, a deep front lip with a tow strap, bonnet vents, a
notchback cabin, side skirts, a tall GT wing on two stands, a black tail panel between the lamps and
one big exhaust can."""
import math
import numpy as np
import bpy
from kit import S, P, join, car_profile, mesh_object, select_only

PAINT, ACCENT = (245, 245, 245), (255, 60, 90)
L, YF = 8.7, 4.35
UF, UR = 0.172, 0.822
R, W, X = 0.76, 0.8, 2.36
WS0, WS1, RW0, RW1 = 0.4, 0.535, 0.645, 0.79
DOOR = (0.415, 0.67)

prof = car_profile(L, 2.56, UF, UR, R, R, belt=1.4, nose_z=1.02, hood_z=1.42, deck_z=1.55, tail_z=1.5,
	roof_z=2.42, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.22, roof_x=1.68, zb=0.32, nose_hw=2.42,
	tail_hw=2.5, waist=0.04, crown=0.1, hood_crown=0.04, fender_skin=0.1, xi_f=X - W / 2 - 0.08,
	xi_r=X - W / 2 - 0.08)

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.012 <= u <= RW0 - 0.004:
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.6 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	seam,
	("vent", 0.17, 0.26, 8.75, 9.55),
	("tailpanel", 0.975, 2.0, 4.2, 6.2),
	("skirt", 0.26, 0.74, 0.9, 2.0),
	("lip", -1.0, 0.03, 0.0, 2.6),
]
MATS = {"seam": "trim", "vent": "trim", "tailpanel": "trim", "skirt": "trim", "lip": "trim"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def flare(k, wh, side):
	"""A bolt-on overfender: a box section bent round the arch, out past the tyre."""
	r_in, r_out = wh["r"] + 0.08, wh["r"] + 0.24
	x_in, x_out = 2.4, 2.82
	verts, faces = [], []
	angles = np.linspace(math.radians(-8), math.radians(188), 16)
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
	ob = mesh_object("Accent_Flare", verts, faces, [k.M["accent"]])
	bolts = []
	for a in np.linspace(math.radians(15), math.radians(165), 4):
		r = (r_in + r_out) / 2
		bolts.append(k.cyl("bolt", 0.04, 0.04, (side * (x_out + 0.012), wh["y"] + r * math.cos(a), wh["zc"] + r * math.sin(a)), "chrome", axis="X", verts=8))
	return ob, bolts

def flares(k):
	bodies, bolts = [], []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			f, b = flare(k, wh, side)
			bodies.append(f); bolts += b
	join(bodies[1:], bodies[0], "Accent_Flares")
	join(bolts[1:], bolts[0], "Chrome_FlareBolts")

def front(k):
	yf = k.shell_info["front"][0][1]
	# pop-up headlamps, raised: a painted pod on each bonnet corner with the lamp in its face
	pods, lenses = [], []
	u = 0.085
	for side in (-1, 1):
		x = side * 1.55
		z = k.surface_z(u, abs(x))
		pods.append(k.box("pp", (0.92, 0.42, 0.26), (x, k.y_of(u), z + 0.08), "paint", rot=(math.radians(-8), 0, 0), bevel=0.05, segments=1))
		lenses.append(k.box("pl", (0.76, 0.04, 0.15), (x, k.y_of(u) + 0.22, z + 0.11), "head", rot=(math.radians(-8), 0, 0), bevel=0.02, segments=1))
	join(pods[1:], pods[0], "Body_PopUps"); join(lenses[1:], lenses[0], "Headlight")
	k.box("Trim_Intake", (2.6, 0.06, 0.3), (0, yf + 0.0, 0.62), "trim", bevel=0.05, segments=1)
	bl = [k.box("b", (0.42, 0.05, 0.12), (side * 1.85, yf - 0.03, 0.72), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")
	k.flat("Trim_Splitter", [(-2.6, YF - 0.45), (2.6, YF - 0.45), (2.45, YF + 0.2), (-2.45, YF + 0.2)], 0.24, 0.3, "trim")
	k.box("Accent_TowStrap", (0.12, 0.2, 0.32), (1.05, yf + 0.06, 0.5), "accent", rot=(math.radians(-20), 0, 0), bevel=0.02, segments=1)

def wing(k):
	wy, wz, span, chord = k.y_of(0.955), 2.5, 2.7, 0.78
	w = k.airfoil("Accent_Wing", span, chord, wy, wz, "accent", rise=0.1)
	plates = [k.box("p", (0.05, chord + 0.2, 0.52), (x, wy - 0.04, wz + 0.04), "accent", bevel=0.015, segments=1) for x in (-span - 0.02, span + 0.02)]
	join(plates, w)
	ups = []
	for x in (-1.15, 1.15):
		base = k.surface_z(k.u_of(wy + 0.05), abs(x)) - 0.06
		ups.append(k.box("u", (0.07, 0.3, wz - base), (x, wy + 0.05, (wz + base) / 2), "trim", bevel=0.02, segments=1))
	join(ups[1:], ups[0], "Trim_WingStands")

def rear(k):
	yr = k.shell_info["rear"][0][1]
	lamps = []
	for side in (-1, 1):
		lamps.append(k.box("t", (0.95, 0.05, 0.26), (side * 1.62, yr - 0.02, 1.2), "tail", bevel=0.02, segments=1))
		lamps.append(k.box("t2", (0.34, 0.05, 0.12), (side * 1.62, yr - 0.025, 0.96), "tail", bevel=0.015, segments=1))
	join(lamps[1:], lamps[0], "BrakeLight")
	k.box("Trim_Diffuser", (3.6, 0.5, 0.2), (0, YF - L + 0.06, 0.34), "trim", bevel=0.03, segments=1)
	k.lathe("Chrome_Tailpipe", [(0.0, 0.0), (0.0, 0.17), (0.04, 0.19), (0.42, 0.19), (0.42, 0.15), (0.06, 0.15), (0.06, 0.0)], 18, (1.2, yr + 0.02, 0.5), "chrome", axis="Y", side=-1, closed=True)

def mirrors(k):
	u = WS0 + 0.035
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def one(side):
		mb = k.pod("m", [u - 0.012, u + 0.014], lambda v: 0.19, lambda v: 0.14, lambda v: z7 + 0.18, "paint", ex=2.4, ring=14, x0=side * (x7 + 0.38))
		return join([k.box("stalk", (0.3, 0.05, 0.05), (side * (x7 + 0.13), y, z7 + 0.16), "trim")], mb)
	k.pair(one, "Body_Mirror_L", "Body_Mirror_R")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"seam": 0.012, "vent": 0.03, "tailpanel": 0.02},
		cap_front=0.1, cap_rear=0.1, arch_x_in=X - W / 2 - 0.05, stations=44,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)])
	k.split_shell({"trim": "Trim_Body"})
	k.wheels(style="sport", spokes=5, caliper=True, dish=0.06, segs=24)
	flares(k)
	front(k)
	wing(k)
	rear(k)
	mirrors(k)
