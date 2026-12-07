"""Blown: the supercharged muscle coupe (Grudge): the Muscle body (built by Muscle.py) with a chrome
blower bursting through the bonnet, a black scoop on top with its mouth in the accent colour, a belt
pulley, chrome headers out of the front fenders, fatter rear tyres on a raked stance and the stripes over
the roof and boot."""
import math
import numpy as np
import bpy
from kit import join, bezier
import Muscle as M

PAINT, ACCENT = (22, 22, 26), (210, 30, 30)
REAR = (0.92, 0.98, 2.3)    # radius, width, x of the fat rears

prof = M.profile(0.78, REAR[0])

def blower(k):
	u0, u1 = 0.13, 0.3
	y0, y1 = k.y_of(u0), k.y_of(u1)
	zh = k.surface_z((u0 + u1) / 2, 0.0)
	parts = [k.box("bl", (1.25, y0 - y1, 0.6), (0, (y0 + y1) / 2, zh + 0.22), "chrome", bevel=0.08, segments=1)]
	for i in range(5):
		y = y0 - 0.12 - i * (y0 - y1 - 0.24) / 4
		parts.append(k.box("rib", (1.32, 0.05, 0.08), (0, y, zh + 0.4), "chrome", bevel=0.015, segments=1))
	join(parts[1:], parts[0], "Chrome_Blower")
	k.box("Trim_Scoop", (1.05, y0 - y1 - 0.15, 0.32), (0, (y0 + y1) / 2 - 0.05, zh + 0.68), "trim", bevel=0.05, segments=1)
	k.box("Accent_ScoopMouth", (0.9, 0.05, 0.22), (0, y0 - 0.05, zh + 0.69), "accent", bevel=0.02, segments=1)
	k.cyl("Trim_Pulley", 0.24, 0.1, (0, y0 + 0.08, zh + 0.22), "trim", axis="Y", verts=16)

def headers(k):
	pipes = []
	for side in (-1, 1):
		for i in range(4):
			u = 0.215 + i * 0.03
			x = k.side_x(u, 0.9)
			p0 = (side * (x - 0.05), k.y_of(u), 0.95)
			p1 = (side * (x + 0.28), k.y_of(u + 0.01), 0.82)
			p2 = (side * (x + 0.22), k.y_of(u + 0.06), 0.46)
			pipes.append(k.tube("h", bezier(p0, p1, p2, 5), 0.07, "chrome", segs=7, caps=False))
	join(pipes[1:], pipes[0], "Chrome_Headers")

def build(k):
	M.build_muscle(k, prof, blower=True, rear_wheel=REAR, stations=30, segs=20, samples=(2, 2, 3, 2, 2, 2, 2, 3, 2, 3))
	blower(k)
	headers(k)
