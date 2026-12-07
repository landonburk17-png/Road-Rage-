"""Plow: a snow plow dump truck (Snow Problem): a medium-duty cab with a long full-width hood, a tall
chrome grille between rectangular lamps, plow lights on posts over the hood, amber beacons and roof
markers, west-coast mirrors, chrome steps and fuel tank; behind it a dump body in the accent colour
with ribbed sides, a cab protector over the cab, red and white reflective tape, a heap of sand in it
and a spreader spinner under the tailgate.

In front, a curved plow blade in the accent colour, angled across the road, on push arms and a lift
ram, with a dark cutting edge, red markers at its ends and two blade guides with red balls on top.
The blade stays close to the bumper (the jam packs cars tight), as on the part-built one."""
import math
import bmesh
import numpy as np
from kit import S, P, join, car_profile, mesh_object

PAINT, ACCENT = (250, 120, 20), (250, 250, 250)
L, YF = 10.8, 5.4
R, W, X = 1.0, 0.95, 2.725
FRONT_Y = 3.75
HW = 2.95
CAB_L = YF + 0.7                    # nose to the cab's back wall (clear of the first drive wheel's arch)
UF = (YF - FRONT_Y) / CAB_L
WS0, WS1 = (YF - 1.5) / CAB_L, (YF - 0.7) / CAB_L
DOOR = (WS0 + 0.016, 0.942)
BODY_Y, BODY_L = -0.95, 4.55        # the dump body: front wall to tailgate
BODY_ZB, BODY_TOP = 2.2, 3.8
BLADE_Y, BLADE_Z, BLADE_YAW = 6.03, 0.22, math.radians(4)


def cab_profile():
	return car_profile(CAB_L, HW, UF, 0.95, R, R, belt=2.66, nose_z=2.42, hood_z=2.6, deck_z=3.62,
		tail_z=3.62, roof_z=3.72, ws0=WS0, ws1=WS1, rw0=0.978, rw1=1.0, sill_x=HW - 0.24, roof_x=HW - 0.38,
		zb=1.12, nose_hw=HW - 0.1, tail_hw=HW - 0.05, waist=0.0, crown=0.03, hood_crown=0.04,
		fender_skin=0.16, xs=0.97, xi_f=X - W / 2 - 0.08, xi_r=HW - 0.33, tail_roof=0.98, ws_shape=(0.35, 0.8),
		nose_round=0.05, extra={"zb": P([(0, 1.2), (0.06, 1.12), (1, 1.12)])})


def body_profile():
	"""The dump body: a box with a rounded top rail; its top is recessed into the load space."""
	return {
		"hw": S(HW), "zb": S(BODY_ZB), "zs": S(BODY_TOP - 0.08), "xs": S(0.985), "xi": S(HW - 0.2), "zi": S(0.0),
		"x7": S(HW - 0.23), "z7": S(BODY_TOP), "x8": S(HW - 0.34), "z8": S(BODY_TOP + 0.01), "z10": S(BODY_TOP + 0.02),
	}


def side_glass(u, s):
	if 7.08 <= s <= 7.8 and WS0 + 0.03 <= u <= 0.93:
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.0032 for d in DOOR):
		return "seam"


CREASES = [WS0 - 0.006, WS1 - 0.006, WS1 + 0.006, 0.97]
CAB_REGIONS = [("glass", WS0 + 0.008, WS1 - 0.004, 8.1, 10), side_glass, seam]


def place(ob, yaw, at):
	"""Turns a part built round the origin by `yaw` about the vertical, then moves it to `at`."""
	c, s = math.cos(yaw), math.sin(yaw)
	for v in ob.data.vertices:
		x, y, z = v.co
		v.co = (x * c - y * s + at[0], x * s + y * c + at[1], z + at[2])
	ob.data.update()
	return ob


def front(k, plow_lights=True):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_GrilleSurround", (2.75, 0.08, 1.12), (0, yf - 0.02, 1.8), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (2.6, 0.08, 0.1), (0, yf + 0.02, 1.38 + i * 0.21), "chrome") for i in range(5)]
	bars += [k.box("v", (0.1, 0.08, 1.0), (x, yf + 0.03, 1.8), "chrome") for x in (-1.3, 1.3)]
	join(bars[1:], bars[0], "Chrome_Grille")
	bez, lens, bl = [], [], []
	for side in (-1, 1):
		x = side * 2.12
		bez.append(k.box("z", (0.86, 0.07, 0.46), (x, yf - 0.01, 1.98), "chrome", bevel=0.03, segments=1))
		lens.append(k.box("l", (0.74, 0.05, 0.34), (x, yf + 0.03, 1.98), "head", bevel=0.03, segments=1))
		bl.append(k.box("a", (0.56, 0.05, 0.16), (x, yf - 0.01, 1.55), "amber", bevel=0.02, segments=1))
	join(bez[1:], bez[0], "Chrome_LampBezels"); join(lens[1:], lens[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	if not plow_lights:
		return
	# plow lights on posts over the hood's front corners (the blade hides the headlights)
	posts, pods, plens = [], [], []
	for side in (-1, 1):
		x = side * 1.95
		yl = YF - 0.5
		z0 = k.surface_z(0.5 / CAB_L, abs(x))
		posts.append(k.box("p", (0.08, 0.08, 0.32), (x, yl, z0 + 0.12), "trim"))
		pods.append(k.box("o", (0.62, 0.26, 0.34), (x, yl, z0 + 0.44), "chrome", bevel=0.04, segments=1))
		plens.append(k.box("n", (0.5, 0.05, 0.24), (x, yl + 0.14, z0 + 0.44), "head"))
	join(posts[1:], posts[0], "Trim_PlowLightPosts"); join(pods[1:], pods[0], "Chrome_PlowLights"); join(plens[1:], plens[0], "Headlight_Plow")


def cab_bits(k, beacons=True):
	ym = k.y_of(WS0 + 0.03)
	mirrors = []
	for side in (-1, 1):
		mirrors.append(k.box("m", (0.12, 0.3, 0.84), (side * 3.08, ym, 2.95), "chrome", bevel=0.03, segments=1))
		mirrors.append(k.tube("a", [(side * 2.86, ym, 2.55), (side * 3.06, ym, 2.57), (side * 3.06, ym, 3.38), (side * 2.86, ym, 3.4)], 0.03, "chrome", segs=6))
	join(mirrors[1:], mirrors[0], "Chrome_Mirrors")
	hu = DOOR[1] - 0.04
	handles = [k.box("h", (0.05, 0.3, 0.07), (side * (k.side_x(hu, 2.45) + 0.008), k.y_of(hu), 2.45), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	steps = [k.box("s", (0.5, 0.9, 0.06), (side * 2.78, 1.25, z), "chrome") for side in (-1, 1) for z in (0.5, 0.92)]
	join(steps[1:], steps[0], "Chrome_Steps")
	k.cyl("Chrome_FuelTank", 0.4, 1.3, (-2.45, 0.0, 0.82), "chrome", axis="Y", verts=14)
	k.box("Trim_BatteryBox", (0.8, 1.2, 0.76), (2.45, 0.0, 0.82), "trim", bevel=0.04, segments=1)
	# beacons on a bar at the roof's front, amber markers on its front edge
	yr = k.y_of(WS1 + 0.03)
	zr = k.surface_z(WS1 + 0.03, 0.0)
	k.box("Trim_BeaconBar", (3.6, 0.36, 0.1), (0, yr, zr + 0.05), "trim", bevel=0.02, segments=1)
	if beacons:
		lamps = [k.lathe("b", [(0.0, 0.2), (0.12, 0.2), (0.24, 0.13), (0.28, 0.0)], 10, (x, yr, zr + 0.1), "amber", axis="Z") for x in (-1.45, 1.45)]
		join(lamps[1:], lamps[0], "Blinker_Beacons")
	marks = [k.box("m", (0.22, 0.06, 0.07), (x, yr + 0.2, zr + 0.05), "amber") for x in (-0.5, 0.0, 0.5)]  # on the bar's front
	join(marks[1:], marks[0], "Blinker_RoofMarkers")
	k.box("Glass_Rear", (2.6, 0.04, 0.55), (0, k.shell_info["rear"][0][1] - 0.012, 3.15), "glass", bevel=0.02, segments=1)


def dump_body(k, load="sand", tail_tape=True):
	yr = k.shell_info["rear"][0][1]
	ribs = []
	for side in (-1, 1):
		for u in (0.2, 0.42, 0.64, 0.86):
			ribs.append(k.box("r", (0.07, 0.15, 1.28), (side * (HW + 0.03), BODY_Y - u * BODY_L, 3.08), "trim"))
	join(ribs[1:], ribs[0], "Trim_BodyRibs")
	# reflective tape along the body's lower edge: alternating red and white
	reds, whites = [], []
	n = 11
	for i in range(n):
		u0, u1 = 0.02 + 0.96 * i / n, 0.02 + 0.96 * (i + 1) / n - 0.004
		(reds if i % 2 == 0 else whites).append([(u0, 2.3), (u1, 2.3), (u1, 2.42), (u0, 2.42)])
	k.decal("Red_Tape", reds, "red", off=0.006, step=0.6, max_edge=0.8)
	k.decal("White_Tape", whites, "white", off=0.006, step=0.6, max_edge=0.8)
	# the front wall stands higher, and the cab protector reaches forward over the cab's back
	k.box("Accent_FrontWall", (2 * HW - 0.1, 0.22, 0.5), (0, BODY_Y - 0.08, BODY_TOP + 0.22), "accent", bevel=0.04, segments=1)
	k.box("Accent_CabProtector", (2 * HW - 0.5, 1.2, 0.1), (0, BODY_Y + 0.5, BODY_TOP + 0.42), "accent", rot=(math.radians(-6), 0, 0), bevel=0.03, segments=1)
	# the tailgate: hinges at its top, a seam round it, tape along its bottom
	gate = [k.box("h", (0.3, 0.14, 0.22), (side * 2.3, yr - 0.05, BODY_TOP - 0.12), "trim") for side in (-1, 1)]
	gate += [k.box("s", (2 * HW - 0.5, 0.03, 0.05), (0, yr - 0.012, BODY_TOP - 0.3), "trim")]
	join(gate[1:], gate[0], "Trim_Tailgate")
	if tail_tape:
		tape_r, tape_w = [], []
		for i in range(6):
			x = -2.5 + i * 1.0
			(tape_r if i % 2 == 0 else tape_w).append(k.box("t", (0.96, 0.03, 0.14), (x, yr - 0.012, BODY_ZB + 0.16), "red" if i % 2 == 0 else "white"))
		join(tape_r[1:], tape_r[0], "Red_TailTape"); join(tape_w[1:], tape_w[0], "White_TailTape")
	# the load: a heap of sand over the rails
	if load == "sand":
		k.sphere("Tan_Sand", 1.0, (0, BODY_Y - BODY_L / 2, BODY_TOP - 0.38), "tan", scale=(2.5, 2.0, 0.5), segs=12, rings=6)


def chassis(k, spreader=True):
	rails = [k.box("r", (0.3, 10.3, 0.48), (x, -0.15, 1.5), "trim") for x in (-0.95, 0.95)]
	rails += [k.box("s", (0.3, BODY_L - 0.1, 0.46), (x, BODY_Y - BODY_L / 2, 1.97), "trim") for x in (-0.95, 0.95)]  # the dump body's sub-frame
	join(rails[1:], rails[0], "Trim_Frame")
	k.cyl("Chrome_Hoist", 0.16, 0.5, (0, BODY_Y - 0.5, 1.95), "chrome", axis="Z", verts=10)
	# curved fenders over the drive axles, mud flaps behind them
	y1, y2 = -1.9, -4.15
	r, t = R + 0.17, 0.08
	path = [(y1, a) for a in (15, 40, 65, 90)] + [(y2, a) for a in (90, 115, 140, 165)]
	out = []
	for side in (-1, 1):
		verts, faces = [], []
		for (yc, deg) in path:
			c, s_ = math.cos(math.radians(deg)), math.sin(math.radians(deg))
			for (rr, x) in ((r, 2.15), (r + t, 2.15), (r + t, 3.22), (r, 3.22)):
				verts.append((side * x, yc + rr * c, R + rr * s_))
		n = len(path)
		for i in range(n - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((0, 1, 2, 3)); last = (n - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
		out.append(mesh_object("g", verts, faces, [k.M["paint"]]))
	join(out[1:], out[0], "Body_Fenders")
	flaps = [k.box("f", (0.95, 0.05, 0.85), (side * 2.7, -5.36, 0.9), "trim") for side in (-1, 1)]
	join(flaps[1:], flaps[0], "Trim_MudFlaps")
	k.box("Trim_LampBar", (4.8, 0.12, 0.3), (0, -5.55, 1.05), "trim", bevel=0.02, segments=1)
	tl = [k.box("t", (0.46, 0.06, 0.22), (side * 2.05, -5.62, 1.05), "tail", bevel=0.02, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	rv = [k.box("v", (0.22, 0.05, 0.16), (side * 1.55, -5.62, 1.05), "white", bevel=0.02, segments=1) for side in (-1, 1)]
	join(rv[1:], rv[0], "White_Reverse")
	k.box("White_Plate", (0.8, 0.04, 0.26), (-0.75, -5.62, 1.05), "white", bevel=0.02, segments=1)
	if not spreader:
		return
	# the spreader: a chute under the tailgate down to a spinner disc, between the frame rails and
	# under the body's overhang (behind it would make the truck longer than its collision box)
	k.lathe("Trim_Spreader", [(0.0, 0.32), (0.42, 0.12), (0.42, 0.0)], 12, (0.0, -5.3, BODY_ZB - 0.02), "trim", axis="Z", side=-1)
	k.cyl("Chrome_Spinner", 0.34, 0.05, (0.0, -5.3, BODY_ZB - 0.49), "chrome", axis="Z", verts=12)


def blade(k):
	"""A curved moldboard, concave to the front, angled across the road; built at the origin and placed."""
	face = [(0.0, 0.0), (-0.12, 0.3), (-0.18, 0.65), (-0.17, 1.0), (-0.1, 1.3), (0.06, 1.55)]  # (forward, up)
	back = [(y - 0.09, z) for (y, z) in face[::-1]]
	half = 3.1
	board = k.extrude_profile("Accent_Blade", face + back, -half, half, "accent")
	place(board, BLADE_YAW, (0, BLADE_Y, BLADE_Z))
	edge = k.box("Trim_CuttingEdge", (2 * half, 0.1, 0.16), (0, 0.02, 0.06), "trim")
	place(edge, BLADE_YAW, (0, BLADE_Y, BLADE_Z))
	# red markers on the face near each end, following its curve
	marks = []
	for xc in (-2.8, -2.25, 2.25, 2.8):
		strip = [(y + 0.012, z) for (y, z) in face[1:5]]
		prof = strip + [(y - 0.01, z) for (y, z) in strip[::-1]]
		m = k.extrude_profile("m", prof, xc - 0.17, xc + 0.17, "red")
		marks.append(place(m, BLADE_YAW, (0, BLADE_Y, BLADE_Z)))
	join(marks[1:], marks[0], "Red_BladeMarkers")
	# blade guides: rods up from the top corners, red balls on top
	rods, balls = [], []
	for side in (-1, 1):
		x = side * (half - 0.15)
		c, s = math.cos(BLADE_YAW), math.sin(BLADE_YAW)
		px, py = x * c - (-0.12) * s, x * s + (-0.12) * c + BLADE_Y
		rods.append(k.cyl("r", 0.03, 1.3, (px, py, BLADE_Z + 1.5 + 0.65), "trim", axis="Z", verts=6))
		balls.append(k.sphere("b", 0.09, (px, py, BLADE_Z + 2.85), "red", segs=6, rings=4))
	join(rods[1:], rods[0], "Trim_BladeGuides"); join(balls[1:], balls[0], "Red_GuideBalls")
	# push arms from the blade's back to the frame, a lift tower and ram at the middle
	yb = k_front[0]
	arms = [k.tube("a", [(side * 1.1, BLADE_Y - 0.3, BLADE_Z + 0.5), (side * 0.95, 4.95, 1.5)], 0.1, "trim", segs=6) for side in (-1, 1)]
	arms.append(k.box("t", (0.5, 0.25, 0.7), (0, yb - 0.05, 1.0), "trim"))   # the lift tower, up into the nose
	join(arms[1:], arms[0], "Trim_PushFrame")
	k.tube("Chrome_LiftRam", [(0, yb + 0.05, 1.15), (0, BLADE_Y - 0.2, BLADE_Z + 1.2)], 0.07, "chrome", segs=8)


k_front = [0.0]


def build(k):
	k.shell(cab_profile(), CAB_L, YF, CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=X - W / 2 - 0.05, stations=12,
		extra_u=[d + o for d in DOOR for o in (-0.0032, 0.0032)] + CREASES, samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	k_front[0] = k.shell_info["front"][0][1]
	front(k)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(body_profile(), BODY_L, BODY_Y, [("load", 0.03, 0.97, 7.35, 10)], region_mats={"paint": "accent", "load": "trim"}, corners=(1, 5),
		recess={"load": 1.0}, cap_front=0.03, cap_rear=0.07, stations=6, samples=[1, 1, 1, 1, 1, 2, 1, 2, 1, 1])
	dump_body(k)
	k.split_shell({"accent": "Accent_Body", "trim": "Trim_BodyLiner"})
	k.wheels(style="disc", caliper=False, dish=0.06, segs=12, tire_profile=0.38)
	chassis(k)
	blade(k)
