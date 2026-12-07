"""Track: the Hyper's race version (Redline Zero, a Showroom pass car): a tall wing on swan necks with a
second flap, an airbox scoop and a shark fin on the roof, dive planes, carbon skirts, a centre stripe,
race roundels with a "0" on the doors and a rain light. Shares the Hyper's shell, wheels and lamps."""
import math
import numpy as np
from kit import join, bezier, ribbon
import Hyper as H

PAINT, ACCENT = (230, 30, 40), (255, 255, 255)
L, YF = H.L, H.YF

REGIONS = [
	("glass", 0.35, 0.48, 7.3, 10),
	("glass", 0.50, 0.72, 7.25, 8.0),
	("intake", 0.55, 0.70, 2.4, 3.8),
	("carbon", 0.24, 0.75, 0.9, 1.7),
	("head", 0.03, 0.085, 4.75, 5.2),
	("housing", 0.012, 0.105, 4.3, 5.6),
	("tail", 0.965, 2.0, 4.7, 5.25),
	("housing", 0.945, 2.0, 4.25, 5.7),
	("vent", 0.12, 0.2, 7.4, 8.4),
	("stripe", -1.0, 0.36, 9.3, 10),
	("stripe", 0.48, 2.0, 9.3, 10),
]
MATS = dict(H.REGION_MATS, carbon="trim")

def track_wing(k):
	span, chord, wz = 2.75, 0.8, 2.4
	wy = YF - L + 0.33
	af = [(0.0, 0.0), (0.1, 0.05), (0.35, 0.07), (0.7, 0.045), (1.0, 0.012), (1.0, -0.004), (0.6, -0.02), (0.2, -0.024), (0.05, -0.016)]
	main = [(wy + chord * 0.5 - c * chord, wz + t * 1.4 + c * 0.14) for (c, t) in af]
	wing = k.extrude_profile("Trim_Wing", main, -span, span, "trim")
	fc = 0.34
	fy = wy + chord * 0.5 - 0.78 * chord
	flap = [(fy - c * fc, wz + 0.17 + t * 1.2 + c * 0.16) for (c, t) in af]
	fl = k.extrude_profile("Accent_WingFlap", flap, -span, span, "accent")
	plates = []
	y0, y1 = wy + chord * 0.5 + 0.1, wy - chord * 0.5 - 0.14
	plate = [(y0, wz - 0.3), (y0, wz + 0.08), (y0 - 0.22, wz + 0.34), (y1, wz + 0.44), (y1, wz - 0.2)]
	for x in (-span, span):
		plates.append(k.extrude_profile("plate", plate, x - 0.022, x + 0.022, "accent"))
	join(plates, fl)
	# swan necks: rise from the engine cover ahead of the wing, arc over its leading edge, land on top
	necks = []
	by = wy + chord * 0.5 + 0.3
	for x in (-0.85, 0.85):
		bz = k.surface_z(k.u_of(by), abs(x)) - 0.08
		ya = wy + chord * 0.5 - 0.4 * chord
		za = wz + 0.4 * 0.14 + 0.065 * 1.4
		line = bezier((by, bz), (by - 0.05, wz + 0.62), (ya, za + 0.01), 14)
		necks.append(k.extrude_profile("neck", ribbon(line, 0.16, 0.1), x - 0.03, x + 0.03, "trim"))
	join(necks, wing)

def airbox_and_fin(k):
	"""An airbox scoop over the driver that runs back into a shark fin, as on a Le Mans prototype."""
	z10 = H.prof["z10"]
	ease = lambda t: 0.5 - 0.5 * math.cos(math.pi * min(max(t, 0), 1))
	bump = lambda u: 0.24 - 0.2 * ease((u - 0.55) / 0.13)
	us = np.linspace(0.482, 0.68, 14)
	k.pod("Body_Scoop", us, lambda u: 0.31 - 0.16 * ease((u - 0.5) / 0.18), lambda u: bump(u) + 0.12,
		lambda u: z10(u) - 0.12, "paint", ex=3.0)
	k.pod("Trim_ScoopMouth", [0.4805, 0.488], lambda u: 0.235, lambda u: 0.15, lambda u: z10(0.482) - 0.01, "trim", ex=3.0)
	us = np.linspace(0.62, 0.9, 9)
	top = [(k.y_of(u), z10(0.62) + 0.06 - 0.2 * (u - 0.62) / 0.28) for u in us] + [(k.y_of(0.955), z10(0.955) - 0.04)]
	bottom = [(k.y_of(u), z10(u) - 0.06) for u in np.linspace(0.9, 0.62, 8)]
	k.extrude_profile("Body_Fin", top + bottom, -0.024, 0.024, "paint")

def dive_planes(k):
	parts = []
	for z, out in ((0.5, 0.3), (0.67, 0.22)):
		for side in (-1, 1):
			ya, yb, yt = k.y_of(0.045), k.y_of(0.115), k.y_of(0.06)
			xa, xb = k.side_x(0.045, z) - 0.05, k.side_x(0.115, z) - 0.05
			pts = [(side * xa, ya), (side * xb, yb), (side * (xa + out + 0.05), yt)]
			if side < 0:
				pts = pts[::-1]
			parts.append(k.flat("dp", pts, z - 0.018, z + 0.018, "trim"))
	join(parts[1:], parts[0], "Trim_DivePlanes")

def roundels(k):
	k.decal_side("White_Roundel", 0.43, 0.79, 0.31, 0.31, "white", off=0.01)
	k.decal_side("Trim_Number", 0.43, 0.79, 0.105, 0.175, "trim", inner=(0.058, 0.122), off=0.018, rings=1)

def build(k):
	H.shell(k, regions=REGIONS, mats=MATS, names={"accent": "Accent_Stripe", "trim": "Trim_Body"})
	k.wheels(style="multi", spokes=5, caliper=True)
	H.tail_and_nose(k, splitter=(5.4, 0.5, 0.1), pipe_z=0.8, rain=True)
	track_wing(k)
	airbox_and_fin(k)
	dive_planes(k)
	roundels(k)
	H.mirrors(k, prefix="Body_Mirror", mat="paint")
