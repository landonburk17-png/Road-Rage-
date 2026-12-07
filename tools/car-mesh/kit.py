"""Car mesh kit: builds the collection's car bodies as real meshes in Blender (Python module `bpy`).

Every body is a lofted shell: cross-sections (11 control points, bottom centre to top centre, mirrored)
placed along the car and joined into one smooth surface, closed at both ends, with the wheel arches cut
out. Regions of that surface (windows, lamps, intakes, stripes) become separate parts, named the way the
artist brief and CarModels.BriefRoles expect (Body, Glass, Trim_..., Accent_..., Headlight, BrakeLight,
Rim_.., Tire_..). Wheels, wings, mirrors, bumpers and the rest are added as their own parts.

Frame: Blender X = width, +Y = the nose, Z = up, in Roblox studs, ground at Z = 0. Sizes and wheel
positions come from the body's part-built blueprint (src/shared/CarBlueprints.luau), so the mesh car
has the same stance and footprint as the car players already know.

A body is a file in bodies/ with `build(k)`; make.py runs it. Section control points, by index:
	0 bottom centre      1 bottom edge (corner)   2 rocker       3 widest point of the side
	4 upper side         5 shoulder crest (corner) 6 inner edge of the shoulder / fender top
	7 deck edge or cabin base (window sill)       8 cabin top edge (window top) or mid hood
	9 roof / hood crown  10 top centre
The ring parameter s runs 0..10 on the right half (k + t inside segment k) and mirrors on the left. """
import math, os, re, json
import numpy as np
import bpy, bmesh

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
GROUND = -0.93  # the road relative to the chassis centre in the blueprints (CarBody.GROUND)

# ---------------------------------------------------------------------------------------------- curves
def S(points):
	"""Natural cubic spline through (u, value) points: C2, so reflections run smoothly along the car."""
	if isinstance(points, (int, float)):
		v = float(points)
		return lambda u: v
	xs = np.array([p[0] for p in points], float)
	ys = np.array([p[1] for p in points], float)
	n = len(xs)
	if n == 1:
		return lambda u: float(ys[0])
	if n == 2:
		return lambda u: float(ys[0] + (ys[1] - ys[0]) * (min(max(u, xs[0]), xs[1]) - xs[0]) / (xs[1] - xs[0]))
	h = np.diff(xs)
	A = np.zeros((n, n)); r = np.zeros(n)
	A[0, 0] = A[-1, -1] = 1
	for i in range(1, n - 1):
		A[i, i - 1] = h[i - 1]; A[i, i] = 2 * (h[i - 1] + h[i]); A[i, i + 1] = h[i]
		r[i] = 3 * ((ys[i + 1] - ys[i]) / h[i] - (ys[i] - ys[i - 1]) / h[i - 1])
	c = np.linalg.solve(A, r)
	b = (ys[1:] - ys[:-1]) / h - h * (2 * c[:-1] + c[1:]) / 3
	d = (c[1:] - c[:-1]) / (3 * h)
	def f(u):
		x = min(max(u, xs[0]), xs[-1])
		i = int(min(max(np.searchsorted(xs, x) - 1, 0), n - 2))
		t = x - xs[i]
		return float(ys[i] + b[i] * t + c[i] * t * t + d[i] * t ** 3)
	return f

def P(points):
	"""Monotone (shape-keeping) cubic through the points: never overshoots, for steps like a windscreen."""
	xs = np.array([p[0] for p in points], float)
	ys = np.array([p[1] for p in points], float)
	h = np.diff(xs); d = np.diff(ys) / h
	m = np.zeros_like(ys)
	m[0], m[-1] = d[0], d[-1]
	for i in range(1, len(xs) - 1):
		if d[i - 1] * d[i] <= 0:
			m[i] = 0
		else:
			w1 = 2 * h[i] + h[i - 1]; w2 = h[i] + 2 * h[i - 1]
			m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
	def f(u):
		x = min(max(u, xs[0]), xs[-1])
		i = int(min(max(np.searchsorted(xs, x) - 1, 0), len(xs) - 2))
		t = (x - xs[i]) / h[i]
		return float((2*t**3 - 3*t**2 + 1) * ys[i] + (t**3 - 2*t**2 + t) * h[i] * m[i] + (-2*t**3 + 3*t**2) * ys[i+1] + (t**3 - t**2) * h[i] * m[i+1])
	return f

def unloop(row, span=10):
	"""Cuts the small loops an inward offset makes at tight convex turns (a rocker seen from the front):
	the points inside a loop move onto the crossing point, so the ring keeps its point count."""
	pts = [list(p) for p in row]
	n = len(pts)
	def cross(a, b, c, d):
		r = (b[0] - a[0], b[1] - a[1]); q = (d[0] - c[0], d[1] - c[1])
		den = r[0] * q[1] - r[1] * q[0]
		if abs(den) < 1e-12:
			return None
		t = ((c[0] - a[0]) * q[1] - (c[1] - a[1]) * q[0]) / den
		u = ((c[0] - a[0]) * r[1] - (c[1] - a[1]) * r[0]) / den
		if 0 < t < 1 and 0 < u < 1:
			return (a[0] + t * r[0], a[1] + t * r[1])
		return None
	i = 0
	while i < n:
		for j in range(i + 2, min(i + span, i + n - 1)):
			a, b = pts[i % n], pts[(i + 1) % n]; c, d = pts[j % n], pts[(j + 1) % n]
			x = cross(a, b, c, d)
			if x:
				for m in range(i + 1, j + 1):
					pts[m % n][0], pts[m % n][1] = x
				break
		i += 1
	return [tuple(p) for p in pts]

def catmull(p0, p1, p2, p3, t, alpha=0.5):
	def tj(ti, a, b):
		return ti + max(np.linalg.norm(b - a), 1e-6) ** alpha
	t0 = 0.0; t1 = tj(t0, p0, p1); t2 = tj(t1, p1, p2); t3 = tj(t2, p2, p3)
	tt = t1 + (t2 - t1) * t
	a1 = (t1 - tt) / (t1 - t0) * p0 + (tt - t0) / (t1 - t0) * p1
	a2 = (t2 - tt) / (t2 - t1) * p1 + (tt - t1) / (t2 - t1) * p2
	a3 = (t3 - tt) / (t3 - t2) * p2 + (tt - t2) / (t3 - t2) * p3
	b1 = (t2 - tt) / (t2 - t0) * a1 + (tt - t0) / (t2 - t0) * a2
	b2 = (t3 - tt) / (t3 - t1) * a2 + (tt - t1) / (t3 - t1) * a3
	return (t2 - tt) / (t2 - t1) * b1 + (tt - t1) / (t2 - t1) * b2

def bezier(p0, p1, p2, n):
	"""n points along a quadratic Bezier curve (2-D or 3-D tuples)."""
	a, b, c = np.array(p0, float), np.array(p1, float), np.array(p2, float)
	return [tuple((1 - t) ** 2 * a + 2 * t * (1 - t) * b + t * t * c) for t in np.linspace(0, 1, n)]

def ribbon(points, w0, w1=None):
	"""A closed 2-D outline around a centreline, w0 wide at the start and w1 at the end (struts, necks, fins)."""
	w1 = w0 if w1 is None else w1
	left, right = [], []
	n = len(points)
	for i, (y, z) in enumerate(points):
		a = points[max(i - 1, 0)]; b = points[min(i + 1, n - 1)]
		ty, tz = b[0] - a[0], b[1] - a[1]
		ln = math.hypot(ty, tz) or 1
		ny, nz = -tz / ln, ty / ln
		w = (w0 + (w1 - w0) * i / max(n - 1, 1)) / 2
		left.append((y + ny * w, z + nz * w)); right.append((y - ny * w, z - nz * w))
	return left + right[::-1]

def car_profile(L, hw, uf, ur, rf, rr, belt, nose_z, hood_z, deck_z, tail_z, roof_z, ws0, ws1, rw0, rw1,
		sill_x, roof_x, zb=0.36, nose_hw=None, tail_hw=None, waist=0.05, crown=0.06, hood_crown=0.03,
		fender_skin=0.16, rear_rise=0.0, xs=0.94, xi_in=0.32, ws_shape=(0.38, 0.8), rw_shape=(0.25, 0.65),
		tail_kick=0.0, nose_round=0.06, xi_f=None, xi_r=None, tail_roof=0.9, extra=None):
	"""Profile curves for a car with a hood, a cabin and a deck (sedans, coupes, GTs, wagons, SUVs).
	Heights are above the road; u runs 0 (nose) to 1 (tail). ws0/ws1: windscreen base and top, rw0/rw1:
	rear window top and base (rw1 = 1 for a hatch or wagon). The shoulder rises over each wheel to clear
	its arch by `fender_skin`; xi_f / xi_r (the inner edge of that shoulder at each axle) should sit inside
	the tyre's inner face, or the arch cut opens a hole in the fender top. `extra` overrides any curve."""
	nose_hw = hw - 0.3 if nose_hw is None else nose_hw
	tail_hw = hw - 0.18 if tail_hw is None else tail_hw
	mid = (ws0 + rw1) / 2
	f_top = rf * 2 + fender_skin  # the arch top is the tyre top + gap; the skin sits above it
	r_top = rr * 2 + fender_skin
	def lerp(a, b, t):
		return a + (b - a) * t
	shoulder_f = max(lerp(nose_z, belt, min(uf / max(ws0, 1e-3), 1)), f_top)
	shoulder_r = max(belt + rear_rise, r_top)
	# a wagon's tail top is its roof: the shoulder stays at the belt and the tailgate closes the rest
	zs_tail = tail_z - 0.02 if rw1 < 0.985 else max(belt, shoulder_r - 0.04)
	prof = {
		"hw": S([(0, nose_hw), (0.05, lerp(nose_hw, hw, 0.7)), (uf, hw), (mid, hw - waist), (ur, hw), (0.96, lerp(hw, tail_hw, 0.5)), (1, tail_hw)]),
		# monotone: a natural spline through these four points sags ~0.2 between the wheels
		"zb": P([(0, zb + 0.07), (0.06, zb), (0.94, zb), (1, zb + 0.08)]),
		# the shoulder flows from the front fender back to the windscreen base, then eases into the belt
		"zs": P([(0, nose_z - 0.02), (uf * 0.45, lerp(nose_z, shoulder_f, 0.75)), (uf, shoulder_f),
			(lerp(uf, ws0, 0.55), lerp(shoulder_f, max(belt, hood_z - 0.02), 0.45)), (ws0, max(belt, min(shoulder_f, hood_z + 0.02))),
			(mid, belt), (lerp(mid, ur, 0.6), lerp(belt, shoulder_r, 0.75)), (ur, shoulder_r), (lerp(ur, 1, 0.6), lerp(shoulder_r, zs_tail, 0.6)), (1, zs_tail)]),
		"xs": S(xs),
		"xi": P([(0, nose_hw * xs - xi_in), (uf, xi_f or hw * xs - xi_in), (mid, (hw - waist) * xs - xi_in * 0.6), (ur, xi_r or hw * xs - xi_in), (1, tail_hw * xs - xi_in)]),
		"x7": P([(0, nose_hw * xs - xi_in - 0.15), (uf, (xi_f or hw * xs - xi_in) - 0.2), (ws0, sill_x), (mid, sill_x), (rw1 if rw1 < 0.99 else 0.95, sill_x - 0.05), (1, tail_hw * xs - xi_in - 0.15)]),
		"z7": P([(0, nose_z), (uf, lerp(nose_z, hood_z, uf / ws0)), (ws0, hood_z), (ws0 + 0.04, belt + 0.03), (mid, belt), (min(rw1, 0.97), max(belt, deck_z)), (1, tail_z)] if rw1 < 0.97 else
			[(0, nose_z), (uf, lerp(nose_z, hood_z, uf / ws0)), (ws0, hood_z), (ws0 + 0.04, belt + 0.03), (mid, belt), (1, belt + 0.02)]),
		# glass is narrower at the top: the windscreen and rear window are wider at their bases than the roof
		"x8": P([(0, roof_x * 0.8), (ws0, max(roof_x + 0.12, sill_x - 0.16)), (ws1, roof_x), (rw0, roof_x),
			(min(rw1, 0.98), max(roof_x + 0.08, sill_x - 0.2)) if rw1 < 0.985 else (0.99, roof_x * (1 + tail_roof) / 2), (1, roof_x * tail_roof)]),
	}
	a, b = ws_shape
	c, d = rw_shape
	z8 = [(0, nose_z - nose_round * 0.2), (uf, lerp(nose_z, hood_z, uf / ws0)), (ws0, hood_z),
		(lerp(ws0, ws1, a), lerp(hood_z, roof_z, b * 0.6)), (lerp(ws0, ws1, 0.75), lerp(hood_z, roof_z, 0.93)), (ws1, roof_z - crown * 0.5),
		(rw0, roof_z - crown * 0.5)]
	if rw1 < 0.985:
		z8 += [(lerp(rw0, rw1, c), lerp(roof_z, deck_z, d * 0.5)), (lerp(rw0, rw1, 0.7), lerp(roof_z, deck_z, 0.86)), (rw1, deck_z), (1, tail_z)]
	else:
		z8 += [(lerp(rw0, 1, 0.5), roof_z - crown * 0.5 - 0.04), (1, tail_z)]
	# along the cabin the window sill never dips below the shoulder (no trough beside the glass); over a
	# high rear haunch the window line kicks up instead
	z7b, zsf = prof["z7"], prof["zs"]
	prof["z7"] = lambda u: max(z7b(u), zsf(u) - 0.04) if ws0 + 0.04 <= u <= rw1 else z7b(u)
	prof["z8"] = P(z8)
	bump = lambda u: hood_crown if u < ws0 or u > rw1 else crown
	prof["z10"] = P([(u, z + (crown * 0.5 + 0.0 if ws1 <= u <= rw0 else hood_crown)) for (u, z) in z8])
	if tail_kick:
		for key in ("z8", "z10", "z7"):
			f = prof[key]
			prof[key] = (lambda f: lambda u: f(u) + tail_kick * max(0.0, (u - 0.9) / 0.1) ** 2)(f)
	if extra:
		prof.update(extra)
	return prof

# Wing section: (share of the chord from the leading edge, thickness share), upper side then lower side
AIRFOIL = [(0.0, 0.0), (0.1, 0.05), (0.35, 0.07), (0.7, 0.045), (1.0, 0.012), (1.0, -0.004), (0.6, -0.02), (0.2, -0.024), (0.05, -0.016)]

# ---------------------------------------------------------------------------------------------- blueprint
def blueprint(body):
	text = open(os.path.join(ROOT, "src", "shared", "CarBlueprints.luau")).read()
	start = text.index("\t" + body + " = {")
	m = re.match(r"\t\w+ = \{ width = ([\d.]+), length = ([\d.]+), height = ([\d.]+)", text[start:])
	end = text.index("\n\t} },", start)
	wheels = []
	for name, shape, role, rest in re.findall(r'\{ "([^"]*)", "(\w+)", "(\w+)", ([^}]*)\}', text[start:end]):
		if role != "tire" or shape != "Cyl" or name.startswith("Spare"):
			continue
		vals = [float(v) for v in re.findall(r"-?\d+\.?\d*(?:e-?\d+)?", rest)]
		x, y, z, sx, sy, sz = vals[:6]
		mirrored = "true" in rest
		wheels.append({"x": abs(x), "y": -z, "zc": y - GROUND, "r": sy / 2, "w": sx, "pair": mirrored or abs(x) > 0.05})
	return {"W": float(m.group(1)), "L": float(m.group(2)), "H": float(m.group(3)), "wheels": wheels}

def catalog_colors(body):
	"""Paint and accent of the first catalog car on this body (for preview renders only)."""
	text = open(os.path.join(ROOT, "src", "shared", "CarCatalog.luau")).read()
	m = re.search(r'body = "' + body + r'"[^\n]*\n\s*color = rgb\((\d+), (\d+), (\d+)\), accent = rgb\((\d+), (\d+), (\d+)\)', text)
	if not m:
		return (200, 60, 50), (240, 240, 235)
	v = [int(g) for g in m.groups()]
	return tuple(v[:3]), tuple(v[3:])

# ---------------------------------------------------------------------------------------------- materials
def srgb(c):
	return tuple(((v / 255) ** 2.2) for v in c)

class Mats:
	def __init__(self, paint, accent):
		self.m = {}
		self.add("paint", "Body", srgb(paint), metallic=0.3, rough=0.25, coat=1.0)
		self.add("accent", "Accent", srgb(accent), metallic=0.2, rough=0.3, coat=0.6)
		self.add("glass", "Glass", (0.015, 0.02, 0.025), rough=0.05, coat=1.0)
		self.add("trim", "Trim", (0.02, 0.022, 0.026), rough=0.55)
		self.add("chrome", "Chrome", (0.75, 0.77, 0.8), metallic=1.0, rough=0.15)
		self.add("tire", "Tire", (0.012, 0.012, 0.013), rough=0.85)
		self.add("rim", "Rim", (0.7, 0.72, 0.75), metallic=1.0, rough=0.22)
		self.add("disc", "Disc", (0.25, 0.25, 0.26), metallic=1.0, rough=0.5)
		self.add("head", "Headlight", (0.9, 0.9, 0.85), rough=0.1, emit=(1.0, 0.97, 0.9))
		self.add("tail", "BrakeLight", (0.6, 0.02, 0.02), rough=0.1, emit=(1.0, 0.05, 0.04))
		self.add("amber", "Blinker", (0.9, 0.45, 0.02), rough=0.1, emit=(1.0, 0.5, 0.05))
		self.add("white", "White", (0.85, 0.85, 0.82), rough=0.5)
		self.add("seat", "Seat", srgb((58, 42, 34)), rough=0.6)  # leather; BRIEF "^seat" in game
		self.add("red", "Red", srgb((226, 54, 47)), rough=0.35)  # BRIEF "^red_": fixed red
		self.add("tan", "Tan", srgb((217, 163, 94)), rough=0.6)  # BRIEF "^tan_": the game's "cone" colour (wafer, wood)
		# neon in the accent, or in the paint when the accent is dark (the game's CarBody.glowColor); BRIEF "^glow"
		lit = accent if max(accent) >= 128 else paint
		self.add("glow", "Glow", srgb(lit), rough=0.2, emit=srgb(lit))

	def add(self, key, name, color, metallic=0.0, rough=0.4, coat=0.0, emit=None):
		m = bpy.data.materials.new(name)
		m.use_nodes = True
		b = m.node_tree.nodes.get("Principled BSDF")
		b.inputs["Base Color"].default_value = (*color, 1)
		b.inputs["Metallic"].default_value = metallic
		b.inputs["Roughness"].default_value = rough
		if coat:
			b.inputs["Coat Weight"].default_value = coat
			b.inputs["Coat Roughness"].default_value = 0.05
		if emit:
			b.inputs["Emission Color"].default_value = (*emit, 1)
			b.inputs["Emission Strength"].default_value = 4.0
		self.m[key] = m

	def __getitem__(self, key):
		return self.m[key]

# Region material -> part name (one part per material on the shell, as the brief asks)
PART_NAMES = {"paint": "Body", "glass": "Glass", "trim": "Trim_Body", "accent": "Accent_Body", "chrome": "Chrome_Body",
	"head": "Headlight", "tail": "BrakeLight", "amber": "Blinker", "white": "White_Trim", "seat": "Seat_Body", "glow": "Glow_Body",
	"red": "Red_Body", "tan": "Tan_Body"}

# ---------------------------------------------------------------------------------------------- objects
def mesh_object(name, verts, faces, mats=None, fmat=None, smooth=None):
	me = bpy.data.meshes.new(name)
	me.from_pydata([tuple(v) for v in verts], [], [tuple(f) for f in faces])
	me.validate()
	me.update()
	ob = bpy.data.objects.new(name, me)
	bpy.context.collection.objects.link(ob)
	for m in (mats or []):
		me.materials.append(m)
	if fmat:
		for p, mi in zip(me.polygons, fmat):
			p.material_index = mi
	return ob

def apply_mods(ob):
	bpy.context.view_layer.objects.active = ob
	for m in list(ob.modifiers):
		bpy.ops.object.modifier_apply(modifier=m.name)

def select_only(ob):
	bpy.ops.object.select_all(action="DESELECT")
	ob.select_set(True)
	bpy.context.view_layer.objects.active = ob

def join(objs, target, name=None):
	objs = [o for o in objs if o is not None and o != target]
	if objs:
		bpy.ops.object.select_all(action="DESELECT")
		for o in objs:
			o.select_set(True)
		target.select_set(True)
		bpy.context.view_layer.objects.active = target
		bpy.ops.object.join()
	if name:
		target.name = name
	return target

def densify(outline, length_of, step=0.25):
	"""Adds points along each edge of a closed outline so no edge is longer than `step` (in studs, as
	measured by length_of(a, b)): decals then follow a curved skin without long chords."""
	out = []
	n = len(outline)
	for i in range(n):
		a, b = outline[i], outline[(i + 1) % n]
		m = max(1, int(math.ceil(length_of(a, b) / step)))
		for j in range(m):
			t = j / m
			out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
	return out

class Kit:
	def __init__(self, body, paint=None, accent=None):
		bpy.ops.wm.read_factory_settings(use_empty=True)
		self.body = body
		self.bp = blueprint(body)
		cp, ca = catalog_colors(body)
		self.M = Mats(paint or cp, accent or ca)
		self.shell_info = {}

	# ------------------------------------------------------------------ primitives
	def box(self, name, size, loc, mat, rot=(0, 0, 0), bevel=0.0, segments=2):
		bpy.ops.mesh.primitive_cube_add(size=1, location=loc, rotation=rot)
		ob = bpy.context.active_object
		ob.name = name
		ob.scale = size
		bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
		if bevel > 0:
			mod = ob.modifiers.new("bev", "BEVEL"); mod.width = bevel; mod.segments = segments; mod.limit_method = "NONE"
			apply_mods(ob)
		ob.data.materials.append(self.M[mat])
		return ob

	def cyl(self, name, radius, depth, loc, mat, axis="X", verts=24, bevel=0.0):
		rot = {"X": (0, math.pi / 2, 0), "Y": (math.pi / 2, 0, 0), "Z": (0, 0, 0)}[axis]
		bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=radius, depth=depth, location=loc, rotation=rot)
		ob = bpy.context.active_object
		ob.name = name
		bpy.ops.object.transform_apply(location=False, rotation=True, scale=False)
		if bevel > 0:
			mod = ob.modifiers.new("bev", "BEVEL"); mod.width = bevel; mod.segments = 2
			apply_mods(ob)
		ob.data.materials.append(self.M[mat])
		return ob

	def sphere(self, name, radius, loc, mat, scale=(1, 1, 1), segs=16, rings=10):
		bpy.ops.mesh.primitive_uv_sphere_add(radius=radius, segments=segs, ring_count=rings, location=loc)
		ob = bpy.context.active_object
		ob.name = name
		ob.scale = scale
		bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
		ob.data.materials.append(self.M[mat])
		return ob

	def lathe(self, name, profile, segs, center, mat, axis="X", side=1, cap=False, closed=False):
		"""Revolve (offset along axis, radius) points around an axis through `center`. closed=True joins the
		last point back to the first, so the part is a solid ring instead of a folded sheet (Roblox draws
		only the front of each face, so a sheet seen from both sides needs to be a solid)."""
		cx, cy, cz = center
		verts, faces = [], []
		n = len(profile)
		for k in range(segs):
			a = 2 * math.pi * k / segs
			ca, sa = math.cos(a), math.sin(a)
			for (o, r) in profile:
				if axis == "X":
					verts.append((cx + side * o, cy + r * ca, cz + r * sa))
				elif axis == "Y":
					verts.append((cx + r * ca, cy + side * o, cz + r * sa))
				else:
					verts.append((cx + r * ca, cy + r * sa, cz + side * o))
		for k in range(segs):
			k2 = (k + 1) % segs
			for i in range(n if closed else n - 1):
				i2 = (i + 1) % n
				a, b, c, d = k * n + i, k * n + i2, k2 * n + i2, k2 * n + i
				faces.append((a, b, c, d) if side > 0 else (a, d, c, b))
		ob = mesh_object(name, verts, faces, [self.M[mat]])
		# a profile point on the axis is repeated once per segment: weld them into one pole
		bm = bmesh.new(); bm.from_mesh(ob.data)
		bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-7)
		bm.to_mesh(ob.data); bm.free()
		if axis != "X":
			# the winding above is set for X; recalc so normals face out
			select_only(ob)
			bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
			bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
		return ob

	def extrude_profile(self, name, profile, x0, x1, mat, axis="X"):
		"""A closed 2-D profile (y, z) swept straight from x0 to x1 (wings, splitters, fins)."""
		verts, faces = [], []
		n = len(profile)
		for x in (x0, x1):
			for (y, z) in profile:
				verts.append((x, y, z) if axis == "X" else (y, x, z) if axis == "Y" else (y, z, x))
		for i in range(n):
			j = (i + 1) % n
			faces.append((i, j, n + j, n + i))
		faces.append(tuple(range(n - 1, -1, -1)))
		faces.append(tuple(range(n, 2 * n)))
		ob = mesh_object(name, verts, faces, [self.M[mat]])
		select_only(ob)
		bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
		bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
		return ob

	def decal_side(self, name, uc, zc, rx, rz, mat, inner=None, off=0.008, segs=40, rings=5, sides=(-1, 1)):
		"""An ellipse (rx along the car, rz up) laid on the shell's side at (u, z), following the curve of the
		side (roundels, race numbers, emblems). inner = (rx, rz) of a hole makes it a ring. Both sides joined."""
		objs = []
		yc = self.y_of(uc)
		def on_side(y, z, side):
			return (side * (self.side_x(self.u_of(y), z) + off), y, z)
		for side in sides:
			verts, faces = [], []
			if inner:
				for i in range(rings + 1):
					t = i / rings
					for j in range(segs):
						a = 2 * math.pi * j / segs
						ex = inner[0] + (rx - inner[0]) * t; ez = inner[1] + (rz - inner[1]) * t
						verts.append(on_side(yc + ex * math.cos(a), zc + ez * math.sin(a), side))
				for i in range(rings):
					for j in range(segs):
						a = i * segs + j; b = i * segs + (j + 1) % segs
						faces.append((a, b, b + segs, a + segs))
			else:
				verts.append(on_side(yc, zc, side))
				for i in range(rings):
					t = (i + 1) / rings
					for j in range(segs):
						a = 2 * math.pi * j / segs
						verts.append(on_side(yc + rx * t * math.cos(a), zc + rz * t * math.sin(a), side))
				for j in range(segs):
					faces.append((0, 1 + j, 1 + (j + 1) % segs))
				for i in range(rings - 1):
					for j in range(segs):
						a = 1 + i * segs + j; b = 1 + i * segs + (j + 1) % segs
						faces.append((a, b, b + segs, a + segs))
			ob = mesh_object(name, verts, faces, [self.M[mat]])
			me = ob.data
			if sum(p.normal.x for p in me.polygons) * side < 0:
				for p in me.polygons:
					p.flip()
				me.update()
			objs.append(ob)
		return join(objs[1:], objs[0], name)

	def pod(self, name, us, hw, h, base, mat, ex=2.8, ring=20, x0=0.0, caps=True):
		"""A rounded box (superellipse section, exponent ex) lofted along the car through stations us
		(u values, front to back): airboxes, scoops, light bars, bumpers, roof boxes. hw(u), h(u) and
		base(u) give its half-width, height and bottom; x0 moves it sideways."""
		verts, faces = [], []
		n = ring
		for u in us:
			y = self.y_of(u)
			w, hh, b = hw(u), max(h(u), 1e-4), base(u)
			for j in range(n):
				a = 2 * math.pi * j / n
				c, sn = math.cos(a), math.sin(a)
				x = w * math.copysign(abs(c) ** (2 / ex), c)
				z = b + hh / 2 + hh / 2 * math.copysign(abs(sn) ** (2 / ex), sn)
				verts.append((x0 + x, y, z))
		for i in range(len(us) - 1):
			for j in range(n):
				a = i * n + j; b2 = i * n + (j + 1) % n
				faces.append((a, a + n, b2 + n, b2))
		if caps:
			faces.append(tuple(range(n - 1, -1, -1)))
			last = (len(us) - 1) * n
			faces.append(tuple(range(last, last + n)))
		ob = mesh_object(name, verts, faces, [self.M[mat]])
		select_only(ob)
		bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
		bpy.ops.mesh.remove_doubles(threshold=1e-5)
		bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
		return ob

	def airfoil(self, name, span, chord, wy, wz, mat, rise=0.12, thick=1.4, x0=0.0):
		"""A wing from x0 - span to x0 + span; its leading edge at wy + chord / 2, chord line at wz,
		the trailing edge `rise` higher (downforce angle)."""
		pts = [(wy + chord * 0.5 - c * chord, wz + t * thick * chord + c * rise) for (c, t) in AIRFOIL]
		return self.extrude_profile(name, pts, x0 - span, x0 + span, mat)

	def flat(self, name, pts, z0, z1, mat):
		"""A plan-view outline (x, y) extruded from z0 to z1 (splitters, canards, skid plates)."""
		return self.extrude_profile(name, pts, z0, z1, mat, axis="Z")

	def tube(self, name, points, r, mat, segs=8, caps=True):
		"""A round tube swept along 3-D points (headers, radius rods, roll hoops, nerf bars). r is a number
		or one radius per point. Frames are carried along the path, so the tube never twists."""
		pts = [np.array(p, float) for p in points]
		n = len(pts)
		rs = r if isinstance(r, (list, tuple)) else [r] * n
		tans = []
		for i in range(n):
			t = pts[min(i + 1, n - 1)] - pts[max(i - 1, 0)]
			tans.append(t / (np.linalg.norm(t) or 1.0))
		ref = np.array([0.0, 0.0, 1.0]) if abs(tans[0][2]) < 0.9 else np.array([1.0, 0.0, 0.0])
		nrm = np.cross(tans[0], ref); nrm /= np.linalg.norm(nrm)
		verts, faces = [], []
		for i in range(n):
			if i:
				nrm = nrm - np.dot(nrm, tans[i]) * tans[i]
				nrm /= (np.linalg.norm(nrm) or 1.0)
			bi = np.cross(tans[i], nrm)
			for k in range(segs):
				a = 2 * math.pi * k / segs
				verts.append(tuple(pts[i] + rs[i] * (math.cos(a) * nrm + math.sin(a) * bi)))
		for i in range(n - 1):
			for k in range(segs):
				k2 = (k + 1) % segs
				faces.append((i * segs + k, i * segs + k2, (i + 1) * segs + k2, (i + 1) * segs + k))
		if caps:
			faces.append(tuple(range(segs - 1, -1, -1)))
			faces.append(tuple((n - 1) * segs + k for k in range(segs)))
		ob = mesh_object(name, verts, faces, [self.M[mat]])
		select_only(ob)
		bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
		bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
		return ob

	def decal(self, name, outlines, mat, off=0.008, sides=(-1, 1), step=0.25, max_edge=0.4):
		"""Flat shapes (flames, scallops, stripes) laid on the shell's side: each outline is a list of (u, z)
		points, projected onto the side `off` out from the skin and filled. One part for all of them.
		step / max_edge: the longest outline edge and filled edge; larger ones save triangles where the
		side is flat (a long chord cuts under a curved skin)."""
		objs = []
		for side in sides:
			bm = bmesh.new()
			for outline in outlines:
				pts = densify(outline, lambda a, b: math.hypot((b[0] - a[0]) * self.L, b[1] - a[1]), step=step)
				vs = [bm.verts.new((side * (self.side_x(u, z) + off), self.y_of(u), z)) for (u, z) in pts]
				f = bm.faces.new(vs if side > 0 else vs[::-1])
				bmesh.ops.triangulate(bm, faces=[f], quad_method="BEAUTY", ngon_method="BEAUTY")
			# long chords cut through a curved side: split what is left and put every point back on the skin
			for _ in range(2):
				long = [e for e in bm.edges if e.calc_length() > max_edge]
				if not long:
					break
				bmesh.ops.subdivide_edges(bm, edges=long, cuts=1, use_grid_fill=True)
				bmesh.ops.triangulate(bm, faces=bm.faces[:], quad_method="BEAUTY", ngon_method="BEAUTY")
			for v in bm.verts:
				v.co.x = side * (self.side_x(self.u_of(v.co.y), v.co.z) + off)
			bm.normal_update()
			for f in bm.faces:
				if f.normal.x * side < 0:
					f.normal_flip()  # each face out from the car: outlines may wind either way
			me = bpy.data.meshes.new(name)
			bm.to_mesh(me); bm.free()
			# orient() leaves these alone (as it does the shell): each face is already set out from the car
			tag = me.attributes.new("kit_shell", "INT", "FACE")
			tag.data.foreach_set("value", [1] * len(me.polygons))
			ob = bpy.data.objects.new(name, me)
			bpy.context.collection.objects.link(ob)
			me.materials.append(self.M[mat])
			objs.append(ob)
		return join(objs[1:], objs[0], name)

	def decal_top(self, name, outlines, mat, off=0.008):
		"""Flat shapes laid on the shell's top (racing stripes, bonnet graphics): each outline is a list of
		(u, x) points, projected down onto the bonnet, roof or deck `off` above the skin. One part."""
		bm = bmesh.new()
		for outline in outlines:
			pts = densify(outline, lambda a, b: math.hypot((b[0] - a[0]) * self.L, b[1] - a[1]), step=0.3)
			vs = [bm.verts.new((x, self.y_of(u), self.surface_z(u, abs(x)) + off)) for (u, x) in pts]
			f = bm.faces.new(vs)
			bmesh.ops.triangulate(bm, faces=[f], quad_method="BEAUTY", ngon_method="BEAUTY")
		for _ in range(2):
			long = [e for e in bm.edges if e.calc_length() > 0.45]
			if not long:
				break
			bmesh.ops.subdivide_edges(bm, edges=long, cuts=1, use_grid_fill=True)
			bmesh.ops.triangulate(bm, faces=bm.faces[:], quad_method="BEAUTY", ngon_method="BEAUTY")
		for v in bm.verts:
			v.co.z = self.surface_z(self.u_of(v.co.y), abs(v.co.x)) + off
		bm.normal_update()
		for f in bm.faces:
			if f.normal.z < 0:
				f.normal_flip()
		me = bpy.data.meshes.new(name)
		bm.to_mesh(me); bm.free()
		tag = me.attributes.new("kit_shell", "INT", "FACE")  # set facing up already: orient() skips it
		tag.data.foreach_set("value", [1] * len(me.polygons))
		ob = bpy.data.objects.new(name, me)
		bpy.context.collection.objects.link(ob)
		me.materials.append(self.M[mat])
		return ob

	def wrap(self, name, end, u_end, z0, z1, mat, off=0.0, depth=0.06, n_side=4, steps=4):
		"""A band round the nose (end="front") or the tail ("rear") between heights z0 and z1, from u_end on
		one side round to u_end on the other: bumpers, rub strips, lamp bands. It follows the shell's plan
		outline at both heights (round the rounded corner of the end cap too), its back just inside the skin
		and its face `off + depth` out from it. Keep z0..z1 on the body side (between zb and the shoulder)."""
		front = end == "front"
		r = self.shell_info["caps"][0 if front else 1]
		u_tip = 0.0 if front else 1.0
		sgn = 1.0 if front else -1.0
		y_tip = self.y_of(u_tip)
		def outline(z):
			pts = [(self.side_x(u, z), self.y_of(u)) for u in np.linspace(u_end, u_tip, n_side)]
			xs = pts[-1][0]
			for k in range(1, steps + 1):
				th = (math.pi / 2) * k / steps
				pts.append((xs - r * (1 - math.cos(th)), y_tip + sgn * r * math.sin(th)))
			pts.append((0.0, y_tip + sgn * r))
			return pts
		def normals(pts):
			out = []
			for i in range(len(pts)):
				a = pts[max(i - 1, 0)]; b = pts[min(i + 1, len(pts) - 1)]
				tx, ty = b[0] - a[0], b[1] - a[1]
				ln = math.hypot(tx, ty) or 1.0
				nx, ny = ty / ln * sgn, -tx / ln * sgn  # outward: away from the car's middle
				if nx * pts[i][0] + ny * (pts[i][1] - (self.YF - self.L / 2)) < 0:
					nx, ny = -nx, -ny
				out.append((nx, ny))
			return out
		lo, hi = outline(z0), outline(z1)
		# the whole path: left side, round the end, right side (the centre point once)
		lo = [(-x, y) for (x, y) in lo[:-1]] + lo[::-1]
		hi = [(-x, y) for (x, y) in hi[:-1]] + hi[::-1]
		nlo, nhi = normals(lo), normals(hi)
		verts, faces = [], []
		for (pl, nl, ph, nh) in zip(lo, nlo, hi, nhi):
			for (p, n, z, d) in ((pl, nl, z0, -0.01), (pl, nl, z0, off + depth), (ph, nh, z1, off + depth), (ph, nh, z1, -0.01)):
				verts.append((p[0] + n[0] * d, p[1] + n[1] * d, z))
		m = len(lo)
		for i in range(m - 1):
			for j in range(4):
				a, b = i * 4 + j, i * 4 + (j + 1) % 4
				faces.append((a, b, b + 4, a + 4))
		faces.append((0, 1, 2, 3)); last = (m - 1) * 4
		faces.append((last + 3, last + 2, last + 1, last))
		ob = mesh_object(name, verts, faces, [self.M[mat]])
		select_only(ob)
		bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT")
		bpy.ops.mesh.remove_doubles(threshold=1e-5)
		bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
		return ob

	def pair(self, fn, name_l, name_r):
		"""Calls fn(side) for side = -1 (left) and +1 (right) and names the results."""
		left, right = fn(-1), fn(1)
		left.name, right.name = name_l, name_r
		return left, right

	# ------------------------------------------------------------------ the shell
	def shell(self, prof, L, y_front, regions, recess=None, samples=None, corners=(1, 5), stations=70,
			cap_front=0.1, cap_rear=0.12, arch_gap=0.08, arch_x_in=None, arch_keep_top=None, extra_u=(),
			intakes=None, region_mats=None, arch_verts=48, cap_steps=(3, 3)):
		"""Builds the lofted shell.
		prof: dict of profile functions of u (0 = nose, 1 = tail): hw, zb, zs, z7, x7, z8, x8, z10 and the
		optional xs (shoulder crest x as a share of hw, default 0.94), xi (fender top inner x),
		k3 (height of the widest point as a share between zb and zs, default 0.45), x9f (x of point 9 as a
		share of x8, default 0.55), z9 (height of point 9, default z10 - 0.012).
		regions: list of (name, u0, u1, s0, s1) or callables (u, s) -> name|None, first match wins.
		recess: {region: depth} pushes those faces into the body along the surface normal.
		arch_verts: sides of the round cutter that makes each wheel arch (fewer for the cheap rarities).
		cap_steps: rings that round off the nose and the tail (fewer where the rounding is small)."""
		self.L, self.YF = L, y_front
		samples = samples or [3, 2, 3, 3, 2, 2, 3, 4, 3, 3]
		nseg = len(samples)
		top = float(nseg)
		g = lambda key, default: prof.get(key, default)
		xs_f = g("xs", lambda u: 0.94)
		k3_f = g("k3", lambda u: 0.45)
		x9f = g("x9f", lambda u: 0.55)

		def section(u):
			w, b, s_ = prof["hw"](u), prof["zb"](u), prof["zs"](u)
			xs = w * xs_f(u)
			xi = prof["xi"](u) if "xi" in prof else xs - 0.15
			xi = min(xi, xs - 0.05)
			z10 = prof["z10"](u)
			z9 = prof["z9"](u) if "z9" in prof else z10 - 0.012
			# each point stays inside the one before it, or the skin folds through itself
			x7 = min(prof["x7"](u), xi - 0.03)
			x8 = min(prof["x8"](u), x7 - 0.06)
			# side points keep their order on thin sections (a low nose), or the ring would loop
			h = s_ - b
			z2 = b + min(0.13, 0.28 * h)
			z4 = s_ - min(0.16, 0.28 * h)
			z3 = min(max(b + k3_f(u) * h, z2 + 0.15 * h), z4 - 0.15 * h)
			return [
				(0.0, b),
				(w * 0.80, b),
				(w * 0.975, z2),
				(w, z3),
				(w * 0.99, z4),
				(xs, s_),
				(xi, s_ - prof.get("zi", lambda u: 0.04)(u)),
				(x7, prof["z7"](u)),
				(x8, prof["z8"](u)),
				(x8 * x9f(u), z9),
				(0.0, z10),
			]

		def ring(u):
			Pp = [np.array(p) for p in section(u)]
			ext = [np.array([-Pp[1][0], Pp[1][1]])] + Pp + [np.array([-Pp[-2][0], Pp[-2][1]])]
			right = []
			for k in range(nseg):
				p0, p1, p2, p3 = ext[k], ext[k + 1], ext[k + 2], ext[k + 3]
				if k in corners:
					p0 = 2 * p1 - p2
				if (k + 1) in corners:
					p3 = 2 * p2 - p1
				n = samples[k]
				for j in range(n):
					q = catmull(p0, p1, p2, p3, j / n)
					right.append((q[0], q[1], k + j / n))
			right.append((0.0, Pp[-1][1], top))
			left = [(-x, z, 2 * top - s) for (x, z, s) in reversed(right[1:-1])]
			return right + left

		def sym(s):
			return s if s <= top else 2 * top - s
		self._ring = ring
		self._ring_cache = {}

		def region_of(u, s):
			s = sym(s)
			for r in regions:
				if callable(r):
					v = r(u, s)
					if v:
						return v
				else:
					name, u0, u1, s0, s1 = r
					if u0 <= u <= u1 and s0 <= s <= s1:
						return name
			return "paint"

		# stations: uniform plus every region edge, so region borders run straight along the body
		us = set(round(u, 4) for u in np.linspace(0, 1, stations))
		for r in regions:
			if not callable(r):
				for u in (r[1], r[2]):
					if 0 < u < 1:
						us.add(round(u, 4))
		for u in extra_u:
			us.add(round(u, 4))
		us = sorted(us)

		verts, faces, fregion = [], [], []
		rows, rows_u = [], []
		def add_ring(pts, y):
			idx = []
			for (x, z, s) in pts:
				idx.append(len(verts))
				verts.append([x, y, z])
			return idx
		ring_s = [p[2] for p in ring(0.5)]
		def cap(u, r, steps=3):
			"""Rings that round off an end: each point moves into the body along its inward normal. The
			inward side comes from the ring's winding, so concave stretches (a valley between fender humps)
			move inward too instead of folding outward."""
			pts = ring(u)
			n = len(pts)
			area = sum(pts[i][0] * pts[(i + 1) % n][1] - pts[(i + 1) % n][0] * pts[i][1] for i in range(n))
			sgn = 1.0 if area > 0 else -1.0
			normals = []
			for i in range(n):
				ax, az, _ = pts[i - 1]; bx, bz, _ = pts[(i + 1) % n]
				tx, tz = bx - ax, bz - az
				ln = math.hypot(tx, tz) + 1e-9
				normals.append((-tz / ln * sgn, tx / ln * sgn))
			out = []
			for k in range(1, steps + 1):
				th = (math.pi / 2) * k / steps
				inward = r * (1 - math.cos(th))
				row = [(x + nx * inward, z + nz * inward, s_) for (x, z, s_), (nx, nz) in zip(pts, normals)]
				out.append((unloop(row), r * math.sin(th)))
			return out
		yf0 = y_front
		front_caps = cap(us[0], cap_front, cap_steps[0])
		for row, dy in reversed(front_caps):
			rows.append(add_ring(row, yf0 + dy)); rows_u.append(-dy / L)
		for u in us:
			rows.append(add_ring(ring(u), y_front - u * L)); rows_u.append(u)
		yr0 = y_front - L
		rear_caps = cap(us[-1], cap_rear, cap_steps[1])
		for row, dy in rear_caps:
			rows.append(add_ring(row, yr0 - dy)); rows_u.append(1 + dy / L)
		n = len(ring_s)
		for a in range(len(rows) - 1):
			ra, rb = rows[a], rows[a + 1]
			um = 0.5 * (rows_u[a] + rows_u[a + 1])
			for i in range(n):
				j = (i + 1) % n
				faces.append((ra[i], ra[j], rb[j], rb[i]))
				s_hi = ring_s[j] if j != 0 else 2 * top
				fregion.append(region_of(um, 0.5 * (ring_s[i] + s_hi)))

		# materials per region
		rmat = {"paint": "paint", "glass": "glass", "trim": "trim", "accent": "accent", "chrome": "chrome",
			"head": "head", "tail": "tail", "amber": "amber", "white": "white"}
		rmat.update(region_mats or {})
		order = []
		for r in fregion:
			mk = rmat.get(r, "trim")
			if mk not in order:
				order.append(mk)
		# slot 0 is what the default region becomes ("paint", unless region_mats remaps it): the end caps and
		# the arch walls take slot 0, so a shell remapped to "accent" (a dump body) has accent ends too
		base = rmat.get("paint", "paint")
		if base in order:
			order.remove(base)
		order.insert(0, base)
		fmat = [order.index(rmat.get(r, "trim")) for r in fregion]

		ob = mesh_object("Shell", verts, faces, [self.M[k] for k in order], fmat)
		me = ob.data
		# recesses along the vertex normal
		depth = {}
		for f, r in zip(faces, fregion):
			d = (recess or {}).get(r)
			if d:
				for i in f:
					depth[i] = max(depth.get(i, 0), d)
		if intakes:
			for f, r in zip(faces, fregion):
				if r in intakes:
					for i in f:
						depth[i] = max(depth.get(i, 0), intakes[r]((y_front - verts[i][1]) / L))
		if depth:
			normals = [v.normal.copy() for v in me.vertices]
			for i, d in depth.items():
				nrm = normals[i]
				me.vertices[i].co = me.vertices[i].co - nrm * d
			me.update()
		# close both ends with an ear-clipped fill (the outlines are not convex). Points that unloop moved
		# onto one spot are merged first: a fill over zero-length edges leaves holes.
		bm = bmesh.new(); bm.from_mesh(me)
		bm.verts.ensure_lookup_table()
		end_layer = bm.verts.layers.int.new("end")  # recesses can move end points off the end plane
		for tag, loop in ((1, rows[0]), (2, rows[-1])):
			for i in loop:
				bm.verts[i][end_layer] = tag
		bmesh.ops.remove_doubles(bm, verts=[bm.verts[i] for i in rows[0] + rows[-1]], dist=1e-6)
		for tag in (1, 2):
			edges = [e for e in bm.edges if e.is_boundary and all(v[end_layer] == tag for v in e.verts)]
			for e in edges:
				e.smooth = False  # a sharp rim: the flat end face must not bend the rounded edge's shading
			res = bmesh.ops.triangle_fill(bm, use_beauty=True, use_dissolve=False, edges=edges)
			for f in res["geom"]:
				if isinstance(f, bmesh.types.BMFace):
					f.material_index = 0
					f.smooth = False
			left = [e for e in bm.edges if e.is_boundary and all(v[end_layer] == tag for v in e.verts)]
			if left:
				print("[kit] warning: %d open edges left at an end of %s" % (len(left), self.body))
		bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
		bm.verts.layers.int.remove(end_layer)
		bm.to_mesh(me); bm.free(); me.update()
		tag = me.attributes.new("kit_shell", "INT", "FACE")  # orient() skips these; finish() removes it
		tag.data.foreach_set("value", [1] * len(me.polygons))
		self._rows, self._verts = rows, verts
		self.shell_info = {"front": [verts[i] for i in rows[0]], "rear": [verts[i] for i in rows[-1]], "ring": ring, "section": section, "order": order, "caps": (cap_front, cap_rear)}
		# wheel arches
		if self.bp["wheels"]:
			self.cut_arches(ob, arch_gap, arch_x_in, arch_keep_top, arch_verts)
		self.shell_obj = ob
		return ob

	def cut_arches(self, ob, gap, x_in=None, keep_top=None, verts=48):
		for wh in self.bp["wheels"]:
			if not wh["pair"]:
				continue  # a centred wheel (a trike's) gets its own arch from the body file
			r = wh["r"] + gap
			xin = x_in if x_in is not None else wh["x"] - wh["w"] * 0.5 - 0.05
			xout = wh["x"] + 2.0
			for side in (1, -1):
				cx = side * (xin + xout) / 2
				depth = xout - xin
				bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=depth, location=(cx, wh["y"], wh["zc"]), rotation=(0, math.pi / 2, 0))
				c = bpy.context.active_object
				c.data.materials.append(self.M["trim"])
				mod = ob.modifiers.new("arch", "BOOLEAN")
				mod.operation = "DIFFERENCE"; mod.solver = "EXACT"; mod.object = c; mod.material_mode = "TRANSFER"
				before = len(ob.data.polygons)
				apply_mods(ob)
				if len(ob.data.polygons) < before * 0.7:
					raise RuntimeError("wheel arch cut lost most of the shell: the shell folds through itself somewhere")
				bpy.data.objects.remove(c, do_unlink=True)

	def split_shell(self, names=None):
		"""Separates the shell by material into the brief's parts."""
		ob = self.shell_obj
		select_only(ob)
		bpy.ops.object.mode_set(mode="EDIT")
		bpy.ops.mesh.select_all(action="SELECT")
		bpy.ops.mesh.separate(type="MATERIAL")
		bpy.ops.object.mode_set(mode="OBJECT")
		inv = {self.M[k].name: k for k in self.M.m}
		out = {}
		for o in list(bpy.context.selected_objects):
			used = sorted({p.material_index for p in o.data.polygons})
			if not used:
				bpy.data.objects.remove(o, do_unlink=True)
				continue
			m = o.data.materials[used[0]]
			key = inv.get(m.name, "trim")
			o.name = (names or {}).get(key, PART_NAMES.get(key, "Trim_Body"))
			o.data.materials.clear(); o.data.materials.append(m)
			for p in o.data.polygons:
				p.material_index = 0
			out[key] = o
		return out

	# ------------------------------------------------------------------ surface queries
	def surface_z(self, u, x):
		"""Top of the shell at (u, |x|), read from the section curve (for placing parts on it)."""
		pts = [(px, pz) for (px, pz, ps) in self.shell_info["ring"](u) if px >= -1e-6 and ps <= 10.0001]
		zmax = max(p[1] for p in pts)
		upper = sorted([p for p in pts if p[1] >= zmax - 1.5], key=lambda p: p[0])
		best = None
		for (ax, az), (bx, bz) in zip(upper, upper[1:]):
			if ax <= x <= bx and bx > ax:
				z = az + (bz - az) * (x - ax) / (bx - ax)
				best = z if best is None else max(best, z)
		return best if best is not None else zmax

	def side_x(self, u, z):
		"""Outer side of the shell at (u, z)."""
		pts = [(px, pz) for (px, pz, ps) in self.shell_info["ring"](u) if px >= -1e-6 and ps <= 10.0001]
		best = 0.0
		for (ax, az), (bx, bz) in zip(pts, pts[1:]):
			if min(az, bz) <= z <= max(az, bz) and abs(bz - az) > 1e-6:
				x = ax + (bx - ax) * (z - az) / (bz - az)
				best = max(best, x)
		return best

	def point(self, u, s):
		"""(x, z) of the shell's surface at (u, s) on the right half, for region rules that need real
		positions (a roundel on a door, a stripe at a given height). Rings are cached per u."""
		key = round(u, 5)
		pts = self._ring_cache.get(key)
		if pts is None:
			pts = [(px, pz, ps) for (px, pz, ps) in self._ring(u) if ps <= 10.0001]
			self._ring_cache[key] = pts
		s = min(max(s, 0.0), 10.0)
		for (ax, az, a_s), (bx, bz, b_s) in zip(pts, pts[1:]):
			if a_s <= s <= b_s:
				t = (s - a_s) / max(b_s - a_s, 1e-9)
				return ax + (bx - ax) * t, az + (bz - az) * t
		return pts[-1][0], pts[-1][1]

	def y_of(self, u):
		return self.YF - u * self.L

	def u_of(self, y):
		return (self.YF - y) / self.L

	# ------------------------------------------------------------------ wheels
	def wheels(self, style="sport", spokes=5, caliper=True, dish=0.0, tire_profile=0.32, rim_scale=1.0, whitewall=False, segs=32, lite=False):
		"""segs: segments around a tyre (32 for Legendary bodies; fewer keeps cheaper rarities in budget).
		lite: for the Common and Uncommon budget: a plainer tyre section (the inner sidewall is one
		straight band) and, behind a disc or hubcap that hides them, no hub and no brake disc."""
		out = []
		for idx, wh in enumerate(self.bp["wheels"]):
			sides = (-1, 1) if wh["pair"] else (0,)
			for side in sides:
				tag = ("F" if wh["y"] > 0 else "R") + ("L" if side < 0 else "R" if side > 0 else "C")
				if len([w for w in self.bp["wheels"] if (w["y"] > 0) == (wh["y"] > 0)]) > 1:
					tag += str(idx)
				out.append(self.wheel(tag, wh, side, style, spokes, caliper, dish, tire_profile, rim_scale, whitewall, segs, lite))
		return out

	def wheel(self, tag, wh, side, style, spokes, caliper, dish, tire_profile, rim_scale, whitewall, segs=32, lite=False):
		R = wh["r"]; W = wh["w"]; y = wh["y"]; zc = wh["zc"]
		xc = side * wh["x"] if side != 0 else 0.0
		sgn = side if side != 0 else 1
		hw = W / 2
		rb = R * (1 - tire_profile) * rim_scale  # rim radius
		sh = min(0.1, R * 0.12)
		prof = []
		if lite:
			prof += [(-hw, rb), (-hw, R - sh)]
			for k in range(1, 4):
				a = math.pi * k / 4
				prof.append((-hw * math.cos(a), R - sh + sh * math.sin(a)))
		else:
			for k in range(3):
				t = k / 2
				prof.append((-hw + 0.03 * math.sin(t * math.pi), rb + (R - sh - rb) * t))
			for k in range(1, 6):
				a = math.pi * k / 6
				prof.append((-hw * math.cos(a), R - sh + sh * math.sin(a)))
		for k in range(0, 3):
			t = k / 2
			prof.append((hw - 0.03 * math.sin(t * math.pi), R - sh - (R - sh - rb) * t))
		tire = self.lathe("Tire_" + tag, prof, segs, (xc, y, zc), "tire", side=sgn)
		s_hub, s_disc = max(12, round(segs * 0.625)), max(8 if lite else 12, round(segs * 0.75))
		covered = lite and style in ("disc", "classic", "steel")  # the disc and the cap hide what is behind
		parts = []
		face = hw - dish  # where the spokes sit
		rim = self.lathe("Rim_" + tag, [(-hw + 0.06, rb - 0.01), (hw - 0.02, rb - 0.01), (hw + 0.005, rb + 0.01), (hw + 0.005, rb - 0.05), (hw - 0.08, rb - 0.06)], segs, (xc, y, zc), "rim", side=sgn, closed=True)
		if whitewall:
			# its own part, so it keeps a fixed white (BRIEF "^white") instead of the rim colour
			self.lathe("White_Wall_" + tag, [(hw + 0.002, rb + 0.03), (hw + 0.014, rb + (R - rb) * 0.3), (hw + 0.014, rb + (R - rb) * 0.62), (hw + 0.002, rb + (R - rb) * 0.68)], segs, (xc, y, zc), "white", side=sgn)
		hub_r = rb * 0.24
		if not covered:
			parts.append(self.lathe("hub", [(face - 0.1, 0.0), (face - 0.1, hub_r), (face - 0.02, hub_r * 1.05), (face, hub_r * 0.7), (face, 0.0)], s_hub, (xc, y, zc), "rim", side=sgn))
		if style in ("sport", "multi", "offroad", "truck"):
			pairs = {"sport": (spokes, (-0.13, 0.13)), "multi": (spokes * 2, (0.0,)), "offroad": (spokes, (0.0,)), "truck": (spokes, (0.0,))}[style]
			count, offs = pairs
			thick = {"sport": 0.06, "multi": 0.045, "offroad": 0.12, "truck": 0.1}[style]
			r_in, r_out = hub_r * 0.8, rb - 0.06
			ln = r_out - r_in
			r_mid = (r_in + r_out) / 2
			for k in range(count):
				for off in offs:
					a = 2 * math.pi * k / count + off
					sp = self.box("sp", (0.06, ln, thick), (0, 0, 0), "rim")
					sp.rotation_euler = (a, 0, 0)
					sp.location = (xc + sgn * (face - 0.045), y + r_mid * math.cos(a), zc + r_mid * math.sin(a))
					select_only(sp)
					bpy.ops.object.transform_apply(location=False, rotation=True, scale=False)
					parts.append(sp)
		elif style in ("disc", "classic", "steel"):
			# a dished disc with a hubcap
			cap_r = rb * (0.62 if style == "classic" else 0.5)
			parts.append(self.lathe("disc", [(face - 0.05, rb - 0.04), (face - 0.02, rb * 0.8), (face - 0.06, rb * 0.6), (face - 0.04, 0.0)], s_disc, (xc, y, zc), "rim", side=sgn))
			parts.append(self.lathe("cap", [(face - 0.04, cap_r), (face + 0.02, cap_r * 0.9), (face + 0.06, cap_r * 0.5), (face + 0.075, 0.0)], s_disc, (xc, y, zc), "rim" if style != "steel" else "chrome", side=sgn))
			if style == "steel":
				for k in range(6):
					a = 2 * math.pi * k / 6
					hole = self.cyl("hole", rb * 0.09, 0.03, (xc + sgn * (face - 0.02), y + rb * 0.68 * math.cos(a), zc + rb * 0.68 * math.sin(a)), "trim", axis="X", verts=10)
					parts.append(hole)
		elif style == "aero":
			parts.append(self.lathe("aero", [(face - 0.05, rb - 0.03), (face, rb * 0.7), (face + 0.01, rb * 0.25), (face, 0.0)], segs, (xc, y, zc), "rim", side=sgn))
		join(parts, rim)
		if not covered:
			disc = self.lathe("disc", [(hw - 0.32, 0.0), (hw - 0.32, rb * 0.85), (hw - 0.24, rb * 0.85), (hw - 0.24, 0.0)], s_disc, (xc, y, zc), "disc", side=sgn)
			join([disc], tire)
		cal = None
		if caliper:
			cal = self.box("Accent_Caliper_" + tag, (0.16, rb * 0.5, 0.16), (xc + sgn * (hw - 0.2), y - (0.3 * rb if y > 0 else -0.3 * rb), zc + rb * 0.5), "accent", bevel=0.04)
		return tire, rim, cal

	# ------------------------------------------------------------------ finishing
	def _visibility(self):
		"""A ray test against the whole car: escape(point, normal) = share of rays from the point, over the
		hemisphere around normal, that leave without hitting the car."""
		from mathutils import Vector
		from mathutils.bvhtree import BVHTree
		verts, polys = [], []
		for o in bpy.data.objects:
			if o.type == "MESH":
				mw = o.matrix_world; base = len(verts)
				verts += [mw @ v.co for v in o.data.vertices]
				polys += [[base + i for i in p.vertices] for p in o.data.polygons]
		tree = BVHTree.FromPolygons(verts, polys, all_triangles=False, epsilon=0.0)
		K = 12
		def escape(c, n):
			t = n.orthogonal().normalized(); b = n.cross(t)
			hits = 0
			for i in range(K):
				z = (i + 0.5) / K; phi = i * 2.399963; r = math.sqrt(max(0.0, 1 - z * z))
				d = (t * (r * math.cos(phi)) + b * (r * math.sin(phi)) + n * z).normalized()
				if tree.ray_cast(c + n * 0.002 + d * 0.002, d, 60.0)[0] is None:
					hits += 1
			return hits / K
		return escape

	@staticmethod
	def _islands(bm):
		seen, out = set(), []
		for f in bm.faces:
			if f.index in seen:
				continue
			stack, isl = [f], []
			seen.add(f.index)
			while stack:
				g = stack.pop(); isl.append(g)
				for e in g.edges:
					for h in e.link_faces:
						if h.index not in seen:
							seen.add(h.index); stack.append(h)
			out.append(isl)
		return out

	def orient(self):
		"""Roblox draws only the front of each face (Cycles draws both, so the renders can't show this).
		Every piece of every part but the shell gets consistent normals, then faces the side that can be
		seen from outside the car: the side more test rays escape from."""
		escape = self._visibility()
		for o in bpy.data.objects:
			if o.type != "MESH":
				continue
			bm = bmesh.new(); bm.from_mesh(o.data)
			bm.faces.ensure_lookup_table()
			shell = bm.faces.layers.int.get("kit_shell")
			mw = o.matrix_world; nm = mw.to_3x3().inverted().transposed()
			for isl in self._islands(bm):
				if shell is not None and any(f[shell] == 1 for f in isl):
					continue
				bmesh.ops.recalc_face_normals(bm, faces=isl)
				vote = 0.0
				for f in isl:
					f.normal_update()
					n = (nm @ f.normal)
					if n.length < 1e-9:
						continue
					n.normalize(); c = mw @ f.calc_center_median()
					vote += f.calc_area() * (escape(c, n) - escape(c, -n))
				if vote < 0:
					bmesh.ops.reverse_faces(bm, faces=isl)
			bm.to_mesh(o.data); bm.free()

	def facing_report(self, limit=0.03):
		"""Parts with more than `limit` of their area facing away from where they are seen (they would
		show holes in Roblox): {name: share}."""
		escape = self._visibility()
		out = {}
		for o in bpy.data.objects:
			if o.type != "MESH":
				continue
			mw = o.matrix_world; nm = mw.to_3x3().inverted().transposed()
			bad = tot = 0.0
			for p in o.data.polygons:
				n = nm @ p.normal
				if n.length < 1e-9 or p.area < 1e-7:
					continue
				n.normalize(); c = mw @ p.center
				tot += p.area
				if escape(c, -n) > escape(c, n) + 0.15:
					bad += p.area
			if tot and bad / tot > limit:
				out[o.name] = round(bad / tot, 3)
		return out

	def finish(self, out_dir, smooth_angle=38):
		self.orient()
		for o in bpy.data.objects:
			if o.type == "MESH":
				o.data.name = o.name  # FBX / glTF importers may name a part after its mesh
				if "kit_shell" in o.data.attributes:
					o.data.attributes.remove(o.data.attributes["kit_shell"])
		for o in list(bpy.data.objects):
			if o.type == "MESH":
				select_only(o)
				ang = 50 if o.name.startswith(("Tire", "Rim")) else smooth_angle
				bpy.ops.object.shade_smooth_by_angle(angle=math.radians(ang), keep_sharp_edges=True)
		report = {}
		for o in bpy.data.objects:
			if o.type == "MESH":
				report[o.name] = sum(len(p.vertices) - 2 for p in o.data.polygons)
		os.makedirs(out_dir, exist_ok=True)
		bpy.ops.wm.save_as_mainfile(filepath=os.path.join(out_dir, self.body + ".blend"))
		return report
