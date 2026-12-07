"""Garbage: a rear-loader garbage truck (Trash Talk): a low-entry cab-forward cab in the paint colour
with a big raked windscreen, a chrome grille between square lamps, a deep dark bumper, west-coast
mirrors and amber beacons; behind it a tall ribbed body in the accent colour with rounded top edges
and a band in the paint colour along its foot; at the back a tailgate hopper in the paint colour with
a sloping top and an open mouth over a chrome loading lip, the packer blade inside, hazard stripes,
lift rams, grab bars and riding steps; a side loader arm with its grabber on the right (kerb) side."""
import math
from kit import P, S, join, apply_mods

PAINT, ACCENT = (46, 140, 80), (235, 235, 225)
YF = 5.7
R, W, X = 0.8, 0.72, 2.71
CAB_L = 2.95                     # nose to the cab's back wall
BODY_Y, BODY_L = 2.66, 6.81      # the body: its front face and its length (to y -4.15)
HOP_Y, HOP_L = -4.13, 1.8        # the tailgate's upper block (to y -5.93, its rounded tail to -6.0)
MOUTH_Z, FLOOR_Z = 2.95, 1.42    # the hopper mouth's top and its floor
CHEEK = 0.5                      # width of the tailgate's sides either side of the mouth
WS = (0.055, 0.19)               # windscreen base and top (u)
QUARTER = (0.225, 0.37)          # the small side window ahead of the door
DOOR = (0.395, 0.955)            # door seams
DOOR_GLASS = (0.425, 0.925)
RIBS = (1.55, 0.15, -1.25, -2.65)

CAB = {
	"hw": P([(0, 2.8), (0.05, 2.88), (0.15, 2.9), (1, 2.9)]),
	"zb": S(0.62),
	"zs": S(2.25), "xs": S(0.99),
	"xi": P([(0, 2.72), (0.1, 2.8), (1, 2.82)]), "zi": S(0.0),
	"x7": P([(0, 2.62), (0.1, 2.74), (1, 2.76)]), "z7": S(2.3),
	"x8": P([(0, 2.45), (0.1, 2.56), (0.2, 2.64), (1, 2.66)]),
	"z8": P([(0, 2.32), (WS[0], 2.36), (0.17, 3.62), (0.2, 3.78), (1, 3.78)]),
	"z10": P([(0, 2.36), (WS[0], 2.4), (0.17, 3.84), (0.21, 4.05), (1, 4.05)]),
}


def body_profile():
	return {
		"hw": P([(0, 2.92), (0.01, 2.95), (0.99, 2.95), (1, 2.92)]),
		"zb": S(1.72),
		"zs": S(4.62), "xs": S(0.995), "xi": S(2.885), "zi": S(-0.16), "k3": S(0.18),
		"x7": S(2.8), "z7": S(4.95),
		"x8": S(2.6), "z8": S(5.08),
		"z10": S(5.18), "x9f": S(0.75),
	}


def hopper_profile():
	"""The tailgate's upper block: rounded top edges like the body's, its top sloping down to the tail."""
	return {
		"hw": S(2.97),
		"zb": S(MOUTH_Z),
		"zs": P([(0, 4.72), (1, 4.18)]), "xs": S(0.995), "xi": S(2.905), "zi": S(-0.14),
		"x7": S(2.82), "z7": P([(0, 4.98), (1, 4.42)]),
		"x8": S(2.6), "z8": P([(0, 5.1), (1, 4.52)]),
		"z10": P([(0, 5.16), (1, 4.58)]), "x9f": S(0.75),
	}


def cab_glass(u, s):
	if 7.0 <= s <= 8.0 and (QUARTER[0] <= u <= QUARTER[1] or DOOR_GLASS[0] <= u <= DOOR_GLASS[1]):
		return "glass"


def cab_seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.004 for d in DOOR):
		return "seam"


CAB_REGIONS = [("glass", WS[0] + 0.004, WS[1] - 0.006, 8.0, 10), cab_glass, cab_seam]


def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Chrome_Grille", (2.0, 0.08, 0.86), (0, yf - 0.02, 1.43), "chrome", bevel=0.04, segments=1)
	bars = [k.box("b", (1.8, 0.05, 0.07), (0, yf + 0.025, 1.12 + i * 0.13), "trim") for i in range(6)]
	join(bars[1:], bars[0], "Trim_GrilleBars")
	lamps, bez, bl = [], [], []
	for side in (-1, 1):
		lamps.append(k.box("l", (0.78, 0.06, 0.34), (side * 1.95, yf + 0.03, 1.3), "head", bevel=0.03, segments=1))
		bez.append(k.box("z", (0.9, 0.05, 0.7), (side * 1.95, yf + 0.005, 1.17), "chrome"))
		bl.append(k.box("a", (0.78, 0.05, 0.16), (side * 1.95, yf + 0.02, 0.96), "amber"))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Chrome_LampBezels"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Trim_BumperFront", (5.98, 0.52, 0.3), (0, yf - 0.16, 0.5), "trim", bevel=0.05, segments=1)
	wipers = [k.box("w", (1.0, 0.04, 0.04), (side * 0.75, k.y_of(WS[0] + 0.012) + 0.02, 2.47), "trim", rot=(0, side * 0.12, 0)) for side in (-1, 1)]
	join(wipers[1:], wipers[0], "Trim_Wipers")


def cab_bits(k):
	# west-coast mirrors on arms off the windscreen pillars
	ym = k.y_of(WS[1] + 0.02)
	m = []
	for side in (-1, 1):
		m.append(k.box("m", (0.12, 0.26, 0.64), (side * 3.22, ym, 2.62), "trim"))
		m.append(k.box("u", (0.4, 0.06, 0.06), (side * 3.0, ym, 2.88), "trim"))
		m.append(k.box("d", (0.4, 0.06, 0.06), (side * 3.0, ym, 2.36), "trim"))
	join(m[1:], m[0], "Trim_Mirrors")
	# door handle and a grab handle beside the door, steps behind the front wheel
	hu = DOOR[1] - 0.05
	h = []
	for side in (-1, 1):
		h.append(k.box("h", (0.05, 0.26, 0.07), (side * (k.side_x(hu, 2.05) + 0.01), k.y_of(hu), 2.05), "chrome"))
		h.append(k.box("g", (0.06, 0.06, 0.95), (side * (k.side_x(0.975, 1.6) + 0.04), k.y_of(0.975), 1.6), "chrome"))
	join(h[1:], h[0], "Chrome_Handles")
	steps = [k.box("s", (0.16, 0.36, 0.05), (side * 2.86, k.y_of(0.92), z), "chrome") for side in (-1, 1) for z in (0.7, 1.22)]
	join(steps[1:], steps[0], "Chrome_Steps")
	# amber beacons near the roof's front corners, three marker lamps across its front edge
	bases, lamps = [], []
	yb = k.y_of(0.48)
	for side in (-1, 1):
		z = k.surface_z(0.48, 1.5)
		bases.append(k.box("b", (0.46, 0.46, 0.08), (side * 1.5, yb, z + 0.02), "trim"))
		lamps.append(k.cyl("l", 0.17, 0.26, (side * 1.5, yb, z + 0.19), "amber", axis="Z", verts=10))
	join(bases[1:], bases[0], "Trim_BeaconBases")
	ym = k.y_of(0.235)
	for x in (-0.45, 0.0, 0.45):
		lamps.append(k.box("i", (0.18, 0.08, 0.07), (x, ym, k.surface_z(0.235, abs(x)) + 0.02), "amber"))
	join(lamps[1:], lamps[0], "Blinker_Beacons")


def body_bits(k):
	ribs = []
	for y in RIBS:
		for side in (-1, 1):
			ribs.append(k.box("r", (0.08, 0.17, 2.3), (side * 2.97, y, 2.29 + 1.15), "accent"))
	join(ribs[1:], ribs[0], "Accent_Ribs")
	# the tailgate's lift rams: a cylinder on the body, its rod into the tailgate
	rams = []
	for side in (-1, 1):
		x = side * 3.02
		a, m, b = (x, -3.35, 3.0), (x, -3.85, 3.9), (x, -4.45, 4.6)
		rams.append(k.tube("c", [a, m], 0.09, "chrome", segs=6))
		rams.append(k.tube("r", [m, b], 0.045, "chrome", segs=6))
	join(rams[1:], rams[0], "Chrome_LiftRams")
	# the side loader on the right: its track, the lifting arm and the grabber's claws
	k.box("Trim_ArmRail", (0.2, 5.85, 0.2), (3.06, -0.775, 2.08), "trim")
	arm = [k.box("a", (0.22, 0.32, 1.3), (3.2, 0.4, 2.85), "paint", bevel=0.04, segments=1),
		k.box("p", (0.2, 0.42, 0.24), (3.12, 0.4, 2.12), "paint")]
	join(arm[1:], arm[0], "Body_Arm")
	claws = [k.box("m", (0.12, 0.9, 0.34), (3.34, 0.4, 2.05), "trim")]
	for sgn in (-1, 1):
		pts = [(3.38, 0.4 + sgn * 0.42, 2.05), (3.47, 0.4 + sgn * 0.36, 2.05), (3.48, 0.4 + sgn * 0.2, 2.05)]
		claws.append(k.tube("c", pts, 0.06, "trim", segs=6))
	join(claws[1:], claws[0], "Trim_Grabber")


def hopper(k):
	"""The tailgate: its sides either side of the mouth (with an arch over the last wheel), the dark
	inside of the mouth with the packer blade, the loading lip, lamps, stripes, grab bars and steps."""
	yr = k.shell_info["rear"][0][1]
	yfh = HOP_Y
	# the side cheeks: (y, z) outline with the wheel arch, swept across CHEEK
	wy, wz, ar = -4.05, R, R + 0.1
	arch = []
	ya =wy - math.sqrt(max(ar * ar - (FLOOR_Z - wz) ** 2, 0.0))   # where the arch meets the floor line
	for t in range(5):
		y = ya + (yfh - ya) * t / 4
		arch.append((y, wz + math.sqrt(max(ar * ar - (y - wy) ** 2, 0.0))))
	outline = [(yfh, MOUTH_Z + 0.16), (yr, MOUTH_Z + 0.16), (yr, 1.95), (yr + 0.13, 1.62), (yr + 0.4, FLOOR_Z)] + arch
	cheeks = [k.extrude_profile("c", outline, side * (2.97 - CHEEK), side * 2.97, "paint") for side in (-1, 1)]
	for ob in cheeks:
		# the outline is concave round the arch: triangulate it here rather than trust an importer to
		mod = ob.modifiers.new("tri", "TRIANGULATE"); mod.min_vertices = 5
		apply_mods(ob)
	join(cheeks[1:], cheeks[0], "Body_HopperSides")
	# the mouth's dark inside: back wall, floor, side and roof liners
	xi = 2.97 - CHEEK
	yb = yr + 0.62
	d = [k.box("w", (2 * xi, 0.06, MOUTH_Z - FLOOR_Z), (0, yb, (MOUTH_Z + FLOOR_Z) / 2), "trim"),
		k.box("f", (2 * xi, yb - yr, 0.08), (0, (yb + yr) / 2, FLOOR_Z + 0.04), "trim"),
		k.box("r", (2 * xi, yb - yr, 0.05), (0, (yb + yr) / 2, MOUTH_Z - 0.025), "trim")]
	for side in (-1, 1):
		d.append(k.box("s", (0.02, yb - yr, MOUTH_Z - FLOOR_Z), (side * (xi - 0.01), (yb + yr) / 2, (MOUTH_Z + FLOOR_Z) / 2), "trim"))
	join(d[1:], d[0], "Trim_Hopper")
	k.box("Trim_PackerBlade", (2 * xi - 0.1, 0.06, 0.9), (0, yb - 0.18, 2.42), "trim", rot=(-0.6, 0, 0))
	k.box("Chrome_HopperLip", (2 * xi + 0.2, 0.22, 0.2), (0, yr + 0.05, FLOOR_Z + 0.01), "chrome")
	# hazard stripes across the upper tailgate
	z0, z1, xw = 3.7, 4.12, 5.3
	k.box("Trim_HazardPanel", (xw, 0.03, z1 - z0), (0, yr - 0.015, (z0 + z1) / 2), "trim")
	stripes = []
	n = 9
	step = xw / n
	for i in range(n):
		x = -xw / 2 + (i + 0.2) * step
		pts = [(x, z0), (x + step * 0.5, z0), (x + step * 0.5 + 0.24, z1), (x + 0.24, z1)]
		pts = [(min(max(a, -xw / 2), xw / 2), b) for a, b in pts]
		stripes.append(k.extrude_profile("s", pts, yr - 0.045, yr - 0.03, "accent", axis="Y"))
	join(stripes[1:], stripes[0], "Accent_HazardStripes")
	# lamps on the tailgate's lower corners, amber strobes on its top corners
	tl = [k.box("t", (0.3, 0.05, 0.62), (side * 2.72, yr - 0.02, 2.2), "tail") for side in (-1, 1)]
	join(tl[1:], tl[0], "BrakeLight")
	am = [k.box("a", (0.3, 0.05, 0.22), (side * 2.72, yr - 0.02, 2.7), "amber") for side in (-1, 1)]
	for side in (-1, 1):
		am.append(k.cyl("s", 0.12, 0.18, (side * 2.45, yr + 0.35, k.surface_z(0.8, 2.45) + 0.08), "amber", axis="Z", verts=8))
	join(am[1:], am[0], "Blinker_Rear")
	# grab bars on the tailgate's sides, riding steps under its corners
	g = []
	for side in (-1, 1):
		x = side * 3.03
		g.append(k.box("b", (0.06, 0.06, 1.3), (x, yr + 0.25, 2.55), "chrome"))
		for z in (1.95, 3.15):
			g.append(k.box("o", (0.1, 0.05, 0.05), (side * 2.99, yr + 0.25, z), "chrome"))
	join(g[1:], g[0], "Chrome_GrabBars")
	steps = [k.box("s", (0.7, 0.34, 0.06), (side * 2.45, yr + 0.08, 0.86), "chrome") for side in (-1, 1)]
	join(steps[1:], steps[0], "Chrome_RidingSteps")


def chassis(k, yr):
	k.box("Trim_BumperRear", (5.98, 0.46, 0.28), (0, yr + 0.42, 0.5), "trim")
	k.box("White_Plate", (0.9, 0.03, 0.3), (-1.6, yr + 0.18, 0.5), "white")
	fr = [k.box("f", (0.25, 8.6, 0.42), (side * 1.05, -0.65, 1.1), "trim") for side in (-1, 1)]
	fr.append(k.box("x", (2.0, 0.25, 0.3), (0, -4.6, 1.2), "trim"))
	join(fr[1:], fr[0], "Trim_Frame")
	k.cyl("Chrome_FuelTank", 0.38, 1.5, (-2.45, 1.45, 1.15), "chrome", axis="Y", verts=12)
	k.box("Trim_HydraulicTank", (0.7, 1.3, 0.7), (2.45, 1.75, 1.15), "trim", bevel=0.05, segments=1)
	flaps = [k.box("m", (0.85, 0.04, 1.05), (side * 2.62, -4.98, 0.87), "trim") for side in (-1, 1)]
	join(flaps[1:], flaps[0], "Trim_MudFlaps")


def build(k):
	k.shell(CAB, CAB_L, YF, CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.04, arch_x_in=X - W / 2 - 0.05, stations=10, arch_verts=24, cap_steps=(2, 1),
		extra_u=[d + o for d in DOOR for o in (-0.004, 0.004)] + list(WS) + list(QUARTER) + list(DOOR_GLASS),
		samples=[1, 1, 1, 2, 1, 1, 1, 1, 2, 1])
	front(k)
	cab_bits(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(body_profile(), BODY_L, BODY_Y, [("band", 0.0, 1.0, 0.0, 3.0)], region_mats={"paint": "accent", "band": "paint"},
		corners=(1,), cap_front=0.03, cap_rear=0.04, stations=4, arch_verts=24, cap_steps=(2, 1),
		samples=[1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	k.split_shell({"accent": "Accent_Body", "paint": "Body_Band", "trim": "Trim_BodyEnds"})
	body_bits(k)
	k.shell(hopper_profile(), HOP_L, HOP_Y, [], corners=(1,), cap_front=0.02, cap_rear=0.07, stations=4,
		arch_verts=24, cap_steps=(1, 2), samples=[1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	k.shell_obj.name = "Body_Hopper"
	yr = k.shell_info["rear"][0][1]
	hopper(k)
	chassis(k, yr)
	k.wheels(style="disc", caliper=False, dish=0.06, segs=12, tire_profile=0.38, lite=True)
