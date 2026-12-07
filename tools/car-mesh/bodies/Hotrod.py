"""Hotrod: a '30s highboy hot rod (Flatline): a tall grille shell with chrome bars up front, the engine
out in the open with a chrome blower, velocity stacks, finned rocker covers and headers sweeping into
side pipes, skinny front wheels on a dropped chrome beam axle with radius rods, fat deep-dish rears, a
narrow tub with a chopped cab and a turtle deck, and flames in the accent colour licking back from the
firewall. Rocket.py builds the jet car on the same chassis."""
import math
import numpy as np
import bpy
from kit import S, P, join, ribbon, bezier

PAINT, ACCENT = (28, 28, 34), (255, 120, 20)
L, YF = 8.9, 4.45
FW, TL = 0.55, 4.5            # the tub: its front (the firewall) and its length
RF, WF, XF, YFW = 0.72, 0.55, 2.43, 3.45
RR, WR, XR, YRW = 1.12, 1.25, 2.38, -2.7

def tu(y):
	return (FW - y) / TL

C0, C1, C2 = tu(0.05), tu(-0.4), tu(-2.35)   # windscreen base and top, cab back
DOOR = (C0 + 0.03, 0.52)

def tub_profile(cab=True):
	"""The tub, from the firewall (u 0) to the round tail (u 1). cab=False leaves an open cockpit."""
	if cab:
		z8 = P([(0, 1.94), (C0, 1.97), (C0 + 0.035, 2.25), (C1, 2.6), (C2 - 0.03, 2.6), (C2, 2.45), (C2 + 0.04, 1.76), (0.9, 1.73), (1, 1.56)])
		x8 = P([(0, 1.3), (C0, 1.38), (C1, 1.32), (C2 - 0.02, 1.32), (C2 + 0.05, 1.1), (1, 1.0)])
		crown = P([(0, 0.04), (C1, 0.07), (C2, 0.07), (C2 + 0.04, 0.05), (1, 0.04)])
	else:
		z8 = P([(0, 1.94), (C0, 1.97), (0.9, 1.97), (1, 1.6)])
		x8 = P([(0, 1.3), (0.9, 1.3), (1, 1.0)])
		crown = S(0.05)
	return {
		"hw": S([(0, 1.58), (0.06, 1.65), (0.8, 1.65), (0.95, 1.6), (1, 1.5)]),
		"zb": P([(0, 0.52), (0.9, 0.52), (1, 0.62)]),
		"zs": P([(0, 1.86), (C2, 1.86), (C2 + 0.05, 1.66), (0.9, 1.64), (1, 1.5)]) if cab else P([(0, 1.86), (0.9, 1.86), (1, 1.6)]),
		"xs": S(0.97),
		"xi": P([(0, 1.5), (C2, 1.54), (C2 + 0.05, 1.5), (1, 1.4)]) if cab else P([(0, 1.5), (0.9, 1.54), (1, 1.4)]),
		"zi": S(0.02),
		"x7": P([(0, 1.44), (C0, 1.48), (C2, 1.48), (C2 + 0.05, 1.3), (1, 1.2)]) if cab else P([(0, 1.44), (0.9, 1.48), (1, 1.2)]),
		"z7": P([(0, 1.9), (C2, 1.9), (C2 + 0.05, 1.7), (0.9, 1.68), (1, 1.54)]) if cab else P([(0, 1.9), (0.9, 1.92), (1, 1.58)]),
		"x8": x8,
		"z8": z8,
		"z10": lambda u: z8(u) + crown(u),
	}

prof = tub_profile()

def side_glass(u, s):
	if 7.1 <= s <= 7.8 and C0 + 0.025 <= u <= C2 - 0.04:
		return "glass"

def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.0035 for d in DOOR):
		return "seam"

REGIONS = [
	("glass", C0 + 0.01, C1 - 0.006, 8.0, 10),
	side_glass,
	("glass", C2 - 0.006, C2 + 0.028, 9.1, 10),
	seam,
]
MATS = {"seam": "trim"}

WHEELS = [
	{"x": XF, "y": YFW, "zc": RF, "r": RF, "w": WF, "pair": True},
	{"x": XR, "y": YRW, "zc": RR, "r": RR, "w": WR, "pair": True},
]

def tub(k, profile, regions, extra_u=(), mats=None, recess=None):
	"""The tub shell. The wheels stand clear of it (a highboy has no fenders), so no arches are cut."""
	k.bp["wheels"] = []
	k.shell(profile, TL, FW, regions, region_mats=mats or MATS, corners=(1, 5), recess=recess or {"seam": 0.012},
		cap_front=0.06, cap_rear=0.34, stations=30, extra_u=extra_u, samples=[2, 2, 3, 2, 2, 2, 2, 3, 2, 3])
	k.bp["wheels"] = [dict(w) for w in WHEELS]

def flames(k, reach=2.2):
	"""Three flame tongues out of a band at the firewall, in the accent colour, on both sides: the paint
	shows between them, wider toward the tips."""
	outlines = [[(0.0, 0.72), (0.14 / TL, 0.72), (0.14 / TL, 1.6), (0.0, 1.6)]]
	for i, (zc, long) in enumerate(((0.86, 0.85), (1.16, 1.15), (1.46, 0.8))):
		s1 = 1 if i % 2 else -1
		d = reach * long
		line = [(0.14, zc), (0.14 + d * 0.3, zc + 0.1 * s1), (0.14 + d * 0.62, zc - 0.07 * s1), (0.14 + d, zc + 0.08 * s1)]
		pts = ribbon(line, 0.27, 0.02)
		outlines.append([(dd / TL, z) for (dd, z) in pts])
	k.decal("Accent_Flames", outlines, "accent", off=0.006)

def grille(k):
	y0, y1 = 3.24, 2.72
	k.pod("Body_GrilleShell", [k.u_of(y0), k.u_of((y0 + y1) / 2), k.u_of(y1)], lambda u: 0.92, lambda u: 1.5, lambda u: 0.55, "paint", ex=2.4, ring=20)
	k.box("Trim_GrilleInsert", (1.5, 0.06, 1.22), (0, y0 + 0.01, 1.25), "trim", bevel=0.03, segments=1)
	bars = [k.box("b", (0.05, 0.05, 1.12), (x, y0 + 0.04, 1.25), "chrome") for x in np.linspace(-0.6, 0.6, 9)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	# bucket headlamps on stalks either side of the shell
	cups, lenses, stalks = [], [], []
	for side in (-1, 1):
		x, y, z = side * 1.42, 3.0, 1.62
		cups.append(k.lathe("c", [(-0.26, 0.0), (-0.24, 0.16), (-0.1, 0.26), (0.06, 0.28), (0.08, 0.25), (-0.02, 0.24), (-0.14, 0.15), (-0.2, 0.0)], 14, (x, y, z), "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.24), (0.04, 0.18), (0.06, 0.0)], 14, (x, y + 0.02, z), "head", axis="Y"))
		stalks.append(k.tube("s", [(x, y - 0.12, z - 0.24), (x * 0.9, y - 0.14, 0.9), (side * 1.36, y - 0.1, 0.56)], 0.05, "chrome", segs=6))
	join(cups[1:] + stalks, cups[0], "Chrome_Lamps"); join(lenses[1:], lenses[0], "Headlight")

def engine(k, blower=True):
	k.box("Accent_Engine", (1.5, 2.05, 1.12), (0, 1.62, 1.2), "accent", bevel=0.06, segments=1)
	covers = []
	for side in (-1, 1):
		covers.append(k.box("rc", (0.42, 1.7, 0.2), (side * 0.56, 1.66, 1.84), "chrome", rot=(0, side * math.radians(22), 0), bevel=0.05, segments=1))
	parts = covers[1:]
	if blower:
		parts.append(k.box("bl", (0.92, 1.3, 0.56), (0, 1.7, 2.1), "chrome", bevel=0.08, segments=1))
		for i, y in enumerate((2.1, 1.66, 1.22)):
			parts.append(k.lathe("st", [(0.0, 0.17), (0.34, 0.17), (0.46, 0.24), (0.46, 0.2), (0.36, 0.13), (0.0, 0.13)], 12, (0, y, 2.36), "chrome", axis="Z", closed=True))
	join(parts, covers[0], "Chrome_Engine")
	if blower:
		k.cyl("Trim_BlowerPulley", 0.25, 0.12, (0, 2.42, 2.06), "trim", axis="Y", verts=16)
	# headers: four a side, out of the block and down into the side pipes
	pipes = []
	for side in (-1, 1):
		for i in range(4):
			y = 2.3 - i * 0.42
			p0, p1, p2 = (side * 0.74, y, 1.48), (side * 1.62, y - 0.1, 1.42), (side * 1.78, y - 0.55 - i * 0.05, 0.62)
			pipes.append(k.tube("h", bezier(p0, p1, p2, 6), 0.075, "chrome", segs=7, caps=False))
		pipes.append(k.lathe("sp", [(0.0, 0.0), (0.0, 0.15), (3.0, 0.15), (3.2, 0.12), (3.2, 0.0)], 12, (side * 1.8, 1.0, 0.58), "chrome", axis="Y", side=-1))
	join(pipes[1:], pipes[0], "Chrome_Exhaust")

def chassis(k):
	rails = [k.box("r", (0.24, 7.4, 0.24), (side * 1.38, -0.15, 0.46), "trim") for side in (-1, 1)]
	join(rails[1:], rails[0], "Trim_Frame")
	ax = [k.tube("a", [(-2.2, YFW, RF), (-1.2, YFW, RF - 0.06), (0, YFW, RF - 0.2), (1.2, YFW, RF - 0.06), (2.2, YFW, RF)], 0.07, "chrome", segs=8)]
	ax.append(k.tube("sp", [(-1.3, YFW + 0.08, 0.98), (0, YFW + 0.08, 1.04), (1.3, YFW + 0.08, 0.98)], 0.06, "chrome", segs=6))
	for side in (-1, 1):
		ax.append(k.tube("rr", [(side * 2.05, YFW, RF), (side * 1.42, 1.2, 0.5)], 0.045, "chrome", segs=6))
	join(ax[1:], ax[0], "Chrome_FrontAxle")
	nerf = [(-1.35, -3.62, 0.72), (-1.3, -3.98, 0.64), (0, -4.05, 0.62), (1.3, -3.98, 0.64), (1.35, -3.62, 0.72)]
	k.tube("Chrome_NerfBar", nerf, 0.06, "chrome", segs=8)

def tail_lamps(k):
	yr = k.shell_info["rear"][0][1]
	lamps = [k.lathe("t", [(0.0, 0.0), (0.0, 0.13), (0.05, 0.1), (0.08, 0.0)], 14, (side * 0.95, yr - 0.02, 1.06), "tail", axis="Y", side=-1) for side in (-1, 1)]
	join(lamps[1:], lamps[0], "BrakeLight")
	k.box("White_Plate", (0.7, 0.04, 0.26), (0, yr - 0.02, 0.86), "white", bevel=0.02, segments=1)

def build(k):
	tub(k, prof, REGIONS, extra_u=[d + o for d in DOOR for o in (-0.0035, 0.0035)])
	k.split_shell()
	k.wheels(style="sport", spokes=5, caliper=False, dish=0.1, segs=20, tire_profile=0.36)
	flames(k)
	grille(k)
	engine(k)
	chassis(k)
	tail_lamps(k)
