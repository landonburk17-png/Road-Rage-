// Car body designs for the collection. This file is the SOURCE for src/shared/CarBlueprints.luau:
//   node tools/car-preview/build.js      writes the Luau blueprint table
//   node tools/car-preview/preview.js    renders every catalog car to tools/car-preview/out/*.png
//
// Why JavaScript: a cloud session has no Roblox Studio, so nobody could SEE a car while shaping it.
// Designs written here can be rendered in headless Chromium (three.js) and are then written out as
// plain data that CarBody.luau turns into Parts.
//
// Conventions (same as Roblox): -Z is the nose, +Y is up, sizes in studs. y = 0 is the centre of the
// host's invisible chassis (1.85 tall), so the road is at GROUND. Shapes are the Roblox primitives:
//   Box   Part
//   Wedge WedgePart: full bottom face, full back (+Z) face, the slope faces up and to the front
//   Cyl   cylinder along X (Size.X is its length)
//   Ball  sphere
// A row with mirror = true is built twice, the second time flipped to the other side of the car.
// Each part has a ROLE (paint, accent, glass, ...); CarBody.luau picks colour and material per role,
// so one body can be repainted by the catalog.
'use strict'

const GROUND = -0.93
const DEG = 180 / Math.PI

class Body {
	constructor(width, length) {
		this.width = width
		this.length = length
		this.rows = []
	}

	add(name, shape, role, pos, size, rot, mirror) {
		const r3 = (v) => Math.round(v * 1000) / 1000
		this.rows.push({
			name, shape, role,
			pos: pos.map(r3), size: size.map((v) => Math.max(0.05, r3(v))), rot: (rot || [0, 0, 0]).map(r3),
			mirror: mirror === true,
		})
		return this
	}

	// Box from its extents. o.x = centre (default 0), o.m = mirror, o.rot = [rx, ry, rz] degrees.
	slab(name, role, w, y0, y1, z0, z1, o = {}) {
		return this.add(name, 'Box', role, [o.x || 0, (y0 + y1) / 2, (z0 + z1) / 2],
			[w, Math.abs(y1 - y0), Math.abs(z1 - z0)], o.rot, o.m)
	}

	// Wedge filling the box y0..y1, z0..z1. `face` says where the slope looks:
	//   F  up and forward (windscreen)      R  up and backward (rear window, fastback)
	//   FU down and forward (nose undercut) RU down and backward (tail undercut)
	ramp(name, role, w, y0, y1, z0, z1, face, o = {}) {
		const rot = { F: [0, 0, 0], R: [0, 180, 0], FU: [0, 0, 180], RU: [180, 0, 0] }[face]
		return this.add(name, 'Wedge', role, [o.x || 0, (y0 + y1) / 2, (z0 + z1) / 2],
			[w, Math.abs(y1 - y0), Math.abs(z1 - z0)], rot, o.m)
	}

	// Cylinder. axis 'x' (across the car), 'y' (upright) or 'z' (along the car).
	tube(name, role, len, d, pos, axis = 'x', o = {}) {
		const rot = o.rot || { x: [0, 0, 0], y: [0, 0, 90], z: [0, 90, 0] }[axis]
		return this.add(name, 'Cyl', role, pos, [len, d, d], rot, o.m)
	}

	ball(name, role, d, pos, o = {}) {
		return this.add(name, 'Ball', role, pos, [d, d, d], null, o.m)
	}

	// A bar from point a to point b (both [x, y, z]) with a square or round section: roll cages, booms.
	bar(name, role, a, b, thick, o = {}) {
		const dx = b[0] - a[0], dy = b[1] - a[1], dz = b[2] - a[2]
		const len = Math.hypot(dx, dy, dz)
		// A box is laid with its Y axis along the bar, a cylinder with its X axis (CFrame.Angles order).
		const mid = [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2]
		if (o.round) return this.add(name, 'Cyl', role, mid, [len, thick, thick], barCylRot(dx, dy, dz), o.m)
		return this.add(name, 'Box', role, mid, [thick, len, thick], [Math.atan2(dz, dy) * DEG, 0, -Math.asin(dx / len) * DEG], o.m)
	}
}

// Euler angles (CFrame.Angles order, degrees) that lay a cylinder's X axis along (dx, dy, dz).
function barCylRot(dx, dy, dz) {
	const yaw = Math.atan2(-dz, dx) * DEG // about Y
	const pitch = Math.atan2(dy, Math.hypot(dx, dz)) * DEG // about Z, after the yaw
	return [0, yaw, pitch]
}

// One axle: a pair of wheels with rims, and (optionally) a fender with a dark arch on the body side.
//   face = how far the tyre's outer face is from the centre line
function axle(b, o) {
	const r = o.r, t = o.t || 0.72, y = GROUND + r, z = o.z, face = o.face
	b.tube('Tire', 'tire', t, r * 2, [face - t / 2, y, z], 'x', { m: true })
	b.tube('Rim', o.rim || 'rim', 0.1, r * 1.22, [face + 0.012, y, z], 'x', { m: true })
	b.tube('Hub', o.hub || 'accent', 0.08, r * 0.46, [face + 0.05, y, z], 'x', { m: true })
	if (o.fender) {
		const top = y + r + (o.fenderRise === undefined ? 0.2 : o.fenderRise)
		const outer = face - 0.07
		b.slab('Fender', o.fenderRole || 'paint', 0.6, o.fender.y0, top, z - r - 0.3, z + r + 0.3, { x: outer - 0.3, m: true })
		b.ramp('Fender front', o.fenderRole || 'paint', 0.6, top - 0.34, top, z - r - 0.62, z - r - 0.3, 'F', { x: outer - 0.3, m: true })
		b.ramp('Fender rear', o.fenderRole || 'paint', 0.6, top - 0.34, top, z + r + 0.3, z + r + 0.62, 'R', { x: outer - 0.3, m: true })
		b.tube('Wheel arch', 'dark', 0.05, r * 2 + 0.26, [outer + 0.012, y, z], 'x', { m: true })
	}
	if (o.axle) b.tube('Axle', 'dark', face * 2 - t, 0.24, [0, y, z])
}

// Sloped pillar pair along the edge of a windscreen or rear window.
function pillar(b, role, x, y0, y1, z0, z1, thick) {
	b.bar('Pillar', role, [x, y0, z0], [x, y1, z1], thick || 0.17, { m: true })
}

function headlamps(b, style, x, y, z, o = {}) {
	if (style === 'round') {
		const d = o.d || 0.46
		b.tube('Headlamp bezel', 'chrome', 0.1, d + 0.14, [x, y, z + 0.06], 'z', { m: true })
		b.tube('Headlamp', 'light', 0.1, d, [x, y, z - 0.01], 'z', { m: true })
	} else {
		const w = o.w || 0.95, h = o.h || 0.26
		b.slab('Headlamp', 'light', w, y - h / 2, y + h / 2, z - 0.05, z + 0.08, { x, m: true })
	}
}

function tailLamps(b, x, y, z, w, h) {
	b.slab('Tail light', 'tail', w || 0.85, y - (h || 0.26) / 2, y + (h || 0.26) / 2, z - 0.08, z + 0.05, { x, m: true })
}

// ───────────────────────────────── sedans and their cousins ─────────────────────────────────
// Three-box car: rounded lower body, bonnet, a glasshouse with raked screens, boot.
function sedan(p) {
	const d = Object.assign({
		w: 5, l: 8.6, r: 0.8, tire: 0.72, sill: -0.5, belt: 0.6, hood: 0.2, trunk: 0.17,
		cab0: -1.25, cab1: 2.35, top: 1.78, rakeF: 1.15, rakeR: 0.95, inset: 0.36,
		nose: 'round', tail: 'round', lamps: 'round', bumper: 'chrome', fender: true, doors: 2,
		axF: null, axR: null, rRear: null,
	}, p)
	const b = new Body(d.w, d.l)
	const zf = -d.l / 2, zr = d.l / 2, h = d.belt - d.sill, mid = (d.belt + d.sill) / 2
	const side = d.w / 2
	const noseR = d.nose === 'round' ? h / 2 : 0, tailR = d.tail === 'round' ? h / 2 : 0

	// Lower body
	const body0 = d.nose === 'round' ? zf + noseR : zf + (d.nose === 'chamfer' ? 0.95 : 0.12)
	const body1 = d.tail === 'round' ? zr - tailR : zr - (d.tail === 'chamfer' ? 0.6 : 0.12)
	b.slab('Lower body', 'paint', d.w, d.sill, d.belt, body0, body1)
	if (d.nose === 'round') {
		b.tube('Nose', 'paint', d.w, h, [0, mid, zf + noseR])
	} else if (d.nose === 'chamfer') {
		b.ramp('Nose top', 'paint', d.w, mid - 0.05, d.belt, zf, body0, 'F')
		b.slab('Nose', 'paint', d.w, d.sill + 0.12, mid - 0.05, zf + 0.1, body0)
		b.ramp('Nose under', 'dark', d.w, d.sill - 0.1, d.sill + 0.12, zf + 0.1, body0, 'FU')
	}
	if (d.tail === 'round') {
		b.tube('Tail', 'paint', d.w, h, [0, mid, zr - tailR])
	} else if (d.tail === 'chamfer') {
		b.slab('Tail', 'paint', d.w, mid - 0.15, d.belt, body1, zr - 0.05)
		b.ramp('Tail under', 'paint', d.w, d.sill, mid - 0.15, body1, zr - 0.05, 'RU')
	}

	// Bonnet and boot sit a little inside the body sides, with sloped ends
	const hood0 = zf + (d.nose === 'round' ? noseR * 0.75 : d.nose === 'chamfer' ? 0.95 : 0.3)
	const hood1 = d.cab0 + 0.3
	if (d.hood > 0 && hood1 > hood0) {
		b.ramp('Bonnet front', 'paint', d.w - 0.2, d.belt, d.belt + d.hood, hood0 - 0.45, hood0, 'F')
		b.slab('Bonnet', d.hoodRole || 'paint', d.w - 0.2, d.belt, d.belt + d.hood, hood0, hood1)
	}
	const trunk0 = d.cab1 - 0.3, trunk1 = zr - (d.tail === 'round' ? tailR * 0.75 : 0.3)
	if (d.trunk > 0 && trunk1 > trunk0 + 0.2) {
		b.slab('Boot', 'paint', d.w - 0.2, d.belt, d.belt + d.trunk, trunk0, trunk1)
		b.ramp('Boot rear', 'paint', d.w - 0.2, d.belt, d.belt + d.trunk, trunk1, trunk1 + 0.4, 'R')
	}

	// Glasshouse
	const gw = d.w - d.inset * 2, y0 = d.belt, y1 = d.top
	const g0 = d.cab0 + d.rakeF, g1 = d.cab1 - d.rakeR
	b.ramp('Windscreen', 'glass', gw, y0, y1, d.cab0, g0, 'F')
	b.slab('Side glass', 'glass', gw, y0, y1, g0, g1)
	if (d.rakeR > 0.05) b.ramp('Rear window', 'glass', gw, y0, y1, g1, d.cab1, 'R')
	b.slab('Roof', d.roofRole || 'paint', gw + 0.1, y1 - 0.03, y1 + 0.13, g0 - 0.16, g1 + 0.16)
	const px = gw / 2 - 0.03
	pillar(b, 'paint', px, y0, y1 + 0.02, d.cab0 + 0.04, g0 - 0.02)
	if (d.rakeR > 0.05) pillar(b, 'paint', px, y0, y1 + 0.02, d.cab1 - 0.04, g1 + 0.02, d.cPillar || 0.2)
	else b.slab('Rear pillar', 'paint', 0.2, y0, y1, d.cab1 - 0.2, d.cab1 + 0.02, { x: px, m: true })
	for (let i = 1; i < d.doors; i++) {
		const z = g0 + (g1 - g0) * (i / d.doors)
		b.slab('Door pillar', 'paint', 0.16, y0, y1, z - 0.09, z + 0.09, { x: px, m: true })
	}
	b.slab('Mirror', 'paint', 0.34, d.belt + 0.14, d.belt + 0.38, g0 - 0.55, g0 - 0.25, { x: gw / 2 + 0.24, m: true })

	// Door seams and handles
	const seamZ = [d.cab0 + 0.35, (g0 + g1) / 2, d.cab1 - 0.45]
	for (const z of d.doors >= 2 ? seamZ : [seamZ[0], seamZ[2]]) {
		b.slab('Door seam', 'dark', 0.03, d.sill + 0.12, d.belt - 0.04, z - 0.02, z + 0.02, { x: side + 0.006, m: true })
	}
	b.slab('Door handle', 'chrome', 0.06, d.belt - 0.26, d.belt - 0.17, (g0 + g1) / 2 - 0.62, (g0 + g1) / 2 - 0.22, { x: side + 0.02, m: true })
	b.slab('Sill', 'dark', 0.1, d.sill - 0.08, d.sill + 0.1, body0 + 0.3, body1 - 0.3, { x: side - 0.02, m: true })

	// Wheels
	const axF = d.axF === null ? zf + 1.5 : d.axF, axR = d.axR === null ? zr - 1.55 : d.axR
	const face = side + 0.17
	axle(b, { r: d.r, t: d.tire, z: axF, face, fender: d.fender && { y0: d.sill }, rim: d.rim })
	axle(b, { r: d.rRear || d.r, t: d.tireRear || d.tire, z: axR, face, fender: d.fender && { y0: d.sill }, rim: d.rim })

	// Face and tail
	const lampY = mid + 0.14
	if (d.lamps !== 'none') headlamps(b, d.lamps, side - 0.78, lampY, zf + (d.nose === 'chamfer' ? 0.42 : 0.02), d.lampOpts)
	if (d.grille !== false) {
		const gz = zf + (d.nose === 'chamfer' ? 0.5 : 0.03)
		b.slab('Grille', 'dark', d.w * 0.34, lampY - 0.17, lampY + 0.17, gz - 0.07, gz + 0.1)
		if (d.grilleBar !== false) b.slab('Grille bar', 'chrome', d.w * 0.36, lampY - 0.03, lampY + 0.03, gz - 0.1, gz)
	}
	if (d.bumper !== 'none') {
		b.slab('Front bumper', d.bumper, d.w + 0.08, d.sill - 0.06, d.sill + 0.2, zf - 0.1, zf + 0.42)
		b.slab('Rear bumper', d.bumper, d.w + 0.08, d.sill - 0.06, d.sill + 0.2, zr - 0.42, zr + 0.1)
	}
	if (d.tailLamps !== false) tailLamps(b, side - 0.72, lampY, zr - (d.tail === 'chamfer' ? 0.03 : 0.0), d.tailW, d.tailH)
	b.slab('Number plate', 'white', 1.0, d.sill + 0.26, d.sill + 0.56, zr - 0.02, zr + 0.06)
	b.tube('Exhaust', 'chrome', 0.4, 0.2, [side - 1.15, d.sill - 0.02, zr - 0.05], 'z')
	b.d = d
	b.zf = zf; b.zr = zr; b.g0 = g0; b.g1 = g1; b.gw = gw; b.side = side; b.mid = mid
	return b
}

function taxi() {
	const b = sedan({ w: 5, l: 8.7 })
	const d = b.d
	b.slab('Taxi sign', 'light', 1.7, d.top + 0.13, d.top + 0.58, 0.25, 0.85)
	b.slab('Taxi sign base', 'dark', 1.9, d.top + 0.1, d.top + 0.2, 0.15, 0.95)
	// Checker band along both sides
	const n = 10, z0 = b.zf + 1.0, step = (b.zr - 1.0 - z0) / n
	for (let i = 0; i < n; i++) {
		b.slab('Checker', i % 2 === 0 ? 'accent' : 'white', 0.04, d.belt - 0.38, d.belt - 0.1,
			z0 + i * step, z0 + (i + 1) * step, { x: b.side + 0.012, m: true })
	}
	return b
}

function hatch() {
	const b = sedan({
		w: 4.6, l: 6.7, r: 0.76, belt: 0.62, hood: 0.18, trunk: 0, cab0: -1.55, cab1: 3.05, top: 1.98,
		rakeF: 1.0, rakeR: 0.42, inset: 0.3, doors: 2, tail: 'round', axF: -6.7 / 2 + 1.3, axR: 6.7 / 2 - 1.3,
	})
	const d = b.d
	b.slab('Roof spoiler', 'paint', b.gw, d.top + 0.02, d.top + 0.13, b.g1, b.g1 + 0.5)
	b.slab('Side stripe', 'accent', 0.04, d.sill + 0.34, d.sill + 0.5, b.zf + 0.9, b.zr - 0.9, { x: b.side + 0.012, m: true })
	return b
}

function wagon() {
	const b = sedan({
		w: 5.1, l: 9.3, cab0: -1.5, cab1: 4.2, top: 1.86, rakeF: 1.15, rakeR: 0.5, doors: 3, trunk: 0,
		roofRole: 'accent', tail: 'round',
	})
	const d = b.d
	// Wood-style side panel, roof rack and a surfboard
	b.slab('Side panel', 'accent', 0.04, d.sill + 0.3, d.belt - 0.14, b.zf + 2.6, b.zr - 0.75, { x: b.side + 0.012, m: true })
	for (const z of [b.g0 + 0.5, b.g1 - 0.4]) {
		b.slab('Rack bar', 'chrome', b.gw + 0.2, d.top + 0.24, d.top + 0.33, z - 0.07, z + 0.07)
		b.slab('Rack foot', 'chrome', 0.1, d.top + 0.1, d.top + 0.26, z - 0.07, z + 0.07, { x: b.gw / 2 - 0.1, m: true })
	}
	const by = d.top + 0.33
	b.slab('Surfboard', 'white', 1.25, by, by + 0.16, b.g0 - 0.5, b.g1 + 0.35, { x: -0.55 })
	b.tube('Surfboard nose', 'white', 0.16, 1.25, [-0.55, by + 0.08, b.g0 - 0.5], 'y')
	b.tube('Surfboard tail', 'white', 0.16, 1.25, [-0.55, by + 0.08, b.g1 + 0.35], 'y')
	b.slab('Surfboard stripe', 'paint', 0.3, by + 0.13, by + 0.175, b.g0 - 0.6, b.g1 + 0.45, { x: -0.55 })
	b.ramp('Surfboard fin', 'paint', 0.1, by + 0.16, by + 0.6, b.g1 - 0.35, b.g1 + 0.3, 'F', { x: -0.55 })
	b.slab('Second board', 'accent', 0.9, by, by + 0.14, b.g0 + 0.1, b.g1 + 0.1, { x: 0.8 })
	b.tube('Second board nose', 'accent', 0.14, 0.9, [0.8, by + 0.07, b.g0 + 0.1], 'y')
	b.tube('Second board tail', 'accent', 0.14, 0.9, [0.8, by + 0.07, b.g1 + 0.1], 'y')
	return b
}

function muscle(o = {}) {
	const b = sedan({
		w: 5.5, l: 9.1, r: 0.82, rRear: 0.92, tireRear: 0.9, belt: 0.58, hood: 0.22, trunk: 0.2,
		cab0: -0.55, cab1: 3.5, top: 1.56, rakeF: 1.25, rakeR: 2.0, inset: 0.46, nose: 'flat', tail: 'flat',
		lamps: 'round', bumper: 'chrome', cPillar: 0.3, axF: -9.1 / 2 + 1.55, axR: 9.1 / 2 - 1.75, grilleBar: false,
	})
	const d = b.d
	// Racing stripes over bonnet, roof and boot
	for (const x of [0.42]) {
		b.slab('Stripe', 'accent', 0.5, d.belt + d.hood, d.belt + d.hood + 0.025, b.zf + 0.3, d.cab0 + 0.3, { x, m: true })
		b.slab('Stripe', 'accent', 0.5, d.top + 0.13, d.top + 0.155, b.g0 - 0.16, b.g1 + 0.16, { x, m: true })
		b.slab('Stripe', 'accent', 0.5, d.belt + d.trunk, d.belt + d.trunk + 0.025, d.cab1 - 0.3, b.zr - 0.3, { x, m: true })
	}
	if (o.blower) {
		// Supercharger through the bonnet
		const hy = d.belt + d.hood
		b.slab('Blower', 'chrome', 1.3, hy, hy + 0.55, -3.0, -1.5)
		b.tube('Blower drum', 'chrome', 1.3, 0.62, [0, hy + 0.5, -2.25])
		b.slab('Scoop', 'dark', 1.1, hy + 0.75, hy + 1.1, -2.9, -1.7)
		b.ramp('Scoop mouth', 'accent', 1.1, hy + 0.75, hy + 1.1, -3.2, -2.9, 'F')
		for (const z of [-3.4, -2.9, -2.4, -1.9]) {
			b.tube('Header', 'chrome', 0.9, 0.2, [b.side - 0.1, d.sill + 0.5, z], 'x', { m: true, rot: [0, 0, -25] })
		}
	} else {
		const hy = d.belt + d.hood
		b.slab('Bonnet scoop', 'dark', 1.2, hy, hy + 0.2, -2.8, -1.6)
		b.ramp('Bonnet scoop front', 'dark', 1.2, hy, hy + 0.2, -3.2, -2.8, 'F')
	}
	b.slab('Spoiler', 'paint', d.w - 0.3, d.belt + d.trunk + 0.3, d.belt + d.trunk + 0.4, b.zr - 0.75, b.zr - 0.15)
	b.slab('Spoiler leg', 'paint', 0.14, d.belt + d.trunk, d.belt + d.trunk + 0.3, b.zr - 0.6, b.zr - 0.3, { x: b.side - 0.6, m: true })
	b.tube('Side pipe', 'chrome', 2.6, 0.24, [b.side + 0.1, d.sill - 0.02, 0.9], 'z', { m: true })
	b.slab('Tail panel', 'dark', d.w - 0.5, b.mid - 0.08, b.mid + 0.36, b.zr - 0.02, b.zr + 0.03)
	return b
}

function coupe() {
	const b = sedan({
		w: 5.4, l: 8.8, r: 0.8, rRear: 0.86, tireRear: 0.85, sill: -0.56, belt: 0.5, hood: 0.16, trunk: 0.2,
		cab0: -1.0, cab1: 3.0, top: 1.4, rakeF: 1.5, rakeR: 1.7, inset: 0.5, nose: 'chamfer', tail: 'chamfer',
		lamps: 'rect', bumper: 'none', grille: false, lampOpts: { w: 1.1, h: 0.16 }, tailW: 1.5, tailH: 0.14,
	})
	const d = b.d
	b.slab('Splitter', 'dark', d.w + 0.1, d.sill - 0.1, d.sill - 0.02, b.zf - 0.18, b.zf + 0.6)
	b.slab('Intake', 'dark', d.w * 0.5, d.sill + 0.14, d.sill + 0.4, b.zf + 0.06, b.zf + 0.3)
	b.slab('Bonnet stripe', 'accent', 0.34, d.belt + d.hood, d.belt + d.hood + 0.025, b.zf + 1.0, d.cab0 + 0.3, { x: 0.36, m: true })
	b.slab('Roof stripe', 'accent', 0.34, d.top + 0.13, d.top + 0.155, b.g0 - 0.16, b.g1 + 0.16, { x: 0.36, m: true })
	// Side intake ahead of the rear wheel
	b.ramp('Side intake', 'dark', 0.06, d.sill + 0.3, d.belt - 0.12, 0.7, 1.5, 'R', { x: b.side + 0.02, m: true })
	// Rear wing on two struts
	const wy = d.belt + d.trunk + 0.62
	b.slab('Wing', 'accent', d.w + 0.1, wy, wy + 0.1, b.zr - 0.95, b.zr - 0.2)
	b.slab('Wing end plate', 'dark', 0.08, wy - 0.16, wy + 0.24, b.zr - 1.0, b.zr - 0.15, { x: d.w / 2 + 0.02, m: true })
	b.slab('Wing strut', 'dark', 0.12, d.belt + d.trunk, wy, b.zr - 0.72, b.zr - 0.45, { x: b.side - 1.1, m: true })
	b.slab('Diffuser', 'dark', d.w - 1.0, d.sill - 0.06, d.sill + 0.2, b.zr - 0.5, b.zr + 0.04)
	b.tube('Exhaust', 'chrome', 0.4, 0.26, [0.3, d.sill + 0.08, b.zr], 'z', { m: true })
	return b
}

function limo() {
	const b = sedan({
		w: 5.2, l: 11.4, cab0: -2.4, cab1: 4.3, top: 1.74, rakeF: 1.1, rakeR: 0.8, doors: 4, hood: 0.2, trunk: 0.18,
		nose: 'flat', tail: 'flat', lamps: 'rect', lampOpts: { w: 1.0, h: 0.3 }, axF: -11.4 / 2 + 1.6, axR: 11.4 / 2 - 1.7,
	})
	const d = b.d
	b.slab('Chrome line', 'chrome', 0.04, d.belt - 0.12, d.belt - 0.05, b.zf + 0.5, b.zr - 0.5, { x: b.side + 0.012, m: true })
	b.slab('Coach stripe', 'accent', 0.04, d.sill + 0.28, d.sill + 0.4, b.zf + 0.5, b.zr - 0.5, { x: b.side + 0.012, m: true })
	// Blacked-out rear compartment: a solid panel over the back half of the side glass
	b.slab('Privacy panel', 'paint', 0.05, d.belt + 0.55, d.top - 0.05, 1.9, b.g1 - 0.1, { x: b.gw / 2 + 0.02, m: true })
	b.slab('Tall grille', 'chrome', 1.7, d.sill + 0.3, d.belt + 0.08, b.zf + 0.04, b.zf + 0.2)
	b.slab('Bonnet ornament', 'chrome', 0.1, d.belt + d.hood, d.belt + d.hood + 0.32, b.zf + 0.25, b.zf + 0.35)
	b.bar('Aerial', 'chrome', [1.2, d.belt + d.trunk, b.zr - 0.9], [1.2, d.belt + d.trunk + 1.5, b.zr - 0.3], 0.06)
	b.slab('Sunroof', 'glass', 1.6, d.top + 0.125, d.top + 0.15, 0.2, 1.6)
	return b
}

function derby() {
	const b = sedan({ w: 5.1, l: 8.5, bumper: 'none', hoodRole: 'accent', lamps: 'none', grille: false, top: 1.7 })
	const d = b.d
	// Race number on a white roundel, mismatched bonnet, roll hoop, push bar and a roof number board
	b.tube('Roundel', 'white', 0.05, 1.15, [b.side + 0.02, b.mid + 0.05, 0.55], 'x', { m: true })
	b.slab('Number', 'dark', 0.03, b.mid - 0.3, b.mid + 0.4, 0.42, 0.68, { x: b.side + 0.05, m: true })
	b.slab('Roof board', 'white', 0.14, d.top + 0.13, d.top + 0.9, b.g0 + 0.3, b.g1 - 0.3)
	b.slab('Board number', 'dark', 0.17, d.top + 0.3, d.top + 0.75, (b.g0 + b.g1) / 2 - 0.12, (b.g0 + b.g1) / 2 + 0.12)
	b.tube('Push bar', 'dark', d.w - 0.6, 0.26, [0, b.mid + 0.1, b.zf - 0.25])
	b.tube('Push bar low', 'dark', d.w - 0.6, 0.26, [0, d.sill, b.zf - 0.25])
	b.slab('Push bar post', 'dark', 0.22, d.sill, b.mid + 0.1, b.zf - 0.36, b.zf - 0.14, { x: b.side - 1.0, m: true })
	b.slab('Patch', 'chrome', 0.04, d.sill + 0.25, d.sill + 0.7, -2.6, -1.9, { x: -(b.side + 0.012) })
	b.slab('Patch', 'chrome', 0.04, d.sill + 0.4, d.sill + 0.85, 2.3, 3.1, { x: b.side + 0.012 })
	b.slab('Boot strap', 'dark', 0.22, d.belt + d.trunk, d.belt + d.trunk + 0.03, d.cab1 - 0.2, b.zr - 0.3, { x: 0.9, m: true })
	b.tube('Headlamp', 'light', 0.1, 0.44, [-(b.side - 0.78), b.mid + 0.14, b.zf + 0.0], 'z')
	b.slab('Missing lamp', 'dark', 0.5, b.mid - 0.08, b.mid + 0.36, b.zf - 0.02, b.zf + 0.1, { x: b.side - 0.78 })
	return b
}

// ───────────────────────────────────── vans and buses ─────────────────────────────────────
// One-box body: short sloped nose, tall sides, a cab with glass and a load box behind it.
function van(p) {
	const d = Object.assign({
		w: 5.5, l: 9, r: 0.8, sill: -0.5, belt: 0.75, top: 3.0, nose: 1.2, rake: 1.0, cabLen: 1.9, inset: 0.08,
		boxRole: 'paint', axF: null, axR: null, windows: 0,
	}, p)
	const b = new Body(d.w, d.l)
	const zf = -d.l / 2, zr = d.l / 2, side = d.w / 2, mid = (d.sill + d.belt) / 2
	b.slab('Lower body', 'paint', d.w, d.sill, d.belt, zf + 0.3, zr - 0.1)
	b.tube('Nose', 'paint', d.w, d.belt - d.sill, [0, mid, zf + (d.belt - d.sill) / 2])
	b.slab('Bonnet', 'paint', d.w - 0.1, d.belt, d.belt + 0.14, zf + 0.35, zf + d.nose + 0.2)
	const c0 = zf + d.nose, c1 = c0 + d.rake, c2 = c1 + d.cabLen
	const gw = d.w - d.inset * 2
	b.ramp('Windscreen', 'glass', gw - 0.2, d.belt, d.top, c0, c1, 'F')
	pillar(b, 'paint', gw / 2 - 0.02, d.belt, d.top, c0 + 0.04, c1)
	b.slab('Cab glass', 'glass', gw, d.belt + 0.25, d.top - 0.25, c1, c2)
	b.slab('Cab door', 'paint', d.w, d.belt, d.belt + 0.25, c1 - 0.05, c2)
	b.slab('Cab header', 'paint', d.w, d.top - 0.25, d.top, c1 - 0.05, c2)
	b.slab('Box', d.boxRole, d.w, d.belt, d.top, c2, zr - 0.1)
	b.slab('Roof', 'paint', d.w - 0.3, d.top, d.top + 0.1, c1 + 0.1, zr - 0.3)
	b.slab('Mirror', 'dark', 0.3, d.belt + 0.5, d.belt + 1.1, c1 + 0.1, c1 + 0.3, { x: side + 0.25, m: true })
	b.slab('Mirror arm', 'dark', 0.3, d.belt + 0.75, d.belt + 0.83, c1 + 0.15, c1 + 0.25, { x: side + 0.05, m: true })
	b.slab('Door seam', 'dark', 0.03, d.sill + 0.12, d.top - 0.3, c2 - 0.02, c2 + 0.02, { x: side + 0.006, m: true })
	b.slab('Door handle', 'chrome', 0.06, d.belt - 0.2, d.belt - 0.1, c2 - 0.6, c2 - 0.2, { x: side + 0.02, m: true })
	// Side windows along the box (buses)
	if (d.windows > 0) {
		const w0 = c2 + 0.25, w1 = zr - 0.6, step = (w1 - w0) / d.windows
		for (let i = 0; i < d.windows; i++) {
			b.slab('Window', 'glass', 0.05, d.belt + 0.45, d.top - 0.35, w0 + i * step + 0.1, w0 + (i + 1) * step - 0.1, { x: side + 0.012, m: true })
		}
	}
	const axF = d.axF === null ? zf + 1.6 : d.axF, axR = d.axR === null ? zr - 1.9 : d.axR
	const face = side + 0.12
	axle(b, { r: d.r, z: axF, face, fender: { y0: d.sill }, fenderRise: 0.12 })
	axle(b, { r: d.r, z: axR, face, fender: { y0: d.sill }, fenderRise: 0.12 })
	headlamps(b, d.lamps || 'round', side - 0.75, mid + 0.12, zf + 0.02)
	b.slab('Grille', 'dark', d.w * 0.36, mid - 0.05, mid + 0.29, zf - 0.04, zf + 0.13)
	b.slab('Front bumper', d.bumper || 'dark', d.w + 0.08, d.sill - 0.06, d.sill + 0.22, zf - 0.1, zf + 0.42)
	b.slab('Rear bumper', d.bumper || 'dark', d.w + 0.08, d.sill - 0.06, d.sill + 0.22, zr - 0.4, zr + 0.06)
	b.slab('Tail light', 'tail', 0.3, mid - 0.1, mid + 0.75, zr - 0.12, zr - 0.06, { x: side - 0.25, m: true })
	b.slab('Number plate', 'white', 1.0, d.sill + 0.28, d.sill + 0.58, zr - 0.12, zr - 0.07)
	b.d = d
	b.zf = zf; b.zr = zr; b.side = side; b.mid = mid; b.c1 = c1; b.c2 = c2
	return b
}

function parcelVan() {
	const b = van({})
	const d = b.d
	b.slab('Stripe', 'accent', 0.04, d.belt + 0.95, d.belt + 1.45, b.c2 + 0.3, b.zr - 0.4, { x: b.side + 0.012, m: true })
	b.ramp('Stripe arrow', 'accent', 0.04, d.belt + 0.95, d.belt + 1.45, b.c2 - 0.3, b.c2 + 0.3, 'F', { x: b.side + 0.012, m: true })
	b.slab('Parcel mark', 'white', 0.05, d.belt + 1.05, d.belt + 1.35, b.zr - 2.2, b.zr - 1.5, { x: b.side + 0.02, m: true })
	b.slab('Rear door', 'dark', 0.04, d.belt + 0.1, d.top - 0.15, b.zr - 0.11, b.zr - 0.06, { x: 0 })
	b.slab('Rear door left', 'paint', d.w / 2 - 0.3, d.belt + 0.15, d.top - 0.2, b.zr - 0.1, b.zr - 0.04, { x: d.w / 4, m: true })
	b.slab('Rear handle', 'chrome', 0.1, d.belt + 0.7, d.belt + 1.2, b.zr - 0.05, b.zr + 0.0, { x: 0.25, m: true })
	b.slab('Roof box', 'accent', d.w - 1.6, d.top + 0.1, d.top + 0.4, b.c2 + 0.5, b.zr - 1.2)
	return b
}

function iceCream() {
	const b = van({ w: 5.5, l: 8.8, top: 3.05, boxRole: 'white' })
	const d = b.d
	// Serving hatch with a striped awning on the right-hand side
	const hz0 = b.c2 + 0.7, hz1 = b.zr - 1.0, x = b.side
	b.slab('Serving hatch', 'glass', 0.05, d.belt + 0.75, d.top - 0.45, hz0, hz1, { x: x + 0.012 })
	b.slab('Counter', 'chrome', 0.5, d.belt + 0.65, d.belt + 0.75, hz0 - 0.1, hz1 + 0.1, { x: x + 0.2 })
	const n = 6, step = (hz1 - hz0 + 0.4) / n
	for (let i = 0; i < n; i++) {
		b.add('Awning', 'Wedge', i % 2 === 0 ? 'accent' : 'white', [x + 0.5, d.top - 0.28, hz0 - 0.2 + (i + 0.5) * step],
			[step, 0.34, 1.0], [0, -90, 0])
	}
	b.slab('Side stripe', 'accent', 0.04, d.belt + 0.1, d.belt + 0.4, b.c2 + 0.2, b.zr - 0.3, { x: -(b.side + 0.012) })
	b.slab('Lower stripe', 'accent', 0.04, d.sill + 0.3, d.sill + 0.5, b.zf + 0.9, b.zr - 0.4, { x: b.side + 0.012, m: true })
	// Giant cone on the roof
	const cz = b.c2 + 1.3, top = d.top + 0.1
	const cone = [[0.45, 0.3], [0.7, 0.28], [0.95, 0.26], [1.15, 0.22]]
	let y = top
	for (const [dia, hgt] of cone) {
		b.tube('Cone', 'cone', hgt, dia, [0, y + hgt / 2, cz], 'y')
		y += hgt
	}
	b.ball('Scoop', 'paint', 1.35, [0, y + 0.4, cz])
	b.ball('Scoop', 'accent', 1.05, [0.2, y + 1.15, cz - 0.1])
	b.ball('Cherry', 'red', 0.4, [0.25, y + 1.75, cz - 0.1])
	// Loudspeaker and a row of sprinkles
	b.tube('Speaker', 'chrome', 0.6, 0.7, [0, d.top + 0.45, b.c1 + 0.6], 'z')
	b.tube('Speaker mouth', 'dark', 0.06, 0.56, [0, d.top + 0.45, b.c1 + 0.28], 'z')
	const colours = ['accent', 'paint', 'light', 'red']
	for (let i = 0; i < 7; i++) {
		b.slab('Sprinkle', colours[i % 4], 0.04, d.belt + 1.5 + (i % 3) * 0.25, d.belt + 1.62 + (i % 3) * 0.25,
			b.c2 + 0.4 + i * 0.62, b.c2 + 0.75 + i * 0.62, { x: -(b.side + 0.012), rot: [i % 2 === 0 ? 25 : -30, 0, 0] })
	}
	return b
}

function bus() {
	const b = van({ w: 5.6, l: 10.6, top: 3.15, nose: 1.7, rake: 0.5, cabLen: 1.5, windows: 5, bumper: 'dark', axR: 10.6 / 2 - 2.4 })
	const d = b.d
	for (const y of [d.belt - 0.2, d.belt + 0.2]) {
		b.slab('Rub rail', 'dark', 0.04, y, y + 0.09, b.c1, b.zr - 0.2, { x: b.side + 0.014, m: true })
	}
	b.slab('Roof cap', 'white', d.w - 0.8, d.top + 0.1, d.top + 0.2, b.c2, b.zr - 0.8)
	for (const x of [1.0, 1.8]) {
		b.slab('Warning light', x === 1.0 ? 'amber' : 'red', 0.5, d.top - 0.22, d.top - 0.02, b.c1 - 0.07, b.c1 + 0.02, { x, m: true })
		b.slab('Rear warning light', x === 1.0 ? 'amber' : 'red', 0.5, d.top - 0.3, d.top - 0.08, b.zr - 0.12, b.zr - 0.05, { x, m: true })
	}
	b.slab('Sign board', 'dark', 2.6, d.top - 0.24, d.top - 0.02, b.c1 - 0.075, b.c1 + 0.02)
	// Fold-out stop sign on the left
	b.tube('Stop sign', 'red', 0.06, 0.9, [-(b.side + 0.05), d.belt + 0.85, b.c2 + 0.9], 'x')
	b.tube('Stop sign rim', 'white', 0.04, 1.02, [-(b.side + 0.03), d.belt + 0.85, b.c2 + 0.9], 'x')
	b.slab('Stop sign bar', 'white', 0.04, d.belt + 0.8, d.belt + 0.9, b.c2 + 0.65, b.c2 + 1.15, { x: -(b.side + 0.085) })
	b.slab('Rear door', 'paint', 2.0, d.belt + 0.1, d.top - 0.45, b.zr - 0.11, b.zr - 0.04)
	b.slab('Rear window', 'glass', 1.5, d.belt + 1.0, d.top - 0.6, b.zr - 0.1, b.zr - 0.02)
	b.slab('Bonnet block', 'paint', d.w - 0.5, d.belt, d.belt + 0.5, b.zf + 0.4, b.zf + 1.75)
	b.ramp('Bonnet slope', 'paint', d.w - 0.5, d.belt + 0.14, d.belt + 0.5, b.zf + 0.05, b.zf + 0.4, 'F')
	return b
}

// Big rig tractor unit: long bonnet, upright cab, sleeper, twin stacks, twin rear axles.
function rig() {
	const w = 5.8, l = 10.2
	const b = new Body(w, l)
	const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.3, belt = 1.0, top = 3.1
	b.slab('Frame', 'dark', w - 1.6, sill - 0.2, sill + 0.25, zf + 0.6, zr - 0.1)
	// Bonnet narrows toward the grille
	b.slab('Bonnet', 'paint', w - 1.7, sill, belt + 0.55, zf + 0.45, zf + 3.2)
	b.slab('Bonnet crown', 'paint', w - 2.6, belt + 0.55, belt + 0.7, zf + 0.6, zf + 3.2)
	b.slab('Grille', 'chrome', w - 2.1, sill + 0.1, belt + 0.7, zf + 0.3, zf + 0.5)
	for (let i = 0; i < 5; i++) {
		b.slab('Grille slat', 'dark', w - 2.4, sill + 0.25 + i * 0.3, sill + 0.4 + i * 0.3, zf + 0.27, zf + 0.33)
	}
	b.slab('Front bumper', 'chrome', w + 0.2, sill - 0.45, sill + 0.15, zf - 0.05, zf + 0.5)
	headlamps(b, 'round', side - 0.6, sill + 0.55, zf + 0.42, { d: 0.5 })
	// Front fenders over the steer wheels
	const rF = 0.95, axF = zf + 1.75
	b.slab('Front fender', 'paint', 1.05, GROUND + rF * 2 + 0.05, GROUND + rF * 2 + 0.3, axF - 1.2, axF + 1.2, { x: side - 0.45, m: true })
	b.ramp('Front fender nose', 'paint', 1.05, GROUND + rF * 2 - 0.35, GROUND + rF * 2 + 0.3, axF - 1.55, axF - 1.2, 'F', { x: side - 0.45, m: true })
	axle(b, { r: rF, t: 0.8, z: axF, face: side + 0.05, rim: 'chrome', axle: true })
	// Cab and sleeper
	const c0 = zf + 3.1, c1 = c0 + 0.5, c2 = c1 + 1.6, s1 = c2 + 1.7
	b.slab('Cab base', 'paint', w, sill, belt + 0.55, c0, s1)
	b.ramp('Windscreen', 'glass', w - 0.5, belt + 0.55, top - 0.25, c0, c1, 'F')
	pillar(b, 'paint', w / 2 - 0.2, belt + 0.55, top - 0.25, c0 + 0.03, c1, 0.2)
	b.slab('Cab glass', 'glass', w - 0.14, belt + 0.55, top - 0.25, c1, c2)
	b.slab('Cab rear', 'paint', w, belt + 0.55, top - 0.25, c2 - 0.5, c2)
	b.slab('Cab roof', 'paint', w, top - 0.25, top, c1 - 0.1, c2)
	b.ramp('Visor', 'accent', w - 0.2, top - 0.32, top - 0.1, c0 - 0.25, c1 + 0.1, 'F')
	b.slab('Sleeper', 'paint', w, belt + 0.55, top + 0.35, c2, s1)
	b.ramp('Roof fairing', 'paint', w - 0.2, top, top + 0.35, c1 + 0.3, c2, 'F')
	b.slab('Sleeper stripe', 'accent', 0.04, belt + 0.9, belt + 1.25, c2 + 0.1, s1 - 0.1, { x: side + 0.012, m: true })
	b.slab('Sleeper window', 'glass', 0.05, belt + 1.5, belt + 2.0, c2 + 0.45, s1 - 0.45, { x: side + 0.014, m: true })
	b.slab('Step', 'chrome', 0.5, sill - 0.3, sill - 0.05, c1 - 0.1, c2 + 0.4, { x: side + 0.05, m: true })
	b.slab('Mirror', 'chrome', 0.14, belt + 0.9, belt + 1.9, c0 + 0.3, c0 + 0.5, { x: side + 0.5, m: true })
	b.slab('Mirror arm', 'chrome', 0.5, belt + 1.35, belt + 1.43, c0 + 0.35, c0 + 0.45, { x: side + 0.25, m: true })
	for (const x of [-1.5, -0.75, 0, 0.75, 1.5]) b.slab('Marker light', 'amber', 0.3, top, top + 0.12, c1 - 0.05, c1 + 0.15, { x })
	// Air horns and exhaust stacks
	b.tube('Air horn', 'chrome', 1.3, 0.3, [0.8, top + 0.2, c1 + 0.75], 'z', { m: true })
	b.tube('Air horn bell', 'chrome', 0.3, 0.52, [0.8, top + 0.2, c1 + 0.1], 'z', { m: true })
	b.tube('Stack', 'chrome', 3.4, 0.42, [side - 0.1, sill + 2.1, s1 + 0.3], 'y', { m: true })
	b.tube('Stack guard', 'dark', 1.2, 0.56, [side - 0.1, sill + 1.9, s1 + 0.3], 'y', { m: true })
	// Chassis behind the cab: tanks, fifth wheel, twin axles with mudguards
	b.tube('Fuel tank', 'chrome', 1.9, 0.95, [side - 0.5, sill - 0.05, s1 + 1.45], 'z', { m: true })
	const rR = 0.95
	for (const z of [zr - 2.35, zr - 1.0]) {
		axle(b, { r: rR, t: 1.3, z, face: side + 0.05, rim: 'chrome', axle: true })
	}
	b.slab('Mudguard', 'paint', 1.4, GROUND + rR * 2 + 0.08, GROUND + rR * 2 + 0.2, zr - 3.45, zr + 0.1, { x: side - 0.62, m: true })
	b.slab('Mud flap', 'dark', 1.3, GROUND + 0.35, GROUND + rR * 2 + 0.1, zr + 0.02, zr + 0.1, { x: side - 0.62, m: true })
	b.tube('Fifth wheel', 'dark', 0.2, 2.2, [0, sill + 0.4, zr - 1.7], 'y')
	b.slab('Fifth wheel ramp', 'dark', 1.4, sill + 0.25, sill + 0.5, zr - 1.2, zr - 0.3)
	b.slab('Tail light', 'tail', 0.5, sill - 0.15, sill + 0.15, zr - 0.05, zr + 0.05, { x: 0.9, m: true })
	b.slab('Number plate', 'white', 1.0, sill - 0.15, sill + 0.15, zr - 0.05, zr + 0.03)
	return b
}

// ───────────────────────────────────── trucks and 4x4s ─────────────────────────────────────
// Cab plus load bed (or a tall estate body with wagon = true). lift raises the body on its suspension.
function truck(p) {
	const d = Object.assign({
		w: 5.7, l: 9.2, r: 0.9, tire: 0.85, lift: 0, belt: 0.72, hood: 0.3, top: 2.0, cab0: -1.5, cabLen: 2.5,
		rakeF: 0.8, rakeR: 0.25, inset: 0.3, wagon: false, bumper: 'chrome', lamps: 'rect', axF: null, axR: null,
	}, p)
	const b = new Body(d.w, d.l)
	const zf = -d.l / 2, zr = d.l / 2, side = d.w / 2
	const sill = -0.45 + d.lift, belt = d.belt + d.lift, top = d.top + d.lift, mid = (sill + belt) / 2
	b.slab('Lower body', 'paint', d.w, sill, belt, zf + 0.15, zr - 0.12)
	b.ramp('Nose under', 'dark', d.w, sill - 0.12, sill + 0.25, zf + 0.15, zf + 0.9, 'FU')
	b.slab('Bonnet', 'paint', d.w - 0.16, belt, belt + d.hood, zf + 0.5, d.cab0 + 0.25)
	b.ramp('Bonnet front', 'paint', d.w - 0.16, belt, belt + d.hood, zf + 0.15, zf + 0.5, 'F')
	const gw = d.w - d.inset * 2
	const c1 = d.cab0 + d.rakeF, cabEnd = d.wagon ? zr - 0.35 : d.cab0 + d.cabLen
	const c2 = cabEnd - d.rakeR
	b.ramp('Windscreen', 'glass', gw, belt, top, d.cab0, c1, 'F')
	b.slab('Side glass', 'glass', gw, belt, top, c1, c2)
	if (d.rakeR > 0.05) b.ramp('Rear window', 'glass', gw, belt, top, c2, cabEnd, 'R')
	b.slab('Roof', d.roofRole || 'paint', gw + 0.1, top - 0.03, top + 0.14, c1 - 0.14, c2 + 0.14)
	const px = gw / 2 - 0.03
	pillar(b, 'paint', px, belt, top + 0.02, d.cab0 + 0.04, c1 - 0.02, 0.19)
	b.slab('Rear pillar', 'paint', 0.24, belt, top, c2 - 0.12, cabEnd + 0.02, { x: px, m: true })
	const doorPillars = d.wagon ? [0.36, 0.7] : [0.6]
	for (const f of doorPillars) {
		const z = c1 + (c2 - c1) * f
		b.slab('Door pillar', 'paint', 0.18, belt, top, z - 0.1, z + 0.1, { x: px, m: true })
	}
	b.slab('Mirror', 'dark', 0.34, belt + 0.2, belt + 0.55, c1 - 0.55, c1 - 0.3, { x: gw / 2 + 0.28, m: true })
	b.slab('Door seam', 'dark', 0.03, sill + 0.12, belt - 0.04, d.cab0 + 0.3, d.cab0 + 0.34, { x: side + 0.006, m: true })
	b.slab('Door seam', 'dark', 0.03, sill + 0.12, belt - 0.04, c1 + (c2 - c1) * 0.6, c1 + (c2 - c1) * 0.6 + 0.04, { x: side + 0.006, m: true })
	b.slab('Door handle', 'chrome', 0.06, belt - 0.24, belt - 0.14, c1 + 0.5, c1 + 0.9, { x: side + 0.02, m: true })
	if (!d.wagon) {
		// Open load bed: side walls, tailgate and a dark liner
		const b0 = cabEnd + 0.05, wallTop = belt + 0.5
		b.slab('Bed wall', 'paint', 0.3, belt, wallTop, b0, zr - 0.12, { x: side - 0.15, m: true })
		b.slab('Tailgate', 'paint', d.w - 0.6, belt, wallTop, zr - 0.4, zr - 0.12)
		b.slab('Bed front', 'paint', d.w - 0.6, belt, wallTop + 0.1, b0, b0 + 0.25)
		b.slab('Bed liner', 'dark', d.w - 0.6, belt, belt + 0.06, b0 + 0.25, zr - 0.4)
		b.slab('Bed rail', 'dark', 0.34, wallTop, wallTop + 0.06, b0, zr - 0.12, { x: side - 0.15, m: true })
		b.b0 = b0; b.wallTop = wallTop
	}
	const axF = d.axF === null ? zf + 1.65 : d.axF, axR = d.axR === null ? zr - 1.9 : d.axR
	const face = side + (d.lift > 0.3 ? 0.75 : 0.2)
	const fender = d.lift > 0.3 ? false : { y0: sill }
	axle(b, { r: d.r, t: d.tire, z: axF, face, fender, rim: d.rim, axle: d.lift > 0.3 })
	axle(b, { r: d.r, t: d.tire, z: axR, face, fender, rim: d.rim, axle: d.lift > 0.3 })
	headlamps(b, d.lamps, side - 0.75, mid + 0.18, zf + 0.15, { w: 0.9, h: 0.34 })
	b.slab('Grille', 'dark', d.w * 0.42, mid - 0.12, mid + 0.36, zf + 0.06, zf + 0.22)
	for (const y of [mid, mid + 0.2]) b.slab('Grille bar', 'chrome', d.w * 0.42, y - 0.03, y + 0.03, zf + 0.03, zf + 0.12)
	b.slab('Front bumper', d.bumper, d.w + 0.12, sill - 0.12, sill + 0.2, zf - 0.12, zf + 0.42)
	b.slab('Rear bumper', d.bumper, d.w + 0.12, sill - 0.12, sill + 0.2, zr - 0.4, zr + 0.12)
	b.slab('Tail light', 'tail', 0.28, mid - 0.2, mid + 0.4, zr - 0.14, zr - 0.07, { x: side - 0.2, m: true })
	b.slab('Number plate', 'white', 1.0, sill + 0.3, sill + 0.6, zr - 0.14, zr - 0.08)
	b.d = d
	b.zf = zf; b.zr = zr; b.side = side; b.mid = mid; b.sill = sill; b.belt = belt; b.top = top
	b.c1 = c1; b.c2 = c2; b.cabEnd = cabEnd; b.gw = gw; b.face = face; b.axF = axF; b.axR = axR
	return b
}

function pickup() {
	const b = truck({})
	b.slab('Side stripe', 'accent', 0.04, b.sill + 0.35, b.sill + 0.55, b.zf + 0.8, b.zr - 0.5, { x: b.side + 0.012, m: true })
	// Tool box and a couple of crates in the bed
	b.slab('Tool box', 'chrome', b.d.w - 0.8, b.belt + 0.06, b.wallTop + 0.15, b.b0 + 0.3, b.b0 + 1.0)
	b.slab('Crate', 'cone', 1.3, b.belt + 0.06, b.belt + 0.95, b.b0 + 1.4, b.b0 + 2.6, { x: -0.9 })
	b.slab('Crate', 'cone', 1.1, b.belt + 0.06, b.belt + 0.75, b.b0 + 1.6, b.b0 + 2.6, { x: 0.9, rot: [0, 12, 0] })
	b.tube('Exhaust', 'chrome', 0.4, 0.22, [b.side - 1.0, b.sill - 0.05, b.zr], 'z')
	return b
}

function offroad() {
	const b = truck({ w: 5.8, l: 8.4, r: 1.04, tire: 0.9, lift: 0.3, top: 2.15, cab0: -1.7, rakeF: 0.6, wagon: true, bumper: 'dark', lamps: 'round' })
	const d = b.d
	// Roof rack with a light bar, bull bar, snorkel and a spare on the tailgate
	b.slab('Roof rack', 'dark', b.gw - 0.1, b.top + 0.22, b.top + 0.3, b.c1 + 0.5, b.c2 - 0.2)
	for (const z of [b.c1 + 0.5, b.c2 - 0.2]) b.slab('Rack leg', 'dark', 0.1, b.top + 0.1, b.top + 0.25, z - 0.06, z + 0.06, { x: b.gw / 2 - 0.2, m: true })
	b.slab('Rack rail', 'accent', 0.1, b.top + 0.3, b.top + 0.42, b.c1 + 0.5, b.c2 - 0.2, { x: b.gw / 2 - 0.1, m: true })
	b.slab('Jerry can', 'red', 0.5, b.top + 0.3, b.top + 0.95, b.c2 - 1.3, b.c2 - 0.4, { x: 1.0 })
	b.slab('Kit bag', 'cone', 1.6, b.top + 0.3, b.top + 0.75, b.c2 - 2.6, b.c2 - 0.5, { x: -0.6 })
	b.slab('Light bar', 'dark', b.gw - 0.4, b.top + 0.14, b.top + 0.5, b.c1 - 0.05, b.c1 + 0.2)
	for (const x of [0.45, 1.35]) b.tube('Spot light', 'light', 0.08, 0.34, [x, b.top + 0.32, b.c1 - 0.07], 'z', { m: true })
	for (const y of [b.sill + 0.25, b.mid + 0.5]) b.tube('Bull bar', 'dark', d.w - 1.4, 0.2, [0, y, b.zf - 0.3])
	b.slab('Bull bar post', 'dark', 0.2, b.sill, b.mid + 0.55, b.zf - 0.4, b.zf - 0.2, { x: b.side - 1.3, m: true })
	b.tube('Snorkel', 'dark', 1.9, 0.26, [-(b.gw / 2 + 0.12), b.belt + 0.95, b.c1 - 0.25], 'y', { rot: [0, 0, 90] })
	b.slab('Snorkel head', 'dark', 0.36, b.top - 0.05, b.top + 0.3, b.c1 - 0.5, b.c1 - 0.1, { x: -(b.gw / 2 + 0.12) })
	b.tube('Spare', 'tire', 0.6, 1.9, [0, b.belt + 0.25, b.zr + 0.15], 'z')
	b.tube('Spare cover', 'accent', 0.1, 1.15, [0, b.belt + 0.25, b.zr + 0.47], 'z')
	b.slab('Flare', 'dark', 0.04, b.sill, b.sill + 0.2, b.zf + 0.4, b.zr - 0.3, { x: b.side + 0.014, m: true })
	return b
}

function monster() {
	const b = truck({ w: 5.6, l: 8.8, r: 1.55, tire: 1.35, lift: 1.25, top: 1.95, bumper: 'chrome', rim: 'chrome', axF: -8.8 / 2 + 1.7, axR: 8.8 / 2 - 1.9 })
	const d = b.d
	const hubY = GROUND + d.r
	// Exposed frame, links from the axles up to the body, and shocks
	b.slab('Frame rail', 'dark', 0.4, b.sill - 0.45, b.sill - 0.05, b.zf + 0.8, b.zr - 0.6, { x: 1.3, m: true })
	for (const z of [b.axF, b.axR]) {
		b.bar('Shock', 'accent', [1.6, hubY + 0.1, z - 0.3], [1.9, b.sill + 0.2, z - 0.9 * Math.sign(z)], 0.26, { m: true, round: true })
		b.bar('Link', 'chrome', [1.3, hubY, z], [1.3, b.sill - 0.25, z - 2.0 * Math.sign(z)], 0.18, { m: true, round: true })
		b.ball('Diff', 'chrome', 0.9, [0, hubY, z])
	}
	// Flames along the sides, roll bar with lights in the bed, tall exhausts
	for (let i = 0; i < 4; i++) {
		b.ramp('Flame', 'accent', 0.04, b.sill + 0.2 + (i % 2) * 0.22, b.sill + 0.62 + (i % 2) * 0.22, b.zf + 0.9 + i * 0.85, b.zf + 2.6 + i * 0.85, 'R', { x: b.side + 0.012 + i * 0.002, m: true })
	}
	const rz = b.b0 + 0.6, ry = b.wallTop + 1.25
	b.tube('Roll bar', 'chrome', d.w - 0.9, 0.24, [0, ry, rz])
	b.bar('Roll bar leg', 'chrome', [b.side - 0.45, b.belt, rz], [b.side - 0.45, ry, rz], 0.24, { m: true, round: true })
	b.bar('Roll bar brace', 'chrome', [b.side - 0.45, b.belt, rz + 1.6], [b.side - 0.45, ry - 0.1, rz + 0.1], 0.2, { m: true, round: true })
	for (const x of [0.5, 1.5]) b.tube('Roll bar light', 'light', 0.1, 0.42, [x, ry + 0.32, rz - 0.05], 'z', { m: true })
	b.tube('Exhaust stack', 'chrome', 1.7, 0.3, [b.side - 0.15, b.belt + 1.0, b.b0 + 0.2], 'y', { m: true })
	b.slab('Bonnet scoop', 'dark', 1.4, b.belt + d.hood, b.belt + d.hood + 0.3, b.zf + 1.3, b.zf + 2.4)
	return b
}

function tow() {
	const b = truck({ w: 5.7, l: 9.6, cabLen: 2.3, bumper: 'dark', axR: 9.6 / 2 - 2.1 })
	const d = b.d
	// Flat deck over the bed, boom with a hook, beacon bar, hazard stripes
	b.slab('Deck', 'dark', d.w - 0.5, b.wallTop, b.wallTop + 0.12, b.b0 + 0.1, b.zr - 0.1)
	const base = [0, b.wallTop + 0.1, b.b0 + 1.0], tip = [0, b.wallTop + 2.3, b.zr + 0.7]
	b.bar('Boom', 'accent', [0.5, base[1], base[2]], [0.3, tip[1], tip[2]], 0.34, { m: true })
	b.tube('Boom head', 'dark', 1.0, 0.4, tip)
	b.slab('Winch', 'dark', 1.6, b.wallTop + 0.1, b.wallTop + 0.8, b.b0 + 0.4, b.b0 + 1.4)
	b.tube('Winch drum', 'chrome', 1.2, 0.6, [0, b.wallTop + 0.9, b.b0 + 0.9])
	b.bar('Cable', 'dark', tip, [0, b.wallTop + 0.95, b.zr + 0.7], 0.07)
	b.ball('Hook block', 'chrome', 0.42, [0, b.wallTop + 0.85, b.zr + 0.7])
	b.slab('Hook', 'chrome', 0.14, b.wallTop + 0.35, b.wallTop + 0.7, b.zr + 0.6, b.zr + 0.8)
	b.slab('Beacon bar', 'dark', b.gw - 0.6, b.top + 0.14, b.top + 0.24, b.c1 + 0.3, b.c1 + 0.8)
	for (const x of [0.6, 1.4]) b.slab('Beacon', 'amber', 0.6, b.top + 0.24, b.top + 0.5, b.c1 + 0.35, b.c1 + 0.75, { x, m: true })
	for (let i = 0; i < 6; i++) {
		b.slab('Hazard stripe', i % 2 === 0 ? 'accent' : 'dark', 0.5, b.sill - 0.1, b.sill + 0.22, b.zr + 0.12, b.zr + 0.15, { x: -1.25 + i * 0.5, rot: [0, 0, 0] })
	}
	b.slab('Side stripe', 'accent', 0.04, b.sill + 0.3, b.sill + 0.55, b.zf + 0.8, b.zr - 0.5, { x: b.side + 0.012, m: true })
	b.slab('Tool locker', 'chrome', 0.06, b.sill + 0.7, b.belt + 0.4, b.b0 + 0.3, b.b0 + 1.5, { x: b.side + 0.02, m: true })
	return b
}

// ───────────────────────────────────── open cars ─────────────────────────────────────
function buggy() {
	const w = 4.9, l = 6.9
	const b = new Body(w, l)
	const zf = -l / 2, zr = l / 2, side = w / 2, floor = -0.42
	// Tub: floor pan, sloped nose, side pods
	b.slab('Floor pan', 'paint', w - 1.3, floor, floor + 0.5, zf + 1.2, zr - 0.9)
	b.ramp('Nose', 'paint', w - 1.7, floor + 0.1, floor + 0.95, zf + 0.15, zf + 1.9, 'F')
	b.ramp('Nose under', 'dark', w - 1.7, floor - 0.1, floor + 0.1, zf + 0.15, zf + 1.3, 'FU')
	b.slab('Scuttle', 'paint', w - 1.7, floor + 0.5, floor + 0.95, zf + 1.9, zf + 2.4)
	b.slab('Side pod', 'accent', 0.5, floor, floor + 0.75, zf + 2.0, zr - 1.5, { x: side - 0.9, m: true })
	b.slab('Number panel', 'white', 0.04, floor + 0.15, floor + 0.6, -0.4, 0.5, { x: side - 0.64, m: true })
	// Seats, wheel and dash
	b.slab('Seat', 'seat', 1.0, floor + 0.5, floor + 0.75, 0.0, 1.0, { x: 0.75, m: true })
	b.slab('Seat back', 'seat', 1.0, floor + 0.6, floor + 1.75, 1.0, 1.3, { x: 0.75, m: true, rot: [10, 0, 0] })
	b.slab('Head rest', 'seat', 0.6, floor + 1.75, floor + 2.1, 1.12, 1.36, { x: 0.75, m: true })
	b.tube('Steering wheel', 'dark', 0.1, 0.7, [-0.75, floor + 1.2, -0.45], 'z', { rot: [0, 90, -29] })
	b.bar('Steering column', 'dark', [-0.75, floor + 0.9, -1.0], [-0.75, floor + 1.2, -0.45], 0.1)
	// Roll cage
	const cx = side - 0.85, cy = floor + 2.75, f0 = zf + 2.3, r0 = 1.55
	b.bar('Cage front', 'chrome', [cx, floor + 0.9, f0], [cx - 0.1, cy, f0 + 1.0], 0.2, { m: true, round: true })
	b.bar('Cage rear', 'chrome', [cx, floor + 0.5, r0 + 0.4], [cx - 0.1, cy, r0], 0.2, { m: true, round: true })
	b.bar('Cage roof rail', 'chrome', [cx - 0.1, cy, f0 + 1.0], [cx - 0.1, cy, r0], 0.2, { m: true, round: true })
	b.tube('Cage cross front', 'chrome', (cx - 0.1) * 2, 0.2, [0, cy, f0 + 1.0])
	b.tube('Cage cross rear', 'chrome', (cx - 0.1) * 2, 0.2, [0, cy, r0])
	b.bar('Cage stay', 'chrome', [cx - 0.1, cy, r0], [cx - 0.3, floor + 1.0, zr - 0.5], 0.18, { m: true, round: true })
	b.slab('Roof panel', 'accent', (cx - 0.1) * 2 - 0.1, cy + 0.08, cy + 0.16, f0 + 1.1, r0 - 0.1)
	for (const x of [0.5, 1.3]) b.tube('Spot light', 'light', 0.1, 0.4, [x, cy + 0.34, f0 + 0.95], 'z', { m: true })
	// Engine out the back
	b.slab('Engine', 'dark', 1.7, floor + 0.3, floor + 1.25, zr - 1.5, zr - 0.3)
	b.tube('Air filter', 'chrome', 0.5, 0.7, [0, floor + 1.5, zr - 0.9], 'y')
	b.tube('Exhaust', 'chrome', 1.5, 0.26, [0.6, floor + 1.0, zr - 0.2], 'z', { m: true, rot: [0, -90, 25] })
	b.slab('Rear bar', 'chrome', w - 1.6, floor + 0.2, floor + 0.38, zr - 0.25, zr - 0.07)
	b.slab('Tail light', 'tail', 0.4, floor + 0.55, floor + 0.8, zr - 0.3, zr - 0.2, { x: 1.0, m: true })
	// Wheels: small at the front, fat at the back, on visible arms
	const rF = 0.84, rR = 1.06
	axle(b, { r: rF, t: 0.7, z: zf + 1.15, face: side + 0.2, axle: true })
	axle(b, { r: rR, t: 1.0, z: zr - 1.35, face: side + 0.3, axle: true })
	b.bar('Front arm', 'dark', [0.8, floor + 0.6, zf + 1.6], [side - 0.4, GROUND + rF + 0.2, zf + 1.15], 0.14, { m: true, round: true })
	b.bar('Spring', 'accent', [0.9, floor + 1.0, zf + 1.9], [side - 0.55, GROUND + rF, zf + 1.2], 0.24, { m: true, round: true })
	b.slab('Mud guard', 'paint', 0.8, GROUND + rF * 2 + 0.1, GROUND + rF * 2 + 0.2, zf + 0.5, zf + 1.8, { x: side - 0.2, m: true })
	headlamps(b, 'round', 0.75, floor + 0.75, zf + 0.75, { d: 0.42 })
	return b
}

// Hot rod: upright grille shell, exposed engine, chopped cab at the back, fat rear tyres outside the body.
function hotrod(o = {}) {
	const w = 5.6, l = 8.9
	const b = new Body(w, l)
	// The body is much narrower than the wheels and sits at the back, so the underglow follows the cab, not the footprint.
	b.glow = { width: 3.0, length: 3.7, z: 1.45 }
	const zf = -l / 2, zr = l / 2, side = w / 2, bw = 3.3, sill = -0.42, belt = 0.55
	const rF = 0.72, rR = 1.12
	b.slab('Frame rail', 'dark', 0.3, sill - 0.2, sill + 0.05, zf + 0.9, zr - 0.5, { x: bw / 2 - 0.25, m: true })
	// Grille shell and engine bay
	b.slab('Grille shell', 'paint', 1.9, sill, belt + 0.55, zf + 1.3, zf + 1.75)
	b.slab('Grille', 'chrome', 1.5, sill + 0.15, belt + 0.4, zf + 1.24, zf + 1.34)
	for (let i = 0; i < 4; i++) b.slab('Grille slat', 'dark', 0.1, sill + 0.2, belt + 0.35, zf + 1.21, zf + 1.27, { x: -0.52 + i * 0.35 })
	b.tube('Shell top', 'paint', 0.45, 1.9, [0, belt + 0.55, zf + 1.525], 'z', { rot: [0, 90, 0] })
	b.slab('Engine block', 'dark', 1.5, sill + 0.1, belt + 0.3, zf + 1.8, zf + 3.7)
	b.slab('Rocker cover', 'chrome', 0.5, belt + 0.15, belt + 0.5, zf + 1.9, zf + 3.6, { x: 0.55, m: true, rot: [0, 0, -20] })
	b.slab('Blower', 'chrome', 0.9, belt + 0.3, belt + 0.9, zf + 2.1, zf + 3.4)
	b.tube('Blower belt', 'dark', 0.2, 0.5, [0, belt + 0.55, zf + 2.0], 'z')
	for (const z of [zf + 2.4, zf + 2.9, zf + 3.4 - 0.06]) b.tube('Intake stack', 'chrome', 0.5, 0.36, [0, belt + 1.1, z - 0.08], 'y')
	for (let i = 0; i < 4; i++) {
		const z = zf + 2.0 + i * 0.5
		b.bar('Header', 'chrome', [0.7, belt, z], [1.75, sill + 0.05, z + 0.5], 0.22, { m: true, round: true })
	}
	b.tube('Side pipe', 'chrome', 3.4, 0.3, [1.78, sill + 0.02, zf + 4.4], 'z', { m: true })
	b.slab('Firewall', 'paint', bw, sill, belt + 0.45, zf + 3.7, zf + 4.0)
	// Body tub and chopped cab
	b.slab('Tub', 'paint', bw, sill, belt, zf + 3.9, zr - 1.0)
	b.tube('Tub tail', 'paint', bw, belt - sill, [0, (belt + sill) / 2, zr - 1.0])
	b.slab('Cowl', 'paint', bw - 0.1, belt, belt + 0.45, zf + 3.9, zf + 4.5)
	const c0 = zf + 4.4, c1 = c0 + 0.45, c2 = zr - 2.1, top = belt + 1.15
	if (o.rocket) {
		// Open cockpit with a roll hoop, and a jet where the boot was
		b.ramp('Aero screen', 'glass', bw - 0.5, belt + 0.45, belt + 0.95, c0, c0 + 0.5, 'F')
		b.slab('Seat back', 'seat', bw - 0.8, belt, belt + 1.0, c2 - 0.5, c2 - 0.2)
		b.slab('Cockpit', 'dark', bw - 0.5, belt, belt + 0.04, c0 + 0.4, c2 - 0.2)
		b.tube('Roll hoop', 'chrome', bw - 0.8, 0.22, [0, belt + 1.45, c2])
		b.bar('Roll hoop leg', 'chrome', [bw / 2 - 0.4, belt, c2], [bw / 2 - 0.4, belt + 1.45, c2], 0.22, { m: true, round: true })
		b.tube('Jet', 'chrome', 3.0, 1.9, [0, belt + 0.75, zr - 1.3], 'z')
		b.tube('Jet lip', 'dark', 0.3, 2.1, [0, belt + 0.75, zr + 0.2], 'z')
		b.tube('Jet glow', 'glow', 0.1, 1.5, [0, belt + 0.75, zr + 0.33], 'z')
		b.tube('Jet intake', 'dark', 0.2, 1.6, [0, belt + 0.75, zr - 2.85], 'z')
		b.ramp('Fin', 'accent', 0.14, belt + 1.6, belt + 2.6, zr - 2.2, zr - 0.3, 'F')
		b.slab('Jet cradle', 'paint', bw, belt, belt + 0.25, c2 + 0.2, zr - 0.4)
	} else {
		b.ramp('Windscreen', 'glass', bw - 0.3, belt + 0.45, top, c0, c1, 'F')
		b.slab('Side glass', 'glass', bw - 0.24, belt + 0.45, top, c1, c2)
		b.slab('Cab back', 'paint', bw, belt, top, c2 - 0.5, c2 + 0.15)
		b.slab('Cab side', 'paint', bw, belt, belt + 0.45, c0, c2)
		b.slab('Roof', 'paint', bw, top - 0.02, top + 0.16, c1 - 0.15, c2 + 0.15)
		pillar(b, 'paint', bw / 2 - 0.1, belt + 0.45, top, c0 + 0.03, c1, 0.18)
		b.slab('Rear window', 'glass', 1.3, belt + 0.6, top - 0.2, c2 + 0.12, c2 + 0.17)
		b.slab('Boot', 'paint', bw - 0.1, belt, belt + 0.2, c2, zr - 0.9)
	}
	// Flames licking back from the firewall
	for (let i = 0; i < 3; i++) {
		b.ramp('Flame', 'accent', 0.04, sill + 0.15 + i * 0.22, sill + 0.5 + i * 0.22, zf + 4.0, zf + 5.6 + (i % 2) * 0.7, 'R', { x: bw / 2 + 0.012 + i * 0.002, m: true })
	}
	// Wheels: skinny fronts on a beam axle, fat rears
	axle(b, { r: rF, t: 0.55, z: zf + 1.0, face: side - 0.1, rim: 'chrome', axle: true })
	axle(b, { r: rR, t: 1.25, z: zr - 1.75, face: side + 0.2, rim: 'chrome', axle: true })
	b.bar('Radius rod', 'chrome', [bw / 2 - 0.2, sill, zf + 3.4], [side - 0.75, GROUND + rF, zf + 1.0], 0.12, { m: true, round: true })
	headlamps(b, 'round', 1.35, belt + 0.1, zf + 1.3, { d: 0.5 })
	b.slab('Lamp bar', 'chrome', 3.0, belt - 0.1, belt, zf + 1.35, zf + 1.45)
	b.tube('Tail light', 'tail', 0.1, 0.36, [bw / 2 - 0.5, belt - 0.25, zr - 0.5], 'z', { m: true })
	b.slab('Number plate', 'white', 0.9, sill + 0.1, sill + 0.4, zr - 0.56, zr - 0.5)
	return b
}

// ───────────────────────────────────── supercar ─────────────────────────────────────
function supercar() {
	const w = 5.9, l = 9.2
	const b = new Body(w, l)
	const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.6, belt = 0.36, top = 1.22, mid = (sill + belt) / 2
	// Long wedge nose rising to the screen, flat flanks, tall haunches
	b.slab('Tub', 'paint', w, sill + 0.08, belt, zf + 2.3, zr - 0.5)
	b.ramp('Nose', 'paint', w, sill + 0.3, belt, zf + 0.05, zf + 2.3, 'F')
	b.slab('Nose base', 'paint', w, sill + 0.08, sill + 0.3, zf + 0.15, zf + 2.3)
	b.slab('Splitter', 'dark', w + 0.16, sill - 0.04, sill + 0.08, zf - 0.2, zf + 1.2)
	b.slab('Intake', 'dark', w * 0.3, sill + 0.1, sill + 0.34, zf + 0.02, zf + 0.25, { x: w * 0.27, m: true })
	b.ramp('Bonnet vent', 'dark', 1.5, belt - 0.42, belt - 0.2, zf + 1.1, zf + 1.9, 'F', { x: 0 })
	// Canopy: steep screen, short roof, long engine cover
	const gw = w - 1.5, c0 = -2.35, c1 = c0 + 1.5, c2 = c1 + 0.9, c3 = zr - 1.1
	b.ramp('Windscreen', 'glass', gw, belt, top, c0, c1, 'F')
	b.slab('Side glass', 'glass', gw, belt, top, c1, c2)
	b.slab('Roof', 'paint', gw + 0.06, top - 0.03, top + 0.1, c1 - 0.1, c2 + 0.05)
	pillar(b, 'paint', gw / 2 - 0.03, belt, top + 0.02, c0 + 0.04, c1 - 0.02, 0.16)
	b.ramp('Engine cover', 'paint', gw + 0.06, belt, top + 0.1, c2, c3, 'R')
	for (let i = 0; i < 4; i++) {
		const z = c2 + 0.5 + i * 0.5
		const y = top + 0.1 - ((z - c2) / (c3 - c2)) * (top + 0.1 - belt)
		b.slab('Louvre', 'dark', gw - 0.9, y - 0.02, y + 0.07, z, z + 0.28, { rot: [Math.atan2(top + 0.1 - belt, c3 - c2) * DEG, 0, 0] })
	}
	b.slab('Shoulder', 'paint', 0.8, belt, belt + 0.3, c1, zr - 0.6, { x: side - 0.4, m: true })
	b.ramp('Shoulder front', 'paint', 0.8, belt, belt + 0.3, c1 - 1.0, c1, 'F', { x: side - 0.4, m: true })
	b.ramp('Side intake', 'dark', 0.08, sill + 0.35, belt + 0.05, 0.3, 1.5, 'R', { x: side + 0.02, m: true })
	b.slab('Side blade', 'accent', 0.06, sill + 0.12, sill + 0.26, zf + 2.4, zr - 2.2, { x: side + 0.02, m: true })
	b.slab('Mirror', 'paint', 0.4, belt + 0.3, belt + 0.45, c0 + 0.7, c0 + 0.95, { x: gw / 2 + 0.35, m: true })
	// Tail: light bar, diffuser, quad pipes, wing
	b.slab('Tail', 'paint', w, mid + 0.1, belt, zr - 0.5, zr - 0.05)
	b.ramp('Tail under', 'dark', w, sill + 0.08, mid + 0.1, zr - 0.5, zr - 0.05, 'RU')
	b.slab('Light bar', 'tail', w - 0.6, belt - 0.2, belt - 0.08, zr - 0.07, zr - 0.02)
	b.slab('Diffuser', 'dark', w - 1.6, sill - 0.02, sill + 0.3, zr - 0.6, zr + 0.05)
	for (const x of [0.25, 0.7]) b.tube('Exhaust', 'chrome', 0.3, 0.26, [x, sill + 0.5, zr - 0.05], 'z', { m: true })
	const wy = belt + 0.75
	b.slab('Wing', 'accent', w - 0.2, wy, wy + 0.09, zr - 0.9, zr - 0.15)
	b.slab('Wing strut', 'dark', 0.1, belt + 0.25, wy, zr - 0.75, zr - 0.4, { x: side - 0.9, m: true })
	b.slab('Wing end plate', 'paint', 0.07, wy - 0.12, wy + 0.22, zr - 0.95, zr - 0.1, { x: side - 0.1, m: true })
	headlamps(b, 'rect', side - 0.85, sill + 0.62, zf + 0.75, { w: 1.0, h: 0.1 })
	b.slab('Glow strip', 'glow', 0.05, sill + 0.02, sill + 0.08, zf + 2.4, zr - 2.2, { x: side + 0.02, m: true })
	axle(b, { r: 0.78, t: 0.8, z: zf + 1.75, face: side + 0.08, fender: { y0: sill + 0.08 }, fenderRise: 0.12, rim: 'chrome' })
	axle(b, { r: 0.86, t: 1.0, z: zr - 1.75, face: side + 0.1, fender: { y0: sill + 0.08 }, fenderRise: 0.12, rim: 'chrome' })
	return b
}

const designs = {
	Taxi: taxi, Hatch: hatch, Wagon: wagon, Muscle: () => muscle(), Blown: () => muscle({ blower: true }),
	Coupe: coupe, Limo: limo, Derby: derby,
	Van: parcelVan, IceCream: iceCream, Bus: bus, Rig: rig,
	Pickup: pickup, Offroad: offroad, Monster: monster, Tow: tow,
	Buggy: buggy, Hotrod: () => hotrod(), Rocket: () => hotrod({ rocket: true }),
	Super: supercar,
}

// More bodies live in designs-expansion.js; it gets the shared builders so they stay in one place.
const expansion = require('./designs-expansion')({ Body, axle, sedan, van, truck, pillar, headlamps, tailLamps, GROUND })
for (const name of Object.keys(expansion)) {
	if (designs[name]) throw new Error('Body name used twice: ' + name)
	designs[name] = expansion[name]
}

function buildAll() {
	const out = {}
	for (const [name, make] of Object.entries(designs)) out[name] = make()
	return out
}

module.exports = { buildAll, GROUND }
