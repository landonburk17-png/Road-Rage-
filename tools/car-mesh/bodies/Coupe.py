"""Coupe: a modern grand-touring fastback (Slipstream GT): a low nose with slim lamps and a wide lower
intake over a splitter, fenders that rise above the hood, a long door, a fastback roof that runs down
to a short ducktail, intakes ahead of the wide rear haunches, a full-width tail lamp, a black diffuser
with twin round pipes and five-spoke wheels, staggered (bigger at the back).

It is also the traffic's coupe (TrafficBodies), so it stays light, and what makes the collection's
car special is named `_Prop_`: the rear wing on its stands and the twin stripes over the hood and roof.
Traffic cars leave those off (CarBody.build's `props = false`)."""
import numpy as np
from kit import join, car_profile

PAINT, ACCENT = (122, 81, 239), (153, 249, 210)
L, YF = 8.8, 4.4
UF, UR = 0.1705, 0.8239
RF, WF, XF = 0.8, 0.72, 2.2
RR, WR, XR = 0.86, 0.85, 2.17
WS0, WS1, RW0, RW1 = 0.395, 0.53, 0.6, 0.86
DOOR = (0.41, 0.665)

prof = car_profile(L, 2.62, UF, UR, RF, RR, belt=1.44, nose_z=0.98, hood_z=1.4, deck_z=1.6, tail_z=1.54,
	roof_z=2.42, ws0=WS0, ws1=WS1, rw0=RW0, rw1=RW1, sill_x=2.2, roof_x=1.66, zb=0.34, nose_hw=2.4,
	tail_hw=2.46, waist=0.07, crown=0.1, hood_crown=0.05, fender_skin=0.13, rear_rise=0.08,
	xi_f=XF - WF / 2 - 0.08, xi_r=XR - WR / 2 - 0.08, ws_shape=(0.4, 0.82), rw_shape=(0.4, 0.62), tail_kick=0.05)


def c_pillar(s):
	"""The side glass tapers to a point at the back, under the fastback's roofline."""
	return 0.715 - (0.715 - (RW0 - 0.012)) * (s - 7.08) / 0.66


def side_glass(u, s):
	if 7.08 <= s <= 7.74 and WS0 + 0.012 <= u <= c_pillar(s):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 6.6 and any(abs(u - d) < 0.0026 for d in DOOR):
		return "seam"


REGIONS = [
	("glass", WS0 + 0.008, WS1 - 0.004, 8.0, 10),
	side_glass,
	("glass", RW0 + 0.012, RW1 - 0.014, 8.4, 10),
	seam,
	("intake", 0.672, 0.708, 3.1, 5.0),
	("head", 0.006, 0.05, 4.95, 6.2),
	("housing", 0.0, 0.064, 4.55, 6.5),
	("diffuser", 0.975, 2.0, 0.0, 2.3),
]
MATS = {"seam": "trim", "intake": "trim", "diffuser": "trim", "housing": "trim"}


def setup_wheels(k):
	k.bp["wheels"] = [
		{"x": XF, "y": YF - UF * L, "zc": RF, "r": RF, "w": WF, "pair": True},
		{"x": XR, "y": YF - UR * L, "zc": RR, "r": RR, "w": WR, "pair": True},
	]


def front(k):
	yf = k.shell_info["front"][0][1]
	# the slim lamps are shell regions (REGIONS "head" in a dark "housing") on the nose corners
	# side markers on the nose corners
	bl = []
	for side in (-1, 1):
		u = 0.035
		bl.append(k.box("b", (0.04, 0.3, 0.09), (side * (k.side_x(u, 0.8) + 0.004), k.y_of(u), 0.8), "amber", bevel=0.015, segments=1))
	join(bl[1:], bl[0], "Blinker_Front")
	# a wide lower intake with three bars, over a splitter tucked under the nose
	k.box("Trim_Intake", (2.6, 0.08, 0.32), (0, yf - 0.02, 0.6), "trim", bevel=0.05, segments=1)
	bars = [k.box("b", (2.5, 0.05, 0.03), (0, yf + 0.01, 0.6 + dz), "chrome") for dz in (-0.08, 0.0, 0.08)]
	join(bars[1:], bars[0], "Chrome_IntakeBars")
	k.box("Trim_Splitter", (4.1, 0.3, 0.05), (0, yf - 0.2, 0.31), "trim", bevel=0.02, segments=1)


def rear(k):
	yr = k.shell_info["rear"][0][1]
	# one lamp across the whole tail, wrapping a little round the corners
	k.wrap("BrakeLight", "rear", 0.982, 1.3, 1.41, "tail", off=0.004, depth=0.03, n_side=3, steps=3)
	k.box("White_Plate", (0.95, 0.04, 0.3), (0, yr - 0.02, 0.98), "white", bevel=0.02, segments=1)
	pipes = []
	for side in (-1, 1):
		pipes.append(k.lathe("p", [(0.0, 0.0), (0.0, 0.12), (0.02, 0.13), (0.28, 0.13), (0.28, 0.1), (0.03, 0.1), (0.03, 0.0)], 10,
			(side * 0.75, yr + 0.08, 0.5), "chrome", axis="Y", side=-1, closed=True))
	join(pipes[1:], pipes[0], "Chrome_Tailpipes")


def sides(k):
	u = WS0 + 0.035
	y = k.y_of(u)
	x7, z7 = prof["x7"](u), prof["z7"](u)
	def mirror(side):
		mb = k.pod("m", [u - 0.012, u + 0.014], lambda v: 0.18, lambda v: 0.14, lambda v: z7 + 0.12, "paint", ex=2.6, ring=10, x0=side * (x7 + 0.34))
		return join([k.box("stalk", (0.24, 0.05, 0.05), (side * (x7 + 0.12), y, z7 + 0.15), "trim")], mb)
	k.pair(mirror, "Body_Mirror_L", "Body_Mirror_R")
	hz = 1.22
	hu = DOOR[1] - 0.04
	handles = [k.box("h", (0.04, 0.26, 0.05), (side * (k.side_x(hu, hz) + 0.006), k.y_of(hu), hz), "chrome", bevel=0.015, segments=1) for side in (-1, 1)]
	join(handles[1:], handles[0], "Chrome_Handles")


def props(k):
	"""The collection car's own look, left off traffic coupes."""
	# twin stripes over the hood and roof, down the rear glass's frame to the deck
	stripes = []
	for x0, x1 in ((0.2, 0.5), (-0.5, -0.2)):
		stripes.append([(0.015, x0), (0.39, x0), (0.39, x1), (0.015, x1)])
		stripes.append([(0.535, x0), (0.6, x0), (0.6, x1), (0.535, x1)])
		stripes.append([(0.865, x0), (0.985, x0), (0.985, x1), (0.865, x1)])
	k.decal_top("Accent_Prop_Stripes", stripes, "accent", off=0.006)
	# a wing on two stands over the ducktail
	uw = 0.94
	yw = k.y_of(uw)
	zd = prof["z10"](uw)
	k.airfoil("Accent_Prop_Wing", 2.4, 0.62, yw, zd + 0.42, "accent", rise=0.1, thick=1.3)  # half-span
	stands = [k.box("s", (0.07, 0.34, 0.44), (side * 1.25, yw + 0.05, zd + 0.2), "trim", bevel=0.02, segments=1) for side in (-1, 1)]
	stands += [k.box("e", (0.05, 0.7, 0.28), (side * 2.42, yw - 0.02, zd + 0.46), "trim", bevel=0.015, segments=1) for side in (-1, 1)]
	join(stands[1:], stands[0], "Trim_Prop_WingStands")


def build(k):
	setup_wheels(k)
	k.shell(prof, L, YF, REGIONS, region_mats=MATS, corners=(1, 5), recess={"seam": 0.012, "intake": 0.06, "head": 0.02, "housing": 0.03},
		cap_front=0.12, cap_rear=0.1, stations=22,
		extra_u=[d + o for d in DOOR for o in (-0.0026, 0.0026)], samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 2])
	k.split_shell({"trim": "Trim_Body"})
	k.wheels(style="sport", spokes=5, caliper=False, dish=0.06, segs=16, tire_profile=0.3)
	front(k)
	rear(k)
	sides(k)
	props(k)
