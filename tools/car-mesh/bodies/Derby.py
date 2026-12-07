"""Derby: a demolition-derby sedan (Demo Derby): a battered full-size four-door with dented corners, a
caved-in roof and a dented rear door, a mismatched bonnet in the accent colour with two exhaust pipes
punched up through it, no bumpers but a welded push bar across the nose, one headlamp left and an
empty socket where the other was, a big 7 on white roundels on the front doors and on a number board
bolted to the roof, welded-on chrome patches, straps holding the boot shut, and black steel wheels."""
import math
import numpy as np
import bpy
from kit import join, car_profile
from Taxi import prisms

PAINT, ACCENT = (150, 160, 170), (230, 120, 40)
L, YF = 8.5, 4.27
UF, UR = 0.179, 0.818
R, W, X = 0.8, 0.72, 2.36
WS0, WS1, RW0, RW1 = 0.355, 0.479, 0.673, 0.773
DOOR = (0.348, 0.537, 0.705)
# the 7 (a right, b up) as two convex pieces, its bar and its stroke: a concave outline laid on a curved
# side can fill wrongly
SEVEN = [[(0.0, 1.0), (1.0, 1.0), (1.0, 0.84), (0.0, 0.84)], [(0.74, 0.84), (1.0, 0.84), (0.47, 0.0), (0.24, 0.0)]]

prof = car_profile(L, 2.55, UF, UR, R, R, belt=1.55, nose_z=1.42, hood_z=1.73, deck_z=1.7, tail_z=1.58,
	roof_z=2.76, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.36, roof_x=2.08, zb=0.43, nose_hw=2.42,
	tail_hw=2.44, waist=0.02, crown=0.06, hood_crown=0.04, fender_skin=0.15, xs=0.96,
	xi_f=X - W / 2 - 0.08, xi_r=X - W / 2 - 0.08, ws_shape=(0.4, 0.82), rw_shape=(0.3, 0.7))


def c_pillar(s):
	"""The side glass's rear edge leans back with the rear window."""
	return 0.73 - (0.73 - (RW0 - 0.012)) * (s - 7.08) / 0.68


def side_glass(u, s):
	if 7.08 <= s <= 7.76 and WS0 + 0.014 <= u <= c_pillar(s):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 6.95 and any(abs(u - d) < 0.0028 for d in DOOR):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	("bonnet", 0.03, WS0 - 0.012, 5.5, 10),
	("bpillar", DOOR[1] - 0.008, DOOR[1] + 0.008, 6.95, 7.9),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.012, 8.35, 10),
	seam,
]
MATS = {"bonnet": "accent", "bpillar": "trim", "seam": "trim"}

# dents: (centre, radius, depth), pushed in along the skin's normal with a smooth falloff
DENTS = [
	((2.45, 4.0, 1.0), 0.7, 0.2),        # front right corner (where the lamp got smashed)
	((2.5, -4.0, 0.95), 0.7, 0.2),       # rear right corner
	((-2.6, -1.25, 1.05), 0.62, 0.13),   # left rear door
	((0.55, -0.55, 2.8), 0.75, 0.11),    # the roof, caved in
]


def dents(ob):
	me = ob.data
	me.update()
	for v in me.vertices:
		p, n = v.co.copy(), v.normal.copy()
		push = 0.0
		for (c, r, d) in DENTS:
			dist = math.dist(p, c)
			if dist < r:
				push += d * (1 - (dist / r) ** 2) ** 2
		if push:
			v.co = p - n * push
	me.update()


def seven(a0, b0, wid, hgt):
	"""The 7's pieces at (a0, b0) in a plane."""
	return [[(a0 + a * wid, b0 + b * hgt) for (a, b) in piece] for piece in SEVEN]


def numbers(k):
	"""White roundels on the front doors with a dark 7, reading the right way on each side."""
	uc, zc = (DOOR[0] + DOOR[1]) / 2, 1.08
	k.decal_side("White_Roundels", uc, zc, 0.55, 0.42, "white", off=0.012, segs=16, rings=2)
	wid, hgt = 0.42, 0.56
	outs = []
	for side in (1, -1):
		# reading right is toward the nose on the right side (u falls), toward the tail on the left
		pieces = [[(uc - side * (a - 0.5) * wid / L, zc + (b - 0.5) * hgt) for (a, b) in piece] for piece in SEVEN]
		outs.append(k.decal("n", pieces, "trim", off=0.02, sides=(side,), step=0.2, max_edge=0.3))
	join(outs[1:], outs[0], "Trim_Numbers")


def roof_board(k):
	"""A white number board on two brackets, along the roof, with the 7 on both faces."""
	yc, zb = k.y_of((WS1 + RW0) / 2), 2.8
	bw, bh, t = 1.9, 0.72, 0.12
	k.box("White_RoofBoard", (t, bw, bh), (0, yc, zb + 0.12 + bh / 2), "white")
	br = [k.box("b", (0.5, 0.08, 0.16), (0, yc + o, zb + 0.04), "trim") for o in (-0.6, 0.6)]
	join(br[1:], br[0], "Trim_BoardBrackets")
	wid, hgt = 0.44, 0.56
	z0 = zb + 0.12 + (bh - hgt) / 2
	nums = []
	for side in (1, -1):
		# on the right face reading right is toward the nose (+y), on the left face toward the tail
		nums.append(prisms(k, "n", seven(-wid / 2, 0.0, wid, hgt), (side * t / 2, yc, z0), (0, side, 0), (0, 0, 1), (side, 0, 0), 0.015, "trim"))
	join(nums[1:], nums[0], "Trim_BoardNumbers")


def front(k):
	yf = k.shell_info["front"][0][1]
	# the grille is gone: a dark hole with the radiator behind it, one lamp left, one empty socket
	k.box("Trim_Grille", (2.0, 0.06, 0.34), (0, yf - 0.02, 1.15), "trim")
	k.cyl("Headlight", 0.2, 0.08, (-1.75, yf - 0.0, 1.17), "head", axis="Y", verts=12)
	k.cyl("Chrome_LampBezel", 0.27, 0.06, (-1.75, yf - 0.03, 1.17), "chrome", axis="Y", verts=12)
	k.cyl("Trim_LampSocket", 0.24, 0.08, (1.75, yf - 0.02, 1.17), "trim", axis="Y", verts=12)
	k.box("Blinker_Front", (0.3, 0.05, 0.12), (-2.0, yf - 0.05, 0.86), "amber")
	# the push bar: two rails across the nose on three uprights
	yb = yf + 0.3
	bar = [k.tube("t", [(-2.05, yb - 0.08, 1.25), (-1.9, yb, 1.28), (1.9, yb, 1.28), (2.05, yb - 0.08, 1.25)], 0.11, "trim", segs=8),
		k.tube("l", [(-2.05, yb - 0.08, 0.55), (-1.9, yb, 0.55), (1.9, yb, 0.55), (2.05, yb - 0.08, 0.55)], 0.11, "trim", segs=8)]
	for x in (-1.3, 0.0, 1.3):
		bar.append(k.box("p", (0.16, 0.16, 0.8), (x, yb, 0.9), "trim"))
	for x in (-1.3, 1.3):
		bar.append(k.box("m", (0.12, 0.36, 0.12), (x, yb - 0.2, 0.9), "trim"))
	join(bar[1:], bar[0], "Trim_PushBar")
	# exhaust pipes punched up through the bonnet, leaning back
	pipes = []
	for x in (-0.85, 0.85):
		y0 = k.y_of(WS0 - 0.05)
		z0 = k.surface_z(WS0 - 0.05, abs(x))
		pipes.append(k.tube("p", [(x, y0, z0 - 0.1), (x, y0 - 0.05, z0 + 0.3), (x, y0 - 0.22, z0 + 0.62)], 0.09, "chrome", segs=8))
	join(pipes[1:], pipes[0], "Chrome_HoodPipes")


def body_bits(k):
	# welded-on patches, a little crooked
	p = []
	u, z = k.u_of(2.25), 1.0
	p.append(k.box("a", (0.04, 0.7, 0.45), (-(k.side_x(u, z) + 0.015), 2.25, z), "chrome", rot=(0.08, 0, 0)))
	u, z = k.u_of(-2.7), 1.12
	p.append(k.box("b", (0.04, 0.8, 0.45), (k.side_x(u, z) + 0.015, -2.7, z), "chrome", rot=(-0.06, 0, 0)))
	join(p[1:], p[0], "Chrome_Patches")
	# straps holding the boot shut
	s = []
	u0, u1 = RW1 + 0.01, 0.995
	for x in (-0.9, 0.9):
		pts = []
		for u in np.linspace(u0, u1, 4):
			pts.append((x, k.y_of(u), k.surface_z(u, abs(x)) + 0.02))
		yt, zt = k.y_of(1.0) - 0.03, pts[-1][2] - 0.25
		pts.append((x, yt, zt))
		for (a, b) in zip(pts, pts[1:]):
			mid = [(a[i] + b[i]) / 2 for i in range(3)]
			length = math.dist(a, b)
			ang = math.atan2(b[2] - a[2], -(b[1] - a[1]))
			s.append(k.box("s", (0.22, length + 0.02, 0.03), mid, "trim", rot=(ang, 0, 0)))
	join(s[1:], s[0], "Trim_BootStraps")


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("BrakeLight", (0.6, 0.05, 0.22), (-1.85, yr + 0.02, 1.35), "tail")
	k.box("Trim_LampHole", (0.6, 0.05, 0.22), (1.85, yr + 0.01, 1.35), "trim")
	k.box("White_Plate", (0.9, 0.04, 0.3), (0, yr + 0.0, 0.95), "white")


def build(k):
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.014, "bpillar": 0.006},
		cap_front=0.08, cap_rear=0.08, arch_x_in=X - W / 2 - 0.05, stations=14, arch_verts=24, cap_steps=(2, 2),
		extra_u=[d + o for d in DOOR for o in (-0.0028, 0.0028)], samples=[1, 1, 2, 1, 1, 1, 1, 2, 2, 2])
	numbers(k)
	front(k)
	body_bits(k)
	rear(k)
	dents(k.shell_obj)
	k.split_shell({"accent": "Accent_Bonnet"})
	roof_board(k)
	k.wheels(style="steel", caliper=False, dish=0.05, segs=14, tire_profile=0.38, lite=True)
