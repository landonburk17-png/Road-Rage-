"""Rocket: the hot rod with a jet engine where the boot was (Rage Rocket): the same grille shell, blown
engine, headers, beam axle and fat rears as the Hotrod (built by Hotrod.py), but an open single-seat
cockpit with a raked aero screen and a chrome roll hoop, and a chrome jet riding on the tail with a dark
intake, a nozzle that glows in the accent colour and a tall swept fin. Flames on both sides."""
import math
import numpy as np
import bpy
from kit import join, select_only
import Hotrod as H

PAINT, ACCENT = (226, 40, 40), (255, 200, 40)
CK0, CK1 = H.C0 + 0.03, H.tu(-1.2)      # the cockpit opening
JET_Y, JET_Z, JET_R = -1.5, 2.36, 0.97  # the jet's intake face, its axis height, its radius

prof = H.tub_profile(cab=False)
REGIONS = [("cockpit", CK0, CK1, 7.45, 10)]
MATS = {"cockpit": "trim"}

def cockpit(k):
	floor = 1.6
	# a raked aero screen in a chrome frame at the front of the opening
	y0 = k.y_of(CK0) + 0.02
	tilt = math.radians(32)
	h = 0.46
	cy, cz = y0 - math.sin(tilt) * h / 2, 1.97 + math.cos(tilt) * h / 2
	k.box("Glass", (1.7, 0.03, h), (0, cy, cz), "glass", rot=(-tilt, 0, 0))
	top = (y0 - math.sin(tilt) * h, 1.97 + math.cos(tilt) * h)
	k.tube("Chrome_Screen", [(-0.86, y0, 1.95), (-0.86, top[0], top[1]), (0.86, top[0], top[1]), (0.86, y0, 1.95)], 0.035, "chrome", segs=6)
	yb = k.y_of(CK1)
	seat = [k.box("c", (1.0, 0.75, 0.22), (0, yb + 0.5, floor + 0.11), "seat", bevel=0.07, segments=1),
		k.box("b", (1.0, 0.2, 0.85), (0, yb + 0.12, floor + 0.48), "seat", rot=(math.radians(-12), 0, 0), bevel=0.07, segments=1)]
	join(seat[1:], seat[0], "Seat_Driver")
	wheel = k.lathe("Trim_Steering", [(0.0, 0.25), (0.03, 0.28), (0.0, 0.31), (-0.03, 0.28)], 18, (0, 0, 0), "trim", axis="Y", closed=True)
	wheel.rotation_euler = (math.radians(-28), 0, 0)
	wheel.location = (0, y0 - 0.45, 2.02)
	select_only(wheel); bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
	# roll hoop behind the seat, just ahead of the jet's intake
	yh = yb - 0.08
	k.tube("Chrome_RollHoop", [(-0.95, yh, 1.9), (-0.95, yh, 2.62), (-0.7, yh, 2.98), (0, yh, 3.08), (0.7, yh, 2.98), (0.95, yh, 2.62), (0.95, yh, 1.9)], 0.07, "chrome", segs=8)

def jet(k):
	prof = [(0.0, 0.8), (0.0, 0.9), (0.12, JET_R), (2.45, JET_R), (2.85, 0.88), (3.1, 0.86), (3.1, 0.76), (2.85, 0.78), (0.25, 0.78)]
	body = k.lathe("Chrome_Jet", prof, 24, (0, JET_Y, JET_Z), "chrome", axis="Y", side=-1, closed=True)
	bands = [k.lathe("bd", [(o, JET_R - 0.01), (o, JET_R + 0.025), (o + 0.12, JET_R + 0.025), (o + 0.12, JET_R - 0.01)], 24, (0, JET_Y, JET_Z), "trim", axis="Y", side=-1, closed=True) for o in (0.7, 1.9)]
	intake = k.cyl("ic", 0.78, 0.04, (0, JET_Y - 0.3, JET_Z), "trim", axis="Y", verts=24)
	cone = k.lathe("cn", [(0.0, 0.0), (-0.3, 0.0), (0.0, 0.26)], 16, (0, JET_Y - 0.3, JET_Z), "trim", axis="Y", side=-1, closed=True)
	join(bands + [intake, cone], bands[0] if False else intake, "Trim_JetIntake")
	k.cyl("Glow_Jet", 0.76, 0.04, (0, JET_Y - 2.95, JET_Z), "glow", axis="Y", verts=24)
	fin = [(JET_Y - 0.9, JET_Z + JET_R - 0.06), (JET_Y - 2.85, JET_Z + JET_R - 0.06), (JET_Y - 2.95, JET_Z + 1.78), (JET_Y - 2.2, JET_Z + 1.82)]
	k.extrude_profile("Accent_Fin", fin, -0.07, 0.07, "accent")
	mounts = []
	for y in (JET_Y - 0.6, JET_Y - 2.1):
		for side in (-1, 1):
			mounts.append(k.tube("m", [(side * 0.55, y, JET_Z - 0.7), (side * 0.9, y, 1.82)], 0.06, "trim", segs=6))
	join(mounts[1:], mounts[0], "Trim_JetMounts")

def build(k):
	H.tub(k, prof, REGIONS, extra_u=[CK0, CK1], mats=MATS, recess={"cockpit": 0.38})
	k.split_shell({"trim": "Interior"})
	k.wheels(style="sport", spokes=5, caliper=False, dish=0.1, segs=20, tire_profile=0.36)
	H.flames(k)
	H.grille(k)
	H.engine(k)
	H.chassis(k)
	H.tail_lamps(k)
	cockpit(k)
	jet(k)
