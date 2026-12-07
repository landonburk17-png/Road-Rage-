"""Van: a parcel delivery van (Parcel Rocket): the ice cream van's one-box shell with a short sloped
nose, square headlamps either side of a dark grille, a long cab door and a tall plain box in the paint
colour, dark bumpers and rub strips, split rear doors with tall tail lamps. The collection's van wears
the courier's livery: a stripe in the accent colour that ends in an arrow pointing ahead, a white
parcel badge with its tape, and a roof box in the accent colour.

It is also the traffic's delivery van (TrafficBodies Commuter), so it stays light, and the livery and
the roof box are props (`_Prop_`): traffic vans are plain."""
from kit import join
from IceCream import van_profile, van_regions

PAINT, ACCENT = (67, 75, 194), (255, 165, 72)
L, YF = 9.0, 4.5
HW = 2.75
WHEEL_Y = (2.9, -2.6)
WS0, WS1 = 1.2 / L, 2.2 / L       # windscreen base and top
BOX_U = 4.1 / L                   # the cab door ends, the box starts
DOOR = (WS1 + 0.008, BOX_U - 0.004)
UF, UR = (YF - WHEEL_Y[0]) / L, (YF - WHEEL_Y[1]) / L
ARCH = 1.0 / L                    # half an arch opening, in u


def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (2.0, 0.08, 0.42), (0, yf - 0.03, 1.12), "trim", bevel=0.04, segments=1)
	bars = [k.box("b", (1.84, 0.05, 0.05), (0, yf + 0.01, 1.0 + i * 0.12), "trim") for i in range(3)]
	join(bars[1:], bars[0], "Trim_GrilleBars")
	lamps, bez, bl = [], [], []
	for side in (-1, 1):
		lamps.append(k.box("l", (0.56, 0.06, 0.3), (side * 1.82, yf - 0.02, 1.2), "head", bevel=0.04, segments=1))
		bez.append(k.box("z", (0.66, 0.05, 0.4), (side * 1.82, yf - 0.045, 1.2), "trim", bevel=0.04, segments=1))
		bl.append(k.box("a", (0.3, 0.05, 0.13), (side * 2.28, yf - 0.03, 0.9), "amber", bevel=0.02, segments=1))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Trim_LampBezels"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Trim_BumperFront", (2 * HW + 0.06, 0.34, 0.34), (0, yf + 0.05, 0.6), "trim", bevel=0.08, segments=2)


def cab_bits(k):
	ym = k.y_of(WS1 + 0.02)
	mirrors = []
	for side in (-1, 1):
		mirrors.append(k.box("m", (0.12, 0.24, 0.5), (side * (HW + 0.24), ym, 2.45), "trim", bevel=0.03, segments=1))
		mirrors.append(k.box("a", (0.28, 0.06, 0.06), (side * (HW + 0.1), ym, 2.3), "trim"))
	join(mirrors[1:], mirrors[0], "Trim_Mirrors")
	hu = DOOR[1] - 0.03
	handles = [k.box("h", (0.05, 0.26, 0.07), (side * (k.side_x(hu, 1.6) + 0.008), k.y_of(hu), 1.6), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	# black rub strips between the arches, where kerbs and trolleys hit
	k.decal("Trim_RubStrip", [[(UF + ARCH + 0.01, 0.98), (UR - ARCH - 0.01, 0.98), (UR - ARCH - 0.01, 1.14), (UF + ARCH + 0.01, 1.14)]],
		"trim", off=0.01, step=0.8, max_edge=1.0)


def livery(k):
	"""The courier's stripe ending in an arrow pointing ahead, and a parcel badge with its tape."""
	ub, ut, u1 = BOX_U + 0.065, BOX_U + 0.008, 0.955   # arrow base, its tip, the stripe's tail end
	# the box side is two flat strips meeting at a ring point halfway up: a flat decal across that
	# crease would sink under it, so the livery sits wholly on the upper strip
	crease = max(z for (x, z, s) in k.shell_info["ring"](0.7) if 7.2 < s < 7.8)
	z0 = crease + 0.16
	z1 = z0 + 0.36
	zm = (z0 + z1) / 2
	arrow = [(u1, z0), (ub, z0), (ub, z0 - 0.12), (ut, zm), (ub, z1 + 0.12), (ub, z1), (u1, z1)]
	k.decal("Accent_Prop_Stripe", [arrow], "accent", off=0.008, step=0.8, max_edge=1.0)
	pu0, pu1 = 0.76, 0.83
	k.decal("White_Prop_Parcel", [[(pu0, z0 + 0.06), (pu1, z0 + 0.06), (pu1, z1 - 0.06), (pu0, z1 - 0.06)]], "white", off=0.014, step=0.8, max_edge=1.0)
	pm = (pu0 + pu1) / 2
	tape = [[(pm - 0.0035, z0 + 0.06), (pm + 0.0035, z0 + 0.06), (pm + 0.0035, z1 - 0.06), (pm - 0.0035, z1 - 0.06)],
		[(pu0, zm - 0.025), (pu1, zm - 0.025), (pu1, zm + 0.025), (pu0, zm + 0.025)]]
	k.decal("Accent_Prop_ParcelTape", tape, "accent", off=0.02, step=0.8, max_edge=1.0)


def roof_box(k):
	y0, y1 = -0.1, -3.3
	zr = k.surface_z(k.u_of((y0 + y1) / 2), 0.0)
	k.box("Accent_Prop_RoofBox", (3.9, y0 - y1, 0.3), (0, (y0 + y1) / 2, zr + 0.18), "accent", bevel=0.1, segments=2)
	feet = [k.box("f", (3.6, 0.12, 0.06), (0, y, zr + 0.02), "trim") for y in (y0 - 0.4, y1 + 0.4)]
	join(feet[1:], feet[0], "Trim_Prop_RoofRails")


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Trim_RearDoorSeam", (0.04, 0.05, 2.2), (0, yr - 0.02, 2.75), "trim")
	handles = [k.box("h", (0.08, 0.05, 0.36), (side * 0.18, yr - 0.03, 2.5), "chrome") for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_RearHandles")
	tl = [k.box("t", (0.3, 0.06, 0.9), (side * (HW - 0.28), yr - 0.02, 1.45), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 1.02), "white", bevel=0.02, segments=1)
	k.box("Trim_BumperRear", (2 * HW + 0.06, 0.32, 0.34), (0, yr - 0.06, 0.6), "trim", bevel=0.08, segments=2)
	k.box("Trim_Step", (1.6, 0.3, 0.08), (0, yr - 0.24, 0.42), "trim")


def build(k):
	prof = van_profile(hw=HW, roof_z=4.0, belt=1.68, ws0=WS0, ws1=WS1, length=L, wheel_y=WHEEL_Y, r=0.8)
	k.shell(prof, L, YF, van_regions(WS0, WS1, BOX_U, DOOR, box=None), region_mats={"seam": "trim"}, corners=(1, 5),
		recess={"seam": 0.012}, cap_front=0.12, cap_rear=0.05, stations=12, arch_verts=24, cap_steps=(2, 1),
		extra_u=[d + o for d in DOOR for o in (-0.0025, 0.0025)] + [WS0 - 0.006, WS1 + 0.006], samples=[1, 1, 1, 2, 1, 1, 1, 2, 2, 1])
	cab_bits(k)
	livery(k)
	front(k)
	rear(k)
	roof_box(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body"})
	k.wheels(style="disc", caliper=False, dish=0.05, segs=12, tire_profile=0.36, lite=True)
