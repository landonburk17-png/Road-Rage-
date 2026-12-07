"""Hyper: a mid-engine hypercar with a bubble canopy, high front fenders, side intakes and a rear wing.
Cars: Halo, Green Wave, Umbra (pass), Voltage. Track.py builds its track version from this file."""
import math
from kit import S, join

PAINT, ACCENT = (12, 196, 120), (245, 245, 240)

L, YF = 9.25, 4.625
TIRE_R, TIRE_W, WHEEL_X = 0.72, 0.84, 2.45

prof = {
	"hw": S([(0, 2.42), (0.03, 2.66), (0.1, 2.84), (0.215, 2.92), (0.33, 2.82), (0.48, 2.74), (0.64, 2.86), (0.79, 2.95), (0.93, 2.9), (1.0, 2.76)]),
	"zb": S([(0, 0.36), (0.05, 0.29), (0.5, 0.27), (0.92, 0.29), (1.0, 0.40)]),
	"zs": S([(0, 0.74), (0.05, 0.98), (0.12, 1.36), (0.215, 1.6), (0.31, 1.46), (0.42, 1.25), (0.52, 1.25), (0.62, 1.40), (0.79, 1.64), (0.9, 1.58), (1.0, 1.42)]),
	"xi": S([(0, 1.75), (0.215, 2.22), (0.42, 2.12), (0.79, 2.26), (1.0, 2.0)]),
	"x7": S([(0, 1.45), (0.215, 1.62), (0.33, 1.75), (0.45, 1.84), (0.6, 1.8), (0.79, 1.62), (1.0, 1.5)]),
	"z7": S([(0, 0.72), (0.1, 0.92), (0.215, 1.08), (0.3, 1.15), (0.45, 1.23), (0.6, 1.31), (0.79, 1.42), (0.9, 1.38), (1.0, 1.3)]),
	"z8": S([(0, 0.70), (0.1, 0.90), (0.25, 1.03), (0.335, 1.1), (0.40, 1.5), (0.48, 1.95), (0.54, 2.03), (0.62, 2.0), (0.72, 1.8), (0.82, 1.55), (0.9, 1.43), (1.0, 1.33)]),
	"x8": S([(0, 1.05), (0.3, 1.15), (0.42, 1.2), (0.55, 1.15), (0.7, 1.05), (0.85, 1.0), (1.0, 1.0)]),
	"z10": S([(0, 0.71), (0.1, 0.91), (0.25, 1.04), (0.335, 1.12), (0.40, 1.56), (0.48, 2.04), (0.54, 2.12), (0.62, 2.09), (0.72, 1.88), (0.82, 1.6), (0.9, 1.47), (1.0, 1.37)]),
}

REGIONS = [
	("glass", 0.35, 0.48, 7.3, 10),
	("glass", 0.50, 0.72, 7.25, 8.0),
	("intake", 0.55, 0.70, 2.4, 3.8),
	("skirt", 0.25, 0.73, 0.95, 1.45),
	("head", 0.03, 0.085, 4.75, 5.2),
	("housing", 0.012, 0.105, 4.3, 5.6),
	("tail", 0.965, 2.0, 4.7, 5.25),
	("housing", 0.945, 2.0, 4.25, 5.7),
	("vent", 0.12, 0.2, 7.4, 8.4),
	("stripe", -1.0, 2.0, 9.22, 9.62),
]
REGION_MATS = {"intake": "trim", "skirt": "accent", "housing": "trim", "vent": "trim", "stripe": "accent"}

def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": WHEEL_X, "y": YF - 0.215 * L, "zc": TIRE_R, "r": TIRE_R, "w": TIRE_W, "pair": True},
		{"x": WHEEL_X, "y": YF - 0.79 * L, "zc": TIRE_R, "r": TIRE_R, "w": TIRE_W, "pair": True},
	]

def shell(k, regions=REGIONS, profile=prof, mats=REGION_MATS, names=None):
	setup_wheels(k)
	k.shell(profile, L, YF, regions, region_mats=mats,
		recess={"housing": 0.035, "vent": 0.035, "head": 0.035, "tail": 0.035},
		intakes={"intake": lambda u: 0.08 + 0.14 * min(max((u - 0.55) / 0.15, 0), 1)},
		cap_front=0.09, cap_rear=0.12, arch_x_in=2.23, stations=66)
	k.split_shell(names or {"accent": "Accent_Stripes"})

def tail_and_nose(k, splitter=(5.0, 0.42, 0.12), pipe_z=0.62, rain=False):
	front, rear = k.shell_info["front"], k.shell_info["rear"]
	yf, yr = front[0][1], rear[0][1]
	fz = [p[2] for p in front]; rz = [p[2] for p in rear]
	fx = max(abs(p[0]) for p in front); rx = max(abs(p[0]) for p in rear)
	gz0, gz1 = min(fz), max(fz)
	k.box("Trim_Grille", (fx * 1.3, 0.03, (gz1 - gz0) * 0.42), (0, yf + 0.01, gz0 + (gz1 - gz0) * 0.33), "trim", bevel=0.02)
	sw, sd, sy = splitter
	k.box("Trim_Splitter", (sw, sd, 0.04), (0, YF - sy, 0.27), "trim", bevel=0.015)
	rz0, rz1 = min(rz), max(rz)
	k.box("BrakeLight_Bar", (rx * 1.55, 0.03, 0.06), (0, yr - 0.012, rz0 + (rz1 - rz0) * 0.72), "tail", bevel=0.012)
	df = k.box("Trim_Diffuser", (4.2, 0.55, 0.16), (0, YF - L + 0.05, 0.36), "trim", bevel=0.03)
	join([k.box("fin", (0.04, 0.6, 0.24), (x, YF - L + 0.03, 0.35), "trim") for x in (-1.5, -0.75, 0, 0.75, 1.5)], df)
	k.box("Chrome_Tailpipe", (0.42, 0.1, 0.14), (0, yr - 0.03, pipe_z), "chrome", bevel=0.045)
	if rain:  # a race car's rain light, low in the middle of the diffuser
		k.box("BrakeLight_Rain", (0.34, 0.06, 0.1), (0, yr - 0.02, 0.53), "tail", bevel=0.015)

def rear_wing(k, span=2.2, chord=0.62, wz=1.92, necks=0.85, name="Accent_Wing"):
	wy = YF - L + 0.42
	prof2 = [(0.0, 0.0), (0.12, 0.045), (0.4, 0.06), (0.8, 0.035), (1.0, 0.012), (1.0, -0.004), (0.6, -0.018), (0.2, -0.022)]
	pts = [(wy + chord * 0.5 - c * chord, wz + t * 1.6 + c * 0.1) for (c, t) in prof2]
	wing = k.extrude_profile(name, pts, -span, span, "accent")
	parts = [k.box("endplate", (0.035, chord + 0.12, 0.3), (x, wy, wz + 0.02), "accent", bevel=0.012) for x in (-span, span)]
	base_z = k.surface_z(k.u_of(wy + 0.15), necks)
	for x in (-necks, necks):
		h = wz - base_z + 0.05
		parts.append(k.box("neck", (0.05, 0.22, h), (x, wy + 0.12, base_z + h / 2 - 0.03), "accent", bevel=0.01))
	join(parts, wing)
	return wing

def mirrors(k, prefix="Accent_Mirror", mat="accent"):
	um = 0.40
	ym = k.y_of(um)
	x7 = prof["x7"](um); zm = prof["z7"](um) + 0.2
	def one(side):
		mb = k.box("m", (0.36, 0.14, 0.18), (side * (x7 + 0.42), ym, zm + 0.08), mat, bevel=0.05)
		return join([k.box("stalk", (0.32, 0.05, 0.04), (side * (x7 + 0.16), ym, zm), mat)], mb)
	k.pair(one, prefix + "_L", prefix + "_R")

def build(k):
	shell(k)
	k.wheels(style="sport", spokes=5, caliper=True)
	tail_and_nose(k)
	rear_wing(k)
	mirrors(k)
