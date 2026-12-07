"""Super: an 80s-style mid-engine wedge (Apex R, Sun King): one straight line from the low nose up the
raked windscreen, fender humps over the front wheels, tall haunches with side scoops, a louvred engine
cover, a wide wing on two struts and a full-width tail light bar with quad pipes."""
import math
import numpy as np
from kit import S, P, join

PAINT, ACCENT = (255, 72, 30), (40, 220, 255)
L, YF = 9.0, 4.5
UF, UR = 0.183, 0.817            # axles
RF, RR, WF, WR = 0.72, 0.8, 0.78, 1.0
XF, XR = 2.52, 2.47

prof = {
	"hw": S([(0, 2.5), (0.04, 2.74), (0.12, 2.89), (UF, 2.93), (0.28, 2.89), (0.42, 2.85), (0.6, 2.91), (UR, 2.97), (0.93, 2.93), (1.0, 2.84)]),
	"zb": S([(0, 0.34), (0.06, 0.32), (0.5, 0.30), (0.94, 0.33), (1.0, 0.40)]),
	"zs": P([(0, 0.68), (0.06, 1.08), (0.12, 1.5), (UF, 1.68), (0.26, 1.54), (0.34, 1.43), (0.44, 1.45), (0.56, 1.62), (0.70, 1.79), (UR, 1.86), (0.92, 1.78), (1.0, 1.64)]),
	"xs": S([(0, 0.93), (0.1, 0.965), (0.5, 0.97), (1.0, 0.965)]),
	"k3": S(0.62),
	"zi": S([(0, 0.04), (UF, 0.03), (0.3, 0.04)]),
	"xi": S([(0, 1.9), (0.1, 2.0), (UF, 2.04), (0.26, 2.2), (0.32, 2.4), (0.45, 2.45), (0.6, 2.38), (UR, 2.34), (1.0, 2.15)]),
	"x7": S([(0, 1.6), (UF, 1.74), (0.26, 1.92), (0.4, 2.05), (0.55, 1.98), (0.7, 1.74), (UR, 1.62), (1.0, 1.52)]),
	"z7": P([(0, 0.69), (UF, 1.27), (0.26, 1.37), (0.32, 1.40), (0.45, 1.43), (0.6, 1.53), (UR, 1.65), (1.0, 1.56)]),
	"x8": S([(0, 1.1), (0.26, 1.2), (0.42, 1.45), (0.5, 1.42), (0.62, 1.2), (0.8, 1.05), (1.0, 1.0)]),
	"z8": P([(0, 0.69), (UF, 1.24), (0.26, 1.33), (0.32, 1.66), (0.375, 1.97), (0.42, 2.13), (0.46, 2.16), (0.505, 2.15), (0.6, 1.96), (0.7, 1.8), (UR, 1.69), (0.9, 1.62), (1.0, 1.56)]),
	"z10": P([(0, 0.70), (UF, 1.26), (0.26, 1.35), (0.32, 1.69), (0.375, 2.02), (0.42, 2.19), (0.46, 2.24), (0.505, 2.23), (0.6, 2.03), (0.7, 1.87), (UR, 1.74), (0.9, 1.66), (1.0, 1.59)]),
}

REGIONS = [
	("glass", 0.272, 0.418, 8.0, 10),          # windscreen
	("glass", 0.3, 0.535, 7.1, 7.75),          # side glass
	("glass", 0.508, 0.548, 8.6, 10),          # slot of a rear window
	("intake", 0.535, 0.675, 2.8, 4.9),        # side scoops
	("blade", 0.27, 0.73, 1.9, 2.45),          # accent strake low on the sides
	("head", 0.03, 0.062, 5.4, 6.5),
	("housing", 0.02, 0.075, 5.1, 6.9),
	("nostril", 0.1, 0.17, 8.2, 9.4),          # bonnet vents
]
MATS = {"intake": "trim", "blade": "accent", "housing": "trim", "nostril": "trim"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": XF, "y": YF - UF * L, "zc": RF, "r": RF, "w": WF, "pair": True},
		{"x": XR, "y": YF - UR * L, "zc": RR, "r": RR, "w": WR, "pair": True},
	]

def louvres(k):
	parts = []
	z10 = prof["z10"]
	for i in range(5):
		u = 0.575 + i * 0.052
		y = k.y_of(u)
		dz = (z10(u + 0.01) - z10(u - 0.01)) / (0.02 * L)
		ang = math.atan(dz)  # the cover falls toward the tail
		parts.append(k.box("lv", (2.1 - i * 0.12, 0.2, 0.05), (0, y, z10(u) + 0.015), "trim", rot=(ang, 0, 0), bevel=0.015))
	join(parts[1:], parts[0], "Trim_Louvres")

def wing(k):
	wy, wz, span, chord = k.y_of(0.965), 2.02, 2.86, 0.78
	w = k.airfoil("Accent_Wing", span, chord, wy, wz, "accent", rise=0.1)
	plates = [k.box("Body_Endplate", (0.05, chord + 0.16, 0.36), (x, wy - 0.02, wz + 0.04), "paint", bevel=0.015) for x in (-span, span)]
	join(plates[1:], plates[0], "Body_Endplates")
	struts = []
	for x in (-2.0, 2.0):
		base = k.surface_z(k.u_of(wy), abs(x)) - 0.06
		struts.append(k.box("st", (0.08, 0.34, wz - base), (x, wy + 0.02, (wz + base) / 2), "trim", bevel=0.02))
	join(struts[1:], struts[0], "Trim_WingStruts")

def nose_and_tail(k):
	front, rear = k.shell_info["front"], k.shell_info["rear"]
	yf, yr = front[0][1], rear[0][1]
	k.box("Trim_Intake", (3.4, 0.05, 0.2), (0, yf + 0.0, 0.5), "trim", bevel=0.03)
	k.box("Trim_Splitter", (5.3, 0.5, 0.05), (0, YF - 0.06, 0.3), "trim", bevel=0.02)
	# tail: light bar over a dark panel, diffuser, quad pipes
	k.box("BrakeLight_Bar", (5.0, 0.05, 0.13), (0, yr - 0.012, 1.18), "tail", bevel=0.02)
	k.box("Trim_TailPanel", (4.3, 0.04, 0.34), (0, yr - 0.008, 0.88), "trim", bevel=0.02)
	df = k.box("Trim_Diffuser", (4.0, 0.6, 0.18), (0, YF - L + 0.1, 0.36), "trim", bevel=0.03)
	join([k.box("fin", (0.04, 0.62, 0.26), (x, YF - L + 0.06, 0.36), "trim") for x in (-1.4, -0.7, 0.7, 1.4)], df)
	pipes = [k.cyl("p", 0.13, 0.3, (x, yr - 0.05, 0.62), "chrome", axis="Y", verts=16, bevel=0.02) for x in (-0.7, -0.25, 0.25, 0.7)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")

def mirrors(k):
	u = 0.33
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def one(side):
		mb = k.pod("m", [u - 0.012, u + 0.012], lambda v: 0.2, lambda v: 0.16, lambda v: z7 + 0.25, "paint", ex=2.4, x0=side * (x7 + 0.48))
		return join([k.box("stalk", (0.4, 0.06, 0.05), (side * (x7 + 0.18), y, z7 + 0.22), "paint")], mb)
	k.pair(one, "Body_Mirror_L", "Body_Mirror_R")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5, 7),
		recess={"housing": 0.03, "head": 0.03, "nostril": 0.04},
		intakes={"intake": lambda u: 0.06 + 0.16 * min(max((u - 0.535) / 0.14, 0), 1)},
		cap_front=0.05, cap_rear=0.1, arch_x_in=2.05, stations=70)
	k.split_shell({"accent": "Accent_Strake"})
	k.wheels(style="sport", spokes=5, caliper=True)
	louvres(k)
	wing(k)
	nose_and_tail(k)
	mirrors(k)
