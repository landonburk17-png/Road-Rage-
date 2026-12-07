"""Roadster: a 1950s British two-seater (Sunday Best, Launch Day): flowing front fenders with round
headlamps, a long bonnet with a centre stripe, an oval grille with chrome slats, an open cockpit with
two leather seats behind a chrome-framed windscreen, rounded haunches, small round tail lamps, blade
bumpers, a door roundel and wire wheels with knock-off spinners."""
import math
import numpy as np
import bpy
from kit import S, P, join, select_only

PAINT, ACCENT = (20, 90, 60), (240, 230, 200)
L, YF = 8.6, 4.3
UF, UR = 0.186, 0.814
R, W, X = 0.74, 0.62, 2.3
WS = 0.43                     # windscreen base
CK0, CK1 = 0.445, 0.69        # cockpit opening

prof = {
	"hw": S([(0, 2.0), (0.04, 2.3), (0.1, 2.52), (UF, 2.62), (0.3, 2.52), (0.42, 2.36), (0.55, 2.33), (0.68, 2.45), (UR, 2.62), (0.92, 2.52), (1.0, 2.2)]),
	"zb": S([(0, 0.52), (0.08, 0.42), (0.5, 0.38), (0.92, 0.42), (1.0, 0.54)]),
	"zs": P([(0, 0.96), (0.05, 1.3), (0.11, 1.57), (UF, 1.68), (0.26, 1.6), (0.34, 1.42), (0.42, 1.29), (0.47, 1.25), (0.6, 1.25), (0.69, 1.36), (0.75, 1.55), (UR, 1.64), (0.88, 1.56), (0.95, 1.34), (1.0, 1.06)]),
	"xs": S(0.93),
	"k3": S(0.5),
	"zi": S([(0, 0.06), (UF, 0.12), (0.35, 0.05), (0.5, 0.02), (0.7, 0.05), (UR, 0.12), (1.0, 0.06)]),
	"xi": S([(0, 1.5), (0.1, 1.75), (UF, 1.88), (0.3, 1.98), (0.42, 2.08), (0.55, 2.1), (0.7, 2.02), (UR, 1.9), (0.95, 1.75), (1.0, 1.55)]),
	"x7": S([(0, 1.25), (UF, 1.45), (0.36, 1.66), (0.45, 1.95), (0.6, 1.97), (0.72, 1.8), (UR, 1.55), (1.0, 1.35)]),
	"z7": P([(0, 0.97), (0.1, 1.16), (UF, 1.26), (0.3, 1.3), (0.4, 1.3), (0.45, 1.23), (0.6, 1.23), (0.7, 1.3), (UR, 1.33), (0.9, 1.28), (1.0, 1.07)]),
	"x8": S([(0, 0.7), (0.3, 0.9), (0.45, 1.3), (0.65, 1.3), (0.8, 0.95), (1.0, 0.8)]),
	"z8": P([(0, 0.99), (0.1, 1.2), (UF, 1.32), (0.3, 1.37), (0.4, 1.37), (0.45, 1.26), (0.6, 1.26), (0.72, 1.36), (UR, 1.38), (0.9, 1.33), (1.0, 1.09)]),
	"z10": P([(0, 1.01), (0.1, 1.25), (UF, 1.38), (0.3, 1.43), (0.4, 1.43), (0.45, 1.28), (0.6, 1.28), (0.72, 1.4), (UR, 1.42), (0.9, 1.37), (1.0, 1.11)]),
}

REGIONS = [
	("cockpit", CK0, CK1, 7.3, 10),
	("stripe", 0.02, WS - 0.01, 9.45, 10),
	("stripe", CK1 + 0.02, 0.985, 9.45, 10),
]
MATS = {"cockpit": "trim", "stripe": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": X, "y": YF - UF * L, "zc": R, "r": R, "w": W, "pair": True},
		{"x": X, "y": YF - UR * L, "zc": R, "r": R, "w": W, "pair": True},
	]

def oval(ob, sx, sz):
	ob.scale = (sx, 1, sz)
	select_only(ob)
	bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
	return ob

def front(k):
	yf = k.shell_info["front"][0][1]
	# oval mouth with vertical chrome slats and a chrome surround
	c = (0, yf + 0.0, 0.78)
	mouth = oval(k.cyl("Trim_GrilleMouth", 0.5, 0.06, (0, 0, 0), "trim", axis="Y", verts=28), 1.45, 0.62)
	mouth.location = (0, yf + 0.02, 0.78)
	sur = oval(k.lathe("Chrome_GrilleSurround", [(0.0, 0.47), (0.06, 0.5), (0.1, 0.53), (0.04, 0.56)], 28, (0, 0, 0), "chrome", axis="Y", closed=True), 1.45, 0.62)
	sur.location = (0, yf + 0.0, 0.78)
	slats = [k.box("s", (0.04, 0.05, 0.5 * math.sqrt(max(0.0, 1 - (xx / 0.7) ** 2)) * 0.62 * 2 * 0.9), (xx, yf + 0.05, 0.78), "chrome") for xx in np.linspace(-0.56, 0.56, 9)]
	join(slats[1:], slats[0], "Chrome_Grille")
	# round headlamps in the fender fronts
	rims, lenses = [], []
	u = 0.045
	for side in (-1, 1):
		x = side * 1.86
		y = k.y_of(u) + 0.02
		cz = 1.1
		rims.append(k.lathe("hr", [(-0.06, 0.25), (0.04, 0.25), (0.08, 0.22), (0.08, 0.19), (-0.06, 0.19)], 16, (x, y, cz), "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("hl", [(0.0, 0.0), (0.0, 0.2), (0.05, 0.15), (0.07, 0.0)], 18, (x, y, cz), "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	# blade bumper with two overriders
	k.pod("Chrome_BumperFront", [-0.03, -0.012, 0.004], lambda u: 1.95, lambda u: 0.11, lambda u: 0.56, "chrome", ex=3.0, ring=16)
	ov = [k.box("o", (0.12, 0.16, 0.34), (side * 0.85, yf + 0.13, 0.62), "chrome", bevel=0.04) for side in (-1, 1)]
	join(ov[1:], ov[0], "Chrome_Overriders")
	# amber sidelights under the lamps
	bl = [k.sphere("b", 0.07, (side * 1.6, yf - 0.02, 0.86), "amber", scale=(1.3, 0.6, 1), segs=12, rings=6) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")

def rear(k):
	yr = k.shell_info["rear"][0][1]
	lamps = []
	for side in (-1, 1):
		lamps.append(k.lathe("tl", [(0.0, 0.0), (0.0, 0.14), (0.05, 0.11), (0.07, 0.0)], 16, (side * 1.62, yr - 0.02, 0.98), "tail", axis="Y", side=-1))
	join(lamps[1:], lamps[0], "BrakeLight")
	k.pod("Chrome_BumperRear", [0.996, 1.012, 1.03], lambda u: 1.95, lambda u: 0.11, lambda u: 0.6, "chrome", ex=3.0, ring=16)
	k.cyl("Chrome_Tailpipe", 0.075, 0.42, (1.25, yr - 0.08, 0.5), "chrome", axis="Y", verts=14)

def cockpit(k):
	z0 = 0.86  # cockpit floor after the recess
	# chrome-framed windscreen, raked back
	y = k.y_of(WS)
	zb = prof["z10"](WS) - 0.02
	tilt = math.radians(24)
	h = 0.52
	cy, cz = y - math.sin(tilt) * h / 2, zb + math.cos(tilt) * h / 2
	k.box("Glass", (3.2, 0.03, h), (0, cy, cz), "glass", rot=(-tilt, 0, 0))
	frame = [k.box("f", (3.34, 0.06, 0.06), (0, y - math.sin(tilt) * h, zb + math.cos(tilt) * h), "chrome", rot=(-tilt, 0, 0), bevel=0.02)]
	for side in (-1, 1):
		frame.append(k.box("p", (0.07, 0.07, h + 0.04), (side * 1.64, cy, cz), "chrome", rot=(-tilt, 0, 0), bevel=0.02))
	join(frame[1:], frame[0], "Chrome_Windscreen")
	# seats: cushion + raked back, leather
	seats = []
	for side in (-1, 1):
		x = side * 0.68
		yc = k.y_of(0.6)
		seats.append(k.box("c", (0.9, 0.95, 0.22), (x, yc, z0 + 0.12), "seat", bevel=0.08, segments=1))
		seats.append(k.box("b", (0.9, 0.2, 0.9), (x, yc - 0.52, z0 + 0.55), "seat", rot=(math.radians(-14), 0, 0), bevel=0.08, segments=1))
	join(seats[1:], seats[0], "Seats")
	# dash and steering wheel (left-hand drive: the driver sits on the car's left, -X)
	k.box("Trim_Dash", (3.0, 0.25, 0.3), (0, k.y_of(CK0) - 0.1, 1.1), "trim", bevel=0.05)
	wheel = k.lathe("Trim_Steering", [(0.0, 0.3), (0.035, 0.33), (0.0, 0.36), (-0.035, 0.33)], 20, (0, 0, 0), "trim", axis="Y", closed=True)
	wheel.rotation_euler = (math.radians(-30), 0, 0)
	wheel.location = (-0.68, k.y_of(CK0) - 0.42, 1.28)
	select_only(wheel); bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)

def side_bits(k):
	k.decal_side("White_Roundel", 0.56, 0.86, 0.34, 0.34, "white", segs=28, rings=3)
	# bullet mirrors on the scuttle
	u = WS - 0.035
	def one(side):
		x = side * 1.92
		z = prof["zs"](u) + 0.16
		m = k.lathe("m", [(0.0, 0.0), (0.0, 0.09), (0.12, 0.08), (0.2, 0.0)], 14, (x, k.y_of(u), z), "chrome", axis="Y", side=-1)
		return join([k.box("st", (0.04, 0.04, 0.16), (x, k.y_of(u), z - 0.1), "chrome")], m)
	k.pair(one, "Chrome_Mirror_L", "Chrome_Mirror_R")

def spinners(k):
	parts = []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			x = side * (wh["x"] + wh["w"] / 2 + 0.05)
			for a in (0.0, math.pi / 2):
				parts.append(k.box("sp", (0.05, 0.36, 0.06), (x, wh["y"], wh["zc"]), "chrome", rot=(a, 0, 0), bevel=0.015, segments=1))
	join(parts[1:], parts[0], "Chrome_Spinners")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, recess={"cockpit": 0.42}, corners=(1, 5),
		cap_front=0.12, cap_rear=0.12, arch_x_in=X - W / 2 - 0.05, stations=42,
		extra_u=[CK0, CK1, WS])
	k.split_shell({"accent": "Accent_Stripe", "trim": "Interior"})
	k.wheels(style="multi", spokes=10, caliper=False, segs=22, tire_profile=0.3)
	front(k)
	rear(k)
	cockpit(k)
	side_bits(k)
	spinners(k)
