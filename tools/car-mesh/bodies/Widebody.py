"""Widebody: a tuner coupe with bolt-on box flares (Neon Ghost, Overboost): riveted overfenders on all four
wheels, a deep splitter and a big intake, a roof scoop, pumped rear haunches, a giant wing on tall
uprights, side skirts, a finned diffuser and twin big-bore pipes."""
import math
import numpy as np
from kit import S, P, join, car_profile, mesh_object

PAINT, ACCENT = (240, 244, 255), (0, 230, 255)
L, YF = 8.8, 4.4
UF, UR = 0.159, 0.835
RF, RR, WF, WR = 0.78, 0.82, 0.95, 1.05
XF, XR = 2.42, 2.4
WS0, WS1, RW0, RW1 = 0.42, 0.57, 0.625, 0.79
DOOR = (0.432, 0.69)

prof = car_profile(L, 2.72, UF, UR, RF, RR, belt=1.42, nose_z=1.2, hood_z=1.56, deck_z=1.6, tail_z=1.56,
	roof_z=2.42, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.3, roof_x=1.72, zb=0.32, nose_hw=2.55,
	tail_hw=2.62, waist=0.04, crown=0.1, hood_crown=0.05, fender_skin=0.1, xi_f=XF - WF / 2 - 0.08,
	xi_r=XR - WR / 2 - 0.08)

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.012 <= u <= 0.76 - 0.1 * (s - 7.08) / 0.68:
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.6 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	seam,
	("head", 0.012, 0.05, 4.9, 6.1),
	("housing", 0.0, 0.065, 4.45, 6.45),
	("tail", 0.972, 2.0, 4.7, 5.8),
	("vent", 0.15, 0.24, 8.9, 9.6),
	("stripe", -1.0, WS0 - 0.01, 9.55, 10),
	("skirt", 0.27, 0.73, 1.0, 2.0),
]
MATS = {"seam": "trim", "housing": "trim", "vent": "trim", "stripe": "accent", "skirt": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": XF, "y": YF - UF * L, "zc": RF, "r": RF, "w": WF, "pair": True},
		{"x": XR, "y": YF - UR * L, "zc": RR, "r": RR, "w": WR, "pair": True},
	]

def flare(k, wh, side):
	"""A bolt-on overfender: a box section bent round the wheel arch, out past the tyre."""
	r_in, r_out = wh["r"] + 0.1, wh["r"] + 0.32
	x_in, x_out = 2.5, 2.99
	verts, faces = [], []
	angles = np.linspace(math.radians(-12), math.radians(192), 26)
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
	ob = mesh_object("Body_Flare", verts, faces, [k.M["paint"]])
	from kit import select_only
	import bpy
	select_only(ob)
	bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
	bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
	bolts = []
	for a in np.linspace(math.radians(10), math.radians(170), 5):
		r = (r_in + r_out) / 2
		bolts.append(k.cyl("bolt", 0.045, 0.04, (side * (x_out + 0.012), wh["y"] + r * math.cos(a), wh["zc"] + r * math.sin(a)), "chrome", axis="X", verts=8))
	return ob, bolts

def flares(k):
	bodies, bolts = [], []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			f, b = flare(k, wh, side)
			bodies.append(f); bolts += b
	join(bodies[1:], bodies[0], "Body_Flares")
	join(bolts[1:], bolts[0], "Chrome_FlareBolts")

def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Intake", (3.3, 0.06, 0.34), (0, yf + 0.0, 0.62), "trim", bevel=0.05)
	k.box("Chrome_IntakeMesh", (3.1, 0.03, 0.05), (0, yf + 0.035, 0.62), "chrome")
	k.flat("Trim_Splitter", [(-2.85, YF - 0.5), (2.85, YF - 0.5), (2.7, YF + 0.22), (-2.7, YF + 0.22)], 0.25, 0.31, "trim")

def scoop(k):
	z10 = prof["z10"]
	ease = lambda t: 0.5 - 0.5 * math.cos(math.pi * min(max(t, 0), 1))
	us = np.linspace(WS1 - 0.01, WS1 + 0.085, 10)
	k.pod("Body_Scoop", us, lambda u: 0.42 - 0.1 * ease((u - us[0]) / 0.095), lambda u: 0.2 - 0.12 * ease((u - us[0] - 0.03) / 0.065) + 0.1,
		lambda u: z10(u) - 0.1, "paint", ex=3.0)
	k.pod("Trim_ScoopMouth", [WS1 - 0.0115, WS1 - 0.006], lambda u: 0.34, lambda u: 0.11, lambda u: z10(WS1) + 0.0, "trim", ex=3.0)

def wing(k):
	wy, wz, span, chord = k.y_of(0.95), 2.55, 3.0, 0.9
	w = k.airfoil("Trim_Wing", span, chord, wy, wz, "trim", rise=0.12)
	fl = k.airfoil("Accent_WingFlap", span, 0.36, wy - chord * 0.42, wz + 0.16, "accent", rise=0.1)
	plates = [k.box("p", (0.05, chord + 0.3, 0.7), (x, wy - 0.05, wz + 0.06), "accent", bevel=0.015) for x in (-span - 0.02, span + 0.02)]
	join(plates, fl)
	ups = []
	for x in (-1.3, 1.3):
		base = k.surface_z(k.u_of(wy + 0.05), abs(x)) - 0.06
		ups.append(k.box("u", (0.08, 0.36, wz - base), (x, wy + 0.05, (wz + base) / 2), "trim", bevel=0.02))
	join(ups, w)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	df = k.box("Trim_Diffuser", (4.6, 0.6, 0.24), (0, YF - L + 0.08, 0.34), "trim", bevel=0.03)
	join([k.box("fin", (0.05, 0.66, 0.34), (x, YF - L + 0.03, 0.38), "trim") for x in (-1.2, -0.4, 0.4, 1.2)], df)
	pipes = [k.cyl("p", 0.2, 0.36, (x, yr - 0.08, 0.58), "chrome", axis="Y", verts=20, bevel=0.03) for x in (-0.3, 0.3)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")
	k.box("BrakeLight_Bar", (3.2, 0.05, 0.07), (0, yr - 0.015, 1.3), "tail", bevel=0.015)

def mirrors(k):
	u = WS0 + 0.035
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def one(side):
		mb = k.pod("m", [u - 0.012, u + 0.014], lambda v: 0.2, lambda v: 0.15, lambda v: z7 + 0.2, "accent", ex=2.4, x0=side * (x7 + 0.42))
		return join([k.box("stalk", (0.34, 0.05, 0.05), (side * (x7 + 0.14), y, z7 + 0.17), "trim")], mb)
	k.pair(one, "Accent_Mirror_L", "Accent_Mirror_R")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"housing": 0.03, "head": 0.02, "seam": 0.012, "vent": 0.03},
		cap_front=0.1, cap_rear=0.1, arch_x_in=1.9, stations=68,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)])
	k.split_shell({"accent": "Accent_Body", "trim": "Trim_Body"})
	k.wheels(style="sport", spokes=5, caliper=True, dish=0.08)
	flares(k)
	front(k)
	scoop(k)
	wing(k)
	rear(k)
	mirrors(k)
