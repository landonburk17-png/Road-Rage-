"""Offroad: a boxy four-door 4x4 wagon (Trailbreaker): flat panels, a long flat bonnet, an upright
windscreen, round lamps either side of a slatted grille, a dark steel bumper with red tow hooks and a
bull bar, black box flares over big lugged tyres, rock sliders, a snorkel up the left windscreen pillar,
a roof rack with accent rails carrying a red jerry can and a tan kit bag, a light bar of spot lamps,
and at the back a spare wheel in an accent cover on the rear door."""
import math
import numpy as np
import bmesh
import bpy
from kit import P, S, join, mesh_object

PAINT, ACCENT = (210, 79, 48), (251, 209, 104)
L, YF = 8.16, 4.08
R, W, X = 1.04, 0.9, 2.65
WS0, WS1 = 0.289, 0.363          # windscreen base and top
DOOR = (0.331, 0.572, 0.768)     # front door's leading edge, B pillar, rear door's trailing edge
GLASS = ((0.372, 0.558), (0.586, 0.752), (0.782, 0.938))
ROOF = 3.52

PROFILE = {
	"hw": P([(0, 2.8), (0.02, 2.86), (0.06, 2.88), (0.94, 2.88), (1, 2.85)]),
	"zb": P([(0, 0.98), (0.04, 0.84), (0.96, 0.84), (1, 0.98)]),
	"zs": P([(0, 2.08), (0.03, 2.14), (0.28, 2.17), (0.36, 2.2), (1, 2.2)]),
	"xs": S(0.99),
	"xi": P([(0, 2.72), (0.06, 2.77), (1, 2.78)]), "zi": S(0.0),
	"x7": P([(0, 2.58), (0.05, 2.63), (0.27, 2.64), (0.33, 2.72), (1, 2.72)]),
	"z7": P([(0, 2.18), (0.04, 2.23), (0.28, 2.26), (0.33, 2.28), (1, 2.28)]),
	"x8": P([(0, 2.2), (0.06, 2.3), (0.27, 2.32), (0.36, 2.58), (0.4, 2.62), (1, 2.62)]),
	"z8": P([(0, 2.21), (0.04, 2.26), (WS0, 2.29), (0.355, 3.3), (0.375, 3.38), (0.97, 3.38), (1, 3.3)]),
	"z10": P([(0, 2.25), (0.04, 2.3), (WS0, 2.33), (0.355, 3.44), (0.38, ROOF), (0.97, ROOF), (1, 3.42)]),
}


def side_glass(u, s):
	if 7.0 <= s <= 8.0 and any(a <= u <= b for a, b in GLASS):
		return "glass"


def seam(u, s):
	if 2.0 <= s <= 7.0 and any(abs(u - d) < 0.003 for d in DOOR):
		return "seam"


REGIONS = [("glass", WS0 + 0.006, WS1 - 0.005, 8.0, 10), side_glass, seam]


def lugs(k, tyres, n=9, h=0.07):
	"""Chunky tread (as the Monster's): two staggered rows of n lugs round each tyre, slanted into a V,
	each a block of 5 faces sunk in the tyre, joined into it so it keeps the tyre role."""
	for (tire, wh, side) in tyres:
		r0, hw = wh["r"], wh["w"] / 2
		sh = min(0.1, r0 * 0.12)
		surf = lambda x: r0 - sh + sh * math.sqrt(max(0.0, 1 - (x / hw) ** 2))
		half, skew = 0.2 / r0, 0.08
		xc, y, zc = side * wh["x"], wh["y"], wh["zc"]
		sgn = side if side else 1
		bm = bmesh.new()
		for row, (x0, x1) in enumerate(((0.05 * hw, 0.92 * hw), (-0.05 * hw, -0.92 * hw))):
			for i in range(n):
				a = 2 * math.pi * (i + 0.5 * row) / n
				corners = []
				for r_off in (-0.06, h):
					for (x, da) in ((x0, -half), (x0, half), (x1, half + skew), (x1, -half + skew)):
						r = surf(x) + r_off
						corners.append(bm.verts.new((xc + sgn * x, y + r * math.cos(a + da), zc + r * math.sin(a + da))))
				c = corners[0].co.copy()
				for v in corners[1:]:
					c += v.co
				c /= 8
				for idx in ((4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)):
					f = bm.faces.new([corners[j] for j in idx])
					f.normal_update()
					if f.normal.dot(f.calc_center_median() - c) < 0:
						f.normal_flip()
		me = bpy.data.meshes.new("lugs")
		bm.to_mesh(me); bm.free()
		ob = bpy.data.objects.new("lugs", me)
		bpy.context.collection.objects.link(ob)
		me.materials.append(k.M["tire"])
		join([ob], tire)


def flares(k):
	"""Black box flares round each arch, out past the tyre."""
	out = []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			r_in, r_out = wh["r"] + 0.08, wh["r"] + 0.3
			x_in, x_out = 2.72, 3.04
			verts, faces = [], []
			angles = np.linspace(math.radians(-6), math.radians(186), 7)
			for a in angles:
				c, s_ = math.cos(a), math.sin(a)
				for (r, x) in ((r_in, x_in), (r_out, x_in), (r_out, x_out), (r_in, x_out)):
					verts.append((side * x, wh["y"] + r * c, wh["zc"] + r * s_))
			n = len(angles)
			for i in range(n - 1):
				for j in range(4):
					a, b = i * 4 + j, i * 4 + (j + 1) % 4
					faces.append((a, b, b + 4, a + 4) if side > 0 else (a, a + 4, b + 4, b))
			last = (n - 1) * 4
			if side > 0:
				faces += [(0, 1, 2, 3), (last + 3, last + 2, last + 1, last)]
			else:
				faces += [(3, 2, 1, 0), (last, last + 1, last + 2, last + 3)]
			out.append(mesh_object("f", verts, faces, [k.M["trim"]]))
	join(out[1:], out[0], "Trim_Flares")


def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (2.5, 0.06, 0.74), (0, yf + 0.0, 1.62), "trim")
	bars = [k.box("b", (0.12, 0.05, 0.66), (x, yf + 0.03, 1.62), "paint") for x in np.linspace(-1.0, 1.0, 6)]
	join(bars[1:], bars[0], "Body_GrilleBars")
	lamps, bez, bl = [], [], []
	for side in (-1, 1):
		lamps.append(k.cyl("l", 0.23, 0.08, (side * 2.12, yf + 0.04, 1.62), "head", axis="Y", verts=10))
		bez.append(k.cyl("z", 0.31, 0.06, (side * 2.12, yf + 0.01, 1.62), "chrome", axis="Y", verts=10))
		bl.append(k.box("a", (0.34, 0.05, 0.14), (side * 2.12, yf + 0.02, 1.16), "amber"))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Chrome_LampBezels"); join(bl[1:], bl[0], "Blinker_Front")
	k.box("Trim_BumperFront", (5.92, 0.5, 0.34), (0, yf + 0.06, 0.82), "trim", bevel=0.04, segments=1)
	hooks = [k.box("h", (0.12, 0.2, 0.2), (side * 1.55, yf + 0.38, 0.8), "red") for side in (-1, 1)]
	join(hooks[1:], hooks[0], "Red_TowHooks")
	# the bull bar: a hoop round the grille on two uprights, a cross bar through the middle
	yb = yf + 0.42
	bar = [k.tube("h", [(-1.55, yf + 0.2, 0.98), (-1.55, yb, 1.15), (-1.45, yb, 1.95), (1.45, yb, 1.95), (1.55, yb, 1.15), (1.55, yf + 0.2, 0.98)], 0.08, "trim", segs=6),
		k.tube("c", [(-1.55, yb, 1.45), (1.55, yb, 1.45)], 0.06, "trim", segs=6)]
	join(bar[1:], bar[0], "Trim_BullBar")
	wipers = [k.box("w", (0.95, 0.04, 0.04), (side * 0.7, k.y_of(WS0 + 0.008) + 0.02, 2.36), "trim", rot=(0, side * 0.1, 0)) for side in (-1, 1)]
	join(wipers[1:], wipers[0], "Trim_Wipers")


def sides(k):
	ym = k.y_of(WS0 + 0.035)
	m = []
	for side in (-1, 1):
		m.append(k.box("m", (0.12, 0.26, 0.36), (side * 3.0, ym, 2.48), "trim"))
		m.append(k.box("a", (0.3, 0.06, 0.06), (side * 2.84, ym, 2.4), "trim"))
	join(m[1:], m[0], "Trim_Mirrors")
	h = []
	for u in (DOOR[1] - 0.03, DOOR[2] - 0.03):
		for side in (-1, 1):
			h.append(k.box("h", (0.05, 0.3, 0.08), (side * (k.side_x(u, 2.02) + 0.01), k.y_of(u), 2.02), "chrome"))
	join(h[1:], h[0], "Chrome_Handles")
	rs = [k.box("r", (0.18, 2.4, 0.16), (side * 2.9, (k.bp["wheels"][0]["y"] + k.bp["wheels"][1]["y"]) / 2, 0.92), "trim") for side in (-1, 1)]
	join(rs[1:], rs[0], "Trim_RockSliders")
	# the snorkel: out of the left front wing, up the windscreen pillar, a ram head facing forward
	x = -2.98
	k.tube("Trim_Snorkel", [(x, 1.85, 1.7), (x, 1.62, 2.3), (x + 0.12, 1.42, 3.0), (x + 0.2, 1.3, 3.66)], 0.12, "trim", segs=8)
	k.box("Trim_SnorkelHead", (0.3, 0.42, 0.3), (x + 0.2, 1.36, 3.78), "trim", bevel=0.05, segments=1)


def roof(k):
	z = ROOF
	y0, y1 = 0.6, -3.4
	r = []
	for side in (-1, 1):
		r.append(k.box("s", (0.1, y0 - y1, 0.08), (side * 2.42, (y0 + y1) / 2, z + 0.12), "trim"))
		for y in (y0 - 0.1, y1 + 0.1):
			r.append(k.box("l", (0.1, 0.12, 0.14), (side * 2.42, y, z + 0.03), "trim"))
	for y in np.linspace(y0 - 0.1, y1 + 0.1, 5):
		r.append(k.box("c", (4.84, 0.08, 0.06), (0, y, z + 0.12), "trim"))
	join(r[1:], r[0], "Trim_RoofRack")
	rails = [k.box("a", (0.1, y0 - y1, 0.12), (side * 2.5, (y0 + y1) / 2, z + 0.22), "accent") for side in (-1, 1)]
	join(rails[1:], rails[0], "Accent_RackRails")
	can = [k.box("j", (0.5, 0.9, 0.65), (1.0, -2.75, z + 0.48), "red"),
		k.box("h", (0.08, 0.5, 0.06), (1.0, -2.75, z + 0.84), "red")]
	join(can[1:], can[0], "Red_JerryCan")
	k.box("Tan_KitBag", (1.6, 2.1, 0.45), (-0.6, -1.95, z + 0.38), "tan", bevel=0.1, segments=1)
	k.box("Trim_LightBar", (4.6, 0.24, 0.32), (0, 1.0, z + 0.2), "trim", bevel=0.03, segments=1)
	spots = [k.cyl("s", 0.13, 0.05, (x, 1.13, z + 0.2), "glow", axis="Y", verts=8) for x in (-1.6, -0.55, 0.55, 1.6)]
	join(spots[1:], spots[0], "Glow_SpotLights")


def rear(k, yr):
	tl, am = [], []
	for side in (-1, 1):
		tl.append(k.box("t", (0.28, 0.05, 0.5), (side * 2.6, yr - 0.02, 1.55), "tail"))
		am.append(k.box("a", (0.28, 0.05, 0.2), (side * 2.6, yr - 0.02, 1.2), "amber"))
	join(tl[1:], tl[0], "BrakeLight"); join(am[1:], am[0], "Blinker_Rear")
	k.box("Glass_Rear", (4.3, 0.03, 0.6), (0, yr - 0.01, 3.0), "glass")
	k.box("Trim_RearSeam", (0.03, 0.02, 2.2), (-0.95, yr - 0.008, 2.0), "trim")
	k.box("Chrome_RearHandle", (0.08, 0.05, 0.3), (-0.8, yr - 0.03, 2.1), "chrome")
	k.box("Trim_BumperRear", (5.92, 0.5, 0.34), (0, yr - 0.06, 0.82), "trim", bevel=0.04, segments=1)
	k.box("White_Plate", (0.9, 0.03, 0.3), (1.5, yr - 0.32, 0.82), "white")
	# the spare on its carrier: built facing +x at the origin like the road wheels, then turned to face back.
	# Its cover hides the rim, so there is none: the cover fills the tyre's middle instead
	ys, zs = yr - 0.38, 1.9
	wh = {"x": 0.0, "y": 0.0, "zc": 0.0, "r": 0.95, "w": 0.6, "pair": False}
	tire, rim, _ = k.wheel("SP", wh, 0, "disc", 6, False, 0.06, 0.42, 1.0, False, 14, True)
	bpy.data.objects.remove(rim, do_unlink=True)
	lugs(k, [(tire, wh, 0)], n=8)
	cover = k.lathe("Accent_SpareCover", [(0.34, 0.0), (0.34, 0.6), (0.24, 0.69), (0.2, 0.56), (-0.26, 0.56), (-0.26, 0.0)], 14, (0, 0, 0), "accent", closed=True)
	for ob, name in ((tire, "Tire_Spare"), (cover, "Accent_SpareCover")):
		ob.name = name
		ob.rotation_euler = (0, 0, -math.pi / 2)
		ob.location = (0, ys, zs)
		bpy.context.view_layer.objects.active = ob
		bpy.ops.object.select_all(action="DESELECT"); ob.select_set(True)
		bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
	k.box("Trim_SpareCarrier", (0.5, 0.2, 0.5), (0, yr - 0.1, zs), "trim")


def build(k):
	k.shell(PROFILE, L, YF, REGIONS, region_mats={"seam": "trim"}, corners=(1, 5), recess={"seam": 0.012},
		cap_front=0.05, cap_rear=0.05, arch_x_in=X - W / 2 - 0.05, stations=9, arch_verts=24, cap_steps=(2, 2),
		extra_u=[d + o for d in DOOR for o in (-0.003, 0.003)] + [WS0, WS1] + [g for pair in GLASS for g in pair],
		samples=[1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	yr = k.shell_info["rear"][0][1]
	front(k)
	sides(k)
	k.split_shell({"paint": "Body", "glass": "Glass", "trim": "Trim_Body"})
	flares(k)
	roof(k)
	rear(k, yr)
	wheels = k.wheels(style="offroad", spokes=6, caliper=False, dish=0.1, segs=14, tire_profile=0.42, lite=True)
	tyres = [(wh, s) for wh in k.bp["wheels"] for s in ((-1, 1) if wh["pair"] else (0,))]
	lugs(k, [(t, wh, s) for ((t, _, _), (wh, s)) in zip(wheels, tyres)], n=8)
