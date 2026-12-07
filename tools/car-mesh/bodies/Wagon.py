"""Wagon: a long-roof sixties station wagon (Coastliner, Fresh Start): a wide chrome grille between
round lamps in chrome bezels, a chrome bumper, a roof in the accent colour that runs almost to the
tail, three side windows, wood-look panels in the accent colour on the
doors, an upright tailgate with a big window between tall tail lamps. The collection's wagon carries
a chrome roof rack with two surfboards (one white with a stripe in the paint colour and a fin, one in
the accent colour).

It is also the traffic's wagon (TrafficBodies Sedan), so it stays light; the rack and the boards are
props (`_Prop_`), and traffic cars take the paint for the accent, so their roofs and panels match."""
import math
from kit import join, car_profile

PAINT, ACCENT = (52, 195, 180), (255, 224, 172)
L, YF = 9.3, 4.65
HW = 2.55
R, W, X = 0.8, 0.72, 2.36
UF, UR = (YF - 3.15) / L, (YF + 3.1) / L
WS0, WS1 = 3.15 / L, 4.3 / L       # windscreen base and top
RW0 = 0.97                         # the roof ends; the tailgate is the tail's upright face
DOOR = (0.335, 0.555, 0.745)       # front door's front edge, its rear edge (B-pillar), rear door's rear edge
D_PILLAR = 0.952

prof = car_profile(L, HW, UF, UR, R, R, belt=1.55, nose_z=1.46, hood_z=1.68, deck_z=2.8, tail_z=2.78,
	roof_z=2.86, ws0=WS0, ws1=WS1, rw0=RW0, rw1=1.0, sill_x=HW - 0.24, roof_x=HW - 0.5, zb=0.42,
	nose_hw=HW - 0.12, tail_hw=HW - 0.08, waist=0.03, crown=0.07, hood_crown=0.04, fender_skin=0.12,
	xs=0.96, xi_f=X - W / 2 - 0.08, xi_r=X - W / 2 - 0.08, ws_shape=(0.4, 0.82), tail_roof=0.97, nose_round=0.08)


def side_glass(u, s):
	if 7.08 <= s <= 7.78 and WS0 + 0.014 <= u <= D_PILLAR:
		if any(abs(u - p) < 0.009 for p in DOOR[1:]):
			return None  # B- and C-pillars stay in the paint
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 6.82 and any(abs(u - d) < 0.0026 for d in DOOR[1:]):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("roof", WS1 - 0.004, 0.985, 7.84, 10),
	seam,
]
MATS = {"seam": "trim", "roof": "accent"}


def front(k):
	yf = k.shell_info["front"][0][1]
	gz = 1.06
	k.box("Trim_Grille", (2.5, 0.08, 0.4), (0, yf - 0.02, gz), "trim", bevel=0.03, segments=1)
	bars = [k.box("b", (2.62, 0.07, 0.06), (0, yf + 0.02, gz + dz), "chrome", bevel=0.02, segments=1) for dz in (-0.2, 0.0, 0.2)]
	join(bars[1:], bars[0], "Chrome_Grille")
	rims, lenses, bl = [], [], []
	for side in (-1, 1):
		c = (side * 1.86, yf - 0.03, gz + 0.02)
		rims.append(k.lathe("r", [(-0.06, 0.27), (0.05, 0.27), (0.06, 0.21), (-0.06, 0.21)], 10, c, "chrome", axis="Y", closed=True))
		lenses.append(k.lathe("l", [(0.0, 0.0), (0.0, 0.21), (0.04, 0.15), (0.06, 0.0)], 10, c, "head", axis="Y"))
		bl.append(k.box("a", (0.3, 0.05, 0.1), (side * 1.55, yf + 0.1, 0.62), "amber", bevel=0.02, segments=1))
	join(rims[1:], rims[0], "Chrome_LampRims"); join(lenses[1:], lenses[0], "Headlight"); join(bl[1:], bl[0], "Blinker_Front")
	k.wrap("Chrome_BumperFront", "front", 0.07, 0.48, 0.72, "chrome", off=0.0, depth=0.1, n_side=3, steps=3)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	k.box("Glass_Tailgate", (2 * HW - 1.3, 0.04, 0.72), (0, yr - 0.01, 2.3), "glass")
	k.box("Chrome_TailgateStrip", (2 * HW - 1.4, 0.05, 0.07), (0, yr - 0.02, 1.62), "chrome", bevel=0.02, segments=1)
	tl = [k.box("t", (0.26, 0.05, 0.8), (side * (HW - 0.3), yr - 0.02, 1.4), "tail", bevel=0.03, segments=1) for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 1.04), "white", bevel=0.02, segments=1)
	k.wrap("Chrome_BumperRear", "rear", 0.93, 0.48, 0.72, "chrome", off=0.0, depth=0.1, n_side=3, steps=3)


def sides(k):
	u = WS0 + 0.03
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	m = []
	for side in (-1, 1):
		m.append(k.box("m", (0.12, 0.2, 0.16), (side * (x7 + 0.3), y, z7 + 0.16), "chrome"))
		m.append(k.box("s", (0.26, 0.05, 0.05), (side * (x7 + 0.12), y, z7 + 0.12), "chrome"))
	join(m[1:], m[0], "Chrome_Mirrors")
	hz = 1.36
	handles = [k.box("h", (0.05, 0.24, 0.06), (side * (k.side_x(d, hz) + 0.01), k.y_of(d), hz), "chrome")
		for d in (DOOR[1] - 0.03, DOOR[2] - 0.03) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")
	# wood-look panels on the doors, between the arches
	r = 0.12
	def panel(u0, u1, z0, z1):
		du = r / L
		pts = []
		for (cu, cz, a0) in ((u1 - du, z1 - r, 0), (u0 + du, z1 - r, 90), (u0 + du, z0 + r, 180), (u1 - du, z0 + r, 270)):
			for a in (a0, a0 + 45, a0 + 90):
				t = math.radians(a)
				pts.append((cu + du * math.cos(t), cz + r * math.sin(t)))
		return pts
	k.decal("Accent_WoodPanels", [panel(DOOR[0] + 0.012, DOOR[1] - 0.006, 0.86, 1.3), panel(DOOR[1] + 0.006, DOOR[2] - 0.012, 0.86, 1.3)],
		"accent", off=0.014, step=0.45, max_edge=0.5)


def rack(k):
	"""A chrome rack across the roof and two surfboards: props."""
	bars, feet = [], []
	ys = (k.y_of(WS1 + 0.06), k.y_of(0.9))
	zr = prof["z10"](0.7)
	for y in ys:
		bars.append(k.box("b", (2 * HW - 1.0, 0.1, 0.07), (0, y, zr + 0.26), "chrome"))
		for side in (-1, 1):
			feet.append(k.box("f", (0.08, 0.1, 0.26), (side * (HW - 0.62), y, zr + 0.12), "chrome"))
	join(feet, bars[0]); join(bars[1:], bars[0], "Chrome_Prop_RoofRack")
	zb = zr + 0.3
	def board(name, x0, half, u0, u1, mat):
		us = [u0 + (u1 - u0) * t for t in (0.0, 0.04, 0.16, 0.4, 0.7, 0.92, 1.0)]
		shape = {0: 0.15, 1: 0.55, 2: 0.85, 3: 1.0, 4: 0.95, 5: 0.75, 6: 0.4}
		return k.pod(name, us, lambda u: half * shape[min(range(7), key=lambda i: abs(us[i] - u))], lambda u: 0.1,
			lambda u: zb, mat, ex=2.2, ring=10, x0=x0)
	board("White_Prop_Surfboard", -0.6, 0.6, WS1 - 0.05, 0.99, "white")
	board("Accent_Prop_Surfboard", 0.75, 0.45, WS1 + 0.01, 0.95, "accent")
	# a stripe in the paint colour down the white board, and its fin, swept back over the tail
	k.pod("Body_Prop_SurfStripe", [WS1 - 0.035, 0.6, 0.975], lambda u: 0.07, lambda u: 0.012, lambda u: zb + 0.095, "paint", ex=4, ring=6, x0=-0.6)
	yt = k.y_of(0.93)
	k.extrude_profile("Body_Prop_SurfFin", [(yt + 0.3, zb + 0.1), (yt - 0.15, zb + 0.1), (yt - 0.2, zb + 0.48), (yt - 0.05, zb + 0.46)], -0.63, -0.57, "paint")


def build(k):
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.14, cap_rear=0.1, arch_x_in=X - W / 2 - 0.05, stations=12, arch_verts=24, cap_steps=(2, 2),
		extra_u=[d + o for d in DOOR[1:] for o in (-0.0026, 0.0026)] + [p + o for p in DOOR[1:] for o in (-0.009, 0.009)],
		samples=[1, 1, 2, 1, 1, 1, 1, 2, 2, 2])
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body", "accent": "Accent_Roof"})
	front(k)
	rear(k)
	sides(k)
	rack(k)
	k.wheels(style="classic", caliper=False, dish=0.04, segs=12, tire_profile=0.36, lite=True)
