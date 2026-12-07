"""Tow: a wrecker on the pickup's cab (Tow Rage): the same square nose and cab, a beacon bar with two
amber lamps on the roof, a wrecker body with chrome tool lockers in its sides and a dark deck, a winch
with a chrome drum, a boom in the accent colour rising over the tail with a cable, a chrome hook block
and hook, hazard stripes across the tail, a stripe along the sides and dark bumpers."""
import math
import numpy as np
from kit import join
import Pickup as PK

PAINT, ACCENT = (250, 200, 40), (230, 60, 40)
L, YF = 9.6, 4.8
WHEEL_Y = (3.15, -2.7)
CAB_L = PK.CAB_L
BED_Y = YF - CAB_L - 0.13
BED_L = BED_Y + YF - 0.07          # to the tail at -YF (its end cap adds 0.07)


def lockers(k):
	"""Chrome tool lockers set into the body's sides ahead of the rear wheel, with dark handles."""
	box, handles = [], []
	y0, y1 = BED_Y - 0.25, -1.62
	for side in (-1, 1):
		x = side * (PK.bed_profile()["hw"](0.5) * 0.99 + 0.01)
		box.append(k.box("l", (0.05, y0 - y1, 0.82), (x, (y0 + y1) / 2, 1.5), "chrome", bevel=0.02, segments=1))
		handles.append(k.box("h", (0.06, 0.3, 0.08), (x + side * 0.03, (y0 + y1) / 2, 1.72), "trim", bevel=0.02, segments=1))
	join(box[1:], box[0], "Chrome_Lockers"); join(handles[1:], handles[0], "Trim_LockerHandles")


def wrecker(k):
	z_deck = 2.16
	yf = BED_Y - 0.35
	k.box("Trim_Winch", (1.7, 0.9, 0.62), (0, yf - 0.45, z_deck + 0.31), "trim", bevel=0.05, segments=1)
	k.cyl("Chrome_WinchDrum", 0.32, 1.3, (0, yf - 0.45, z_deck + 0.72), "chrome", axis="X", verts=12)
	# the boom: a box beam from behind the winch up over the tail
	y0, z0 = yf - 1.3, z_deck + 0.3
	y1, z1 = -YF - 0.55, z_deck + 2.25
	length = math.hypot(y1 - y0, z1 - z0)
	ang = math.atan2(z1 - z0, y0 - y1)
	k.box("Accent_Boom", (0.42, length, 0.42), (0, (y0 + y1) / 2, (z0 + z1) / 2), "accent", rot=(-ang, 0, 0), bevel=0.05, segments=1)
	k.box("Trim_BoomBase", (0.9, 0.8, 0.5), (0, y0 + 0.1, z_deck + 0.25), "trim", bevel=0.05, segments=1)
	k.cyl("Trim_BoomHead", 0.24, 0.62, (0, y1, z1), "trim", axis="X", verts=12)
	# cable down to the hook block and the hook
	zh = z_deck + 0.62
	k.cyl("Trim_Cable", 0.035, z1 - zh - 0.2, (0, y1 - 0.18, (z1 + zh) / 2), "trim", axis="Z", verts=6)
	k.sphere("Chrome_HookBlock", 0.2, (0, y1 - 0.18, zh), "chrome", segs=10, rings=6)
	k.tube("Chrome_Hook", [(0, y1 - 0.18, zh - 0.15), (0, y1 - 0.18, zh - 0.42), (0, y1 - 0.02, zh - 0.55), (0, y1 + 0.14, zh - 0.42)], 0.05, "chrome", segs=6)


def hazards(k):
	"""Diagonal hazard stripes in the accent colour across the tail, between the lamps."""
	yr = k.shell_info["rear"][0][1]
	stripes = []
	for i in range(5):
		x = -1.6 + i * 0.8
		stripes.append(k.box("h", (0.32, 0.03, 0.62), (x, yr - 0.01, 1.62), "accent", rot=(0, math.radians(35), 0)))
	join(stripes[1:], stripes[0], "Accent_Hazard")


def beacons(k):
	u = 0.72
	y = k.y_of(u)
	z = 3.04
	k.box("Trim_BeaconBar", (3.6, 0.4, 0.1), (0, y, z + 0.05), "trim", bevel=0.03, segments=1)
	lamps = [k.cyl("b", 0.2, 0.3, (side * 1.25, y, z + 0.25), "amber", axis="Z", verts=10) for side in (-1, 1)]
	join(lamps[1:], lamps[0], "Blinker_Beacons")


def build(k):
	PK.setup_wheels(k, ys=WHEEL_Y)
	k.shell(PK.cab_profile(), CAB_L, YF, PK.CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=PK.X - PK.W / 2 - 0.05, stations=14,
		extra_u=[d + o for d in PK.DOOR for o in (-0.0032, 0.0032)] + PK.CREASES, samples=[1, 2, 2, 2, 2, 2, 2, 2, 2, 1])
	k.decal("Accent_Stripe", PK.stripe([(0.03, 0.175), (0.46, 0.99)]), "accent", off=0.006)
	PK.front(k, bumper="trim")
	PK.cab_bits(k)
	beacons(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(PK.bed_profile(), BED_L, BED_Y, [("deck", 0.02, 0.98, 7.35, 10)], region_mats={"deck": "trim"}, corners=(1, 5),
		cap_front=0.03, cap_rear=0.07, arch_x_in=PK.X - PK.W / 2 - 0.05, stations=8, samples=[1, 2, 1, 1, 2, 2, 1, 2, 1, 1])
	# the rear arch: wheel at -2.7, so the stripe breaks where it passes
	ua, ub = (BED_Y + 2.7 - 0.7) / BED_L, (BED_Y + 2.7 + 0.7) / BED_L
	k.decal("Accent_BodyStripe", PK.stripe([(0.01, ua - 0.01), (ub + 0.01, 0.97)]), "accent", off=0.006)
	k.split_shell({"paint": "Body_Wrecker", "trim": "Trim_Deck"})
	k.wheels(style="disc", caliper=False, dish=0.05, segs=14, tire_profile=0.36)
	lockers(k)
	wrecker(k)
	PK.rear(k, bumper="trim", step=False)
	hazards(k)
