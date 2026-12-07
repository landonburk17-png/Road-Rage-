"""Grand: a front-engined grand tourer (Phantom Lane, a Showroom pass car): a very long bonnet with
louvres, the cabin set far back, a fastback roof into a short ducktail, a chrome window line, a lit
grille, chrome gills behind the front wheels, a full-width tail light and quad pipes."""
import math
import numpy as np
from kit import S, P, join, car_profile

PAINT, ACCENT = (120, 124, 138), (200, 160, 255)  # previews in grey: the catalog's black hides the shape
L, YF = 10.0, 5.0
UF, UR = 0.17, 0.835
RF, RR, WF, WR = 0.75, 0.8, 0.82, 0.92
XF, XR = 2.42, 2.4
WS0, WS1, RW0, RW1 = 0.42, 0.555, 0.635, 0.84
DOOR = (0.432, 0.715)

prof = car_profile(L, 2.86, UF, UR, RF, RR, belt=1.58, nose_z=1.24, hood_z=1.68, deck_z=1.62, tail_z=1.6,
	roof_z=2.54, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.46, roof_x=1.82, zb=0.36, nose_hw=2.56,
	tail_hw=2.7, hood_crown=0.06, crown=0.13, tail_kick=0.07, rear_rise=0.06, fender_skin=0.12,
	xi_f=XF - WF / 2 - 0.08, xi_r=XR - WR / 2 - 0.06)

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.012 <= u <= 0.785 - 0.11 * (s - 7.08) / 0.68:
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.7 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.014, 8.35, 10),
	("chromeline", WS0, 0.8, 6.72, 6.99),
	seam,
	("head", 0.008, 0.042, 4.9, 6.05),
	("housing", 0.0, 0.055, 4.45, 6.4),
	("gill", 0.272, 0.322, 3.3, 4.4),
	("strake", 0.27, 0.79, 1.95, 2.32),
	("tail", 0.978, 2.0, 4.8, 5.7),
]
MATS = {"chromeline": "chrome", "seam": "trim", "housing": "trim", "gill": "chrome", "strake": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": XF, "y": YF - UF * L, "zc": RF, "r": RF, "w": WF, "pair": True},
		{"x": XR, "y": YF - UR * L, "zc": RR, "r": RR, "w": WR, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	g = k.box("Trim_Grille", (2.3, 0.06, 0.46), (0, yf + 0.0, 0.78), "trim", bevel=0.04)
	slats = [k.box("s", (2.2, 0.03, 0.04), (0, yf + 0.035, 0.64 + i * 0.13), "chrome") for i in range(3)]
	join(slats[1:], slats[0], "Chrome_GrilleSlats")
	k.box("Glow_Grille", (2.36, 0.05, 0.05), (0, yf + 0.03, 1.03), "accent")
	k.box("Trim_Splitter", (5.0, 0.5, 0.05), (0, YF - 0.12, 0.33), "trim", bevel=0.02)
	# bonnet louvres: six slats each side, laid on the bonnet's slope
	z10 = prof["z10"]
	lv = []
	for side in (-1, 1):
		for i in range(6):
			u = 0.16 + i * 0.022
			z = k.surface_z(u, 1.2)
			dz = (k.surface_z(u + 0.01, 1.2) - k.surface_z(u - 0.01, 1.2)) / (0.02 * L)
			lv.append(k.box("lv", (0.5, 0.09, 0.03), (side * 1.2, k.y_of(u), z + 0.008), "trim", rot=(math.atan(dz), 0, 0)))
	join(lv[1:], lv[0], "Trim_Louvres")

def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("BrakeLight_Bar", (4.9, 0.05, 0.1), (0, yr - 0.015, 1.3), "tail", bevel=0.02)
	df = k.box("Trim_Diffuser", (4.3, 0.6, 0.2), (0, YF - L + 0.12, 0.38), "trim", bevel=0.03)
	join([k.box("fin", (0.04, 0.62, 0.26), (x, YF - L + 0.08, 0.38), "trim") for x in (-0.95, 0.0, 0.95)], df)
	pipes = [k.cyl("p", 0.14, 0.34, (x, yr - 0.06, 0.48), "chrome", axis="Y", verts=16, bevel=0.02) for x in (-1.25, -0.65, 0.65, 1.25)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")

def doors_and_mirrors(k):
	u = WS0 + 0.035
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def one(side):
		mb = k.pod("m", [u - 0.012, u + 0.014], lambda v: 0.2, lambda v: 0.17, lambda v: z7 + 0.2, "paint", ex=2.4, x0=side * (x7 + 0.4))
		return join([k.box("stalk", (0.3, 0.06, 0.05), (side * (x7 + 0.12), y, z7 + 0.16), "paint")], mb)
	k.pair(one, "Body_Mirror_L", "Body_Mirror_R")
	hu = DOOR[1] - 0.03
	handles = [k.box("h", (0.05, 0.32, 0.07), (side * (k.side_x(hu, 1.22) + 0.012), k.y_of(hu), 1.22), "chrome", bevel=0.02) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")

def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5),
		recess={"housing": 0.03, "head": 0.02, "seam": 0.012, "gill": 0.025},
		cap_front=0.12, cap_rear=0.12, arch_x_in=2.0, stations=72,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)])
	k.split_shell({"accent": "Accent_Strake", "chrome": "Chrome_WindowLine"})
	k.wheels(style="multi", spokes=7, caliper=True)
	front(k)
	rear(k)
	doors_and_mirrors(k)
