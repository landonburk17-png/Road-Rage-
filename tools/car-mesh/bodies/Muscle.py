"""Muscle: a late-60s muscle coupe (Jump Start, Brawler): a long bonnet with a power bulge, fender
peaks, a full-width black grille with quad round lamps, a semi-fastback roof, Coke-bottle hips with a
scoop on each rear quarter, a ducktail, a black tail panel between wide tail lamps, chrome blade
bumpers, twin pipes and mag wheels. Twin racing stripes in the accent colour run over the bonnet, roof
and boot.

Blown.py builds the supercharged one (Grudge) from this file. Muscle is also a traffic body
(TrafficBodies "Sports"), so the stripes are a prop (`_Prop_`) that traffic cars leave off."""
import math
import numpy as np
import bpy
from kit import join, car_profile

PAINT, ACCENT = (40, 90, 200), (245, 245, 245)
L, YF = 9.1, 4.55
UF, UR = 0.17, 0.808
WS0, WS1, RW0, RW1 = 0.4, 0.52, 0.68, 0.85
DOOR = (0.4, 0.655)

def profile(rf, rr):
	return car_profile(L, 2.75, UF, UR, rf, rr, belt=1.56, nose_z=1.42, hood_z=1.66, deck_z=1.66, tail_z=1.62,
		roof_z=2.62, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.38, roof_x=1.8, zb=0.4, nose_hw=2.62,
		tail_hw=2.66, waist=0.08, crown=0.08, hood_crown=0.04, fender_skin=0.12, rear_rise=0.08,
		tail_kick=0.08, xs=0.95, xi_f=2.28 - 0.34 - 0.08, xi_r=2.24 - 0.41 - 0.06, rw_shape=(0.2, 0.55))

def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.014 <= u <= 0.735 - 0.06 * (s - 7.08) / 0.68:
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 6.95 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	seam,
	("scoop", 0.668, 0.7, 3.6, 4.6),
]
MATS = {"seam": "trim", "scoop": "trim"}

def setup_wheels(k, rear=(0.86, 0.82, 2.24)):
	rr, wr, xr = rear
	k.bp["wheels"] = [
		{"x": 2.28, "y": YF - UF * L, "zc": 0.78, "r": 0.78, "w": 0.68, "pair": True},
		{"x": xr, "y": YF - UR * L, "zc": rr, "r": rr, "w": wr, "pair": True},
	]

def front(k):
	yf = k.shell_info["front"][0][1]
	gz = 1.02
	k.box("Trim_Grille", (4.7, 0.08, 0.5), (0, yf - 0.02, gz), "trim", bevel=0.03, segments=1)
	frame = [k.box("f", (4.82, 0.08, 0.05), (0, yf + 0.01, gz + z), "chrome", bevel=0.015, segments=1) for z in (-0.27, 0.27)]
	frame += [k.box("v", (0.05, 0.08, 0.55), (x, yf + 0.01, gz), "chrome", bevel=0.015, segments=1) for x in (-2.41, 2.41)]
	frame += [k.box("b", (1.5, 0.04, 0.03), (0, yf + 0.03, gz + z), "chrome") for z in (-0.08, 0.08)]
	join(frame[1:], frame[0], "Chrome_Grille")
	rims, lenses = [], []
	for x in (-1.85, -1.3, 1.3, 1.85):
		rims.append(k.lathe("r", [(-0.05, 0.22), (0.03, 0.22), (0.05, 0.19), (0.05, 0.16), (-0.05, 0.16)], 12, (x, yf + 0.02, gz), "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.17), (0.03, 0.13), (0.05, 0.0)], 12, (x, yf + 0.02, gz), "head", axis="Y"))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight")
	k.wrap("Chrome_BumperFront", "front", 0.07, 0.56, 0.72, "chrome", off=0.0, depth=0.1, n_side=3, steps=4)
	bl = [k.box("b", (0.36, 0.05, 0.1), (side * 1.6, yf - 0.0, 0.5), "amber", bevel=0.02, segments=1) for side in (-1, 1)]
	join(bl[1:], bl[0], "Blinker_Front")

def bulge(k):
	k.pod("Body_HoodBulge", [0.05, 0.1, 0.3, 0.4], lambda u: 0.27 if 0.08 < u < 0.38 else 0.22, lambda u: 0.12 if 0.08 < u < 0.38 else 0.04,
		lambda u: k.surface_z(u, 0.0) - 0.06, "paint", ex=3.0, ring=16)

def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Trim_TailPanel", (4.5, 0.05, 0.42), (0, yr - 0.015, 1.2), "trim", bevel=0.02, segments=1)
	tl = [k.box("t", (1.3, 0.05, 0.26), (side * 1.45, yr - 0.04, 1.2), "tail", bevel=0.02, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.8, 0.04, 0.26), (0, yr - 0.03, 0.86), "white", bevel=0.02, segments=1)
	k.wrap("Chrome_BumperRear", "rear", 0.94, 0.56, 0.72, "chrome", off=0.0, depth=0.1, n_side=3, steps=4)
	pipes = [k.lathe("p", [(0.0, 0.0), (0.0, 0.1), (0.02, 0.11), (0.3, 0.11), (0.3, 0.085), (0.03, 0.085), (0.03, 0.0)], 10, (side * 1.5, yr + 0.06, 0.44), "chrome", axis="Y", side=-1, closed=True) for side in (-1, 1)]
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")

def sides(k):
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = k.side_x(u, 1.5), 1.62
	def mirror(side):
		m = k.lathe("m", [(0.0, 0.0), (0.0, 0.09), (0.12, 0.08), (0.2, 0.0)], 12, (side * (x7 + 0.12), y, z7 + 0.12), "chrome", axis="Y", side=-1)
		return join([k.box("st", (0.04, 0.04, 0.14), (side * (x7 + 0.08), y, z7 + 0.04), "chrome")], m)
	k.pair(mirror, "Chrome_Mirror_L", "Chrome_Mirror_R")
	hu, hz = DOOR[1] - 0.03, 1.3
	handles = [k.box("h", (0.05, 0.28, 0.06), (side * (k.side_x(hu, hz) + 0.01), k.y_of(hu), hz), "chrome", bevel=0.02, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")

def stripes(k, hood=True):
	"""Twin stripes, bonnet to boot lid, skipping the glass."""
	spans = ([(0.012, WS0 - 0.006)] if hood else []) + [(WS1 + 0.004, RW0 - 0.006), (RW1 + 0.008, 0.99)]
	outlines = []
	for (u0, u1) in spans:
		for x0, x1 in ((0.34, 0.66), (-0.66, -0.34)):
			outlines.append([(u0, x0), (u0, x1), (u1, x1), (u1, x0)])
	k.decal_top("Accent_Prop_Stripes", outlines, "accent", off=0.006)

def build_muscle(k, prof, blower=False, rear_wheel=(0.86, 0.82, 2.24), stations=24, segs=16, samples=(2, 2, 2, 2, 2, 2, 2, 3, 2, 2)):
	"""stations / segs: the plain Muscle is Rare and a traffic body, so it is built lighter than Blown."""
	setup_wheels(k, rear_wheel)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.012, "scoop": 0.04},
		cap_front=0.07, cap_rear=0.08, arch_x_in=1.86, stations=stations,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)], samples=list(samples))
	k.split_shell()
	k.wheels(style="sport", spokes=5, caliper=False, dish=0.07, segs=segs, tire_profile=0.34)
	front(k)
	if not blower:
		bulge(k)
	rear(k)
	sides(k)
	stripes(k, hood=not blower)

prof = profile(0.78, 0.86)

def build(k):
	build_muscle(k, prof)
