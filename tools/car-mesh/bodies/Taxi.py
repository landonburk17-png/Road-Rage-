"""Taxi: a full-size four-door cab (Night Cab, Gold Rush): a tall flat nose with an egg-crate grille and
quad lamps in chrome bezels, slab sides with a black rub strip and a chrome window line, an upright
glasshouse with blacked-out B-pillars, a proper boot with a chrome strip between tall tail lamps, steel
wheels with small hubcaps, and the cab's props: the roof sign with TAXI on both faces and a checker band.

It is also the traffic's sedan (TrafficBodies), so it stays light, and the props are named `_Prop_`:
traffic cars leave those parts off (CarBody.build's `props = false`) and stay plain sedans."""
import math
import numpy as np
import bpy
from kit import join, car_profile, mesh_object, select_only

PAINT, ACCENT = (255, 198, 33), (32, 34, 45)
L, YF = 8.7, 4.35
UF, UR = 0.1724, 0.8218
R, W, X = 0.76, 0.7, 2.13
WS0, WS1, RW0, RW1 = 0.362, 0.48, 0.66, 0.772
DOOR = (0.352, 0.544, 0.712)

prof = car_profile(L, 2.5, UF, UR, R, R, belt=1.56, nose_z=1.46, hood_z=1.62, deck_z=1.62, tail_z=1.54,
	roof_z=2.8, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.28, roof_x=1.98, zb=0.42, nose_hw=2.4,
	tail_hw=2.42, waist=0.03, crown=0.08, hood_crown=0.03, fender_skin=0.15, xs=0.96,
	xi_f=X - W / 2 - 0.08, xi_r=X - W / 2 - 0.08, ws_shape=(0.4, 0.82), rw_shape=(0.3, 0.7))

def c_pillar(s):
	"""The side glass's rear edge leans back with the rear window (a sedan's C-pillar)."""
	return 0.738 - (0.738 - (RW0 - 0.012)) * (s - 7.08) / 0.68

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.014 <= u <= c_pillar(s):
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.95 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	("bpillar", DOOR[1] - 0.008, DOOR[1] + 0.008, 6.95, 7.9),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	("chromeline", WS0 + 0.004, 0.735, 6.84, 6.99),
	seam,
]
MATS = {"bpillar": "trim", "seam": "trim", "chromeline": "chrome"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

# ------------------------------------------------------------------ helpers
def side_strip(k, name, u0, u1, z0, z1, mat, off=0.006, depth=0.02, n=2, sides=(-1, 1)):
	"""A closed strip laid on the body side between u0..u1 and z0..z1, following its curve (rub strips,
	checker squares). Its back face sits just inside the skin, its front `off + depth` outside it."""
	verts, faces = [], []
	for side in sides:
		base = len(verts)
		us = np.linspace(u0, u1, n)
		for u in us:
			y = k.y_of(u)
			for z, out in ((z0, -0.01), (z0, off + depth), (z1, off + depth), (z1, -0.01)):
				x = k.side_x(u, z) + out
				verts.append((side * x, y, z))
		for i in range(n - 1):
			for j in range(4):
				a, b = base + i * 4 + j, base + i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((base, base + 1, base + 2, base + 3))
		last = base + (n - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
	ob = mesh_object(name, verts, faces, [k.M[mat]])
	select_only(ob)
	bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
	bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
	return ob

def prisms(k, name, polys, origin, e1, e2, normal, thick, mat):
	"""2-D outlines (a along e1, b along e2) raised `thick` along `normal` from a face at `origin`
	(letters on the roof sign). Each outline becomes its own little solid."""
	o, e1, e2, nrm = (np.array(v, dtype=float) for v in (origin, e1, e2, normal))
	verts, faces = [], []
	for poly in polys:
		base = len(verts)
		m = len(poly)
		for lift in (-0.004, thick):
			for (a, b) in poly:
				verts.append(tuple(o + a * e1 + b * e2 + lift * nrm))
		for i in range(m):
			j = (i + 1) % m
			faces.append((base + i, base + j, base + m + j, base + m + i))
		faces.append(tuple(base + i for i in range(m - 1, -1, -1)))
		faces.append(tuple(base + m + i for i in range(m)))
	ob = mesh_object(name, verts, faces, [k.M[mat]])
	select_only(ob)
	bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
	bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
	return ob

def letters(text, w=0.19, h=0.24, t=0.05, gap=0.07):
	"""Block capitals as outlines, centred on (0, 0). Only the letters the sign needs."""
	glyphs = {
		"T": [[(0, h - t), (w, h - t), (w, h), (0, h)], [(w / 2 - t / 2, 0), (w / 2 + t / 2, 0), (w / 2 + t / 2, h - t), (w / 2 - t / 2, h - t)]],
		"A": [[(0, 0), (t * 1.1, 0), (w / 2 + t * 0.45, h), (w / 2 - t * 0.45, h)],
			[(w - t * 1.1, 0), (w, 0), (w / 2 + t * 0.45, h), (w / 2 - t * 0.45, h)],
			[(w * 0.24, h * 0.28), (w * 0.76, h * 0.28), (w * 0.68, h * 0.28 + t * 0.85), (w * 0.32, h * 0.28 + t * 0.85)]],
		"X": [[(0, 0), (t * 1.1, 0), (w, h), (w - t * 1.1, h)], [(w - t * 1.1, 0), (w, 0), (t * 1.1, h), (0, h)]],
		"I": [[(w / 2 - t / 2, 0), (w / 2 + t / 2, 0), (w / 2 + t / 2, h), (w / 2 - t / 2, h)]],
	}
	total = len(text) * w + (len(text) - 1) * gap
	out = []
	for i, ch in enumerate(text):
		x0 = -total / 2 + i * (w + gap)
		for poly in glyphs[ch]:
			out.append([(x0 + a, b - h / 2) for (a, b) in poly])
	return out

# ------------------------------------------------------------------ parts
def front(k):
	yf = k.shell_info["front"][0][1]
	# egg-crate grille in a chrome surround
	gz, gw, gh = 1.06, 1.86, 0.44
	k.box("Trim_Grille", (gw, 0.08, gh), (0, yf - 0.01, gz), "trim", bevel=0.03, segments=1)
	sur = [k.box("s", (gw + 0.12, 0.08, 0.06), (0, yf + 0.02, gz + z), "chrome", bevel=0.02, segments=1) for z in (-gh / 2, gh / 2)]
	sur += [k.box("s", (0.06, 0.08, gh + 0.06), (x, yf + 0.02, gz), "chrome", bevel=0.02, segments=1) for x in (-gw / 2 - 0.03, gw / 2 + 0.03)]
	bars = [k.box("b", (gw - 0.04, 0.04, 0.03), (0, yf + 0.03, gz - gh / 2 + gh * f), "chrome") for f in (0.3, 0.55, 0.8)]
	bars += [k.box("v", (0.03, 0.04, gh - 0.04), (x, yf + 0.03, gz), "chrome") for x in np.linspace(-gw / 2 + 0.25, gw / 2 - 0.25, 6)]
	join(sur + bars[1:], bars[0], "Chrome_Grille")
	# quad lamps: two square lenses a side in one chrome bezel
	bez, lens = [], []
	for side in (-1, 1):
		cx = side * 1.47
		bez.append(k.box("bz", (0.94, 0.07, 0.4), (cx, yf + 0.0, gz + 0.02), "chrome", bevel=0.03, segments=1))
		for dx in (-0.22, 0.22):
			lens.append(k.box("l", (0.36, 0.05, 0.3), (cx + dx, yf + 0.04, gz + 0.02), "head", bevel=0.03, segments=1))
	join(bez[1:], bez[0], "Chrome_LampBezels"); join(lens[1:], lens[0], "Headlight")
	# blinkers wrapping round the nose corners
	bl = []
	for side in (-1, 1):
		bl.append(k.box("bf", (0.3, 0.05, 0.22), (side * 2.1, yf - 0.03, gz + 0.02), "amber", bevel=0.02, segments=1))
		u = 0.02
		bl.append(k.box("bs", (0.04, 0.34, 0.16), (side * (k.side_x(u, gz) + 0.005), k.y_of(u), gz + 0.02), "amber", bevel=0.015, segments=1))
	join(bl[1:], bl[0], "Blinker_Front")
	# bumper rub strip, round the corners
	k.pod("Trim_BumperFront", [-0.012, -0.004, 0.02, 0.045], lambda u: k.side_x(max(u, 0.0), 0.62) + 0.035, lambda u: 0.13, lambda u: 0.555, "trim", ex=4.0, ring=16)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	# tall tail lamps at the corners, wrapping onto the sides
	tl = []
	for side in (-1, 1):
		tl.append(k.box("t", (0.62, 0.05, 0.5), (side * 1.88, yr - 0.02, 1.18), "tail", bevel=0.03, segments=1))
		u = 0.985
		tl.append(k.box("ts", (0.04, 0.3, 0.42), (side * (k.side_x(u, 1.18) + 0.005), k.y_of(u), 1.18), "tail", bevel=0.015, segments=1))
	join(tl[1:], tl[0], "BrakeLight")
	rv = [k.box("r", (0.2, 0.05, 0.12), (side * 1.88, yr - 0.04, 0.99), "white", bevel=0.02, segments=1) for side in (-1, 1)]
	join(rv[1:], rv[0], "White_Reverse")
	k.box("Chrome_TrunkStrip", (2.9, 0.05, 0.07), (0, yr - 0.015, 1.36), "chrome", bevel=0.02, segments=1)
	k.box("White_Plate", (0.95, 0.04, 0.32), (0, yr - 0.02, 0.98), "white", bevel=0.02, segments=1)
	k.pod("Trim_BumperRear", [0.955, 0.98, 1.004, 1.012], lambda u: k.side_x(min(u, 1.0), 0.62) + 0.035, lambda u: 0.13, lambda u: 0.555, "trim", ex=4.0, ring=16)
	k.lathe("Chrome_Tailpipe", [(0.0, 0.0), (0.0, 0.08), (0.02, 0.09), (0.3, 0.09), (0.3, 0.065), (0.03, 0.065), (0.03, 0.0)], 12, (-1.35, yr + 0.05, 0.42), "chrome", axis="Y", side=-1, closed=True)

def sides(k):
	# black rub strips along both doors
	side_strip(k, "Trim_RubStrips", 0.29, 0.715, 0.9, 1.0, "trim", off=0.004, depth=0.03, n=10)
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def mirror(side):
		mb = k.pod("m", [u - 0.012, u + 0.016], lambda v: 0.2, lambda v: 0.17, lambda v: z7 + 0.12, "trim", ex=2.6, ring=12, x0=side * (x7 + 0.36))
		return join([k.box("stalk", (0.26, 0.06, 0.05), (side * (x7 + 0.12), y, z7 + 0.17), "trim")], mb)
	k.pair(mirror, "Trim_Mirror_L", "Trim_Mirror_R")
	hz = 1.27
	handles = []
	for d in (DOOR[1] - 0.035, DOOR[2] - 0.035):
		for side in (-1, 1):
			handles.append(k.box("h", (0.05, 0.28, 0.06), (side * (k.side_x(d, hz) + 0.01), k.y_of(d), hz), "chrome", bevel=0.02, segments=1))
	join(handles[1:], handles[0], "Chrome_Handles")

def checkers(k):
	"""Two staggered rows of squares in the accent colour under the window line: the paint shows
	between them, so a yellow cab gets black-and-yellow checks."""
	u0, u1, sq = 0.3, 0.712, 0.135
	n = int((u1 - u0) * L / sq)
	du = (u1 - u0) / n
	z_top = 1.43
	squares = []
	for row in range(2):
		for i in range(n):
			if (i + row) % 2:
				continue
			squares.append(side_strip(k, "c", u0 + i * du, u0 + (i + 1) * du, z_top - (row + 1) * sq, z_top - row * sq, "accent", off=0.003, depth=0.008))
	join(squares[1:], squares[0], "Accent_Prop_Checker")

def roof_sign(k):
	u = 0.57
	y = k.y_of(u)
	z0 = prof["z10"](u) - 0.01
	k.box("Trim_Prop_SignBase", (1.78, 0.56, 0.08), (0, y, z0 + 0.03), "trim", bevel=0.025, segments=1)
	# the sign: a trapezoid prism, its faces leaning back, lit in the glow colour
	bw, tw, bd, td, h = 1.62, 1.5, 0.44, 0.3, 0.38
	zb, zt = z0 + 0.07, z0 + 0.07 + h
	verts = []
	for (hw, hd, z) in ((bw / 2, bd / 2, zb), (tw / 2, td / 2, zt)):
		verts += [(-hw, y - hd, z), (hw, y - hd, z), (hw, y + hd, z), (-hw, y + hd, z)]
	faces = [(0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
	sign = mesh_object("Glow_Prop_TaxiSign", verts, faces, [k.M["glow"]])
	bev = sign.modifiers.new("bev", "BEVEL"); bev.width = 0.03; bev.segments = 1; bev.limit_method = "NONE"
	select_only(sign); bpy.ops.object.modifier_apply(modifier="bev")
	bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
	bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
	# TAXI on the front and the back face, each reading the right way round for someone facing it
	lean = math.atan2((bd - td) / 2, h)
	zc = (zb + zt) / 2
	parts = []
	for face in (1, -1):
		normal = (0, face * math.cos(lean), math.sin(lean))
		up = (0, -face * math.sin(lean), math.cos(lean))
		right = (-face, 0, 0)  # facing the nose (+Y) the viewer's right is -X
		centre = (0, y + face * (bd + td) / 4, zc)
		parts.append(prisms(k, "t", letters("TAXI"), centre, right, up, normal, 0.014, "trim"))
	join(parts[1:], parts[0], "Trim_Prop_SignText")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"seam": 0.012, "bpillar": 0.006},
		cap_front=0.08, cap_rear=0.08, arch_x_in=X - W / 2 - 0.05, stations=28,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)], samples=[2, 2, 3, 2, 2, 2, 2, 3, 2, 3])
	k.split_shell({"chrome": "Chrome_WindowLine"})
	k.wheels(style="steel", caliper=False, dish=0.05, segs=18, tire_profile=0.34)
	front(k)
	rear(k)
	sides(k)
	checkers(k)
	roof_sign(k)
