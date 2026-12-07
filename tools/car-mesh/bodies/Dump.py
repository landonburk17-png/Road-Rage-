"""Dump: a tipper dump truck (Dumpster Fire): the snow plow's truck without the plow kit. A medium-duty
cab with a long full-width hood, a tall chrome grille between rectangular lamps, west-coast mirrors,
amber roof markers, chrome steps and fuel tank; behind it a dump body in the accent colour with
ribbed sides and a cab protector, a heap of gravel in it, and yellow-and-black hazard stripes across
the tailgate. Built from Plow.py's pieces, lighter for the Uncommon budget."""
import numpy as np
from kit import join
import Plow as PL

PAINT, ACCENT = (250, 190, 30), (70, 72, 80)
L, YF = PL.L, PL.YF


def gravel(k):
	"""A lumpy heap of gravel over the rails (a jittered dome)."""
	ob = k.sphere("Tan_Gravel", 1.0, (0, PL.BODY_Y - PL.BODY_L / 2, PL.BODY_TOP - 0.36), "tan", scale=(2.5, 2.0, 0.52), segs=10, rings=6)
	rng = np.random.default_rng(3)
	zc = PL.BODY_TOP - 0.36
	for v in ob.data.vertices:
		if v.co.z > zc + 0.05:
			v.co.z += rng.uniform(-0.07, 0.07)
	ob.data.update()


def hazard(k):
	"""Diagonal stripes in the paint colour on a dark panel across the tailgate's foot."""
	yr = k.shell_info["rear"][0][1]
	z0, z1, xw = PL.BODY_ZB + 0.06, PL.BODY_ZB + 0.42, 2 * PL.HW - 0.6
	k.box("Trim_HazardPanel", (xw, 0.03, z1 - z0), (0, yr - 0.015, (z0 + z1) / 2), "trim")
	stripes = []
	n = 8
	step = xw / n
	for i in range(n):
		x = -xw / 2 + (i + 0.2) * step
		pts = [(x, z0), (x + step * 0.5, z0), (x + step * 0.5 + 0.22, z1), (x + 0.22, z1)]
		pts = [(min(max(a, -xw / 2), xw / 2), b) for a, b in pts]
		stripes.append(k.extrude_profile("s", pts, yr - 0.045, yr - 0.03, "paint", axis="Y"))
	join(stripes[1:], stripes[0], "Body_HazardStripes")


def build(k):
	k.shell(PL.cab_profile(), PL.CAB_L, YF, PL.CAB_REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.08, cap_rear=0.05, arch_x_in=PL.X - PL.W / 2 - 0.05, stations=10, arch_verts=24, cap_steps=(2, 1),
		extra_u=[d + o for d in PL.DOOR for o in (-0.0032, 0.0032)] + PL.CREASES, samples=[1, 1, 1, 2, 1, 1, 1, 2, 2, 1])
	PL.front(k, plow_lights=False)
	PL.cab_bits(k, beacons=False)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Cab"})
	k.shell(PL.body_profile(), PL.BODY_L, PL.BODY_Y, [("load", 0.03, 0.97, 7.35, 10)], region_mats={"paint": "accent", "load": "trim"},
		corners=(1, 5), recess={"load": 1.0}, cap_front=0.03, cap_rear=0.07, stations=6, arch_verts=24, cap_steps=(2, 2),
		samples=[1, 1, 1, 1, 1, 2, 1, 2, 1, 1])
	PL.dump_body(k, load=None, tail_tape=False)
	gravel(k)
	hazard(k)
	k.split_shell({"accent": "Accent_Body", "trim": "Trim_BodyLiner"})
	k.wheels(style="disc", caliper=False, dish=0.06, segs=12, tire_profile=0.38, lite=True)
	PL.chassis(k, spreader=False)
