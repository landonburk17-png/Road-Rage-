"""IceCream: an ice cream van (Sweet Tooth): a cab-forward van with a short rounded nose, round lamps
in chrome bezels and a chrome bumper, a steep windscreen and a cab in the paint colour; behind it a
tall white box over a painted skirt with a stripe in the accent colour. On the kerb side (the right)
a serving hatch with a chrome counter under a striped awning (accent and white), on the left a row of
sprinkles; up top a loudspeaker horn over the cab and a giant cone with two scoops, one in each of the
car's colours, and a cherry.

`van_profile` and `van_regions` are the van shell other van bodies can start from."""
import math
import numpy as np
from kit import P, join, car_profile

PAINT, ACCENT = (255, 150, 190), (120, 220, 230)
L, YF = 8.8, 4.4
R, W, X = 0.8, 0.72, 2.51
WHEEL_Y = (2.8, -2.5)
HW = 2.75
WS0, WS1 = (YF - 3.2) / L, (YF - 2.2) / L    # windscreen base and top
BOX_U = (YF - 0.3) / L                       # where the cab ends and the box starts
DOOR = (WS1 + 0.008, BOX_U - 0.004)
HATCH = ((YF + 0.4) / L, (YF + 3.4) / L, 2.5, 3.55)   # the serving hatch: u0, u1, z0, z1 (right side)


def van_profile(hw=HW, roof_z=4.02, belt=1.75, ws0=WS0, ws1=WS1, length=L, wheel_y=WHEEL_Y, r=R, y_front=None):
	"""A van's sides run straight up from the skirt to the roof: the shoulder's inner edge sits just
	inside its crest everywhere (xi_in 0.06, no pinch over the wheels), so the box's upper sides stay
	flush. The arch tops stay under the shoulder (fender_skin). y_front: where the shell's nose is, when
	it isn't the whole car (a cab in front of a separate box); a wheel behind it is left out."""
	yf = length / 2 if y_front is None else y_front
	uf, ur = (yf - wheel_y[0]) / length, min((yf - wheel_y[1]) / length, 0.9)
	return car_profile(length, hw, uf, ur, r, r, belt=belt, nose_z=1.5, hood_z=1.82, deck_z=roof_z - 0.07,
		tail_z=roof_z - 0.07, roof_z=roof_z, ws0=ws0, ws1=ws1, rw0=0.985, rw1=1.0, sill_x=hw - 0.12,
		roof_x=hw - 0.2, zb=0.45, nose_hw=hw - 0.15, tail_hw=hw - 0.03, waist=0.0, crown=0.04, hood_crown=0.03,
		fender_skin=0.12, xs=0.98, xi_in=0.06, tail_roof=0.97, ws_shape=(0.38, 0.8), nose_round=0.12)


def van_regions(ws0=WS0, ws1=WS1, box_u=BOX_U, door=DOOR, box="white"):
	"""Windscreen, cab door glass and seams; the box above the shoulder in `box` (None: the paint)."""
	def door_glass(u, s):
		if 7.12 <= s <= 7.82 and ws1 + 0.02 <= u <= box_u - 0.02:
			return "glass"
	def seam(u, s):
		if 1.6 <= s <= 7.0 and any(abs(u - d) < 0.0025 for d in door):
			return "seam"
	regs = [("glass", ws0 + 0.006, ws1 - 0.004, 8.12, 10), door_glass, seam]
	if box:
		regs.append((box, box_u, 1.0, 5.0, 10.0))
	return regs


def front(k, bumper="chrome"):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (1.9, 0.08, 0.36), (0, yf - 0.03, 1.12), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (1.8, 0.06, 0.05), (0, yf + 0.01, 1.04 + i * 0.08), "chrome") for i in range(3)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	rims, lenses, bl = [], [], []
	for side in (-1, 1):
		x = side * 1.95
		c = (x, yf - 0.06, 1.2)
		rims.append(k.lathe("r", [(-0.06, 0.25), (0.05, 0.25), (0.07, 0.21), (0.07, 0.18), (-0.06, 0.18)], 12, c, "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.19), (0.05, 0.14), (0.07, 0.0)], 12, c, "head", axis="Y"))
		bl.append(k.box("a", (0.3, 0.05, 0.14), (side * 1.4, yf - 0.03, 0.82), "amber", bevel=0.02, segments=1))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	name = "Chrome_BumperFront" if bumper == "chrome" else "Trim_BumperFront"
	k.box(name, (2 * HW + 0.08, 0.32, 0.3), (0, yf + 0.06, 0.55), bumper, bevel=0.06, segments=2)


def cab_bits(k):
	ym = k.y_of(WS1 + 0.02)
	mirrors = []
	for side in (-1, 1):
		mirrors.append(k.box("m", (0.12, 0.26, 0.56), (side * (HW + 0.24), ym, 2.4), "trim", bevel=0.03, segments=1))
		mirrors.append(k.box("a", (0.28, 0.06, 0.06), (side * (HW + 0.1), ym, 2.3), "trim"))
	join(mirrors[1:], mirrors[0], "Trim_Mirrors")
	hu = DOOR[1] - 0.03
	handles = [k.box("h", (0.05, 0.26, 0.07), (side * (k.side_x(hu, 1.55) + 0.008), k.y_of(hu), 1.55), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")


def rear(k, bumper="chrome"):
	yr = k.shell_info["rear"][0][1]
	k.box("White_RearDoors", (2 * HW - 0.3, 0.04, 2.05), (0, yr - 0.015, 2.87), "white")   # the end cap is the paint: doors above the skirt
	k.box("Trim_RearDoorSeam", (0.04, 0.05, 2.0), (0, yr - 0.03, 2.87), "trim")
	tl = [k.box("t", (0.3, 0.06, 0.85), (side * (HW - 0.3), yr - 0.02, 1.4), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 0.98), "white", bevel=0.02, segments=1)
	name = "Chrome_BumperRear" if bumper == "chrome" else "Trim_BumperRear"
	k.box(name, (2 * HW + 0.08, 0.3, 0.3), (0, yr - 0.08, 0.55), bumper, bevel=0.06, segments=2)


def hatch(k):
	"""The serving hatch on the right: glass in a chrome frame, a counter under it, a striped awning."""
	u0, u1, z0, z1 = HATCH
	um, zm = (u0 + u1) / 2, (z0 + z1) / 2
	ya, yb = k.y_of(u0), k.y_of(u1)
	x = k.side_x(um, zm)
	k.box("Glass_Hatch", (0.04, ya - yb, z1 - z0), (x + 0.012, (ya + yb) / 2, zm), "glass")
	fr = [k.box("t", (0.07, ya - yb + 0.14, 0.07), (x + 0.03, (ya + yb) / 2, z), "chrome") for z in (z0 - 0.035, z1 + 0.035)]
	fr += [k.box("s", (0.07, 0.07, z1 - z0), (x + 0.03, y, zm), "chrome") for y in (ya + 0.035, yb - 0.035)]
	join(fr[1:], fr[0], "Chrome_HatchFrame")
	k.box("Chrome_Counter", (0.5, ya - yb + 0.2, 0.08), (x + 0.25, (ya + yb) / 2, z0 - 0.1), "chrome", bevel=0.02, segments=1)
	# the awning: six slats sloping down and out, alternating accent and white
	n = 6
	step = (ya - yb + 0.4) / n
	ac, wh = [], []
	tilt = math.radians(28)
	for i in range(n):
		y = ya + 0.2 - (i + 0.5) * step
		slat = k.box("a", (0.95, step + 0.004, 0.05), (x + 0.42, y, z1 + 0.2), "accent" if i % 2 == 0 else "white", rot=(0, tilt, 0))
		(ac if i % 2 == 0 else wh).append(slat)
	join(ac[1:], ac[0], "Accent_Awning"); join(wh[1:], wh[0], "White_Awning")
	# its scalloped hem: a half-round flap hanging under each slat's outer edge
	hem_a, hem_w = [], []
	hx = x + 0.42 + 0.475 * math.cos(tilt)
	hz = z1 + 0.2 - 0.475 * math.sin(tilt) - 0.04
	for i in range(n):
		y = ya + 0.2 - (i + 0.5) * step
		rr = step * 0.47
		prof = [(y + rr * math.cos(a), hz + rr * math.sin(a)) for a in np.linspace(math.pi, 2 * math.pi, 7)]
		hem = k.extrude_profile("h", prof, hx - 0.015, hx + 0.015, "accent" if i % 2 == 0 else "white")
		(hem_a if i % 2 == 0 else hem_w).append(hem)
	join(hem_a, ac[0]); join(hem_w, wh[0])


def stripes(k):
	# the left side's stripe along the box, the skirt stripe on both sides, sprinkles on the left
	k.decal("Accent_Stripe", [[(BOX_U + 0.02, 1.88), (0.96, 1.88), (0.96, 2.12), (BOX_U + 0.02, 2.12)]], "accent", off=0.006, sides=(-1,), step=0.6, max_edge=0.8)
	k.decal("Accent_SkirtStripe", [[(0.12, 0.72), (0.95, 0.72), (0.95, 0.86), (0.12, 0.86)]], "accent", off=0.006, step=0.6, max_edge=0.8)
	cols = {"accent": [], "red": [], "paint": []}
	keys = ["accent", "paint", "red"]
	rng = np.random.default_rng(7)
	for i in range(16):
		u = BOX_U + 0.05 + (0.9 - BOX_U) * (i + rng.uniform(0.1, 0.9)) / 16
		z = 2.45 + 1.1 * rng.uniform()
		a = rng.uniform(0, math.pi)
		du, dz = 0.12 * math.cos(a) / L, 0.12 * math.sin(a)
		nu, nz = -0.035 * math.sin(a) / L, 0.035 * math.cos(a)
		cols[keys[i % 3]].append([(u - du - nu, z - dz - nz), (u + du - nu, z + dz - nz), (u + du + nu, z + dz + nz), (u - du + nu, z - dz + nz)])
	k.decal("Accent_Sprinkles", cols["accent"], "accent", off=0.008, sides=(-1,), step=1.0, max_edge=1.0)
	k.decal("Red_Sprinkles", cols["red"], "red", off=0.008, sides=(-1,), step=1.0, max_edge=1.0)
	k.decal("Body_Sprinkles", cols["paint"], "paint", off=0.008, sides=(-1,), step=1.0, max_edge=1.0)


def roof_bits(k):
	# the giant cone: a wafer cone on a stand, two scoops, a cherry
	y = -1.0
	zr = k.surface_z(k.u_of(y), 0.0)
	k.cyl("Trim_ConeStand", 0.3, 0.16, (0, y, zr + 0.06), "trim", axis="Z", verts=12)
	k.lathe("Tan_Cone", [(0.0, 0.0), (0.0, 0.12), (1.0, 0.56), (1.08, 0.62), (1.12, 0.6), (1.12, 0.0)], 14, (0, y, zr + 0.12), "tan", axis="Z")
	# raised ridges round the wafer, in its own colour: they catch the light like a waffle's pattern
	rings = [k.lathe("w", [(t - 0.03, 0.12 + 0.44 * (t - 0.03) - 0.01), (t, 0.12 + 0.44 * t + 0.025),
		(t + 0.03, 0.12 + 0.44 * (t + 0.03) - 0.01)], 14, (0, y, zr + 0.12), "tan", axis="Z", closed=True)
		for t in (0.28, 0.52, 0.76)]
	join(rings[1:], rings[0], "Tan_ConeRidges")
	zc = zr + 0.12 + 1.12
	k.sphere("Body_Scoop", 0.7, (0, y, zc + 0.3), "paint", scale=(1, 1, 0.9), segs=14, rings=8)
	# a drippy rim where the first scoop sits on the cone
	drip = k.lathe("Body_ScoopRim", [(-0.12, 0.62), (0.0, 0.72), (0.1, 0.68), (0.12, 0.5), (-0.12, 0.5)], 14, (0, y, zc + 0.06), "paint", axis="Z", closed=True)
	for v in drip.data.vertices:
		dx, dy = v.co.x, v.co.y - y
		ang = math.atan2(dy, dx)
		if v.co.z < zc + 0.0:
			v.co.z -= 0.1 * max(0.0, math.sin(ang * 5))
	drip.data.update()
	k.sphere("Accent_Scoop", 0.55, (0.12, y - 0.05, zc + 0.98), "accent", scale=(1, 1, 0.9), segs=14, rings=8)
	k.sphere("Red_Cherry", 0.2, (0.18, y - 0.08, zc + 1.62), "red", segs=10, rings=6)
	k.tube("Trim_CherryStem", [(0.2, y - 0.08, zc + 1.78), (0.26, y - 0.1, zc + 1.95), (0.36, y - 0.12, zc + 2.02)], 0.025, "trim", segs=5)
	# the loudspeaker over the cab, pointing ahead
	ys = k.y_of(WS1 + 0.07)
	zs = k.surface_z(WS1 + 0.07, 0.0)
	k.box("Trim_SpeakerStand", (0.18, 0.18, 0.3), (0, ys, zs + 0.12), "trim")
	k.lathe("Chrome_Speaker", [(-0.25, 0.0), (-0.25, 0.12), (0.05, 0.14), (0.2, 0.24), (0.3, 0.36), (0.3, 0.3), (0.18, 0.2), (0.05, 0.08), (0.05, 0.0)],
		12, (0, ys, zs + 0.42), "chrome", axis="Y", closed=True)
	k.cyl("Trim_SpeakerMouth", 0.28, 0.02, (0, ys + 0.28, zs + 0.42), "trim", axis="Y", verts=12)


def build(k):
	prof = van_profile()
	k.shell(prof, L, YF, van_regions(), region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.12, cap_rear=0.05, stations=14,
		extra_u=[d + o for d in DOOR for o in (-0.0025, 0.0025)] + [WS0 - 0.006, WS1 + 0.006], samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	stripes(k)
	front(k)
	cab_bits(k)
	hatch(k)
	rear(k)
	roof_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body", "white": "White_Box"})
	k.wheels(style="disc", caliper=False, dish=0.05, segs=14, tire_profile=0.36)
