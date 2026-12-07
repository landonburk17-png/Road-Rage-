"""Builds one car body as a mesh: python3 make.py <Body> [views] [samples]
Writes out/<Body>.blend, out/<Body>.fbx (-Z forward, Y up), out/<Body>.glb and preview renders.
Setup once: pip install bpy (Blender as a Python module; renders use Cycles on the CPU)."""
import sys, os, math, json, importlib.util
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "bodies"))
import bpy, addon_utils
from mathutils import Vector
import kit

body = sys.argv[1]
views = (sys.argv[2] if len(sys.argv) > 2 else "front,rear").split(",")
samples = int(sys.argv[3]) if len(sys.argv) > 3 else 24
out = os.path.join(HERE, "out")
spec = importlib.util.spec_from_file_location(body, os.path.join(HERE, "bodies", body + ".py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
k = kit.Kit(body, getattr(mod, "PAINT", None), getattr(mod, "ACCENT", None))
mod.build(k)
report = k.finish(out)
tris = sum(report.values())
print("PARTS", len(report), "TRIS", tris)
print(json.dumps(report))
for name, share in k.facing_report().items():
	print("[kit] warning: %s faces away from the viewer on %d%% of its area (holes in Roblox)" % (name, share * 100))
# export. Roblox's Blender guide: scene units None and "FBX Unit Scale", so 1 Blender unit = 1 stud with
# the importer's default Scale Unit (Studs). The nose is +Y here, so -Z forward puts it at Roblox's front.
for o in bpy.data.objects:
	o.select_set(o.type == "MESH")
# every part at the origin with no rotation (primitives and joined parts keep their own location): the
# file then holds plain world positions, with nothing for an importer to get wrong
bpy.context.view_layer.objects.active = next(o for o in bpy.data.objects if o.type == "MESH")
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
bpy.context.scene.unit_settings.system = "NONE"
bpy.ops.export_scene.fbx(filepath=os.path.join(out, body + ".fbx"), use_selection=True, apply_unit_scale=True, apply_scale_options="FBX_SCALE_UNITS", axis_forward="-Z", axis_up="Y", mesh_smooth_type="FACE", object_types={"MESH"}, bake_space_transform=True)
bpy.ops.export_scene.gltf(filepath=os.path.join(out, body + ".glb"), export_format="GLB", use_selection=True)
if views == ["none"]:
	sys.exit(0)
# preview renders
addon_utils.enable("cycles")
scene = bpy.context.scene
scene.render.engine = "CYCLES"; scene.cycles.device = "CPU"; scene.cycles.samples = samples; scene.cycles.use_denoising = True
scene.render.resolution_x, scene.render.resolution_y = 900, 570
scene.view_settings.view_transform = "AgX"
bpy.ops.mesh.primitive_plane_add(size=120, location=(0, 0, 0))
g = bpy.context.active_object
gm = bpy.data.materials.new("Ground"); gm.use_nodes = True
gb = gm.node_tree.nodes["Principled BSDF"]; gb.inputs["Base Color"].default_value = (0.09, 0.1, 0.12, 1); gb.inputs["Roughness"].default_value = 0.6
g.data.materials.append(gm)
world = bpy.data.worlds.new("W"); scene.world = world; world.use_nodes = True
bg = world.node_tree.nodes["Background"]; bg.inputs["Color"].default_value = (0.55, 0.62, 0.75, 1); bg.inputs["Strength"].default_value = 0.6
size = max(k.bp["L"], k.bp["W"] * 1.6, k.bp["H"] * 2.2) / 9.6
def light(name, loc, energy, sz=6):
	ld = bpy.data.lights.new(name, "AREA"); ld.energy = energy * size * size; ld.size = sz * size
	lo = bpy.data.objects.new(name, ld); scene.collection.objects.link(lo)
	lo.location = Vector(loc) * size
	lo.rotation_euler = (Vector((0, 0, 0.8)) - lo.location).to_track_quat("-Z", "Y").to_euler()
light("Key", (8, 10, 12), 2600, 8); light("Fill", (-10, -4, 6), 900, 10); light("Rim", (0, -14, 8), 1200, 8)
cam_d = bpy.data.cameras.new("Cam"); cam_d.lens = 50
cam = bpy.data.objects.new("Cam", cam_d); scene.collection.objects.link(cam); scene.camera = cam
zt = k.bp["H"] * 0.4
shots = {"front": (11.5, 15.5, 6.2), "rear": (-11.5, -15.0, 6.8), "side": (22, 0.0, 2.2), "top": (0.01, 0.0, 26), "chase": (3.0, -19.0, 8.5), "nose": (3.5, 12.0, 2.6)}
files = []
for v in views:
	loc = Vector(shots[v]) * size
	cam.location = loc
	tgt = Vector((0, 0, zt if v != "top" else 0))
	cam.rotation_euler = (tgt - loc).to_track_quat("-Z", "Y").to_euler()
	scene.render.filepath = os.path.join(out, f"{body}_{v}.png")
	bpy.ops.render.render(write_still=True)
	files.append(scene.render.filepath)
try:
	from PIL import Image
	ims = [Image.open(f).convert("RGB") for f in files]
	w = sum(i.width for i in ims); h = max(i.height for i in ims)
	sheet = Image.new("RGB", (w, h))
	x = 0
	for i in ims:
		sheet.paste(i, (x, 0)); x += i.width
	sheet.save(os.path.join(out, f"{body}_sheet.jpg"), quality=88)
except Exception as e:
	print("sheet failed", e)
