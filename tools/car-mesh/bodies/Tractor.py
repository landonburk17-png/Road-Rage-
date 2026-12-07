"""Tractor: a farm tractor (Hay Fever): a narrow rounded bonnet with an accent stripe and side vents, a
dark grille with chrome bars and lamps in its top corners, a stack of front weights, small front
wheels on a beam axle, an exhaust stack with a rain cap and an air pre-cleaner either side of the
bonnet, a four-post glass cab with a rounded roof, work lamps and an amber beacon, mirrors on arms,
steps and a grab rail up to the door, big curved mudguards over huge rear tyres with slanted bar lugs,
accent wheel centres, and a drawbar and three-point linkage at the back."""
import math
import numpy as np
import bmesh
import bpy
from kit import P, S, join, mesh_object

PAINT, ACCENT = (70, 160, 120), (245, 235, 210)
BON_Y, BON_L = 4.02, 4.32         # the bonnet: its nose and its length (to y -0.3)
CAB = (-0.3, -3.4, 2.03, 4.33)    # the cab: front y, back y, floor z, roof z
CAB_HW = 2.0


def bonnet_profile():
	return {
		"hw": P([(0, 0.98), (0.03, 1.07), (0.2, 1.1), (1, 1.12)]),
		"zb": S(0.8),
		"zs": P([(0, 1.66), (0.05, 1.76), (1, 1.8)]), "xs": S(0.99),
		"xi": P([(0, 0.92), (0.03, 1.0), (0.2, 1.03), (1, 1.05)]), "zi": S(-0.08),
		"x7": P([(0, 0.82), (0.03, 0.9), (0.2, 0.93), (1, 0.95)]), "z7": P([(0, 1.86), (0.05, 1.95), (1, 1.98)]),
		"x8": P([(0, 0.6), (0.03, 0.66), (0.2, 0.7), (1, 0.72)]), "z8": P([(0, 1.94), (0.05, 2.02), (1, 2.05)]),
		"z10": P([(0, 1.97), (0.05, 2.05), (1, 2.08)]), "x9f": S(0.5),
	}


def lugs(k, tyres, n=10, h=0.12, half=0.13, skew=0.42):
	"""Tractor tread: two staggered rows of n long bars slanting out from the middle into a V, each a
	block of 5 faces sunk in the tyre and joined into it (it keeps the tyre role)."""
	for (tire, wh, side) in tyres:
		r0, hw = wh["r"], wh["w"] / 2
		sh = min(0.1, r0 * 0.12)
		surf = lambda x: r0 - sh + sh * math.sqrt(max(0.0, 1 - (x / hw) ** 2))
		ha, sk = half / r0, skew
		xc, y, zc = side * wh["x"], wh["y"], wh["zc"]
		bm = bmesh.new()
		for row, (x0, x1) in enumerate(((0.03 * hw, 0.95 * hw), (-0.03 * hw, -0.95 * hw))):
			for i in range(n):
				a = 2 * math.pi * (i + 0.5 * row) / n
				corners = []
				for r_off in (-0.06, h):
					for (x, da) in ((x0, -ha), (x0, ha), (x1, ha + sk), (x1, -ha + sk)):
						r = surf(x) + r_off
						corners.append(bm.verts.new((xc + side * x, y + r * math.cos(a + da), zc + r * math.sin(a + da))))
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


def front(k):
	yf = k.shell_info["front"][0][1]
	k.box("Trim_Grille", (1.8, 0.06, 0.9), (0, yf - 0.0, 1.38), "trim")
	bars = [k.box("b", (1.7, 0.05, 0.05), (0, yf + 0.03, 1.02 + i * 0.17), "chrome") for i in range(5)]
	join(bars[1:], bars[0], "Chrome_GrilleBars")
	lamps, bez = [], []
	for side in (-1, 1):
		bez.append(k.box("z", (0.5, 0.06, 0.26), (side * 0.66, yf - 0.03, 1.85), "trim"))
		lamps.append(k.box("l", (0.42, 0.05, 0.18), (side * 0.66, yf + 0.0, 1.85), "head"))
	join(lamps[1:], lamps[0], "Headlight"); join(bez[1:], bez[0], "Trim_LampBezels")
	w = [k.box("w", (2.3, 0.1, 0.55), (0, yf + 0.12 + i * 0.13, 0.58), "trim", bevel=0.02, segments=1) for i in range(4)]
	w.append(k.box("c", (0.9, 0.62, 0.12), (0, yf + 0.3, 0.92), "trim"))
	join(w[1:], w[0], "Trim_Weights")
	k.box("Accent_WeightHandle", (0.5, 0.08, 0.1), (0, yf + 0.52, 0.72), "accent")
	# the bonnet's accent stripe and the dark vents near its nose
	k.decal("Accent_BonnetStripe", [[(0.03, 1.36), (0.97, 1.36), (0.97, 1.52), (0.03, 1.52)]], "accent", off=0.01, step=0.6, max_edge=1.0)
	vents = []
	for i in range(4):
		u0 = 0.06 + i * 0.045
		vents.append([(u0, 1.0), (u0 + 0.025, 1.0), (u0 + 0.025, 1.28), (u0, 1.28)])
	k.decal("Trim_Vents", vents, "trim", off=0.012, step=0.4, max_edge=0.6)
	# exhaust stack with a rain cap on the right, an air pre-cleaner on the left
	k.tube("Chrome_Exhaust", [(0.62, 0.55, 1.9), (0.62, 0.55, 3.75)], 0.12, "chrome", segs=10)
	k.box("Trim_ExhaustCap", (0.3, 0.32, 0.04), (0.62, 0.52, 3.8), "trim", rot=(0.35, 0, 0))
	k.cyl("Trim_PreCleaner", 0.16, 0.9, (-0.62, 0.55, 2.45), "trim", axis="Z", verts=10)
	k.cyl("Accent_PreCleanerBowl", 0.22, 0.24, (-0.62, 0.55, 3.0), "accent", axis="Z", verts=10)
	# chassis under the bonnet, the front beam axle
	wf = next(w for w in k.bp["wheels"] if w["y"] > 0)
	k.box("Trim_Frame", (1.6, BON_Y + 0.3, 0.5), (0, (BON_Y - 0.3) / 2, 0.75), "trim")
	k.tube("Trim_FrontAxle", [(-(wf["x"] - 0.25), wf["y"], wf["zc"]), (wf["x"] - 0.25, wf["y"], wf["zc"])], 0.1, "trim", segs=8)


def cab(k):
	y0, y1, z0, z1 = CAB
	ym = (y0 + y1) / 2
	k.box("Trim_CabFloor", (2 * CAB_HW + 0.4, y0 - y1 + 0.1, 0.28), (0, ym, z0 - 0.14), "trim")
	k.box("Glass_Cab", (2 * CAB_HW - 0.04, y0 - y1 - 0.1, z1 - z0), (0, ym, (z0 + z1) / 2), "glass", bevel=0.05, segments=1)
	posts = []
	for x in (-CAB_HW + 0.07, CAB_HW - 0.07):
		for y in (y0 - 0.07, y1 + 0.07, ym - 0.2):
			posts.append(k.box("p", (0.16, 0.16, z1 - z0), (x, y, (z0 + z1) / 2), "paint"))
	join(posts[1:], posts[0], "Body_CabPosts")
	k.box("Body_CabRoof", (2 * CAB_HW + 0.4, y0 - y1 + 0.4, 0.26), (0, ym, z1 + 0.13), "paint", bevel=0.12, segments=2)
	k.box("Trim_RoofVent", (1.6, 1.2, 0.14), (0, ym - 0.3, z1 + 0.31), "trim", bevel=0.05, segments=1)
	k.cyl("Blinker_Beacon", 0.15, 0.3, (1.4, y1 + 0.45, z1 + 0.41), "amber", axis="Z", verts=10)
	wl = []
	for x in (-1.5, 1.5):
		wl.append(k.box("f", (0.3, 0.06, 0.16), (x, y0 + 0.22, z1 + 0.06), "glow"))
		wl.append(k.box("r", (0.3, 0.06, 0.16), (x, y1 - 0.22, z1 + 0.06), "glow"))
	join(wl[1:], wl[0], "Glow_WorkLights")
	m = []
	for side in (-1, 1):
		m.append(k.tube("a", [(side * CAB_HW, y0 - 0.05, z1 - 0.3), (side * (CAB_HW + 0.45), y0 + 0.1, z1 - 0.15)], 0.03, "trim", segs=6))
		m.append(k.box("m", (0.1, 0.22, 0.42), (side * (CAB_HW + 0.5), y0 + 0.12, z1 - 0.4), "trim"))
	join(m[1:], m[0], "Trim_Mirrors")
	# steps and a grab rail up to the door on the left
	st = [k.box("s", (0.36, 0.5, 0.05), (-CAB_HW - 0.06, ym + 0.35, z), "trim") for z in (0.95, 1.45)]
	st.append(k.box("r", (0.05, 0.05, 1.5), (-CAB_HW - 0.24, ym + 0.35, 1.25), "trim"))
	join(st[1:], st[0], "Trim_Steps")
	k.tube("Chrome_GrabRail", [(-CAB_HW - 0.06, ym + 0.15, z0 + 0.2), (-CAB_HW - 0.1, ym + 0.15, z0 + 1.3)], 0.035, "chrome", segs=6)
	tl, am = [], []
	for side in (-1, 1):
		tl.append(k.box("t", (0.26, 0.06, 0.22), (side * 1.3, y1 - 0.06, z0 + 0.05), "tail"))
		am.append(k.box("a", (0.26, 0.06, 0.14), (side * 1.62, y1 - 0.06, z0 + 0.05), "amber"))
	join(tl[1:], tl[0], "BrakeLight"); join(am[1:], am[0], "Blinker_Rear")


def rear(k):
	wr = next(w for w in k.bp["wheels"] if w["y"] < 0)
	y0, y1 = CAB[0], CAB[1]
	k.box("Trim_Transmission", (1.5, y0 - y1 + 0.4, 1.2), (0, (y0 + y1) / 2, 1.3), "trim", bevel=0.08, segments=1)
	k.tube("Trim_RearAxle", [(-(wr["x"] - 0.4), wr["y"], wr["zc"]), (wr["x"] - 0.4, wr["y"], wr["zc"])], 0.2, "trim", segs=10)
	# mudguards: a band bent round the top of each rear tyre, out past it
	g = []
	for side in (-1, 1):
		r_in, r_out = wr["r"] + 0.12, wr["r"] + 0.18
		x0, x1 = wr["x"] - wr["w"] / 2 - 0.1, wr["x"] + wr["w"] / 2 + 0.1
		verts, faces = [], []
		angles = np.linspace(math.radians(-5), math.radians(150), 9)
		for a in angles:
			c, s_ = math.cos(a), math.sin(a)
			for (rr, x) in ((r_in, x0), (r_out, x0), (r_out, x1), (r_in, x1)):
				verts.append((side * x, wr["y"] + rr * c, wr["zc"] + rr * s_))
		nn = len(angles)
		for i in range(nn - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4) if side > 0 else (a, a + 4, b + 4, b))
		last = (nn - 1) * 4
		faces += [(0, 1, 2, 3), (last + 3, last + 2, last + 1, last)] if side > 0 else [(3, 2, 1, 0), (last, last + 1, last + 2, last + 3)]
		g.append(mesh_object("g", verts, faces, [k.M["paint"]]))
	join(g[1:], g[0], "Body_Mudguards")
	# the drawbar and the three-point linkage
	h = [k.box("d", (0.5, 0.9, 0.18), (0, y1 - 0.35, 0.62), "trim")]
	for side in (-1, 1):
		h.append(k.tube("l", [(side * 0.55, y1 + 0.3, 0.95), (side * 0.75, y1 - 0.75, 0.55)], 0.06, "trim", segs=6))
	h.append(k.tube("t", [(0, y1 + 0.2, 1.75), (0, y1 - 0.65, 1.35)], 0.06, "trim", segs=6))
	join(h[1:], h[0], "Trim_Hitch")
	k.cyl("Chrome_Pto", 0.07, 0.3, (0, y1 - 0.1, 1.05), "chrome", axis="Y", verts=8)
	k.box("White_Plate", (0.7, 0.03, 0.24), (0, y1 - 0.02, 1.62), "white")


def centres(k):
	cs, hubs = [], []
	for wh in k.bp["wheels"]:
		for side in (-1, 1):
			x = side * (wh["x"] + wh["w"] / 2 - 0.12)
			cs.append(k.cyl("c", wh["r"] * 0.5, 0.06, (x, wh["y"], wh["zc"]), "accent", axis="X", verts=14))
			hubs.append(k.cyl("h", wh["r"] * 0.16, 0.16, (x + side * 0.05, wh["y"], wh["zc"]), "trim", axis="X", verts=8))
	join(cs[1:], cs[0], "Accent_WheelCentres"); join(hubs[1:], hubs[0], "Trim_Hubs")


def build(k):
	k.shell(bonnet_profile(), BON_L, BON_Y, [], corners=(1,), cap_front=0.1, cap_rear=0.04, stations=6, arch_verts=24,
		cap_steps=(2, 1), samples=[1, 1, 1, 1, 1, 1, 1, 1, 1, 1])
	front(k)
	k.split_shell({"paint": "Body"})
	cab(k)
	rear(k)
	centres(k)
	wheels = k.wheels(style="disc", caliper=False, dish=0.12, segs=14, tire_profile=0.5, lite=True)
	tyres = [(wh, s) for wh in k.bp["wheels"] for s in ((-1, 1) if wh["pair"] else (0,))]
	lugs(k, [(t, wh, s) for ((t, _, _), (wh, s)) in zip(wheels, tyres) if wh["y"] < 0])
