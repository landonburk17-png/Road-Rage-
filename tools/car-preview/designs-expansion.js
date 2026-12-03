// More car bodies for the collection (the "more cars" expansion, 2026-12-03). Same conventions as
// designs.js: -Z is the nose, +Y is up, sizes in studs, y = 0 is the chassis centre, GROUND is the road.
//
// These bodies aim higher than the first 20: spoked wheels with brake calipers, lamp clusters with
// housings and indicators, rounded roof and shoulder edges, trim and interiors where glass is open.
// Each shape still has its own body name, so CarModels.luau can later swap a real mesh in by name
// and this part-built body stays as the fallback and the preview.
//
// designs.js passes its helpers in, so the shared builders (sedan, van, truck, axle ...) live in one place.
'use strict'

module.exports = function expansion(h) {
	const { Body, axle, sedan, van, truck, pillar, headlamps, GROUND } = h

	// ─────────────────────────────── detail helpers ───────────────────────────────

	// Spokes, a dark wheel well, a hub cap and a brake caliper laid over an existing wheel's rim.
	function spokes(b, o) {
		const r = o.r, z = o.z, face = o.face, n = o.n || 5, y = GROUND + r
		const len = r * 0.44, c = r * 0.12 + len / 2
		b.tube('Rim well', 'dark', 0.04, r * 0.98, [face + 0.075, y, z], 'x', { m: true })
		if (o.caliper !== false) {
			b.slab('Brake caliper', o.caliper || 'accent', 0.02, y + r * 0.1, y + r * 0.42, z + r * 0.05, z + r * 0.38, { x: face + 0.085, m: true })
		}
		for (let i = 0; i < n; i++) {
			const a = (i * 360) / n + (o.phase || 0), rad = (a * Math.PI) / 180
			b.add('Spoke', 'Box', o.role || 'rim', [face + 0.1, y + Math.cos(rad) * c, z + Math.sin(rad) * c], [0.05, len, o.spokeW || r * 0.17], [a, 0, 0], true)
		}
		b.tube('Hub cap', 'chrome', 0.06, r * 0.3, [face + 0.12, y, z], 'x', { m: true })
	}

	// A complete wheel pair (tyre, rim lip, spokes) for axles the base builders don't make.
	function wheels(b, o) {
		const t = o.t || 0.75, y = GROUND + o.r
		b.tube('Tire', 'tire', t, o.r * 2, [o.face - t / 2, y, o.z], 'x', { m: true })
		b.tube('Rim', o.rim || 'rim', 0.1, o.r * 1.22, [o.face + 0.012, y, o.z], 'x', { m: true })
		spokes(b, o)
		if (o.axle) b.tube('Axle', 'dark', o.face * 2 - t, 0.24, [0, y, o.z])
	}

	// A white sidewall ring for retro tyres.
	function whitewall(b, r, z, face) {
		b.tube('Whitewall', 'white', 0.03, r * 1.62, [face + 0.0, GROUND + r, z], 'x', { m: true })
	}

	// Spokes on both axles of a sedan() body (it builds plain wheels).
	function dressSedan(b, o = {}) {
		const d = b.d
		const axF = d.axF === null ? b.zf + 1.5 : d.axF, axR = d.axR === null ? b.zr - 1.55 : d.axR
		const face = b.side + 0.17
		spokes(b, { ...o, r: d.r, z: axF })
		spokes(b, { ...o, r: d.rRear || d.r, z: axR, face })
		b.axles = [axF, axR]
		return b
	}
	// spokes() needs face; give dressSedan's front call one too.
	const dress = (b, o = {}) => dressSedan(b, { face: b.side + 0.17, ...o })

	function dressVan(b, o = {}) {
		const face = b.side + 0.12
		const axF = b.d.axF === null ? b.zf + 1.6 : b.d.axF, axR = b.d.axR === null ? b.zr - 1.9 : b.d.axR
		spokes(b, { r: b.d.r, z: axF, face, ...o })
		spokes(b, { r: b.d.r, z: axR, face, ...o })
		return b
	}

	function dressTruck(b, o = {}) {
		spokes(b, { r: b.d.r, z: b.axF, face: b.face, ...o })
		spokes(b, { r: b.d.r, z: b.axR, face: b.face, ...o })
		return b
	}

	// Box with rounded top edges along the car (cylinders on the two upper long edges).
	function rbox(b, name, role, w, y0, y1, z0, z1, rad) {
		b.slab(name, role, w, y0, y1 - rad, z0, z1)
		b.slab(name + ' top', role, w - 2 * rad, y1 - rad, y1, z0, z1)
		b.tube(name + ' edge', role, z1 - z0, rad * 2, [w / 2 - rad, y1 - rad, (z0 + z1) / 2], 'z', { m: true })
	}

	// Headlamp in a dark housing, optionally with a daytime-running strip under it. z = front face.
	function lampCluster(b, x, y, z, w, hgt, o = {}) {
		b.slab('Lamp housing', 'dark', w + 0.14, y - hgt / 2 - 0.07, y + hgt / 2 + 0.07, z, z + 0.16, { x, m: true })
		b.slab('Headlamp', 'light', w, y - hgt / 2, y + hgt / 2, z - 0.03, z + 0.08, { x, m: true })
		if (o.drl) b.slab('Daytime strip', 'light', w + 0.1, y - hgt / 2 - 0.16, y - hgt / 2 - 0.09, z - 0.02, z + 0.08, { x, m: true })
		if (o.indicator) b.slab('Indicator', 'amber', 0.22, y - hgt / 2, y + hgt / 2, z - 0.02, z + 0.08, { x: x + w / 2 + 0.17, m: true })
	}

	// Tail light with an amber indicator on the outside, in a dark housing. z = rear face.
	function tailCluster(b, x, y, z, w, hgt) {
		b.slab('Tail housing', 'dark', w + 0.14, y - hgt / 2 - 0.07, y + hgt / 2 + 0.07, z - 0.16, z, { x, m: true })
		b.slab('Tail light', 'tail', w * 0.68, y - hgt / 2, y + hgt / 2, z - 0.08, z + 0.03, { x: x - w * 0.16, m: true })
		b.slab('Indicator', 'amber', w * 0.26, y - hgt / 2, y + hgt / 2, z - 0.08, z + 0.03, { x: x + w * 0.37, m: true })
	}

	// Roof light bar: red on the left, the car's accent colour (neon) on the right.
	function lightbar(b, y, z, w, o = {}) {
		b.slab('Lightbar base', 'dark', w, y, y + 0.12, z - 0.32, z + 0.32)
		b.slab('Lightbar left', o.left || 'tail', w / 2 - 0.16, y + 0.12, y + 0.42, z - 0.26, z + 0.26, { x: -(w / 4 + 0.06) })
		b.slab('Lightbar right', o.right || 'glow', w / 2 - 0.16, y + 0.12, y + 0.42, z - 0.26, z + 0.26, { x: w / 4 + 0.06 })
		b.slab('Lightbar centre', 'white', 0.22, y + 0.12, y + 0.38, z - 0.22, z + 0.22)
	}

	// Two seats with headrests and a steering wheel, for open cars.
	function cockpit(b, y, zSeat, zWheel, spread, o = {}) {
		for (const x of o.single ? [0] : [spread]) {
			b.slab('Seat', 'seat', 0.95, y, y + 0.3, zSeat - 0.45, zSeat + 0.45, { x, m: !o.single })
			b.slab('Seat back', 'seat', 0.95, y + 0.2, y + 1.05, zSeat + 0.35, zSeat + 0.6, { x, m: !o.single, rot: [10, 0, 0] })
			b.slab('Headrest', 'seat', 0.6, y + 1.02, y + 1.32, zSeat + 0.45, zSeat + 0.65, { x, m: !o.single })
		}
		const wx = o.single ? 0 : -spread
		b.tube('Steering wheel', 'dark', 0.08, 0.7, [wx, y + 0.75, zWheel], 'z', { rot: [-25, 90, 0] })
		b.slab('Dash', 'dark', o.dashW || spread * 2 + 1.0, y + 0.3, y + 0.62, zWheel - 0.55, zWheel - 0.15)
	}

	// Front fender arch for custom bodies (the same shape axle() makes, without the wheel).
	function fender(b, r, z, face, y0, role) {
		const top = GROUND + r * 2 + 0.2, outer = face - 0.07
		b.slab('Fender', role || 'paint', 0.6, y0, top, z - r - 0.3, z + r + 0.3, { x: outer - 0.3, m: true })
		b.ramp('Fender front', role || 'paint', 0.6, top - 0.34, top, z - r - 0.62, z - r - 0.3, 'F', { x: outer - 0.3, m: true })
		b.ramp('Fender rear', role || 'paint', 0.6, top - 0.34, top, z + r + 0.3, z + r + 0.62, 'R', { x: outer - 0.3, m: true })
		b.tube('Wheel arch', 'dark', 0.05, r * 2 + 0.26, [outer + 0.012, GROUND + r, z], 'x', { m: true })
	}

	// Diagonal hazard stripes on a flat rear panel (z = its rear face).
	function hazard(b, w, y0, y1, z, n) {
		const step = w / n
		for (let i = 0; i < n; i++) {
			b.slab('Hazard stripe', i % 2 ? 'accent' : 'dark', step, y0, y1, z - 0.02, z + 0.04, { x: -w / 2 + step * (i + 0.5) })
		}
	}

	// ───────────────────────────────── Night Shift ─────────────────────────────────

	// Patrol sedan: two-tone doors, light bar, push bar, spotlight.
	function cruiser() {
		const b = sedan({
			w: 5.2, l: 9.0, doors: 4, nose: 'flat', tail: 'flat', lamps: 'none', bumper: 'dark',
			cab0: -1.3, cab1: 2.6, top: 1.8, hood: 0.22, trunk: 0.2, tailLamps: false,
		})
		const d = b.d
		lampCluster(b, b.side - 0.85, b.mid + 0.14, b.zf + 0.05, 0.95, 0.24, { drl: true, indicator: true })
		tailCluster(b, b.side - 0.75, b.mid + 0.14, b.zr - 0.1, 0.9, 0.3)
		b.slab('Door panel', 'accent', 0.04, d.sill + 0.16, d.belt - 0.03, b.g0 - 0.55, b.g1 + 0.45, { x: b.side + 0.012, m: true })
		b.slab('Door stripe', 'white', 0.04, d.sill + 0.42, d.sill + 0.52, b.zf + 0.6, b.zr - 0.6, { x: b.side + 0.018, m: true })
		lightbar(b, d.top + 0.13, (b.g0 + b.g1) / 2 - 0.25, 3.1)
		b.slab('Push bar', 'dark', 2.7, d.sill + 0.25, d.belt + 0.2, b.zf - 0.5, b.zf - 0.36)
		b.slab('Push bar rail', 'dark', 2.7, d.sill + 0.05, d.sill + 0.17, b.zf - 0.5, b.zf - 0.36)
		b.slab('Push bar post', 'dark', 0.18, d.sill, d.belt + 0.25, b.zf - 0.5, b.zf + 0.05, { x: 0.95, m: true })
		b.slab('Push bar lamp', 'tail', 0.3, d.belt + 0.02, d.belt + 0.16, b.zf - 0.53, b.zf - 0.48, { x: 0.45 })
		b.slab('Push bar lamp', 'glow', 0.3, d.belt + 0.02, d.belt + 0.16, b.zf - 0.53, b.zf - 0.48, { x: -0.45 })
		b.tube('Spotlight', 'chrome', 0.34, 0.34, [b.gw / 2 + 0.16, d.belt + 0.55, b.g0 - 0.15], 'z')
		b.tube('Spotlight lens', 'light', 0.04, 0.26, [b.gw / 2 + 0.16, d.belt + 0.55, b.g0 - 0.33], 'z')
		b.slab('Antenna', 'dark', 0.05, d.top + 0.1, d.top + 1.3, b.g1 - 0.1, b.g1 - 0.05, { x: 0.7 })
		return dress(b, { caliper: 'dark', role: 'chrome', n: 6 })
	}

	// Ambulance: van cab with a tall white box, chevrons, roof lights and a rear step.
	function ambulance() {
		const b = van({ w: 5.7, l: 10.0, top: 3.45, nose: 1.3, rake: 0.8, cabLen: 1.6, boxRole: 'white', lamps: 'rect', bumper: 'dark' })
		const d = b.d
		const boxTop = d.top + 0.25
		b.slab('Box crown', 'white', d.w, d.top, boxTop, b.c2, b.zr - 0.1)
		b.slab('Side band', 'paint', 0.04, d.belt + 0.55, d.belt + 1.0, b.c1 - 0.05, b.zr - 0.3, { x: b.side + 0.012, m: true })
		b.slab('Side band trim', 'accent', 0.04, d.belt + 1.0, d.belt + 1.12, b.c2, b.zr - 0.3, { x: b.side + 0.012, m: true })
		for (let i = 0; i < 4; i++) {
			b.ramp('Chevron', i % 2 ? 'paint' : 'accent', 0.04, d.belt + 1.4, d.belt + 2.1, b.zr - 3.4 + i * 0.7, b.zr - 2.7 + i * 0.7, 'R', { x: b.side + 0.014, m: true })
		}
		b.slab('Box window', 'glass', 0.05, d.belt + 1.35, d.top - 0.4, b.c2 + 0.5, b.c2 + 1.5, { x: b.side + 0.012, m: true })
		lightbar(b, d.top + 0.1, b.c1 + 0.3, d.w - 1.0)
		for (const x of [b.side - 0.3]) {
			b.slab('Corner light', 'tail', 0.3, boxTop - 0.4, boxTop - 0.05, b.zr - 0.4, b.zr - 0.06, { x, m: true })
			b.slab('Corner light', 'glow', 0.06, boxTop - 0.4, boxTop - 0.05, b.c2 + 0.1, b.c2 + 0.5, { x: b.side + 0.02, m: true })
		}
		b.slab('Rear doors', 'white', d.w - 0.5, d.belt, boxTop - 0.3, b.zr - 0.14, b.zr - 0.04)
		b.slab('Rear door seam', 'dark', 0.05, d.belt, boxTop - 0.3, b.zr - 0.1, b.zr - 0.02)
		b.slab('Rear window', 'glass', 0.9, d.belt + 1.3, boxTop - 0.75, b.zr - 0.08, b.zr - 0.0, { x: 0.65, m: true })
		hazard(b, d.w - 0.6, d.belt + 0.25, d.belt + 0.6, b.zr - 0.02, 8)
		b.slab('Rear step', 'chrome', d.w - 1.4, d.sill - 0.1, d.sill + 0.05, b.zr - 0.1, b.zr + 0.4)
		b.slab('Roof vent', 'dark', 1.0, boxTop, boxTop + 0.18, b.zr - 2.5, b.zr - 1.6)
		return dressVan(b, { caliper: 'dark' })
	}

	// Garbage truck: cab-over front, tall body, slanted rear hopper, side arm.
	function garbage() {
		const b = van({ w: 5.9, l: 11.4, top: 3.0, nose: 0.55, rake: 0.4, cabLen: 2.0, boxRole: 'accent', bumper: 'dark', lamps: 'rect', axR: 11.4 / 2 - 3.6 })
		const d = b.d
		const bodyTop = d.top + 0.9
		b.slab('Body crown', 'accent', d.w, d.top, bodyTop, b.c2 + 0.1, b.zr - 1.6)
		rbox(b, 'Body roof', 'accent', d.w, bodyTop, bodyTop + 0.35, b.c2 + 0.1, b.zr - 1.6, 0.3)
		// Hopper at the back leans out over the rear axle
		const hz = b.zr + 0.2 // the hopper's rear face, just past the box
		b.slab('Hopper', 'paint', d.w + 0.04, d.belt - 0.3, bodyTop - 0.3, b.zr - 1.6, hz)
		b.ramp('Hopper top', 'paint', d.w + 0.04, bodyTop - 0.3, bodyTop + 0.3, b.zr - 1.6, hz, 'R')
		b.slab('Hopper mouth', 'dark', d.w - 0.9, d.belt - 0.15, d.belt + 1.2, hz - 0.02, hz + 0.04)
		b.slab('Hopper lip', 'chrome', d.w - 0.7, d.belt - 0.35, d.belt - 0.15, hz - 0.1, hz + 0.12)
		hazard(b, d.w - 0.3, bodyTop - 0.75, bodyTop - 0.35, hz + 0.02, 10)
		b.slab('Hopper tail light', 'tail', 0.3, d.belt - 0.1, d.belt + 0.5, hz - 0.02, hz + 0.05, { x: b.side - 0.25, m: true })
		for (const z of [b.c2 + 1.2, b.c2 + 2.6, b.c2 + 4.0]) {
			b.slab('Rib', 'accent', 0.08, d.belt + 0.1, bodyTop, z - 0.08, z + 0.08, { x: b.side + 0.03, m: true })
		}
		// Side loader arm on the right
		b.slab('Arm rail', 'dark', 0.2, d.belt + 0.3, d.belt + 0.5, b.c2 + 0.6, b.zr - 2.0, { x: b.side + 0.12 })
		b.slab('Arm', 'paint', 0.24, d.belt + 0.4, d.belt + 1.6, b.c2 + 2.2, b.c2 + 2.5, { x: b.side + 0.3 })
		b.slab('Gripper', 'dark', 0.34, d.belt + 0.2, d.belt + 0.6, b.c2 + 1.9, b.c2 + 2.8, { x: b.side + 0.45 })
		b.slab('Beacon base', 'dark', 0.5, d.top + 0.1, d.top + 0.2, b.c1 + 0.3, b.c1 + 0.8, { x: 1.5, m: true })
		b.tube('Beacon', 'amber', 0.36, 0.42, [1.5, d.top + 0.38, b.c1 + 0.55], 'y', { m: true })
		wheels(b, { r: d.r, t: 0.9, z: b.zr - 1.65, face: b.side + 0.12, caliper: 'dark' })
		return dressVan(b, { caliper: 'dark' })
	}

	// Cement mixer: truck cab, tilted three-stage drum with a spiral, chute at the back.
	function mixer() {
		const b = truck({ w: 5.9, l: 11.2, cabLen: 2.1, top: 2.35, r: 0.95, tire: 0.9, bumper: 'dark', axR: 11.2 / 2 - 3.5 })
		const d = b.d
		const cz = b.b0 + 2.1, cy = b.wallTop + 1.2
		b.slab('Drum cradle', 'dark', d.w - 1.0, b.belt, b.wallTop + 0.4, b.b0 + 0.5, b.b0 + 1.0)
		b.slab('Drum cradle', 'dark', d.w - 1.6, b.belt, b.wallTop + 0.9, b.zr - 1.0, b.zr - 0.6)
		const stages = [[1.6, 2.5, -1.0], [2.0, 3.0, 0.7], [1.2, 1.9, 2.2]]
		for (const [len, dia, dz] of stages) {
			b.tube('Drum', 'paint', len, dia, [0, cy + dz * 0.17, cz + dz], 'z', { rot: [-10, 90, 0] })
		}
		for (const dz of [-1.4, 0.0, 1.2, 1.9]) {
			b.tube('Drum spiral', 'accent', 0.22, (dz < -1 ? 2.55 : dz < 1.5 ? 3.05 : 2.4), [0, cy + dz * 0.17, cz + dz], 'z', { rot: [-10, 90, 0] })
		}
		b.tube('Drum front', 'paint', 0.3, 1.9, [0, cy - 0.3, cz - 1.9], 'z', { rot: [-10, 90, 0] })
		b.tube('Hopper', 'dark', 0.6, 1.0, [0, cy + 0.9, b.zr - 0.5], 'y')
		b.bar('Chute', 'dark', [0, cy - 0.2, b.zr - 0.3], [0.9, b.belt + 0.2, b.zr + 0.7], 0.42)
		b.slab('Water tank', 'chrome', 0.8, b.belt, b.belt + 0.9, b.b0 + 0.1, b.b0 + 0.45, { x: 1.5, m: true })
		b.slab('Ladder', 'chrome', 0.08, b.belt, cy + 0.8, b.zr - 0.9, b.zr - 0.75, { x: 1.2 })
		b.slab('Side stripe', 'accent', 0.04, b.sill + 0.35, b.sill + 0.55, b.zf + 0.8, b.c2, { x: b.side + 0.012, m: true })
		wheels(b, { r: d.r, t: d.tire, z: b.zr - 1.3, face: b.face, caliper: 'dark' })
		return dressTruck(b, { caliper: 'dark' })
	}

	// Fire engine: crew cab, lockers, a ladder on the roof, hose reel, light bar and a white band.
	function fireTruck() {
		const b = van({ w: 5.9, l: 12.6, top: 3.0, nose: 0.9, rake: 0.6, cabLen: 2.9, boxRole: 'paint', bumper: 'chrome', lamps: 'rect', axR: 12.6 / 2 - 3.9 })
		const d = b.d
		b.slab('Band', 'white', 0.04, d.belt + 0.05, d.belt + 0.3, b.zf + 0.4, b.zr - 0.2, { x: b.side + 0.012, m: true })
		b.slab('Band trim', 'accent', 0.04, d.belt + 0.3, d.belt + 0.38, b.zf + 0.4, b.zr - 0.2, { x: b.side + 0.012, m: true })
		// Equipment lockers (roller shutters) along the body
		const l0 = b.c2 + 0.2, l1 = b.zr - 0.4, n = 4, step = (l1 - l0) / n
		for (let i = 0; i < n; i++) {
			const z0 = l0 + i * step + 0.08, z1 = l0 + (i + 1) * step - 0.08
			b.slab('Locker', 'chrome', 0.05, d.belt + 0.5, d.top - 0.3, z0, z1, { x: b.side + 0.012, m: true })
			for (let k = 1; k < 5; k += 2) b.slab('Shutter line', 'dark', 0.06, d.belt + 0.5 + k * 0.4, d.belt + 0.53 + k * 0.4, z0, z1, { x: b.side + 0.012, m: true })
			b.slab('Locker handle', 'dark', 0.08, d.belt + 0.55, d.belt + 0.7, (z0 + z1) / 2 - 0.2, (z0 + z1) / 2 + 0.2, { x: b.side + 0.04, m: true })
		}
		// Ladder on the roof
		const ly = d.top + 1.2, lz0 = b.c1 + 0.2, lz1 = b.zr + 0.4
		b.slab('Ladder rest', 'dark', d.w - 1.4, d.top + 0.1, ly, lz0 + 0.3, lz0 + 0.6)
		b.slab('Ladder turntable', 'dark', 2.0, d.top + 0.1, ly, lz1 - 2.0, lz1 - 0.9)
		for (const x of [0.75]) b.slab('Ladder rail', 'chrome', 0.14, ly, ly + 0.3, lz0, lz1, { x, m: true })
		for (let z = lz0 + 0.3; z < lz1 - 0.1; z += 0.55) b.slab('Rung', 'chrome', 1.4, ly + 0.08, ly + 0.16, z - 0.05, z + 0.05)
		b.tube('Hose reel', 'dark', 1.6, 1.0, [0, d.top + 0.6, b.c2 + 0.7])
		b.tube('Hose', 'accent', 1.4, 1.08, [0, d.top + 0.6, b.c2 + 0.7])
		lightbar(b, d.top + 0.02, b.c1 + 0.2, d.w - 0.9)
		b.slab('Rear light', 'tail', 0.3, d.top - 0.45, d.top - 0.1, b.zr - 0.14, b.zr - 0.05, { x: b.side - 0.3, m: true })
		b.slab('Rear light', 'amber', 0.3, d.top - 0.9, d.top - 0.55, b.zr - 0.14, b.zr - 0.05, { x: b.side - 0.3, m: true })
		b.slab('Siren', 'chrome', 1.0, d.sill + 0.15, d.sill + 0.45, b.zf - 0.18, b.zf - 0.1)
		wheels(b, { r: d.r, t: 0.9, z: b.zr - 1.95, face: b.side + 0.12, caliper: 'dark', role: 'chrome' })
		return dressVan(b, { caliper: 'dark', role: 'chrome' })
	}

	// ───────────────────────────────── Retro Rides ─────────────────────────────────

	// Bubble car: tiny rounded body, wraparound glass, big round eyes, skinny wheels.
	function bubble() {
		const w = 4.1, l = 5.6
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.45, belt = 0.55, top = 2.05, r = 0.56
		rbox(b, 'Body', 'paint', w, sill, belt, zf + 0.6, zr - 0.6, 0.35)
		b.tube('Nose', 'paint', w - 0.2, belt - sill, [0, (sill + belt) / 2, zf + 0.6])
		b.tube('Tail', 'paint', w - 0.2, belt - sill, [0, (sill + belt) / 2, zr - 0.6])
		b.slab('Belt trim', 'chrome', w + 0.04, belt - 0.08, belt, zf + 0.6, zr - 0.6)
		// Glass bubble: a rounded glass box with a painted roof cap
		rbox(b, 'Canopy', 'glass', w - 0.5, belt, top, zf + 1.3, zr - 1.0, 0.55)
		b.ramp('Canopy front', 'glass', w - 0.6, belt, top - 0.3, zf + 0.75, zf + 1.3, 'F')
		b.ramp('Canopy back', 'glass', w - 0.6, belt, top - 0.3, zr - 1.0, zr - 0.6, 'R')
		rbox(b, 'Roof cap', 'accent', w - 1.1, top - 0.02, top + 0.12, zf + 1.7, zr - 1.4, 0.06)
		b.slab('Canopy frame', 'chrome', w - 0.4, belt - 0.02, belt + 0.06, zf + 1.1, zr - 0.8)
		for (const z of [zf + 1.6, zr - 1.3]) b.slab('Pillar', 'paint', 0.12, belt, top - 0.55, z - 0.08, z + 0.08, { x: (w - 0.5) / 2 + 0.02, m: true })
		headlamps(b, 'round', side - 0.75, belt - 0.05, zf + 0.25, { d: 0.62 })
		b.slab('Bumper', 'chrome', w * 0.8, sill + 0.05, sill + 0.2, zf - 0.02, zf + 0.25)
		b.slab('Bumper', 'chrome', w * 0.8, sill + 0.05, sill + 0.2, zr - 0.25, zr + 0.02)
		b.tube('Tail light', 'tail', 0.08, 0.36, [side - 0.7, belt - 0.15, zr - 0.08], 'z', { m: true })
		b.slab('Number plate', 'white', 0.8, sill + 0.22, sill + 0.48, zr - 0.06, zr + 0.02)
		for (const z of [zf + 1.2, zr - 1.2]) {
			axle(b, { r, t: 0.45, z, face: side + 0.05, fender: { y0: sill }, fenderRise: 0.15 })
			whitewall(b, r, z, side + 0.06)
		}
		b.tube('Spare wheel', 'tire', 0.32, 1.1, [0, belt - 0.05, zr - 0.2], 'z')
		b.tube('Spare hub', 'chrome', 0.04, 0.5, [0, belt - 0.05, zr - 0.02], 'z')
		return b
	}

	// 1950s-style cruiser: long and low, big chrome bumpers, tail fins with bullet lamps, whitewalls.
	function finner() {
		const b = sedan({
			w: 5.5, l: 10.4, r: 0.8, belt: 0.55, hood: 0.18, trunk: 0.16, cab0: -0.9, cab1: 2.4, top: 1.6,
			rakeF: 1.0, rakeR: 0.8, inset: 0.4, nose: 'flat', tail: 'flat', lamps: 'round', lampOpts: { d: 0.52 },
			bumper: 'chrome', roofRole: 'accent', doors: 2, axF: -10.4 / 2 + 1.8, axR: 10.4 / 2 - 2.0, grilleBar: false,
		})
		const d = b.d
		// Fins rise toward the tail on both sides
		b.ramp('Tail fin', 'paint', 0.5, d.belt + d.trunk, d.belt + d.trunk + 0.75, b.zr - 2.6, b.zr - 0.1, 'F', { x: b.side - 0.25, m: true })
		b.tube('Bullet lamp', 'tail', 0.3, 0.26, [b.side - 0.25, d.belt + d.trunk + 0.45, b.zr - 0.05], 'z', { m: true })
		b.tube('Bullet lamp', 'tail', 0.3, 0.26, [b.side - 0.25, d.belt + d.trunk + 0.15, b.zr - 0.05], 'z', { m: true })
		// Chrome spear and a contrasting side flash
		b.slab('Side spear', 'chrome', 0.05, d.belt - 0.22, d.belt - 0.14, b.zf + 0.6, b.zr - 0.3, { x: b.side + 0.014, m: true })
		b.ramp('Side flash', 'accent', 0.04, d.sill + 0.15, d.belt - 0.24, b.zr - 4.2, b.zr - 0.3, 'R', { x: b.side + 0.012, m: true })
		// Toothy chrome grille with bumper bullets
		b.slab('Grille', 'chrome', d.w * 0.62, b.mid - 0.15, b.mid + 0.25, b.zf - 0.05, b.zf + 0.05)
		for (let i = 0; i < 7; i++) b.slab('Grille tooth', 'dark', 0.12, b.mid - 0.12, b.mid + 0.2, b.zf - 0.08, b.zf - 0.02, { x: -1.4 + i * 0.47 })
		b.ball('Bumper bullet', 'chrome', 0.42, [0.9, d.sill + 0.2, b.zf - 0.2], { m: true })
		b.slab('Hood ornament', 'chrome', 0.12, d.belt + d.hood, d.belt + d.hood + 0.22, b.zf + 0.5, b.zf + 0.9)
		b.slab('Wraparound screen', 'glass', 0.04, d.belt + 0.1, d.top - 0.1, d.cab0 + 0.6, d.cab0 + 1.0, { x: b.gw / 2 + 0.04, m: true })
		const [axF, axR] = [d.axF, d.axR]
		whitewall(b, d.r, axF, b.side + 0.17)
		whitewall(b, d.r, axR, b.side + 0.17)
		for (const z of [axF, axR]) spokes(b, { r: d.r, z, face: b.side + 0.17, role: 'chrome', caliper: false, n: 8, spokeW: 0.08 })
		return b
	}

	// Camper van: two-tone, split windscreen, pop-top roof, roof rack with luggage.
	function camper() {
		const b = van({ w: 5.4, l: 8.8, top: 3.0, nose: 0.45, rake: 0.55, cabLen: 1.4, windows: 3, boxRole: 'paint', lamps: 'round', bumper: 'chrome' })
		const d = b.d
		const split = d.belt + 0.9
		b.slab('Upper colour', 'white', d.w + 0.02, split, d.top + 0.02, b.c2, b.zr - 0.08)
		b.slab('Upper colour cab', 'white', d.w + 0.02, d.top - 0.25, d.top + 0.02, b.c1 - 0.07, b.c2)
		b.ramp('Nose panel', 'white', d.w - 0.6, b.mid + 0.35, d.belt + 0.6, b.zf - 0.02, b.zf + 0.45, 'F')
		b.slab('Windscreen split', 'white', 0.14, d.belt, d.top, b.c1 - 0.3, b.c1 - 0.05)
		b.slab('Swage line', 'chrome', 0.05, split - 0.06, split, b.c1, b.zr - 0.2, { x: b.side + 0.02, m: true })
		// Pop-top tent
		b.slab('Pop top', 'accent', d.w - 1.2, d.top + 0.1, d.top + 0.75, b.c2 + 0.2, b.zr - 1.0)
		b.ramp('Pop top front', 'accent', d.w - 1.2, d.top + 0.1, d.top + 0.75, b.c2 - 0.5, b.c2 + 0.2, 'F')
		b.slab('Pop top lid', 'white', d.w - 1.0, d.top + 0.75, d.top + 0.85, b.c2 - 0.4, b.zr - 0.9)
		b.slab('Tent window', 'glass', 0.04, d.top + 0.3, d.top + 0.6, b.c2 + 0.8, b.zr - 1.6, { x: (d.w - 1.2) / 2 + 0.01, m: true })
		// Roof rack over the cab with luggage
		b.slab('Rack', 'chrome', d.w - 0.8, d.top + 0.1, d.top + 0.16, b.c1 - 0.2, b.c2 - 0.6)
		b.slab('Suitcase', 'cone', 1.4, d.top + 0.16, d.top + 0.7, b.c1, b.c2 - 0.8, { x: -0.8 })
		b.slab('Suitcase', 'red', 1.0, d.top + 0.16, d.top + 0.5, b.c1 + 0.1, b.c2 - 0.9, { x: 0.9 })
		b.slab('Awning', 'accent', 0.3, d.top - 0.1, d.top + 0.05, b.c2 + 0.4, b.zr - 0.5, { x: -(b.side + 0.1) })
		b.slab('Vent', 'chrome', 0.05, d.belt + 0.25, d.belt + 0.65, b.zr - 1.4, b.zr - 0.7, { x: b.side + 0.024, m: true })
		for (const [z] of [[b.zf + 1.6], [b.zr - 1.9]]) whitewall(b, d.r, z, b.side + 0.12)
		return dressVan(b, { caliper: false, role: 'chrome', n: 4 })
	}

	// Three-wheeler: one wheel at the front under a pointed nose, two at the back.
	function trike() {
		const w = 4.4, l = 6.4
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.45, belt = 0.6, top = 1.85
		b.slab('Body', 'paint', w, sill, belt, zf + 2.0, zr - 0.3)
		b.ramp('Nose top', 'paint', w - 1.4, belt - 0.35, belt, zf + 0.5, zf + 2.0, 'F')
		b.slab('Nose', 'paint', w - 1.4, sill + 0.4, belt - 0.35, zf + 0.5, zf + 2.0)
		b.ramp('Nose flank', 'paint', w, sill, belt, zf + 1.4, zf + 2.0, 'F')
		b.tube('Tail', 'paint', w, belt - sill, [0, (sill + belt) / 2, zr - 0.3])
		const cw = w - 0.8, waist = belt + 0.45
		b.slab('Cabin lower', 'paint', cw, belt, waist, zf + 2.3, zr - 0.9)
		rbox(b, 'Cabin', 'glass', cw - 0.1, waist, top, zf + 2.55, zr - 1.1, 0.35)
		b.ramp('Windscreen', 'glass', cw - 0.3, belt, top - 0.05, zf + 1.7, zf + 2.55, 'F')
		b.ramp('Rear glass', 'glass', cw - 0.3, waist, top - 0.05, zr - 1.1, zr - 0.8, 'R')
		rbox(b, 'Roof', 'accent', cw + 0.1, top - 0.02, top + 0.14, zf + 2.4, zr - 1.0, 0.07)
		for (const z of [zf + 2.5, zr - 1.15]) b.slab('Pillar', 'paint', 0.12, waist, top, z - 0.08, z + 0.08, { x: (cw - 0.1) / 2, m: true })
		b.slab('Door handle', 'chrome', 0.05, waist - 0.12, waist - 0.05, zf + 3.3, zf + 3.6, { x: cw / 2 + 0.02, m: true })
		b.slab('Belt line', 'chrome', 0.05, belt - 0.12, belt - 0.04, zf + 2.0, zr - 0.3, { x: side + 0.01, m: true })
		headlamps(b, 'round', 0.85, belt - 0.15, zf + 0.75, { d: 0.42 })
		b.tube('Front wheel', 'tire', 0.5, 1.1, [0, GROUND + 0.55, zf + 1.0], 'x')
		b.tube('Front rim', 'rim', 0.52, 0.66, [0, GROUND + 0.55, zf + 1.0], 'x')
		b.slab('Fork', 'dark', 0.8, GROUND + 0.55, sill + 0.5, zf + 0.9, zf + 1.1)
		b.tube('Tail light', 'tail', 0.08, 0.3, [side - 0.6, (sill + belt) / 2 + 0.1, zr + 0.2], 'z', { m: true })
		b.slab('Number plate', 'white', 0.8, sill + 0.2, sill + 0.45, zr + 0.15, zr + 0.22)
		axle(b, { r: 0.62, t: 0.5, z: zr - 1.4, face: side + 0.05, fender: { y0: sill }, fenderRise: 0.12 })
		return b
	}

	// Open two-seat roadster: long bonnet, tiny screen, seats behind humps, wire wheels.
	function roadster() {
		const w = 5.2, l = 8.4
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.5, belt = 0.55, r = 0.78
		rbox(b, 'Body', 'paint', w, sill, belt, zf + 0.5, zr - 0.5, 0.3)
		b.tube('Nose', 'paint', w - 0.1, belt - sill, [0, (sill + belt) / 2, zf + 0.5])
		b.tube('Tail', 'paint', w - 0.1, belt - sill, [0, (sill + belt) / 2, zr - 0.5])
		b.slab('Bonnet bulge', 'paint', 2.0, belt, belt + 0.18, zf + 0.6, zf + 3.8)
		b.ramp('Bonnet bulge front', 'paint', 2.0, belt, belt + 0.18, zf + 0.2, zf + 0.6, 'F')
		for (let i = 0; i < 4; i++) b.slab('Louvre', 'dark', 0.04, belt - 0.3, belt - 0.12, zf + 2.7 + i * 0.22, zf + 2.82 + i * 0.22, { x: side + 0.012, m: true })
		const sz = 1.25
		b.slab('Cockpit', 'dark', w - 1.0, belt - 0.05, belt + 0.02, zf + 4.1, zr - 2.0)
		cockpit(b, belt - 0.4, sz, zf + 4.6, 0.95)
		b.slab('Cockpit rim', 'seat', 0.12, belt, belt + 0.1, zf + 4.1, zr - 2.0, { x: side - 0.45, m: true })
		b.ramp('Windscreen', 'glass', w - 1.4, belt + 0.1, belt + 0.85, zf + 3.85, zf + 4.25, 'F')
		b.slab('Screen frame', 'chrome', w - 1.3, belt + 0.85, belt + 0.93, zf + 4.15, zf + 4.3)
		b.slab('Screen post', 'chrome', 0.08, belt, belt + 0.93, zf + 3.85, zf + 4.3, { x: (w - 1.3) / 2, m: true })
		for (const x of [0.95]) {
			b.tube('Hump', 'paint', 1.6, 0.8, [x, belt + 0.05, sz + 1.45], 'z', { m: true })
			b.ball('Hump end', 'paint', 0.8, [x, belt + 0.05, sz + 0.65], { m: true })
		}
		b.slab('Boot', 'paint', w - 0.4, belt, belt + 0.06, zr - 2.0, zr - 0.6)
		b.slab('Luggage rack', 'chrome', 1.8, belt + 0.1, belt + 0.16, zr - 1.6, zr - 0.6)
		b.slab('Racing stripe', 'accent', 0.6, belt + 0.18, belt + 0.2, zf + 0.6, zf + 3.8)
		b.tube('Racing roundel', 'white', 0.04, 1.0, [side + 0.02, (sill + belt) / 2 + 0.05, -0.1], 'x', { m: true })
		b.tube('Racing number', 'accent', 0.04, 0.6, [side + 0.04, (sill + belt) / 2 + 0.05, -0.1], 'x', { m: true })
		headlamps(b, 'round', side - 0.9, belt + 0.05, zf + 0.6, { d: 0.55 })
		b.slab('Grille', 'chrome', 1.2, sill + 0.15, belt - 0.15, zf - 0.03, zf + 0.06)
		for (let i = 0; i < 5; i++) b.slab('Grille bar', 'dark', 0.06, sill + 0.2, belt - 0.2, zf - 0.06, zf, { x: -0.4 + i * 0.2 })
		b.tube('Tail light', 'tail', 0.1, 0.32, [side - 0.75, belt - 0.15, zr - 0.04], 'z', { m: true })
		b.tube('Exhaust', 'chrome', 0.5, 0.2, [side - 1.2, sill + 0.02, zr - 0.1], 'z', { m: true })
		for (const z of [zf + 1.5, zr - 1.5]) {
			axle(b, { r, t: 0.62, z, face: side + 0.12, fender: { y0: sill }, rim: 'chrome' })
			spokes(b, { r, z, face: side + 0.12, role: 'chrome', caliper: false, n: 8, spokeW: 0.06 })
		}
		return b
	}

	// ───────────────────────────────── Neon Nights ─────────────────────────────────

	// Tall little box car: flat front and back, huge glass, roof rack and a neon strip.
	function kei() {
		const b = sedan({
			w: 4.5, l: 6.2, r: 0.64, tire: 0.6, belt: 0.55, hood: 0.1, trunk: 0, cab0: -2.25, cab1: 2.95, top: 2.55,
			rakeF: 0.5, rakeR: 0.08, inset: 0.18, nose: 'flat', tail: 'flat', lamps: 'none', bumper: 'dark', doors: 2,
			axF: -6.2 / 2 + 1.3, axR: 6.2 / 2 - 1.3, grille: false,
		})
		const d = b.d
		lampCluster(b, b.side - 0.65, b.mid + 0.2, b.zf + 0.05, 0.75, 0.3, { indicator: true })
		b.slab('Grille strip', 'glow', d.w - 2.4, b.mid + 0.12, b.mid + 0.2, b.zf, b.zf + 0.06)
		tailCluster(b, b.side - 0.45, d.belt + 0.4, b.zr, 0.55, 0.6)
		b.slab('Roof rack', 'dark', b.gw - 0.3, d.top + 0.25, d.top + 0.32, b.g0 + 0.3, b.g1 - 0.2)
		for (const z of [b.g0 + 0.3, b.g1 - 0.2]) b.slab('Rack foot', 'dark', 0.12, d.top + 0.12, d.top + 0.28, z - 0.06, z + 0.06, { x: b.gw / 2 - 0.25, m: true })
		b.slab('Cooler box', 'accent', 1.3, d.top + 0.32, d.top + 0.8, b.g0 + 0.5, b.g0 + 1.4, { x: 0.5 })
		b.slab('Sticker', 'accent', 0.04, d.sill + 0.25, d.belt - 0.1, -0.35, 0.35, { x: b.side + 0.012, m: true })
		b.slab('Front lip', 'dark', d.w + 0.1, d.sill - 0.14, d.sill - 0.04, b.zf - 0.2, b.zf + 0.6)
		b.slab('Underglow strip', 'glow', 0.04, d.sill - 0.05, d.sill + 0.02, b.zf + 1.0, b.zr - 1.0, { x: b.side - 0.1, m: true })
		b.tube('Exhaust', 'chrome', 0.5, 0.3, [b.side - 0.9, d.sill + 0.0, b.zr], 'z')
		return dress(b, { role: 'chrome', n: 6 })
	}

	// Drift coupe: over-fenders, ducktail, swan-neck wing, canards, livery stripe.
	function drift() {
		const b = sedan({
			w: 5.3, l: 8.7, r: 0.78, tire: 0.82, sill: -0.58, belt: 0.48, hood: 0.15, trunk: 0.18, cab0: -0.85, cab1: 2.45,
			top: 1.45, rakeF: 1.35, rakeR: 1.35, inset: 0.48, nose: 'chamfer', tail: 'chamfer', lamps: 'none',
			bumper: 'none', grille: false, tailLamps: false,
		})
		const d = b.d
		lampCluster(b, b.side - 0.75, b.mid + 0.02, b.zf + 0.08, 0.95, 0.16, { drl: true })
		tailCluster(b, b.side - 0.8, b.mid + 0.18, b.zr - 0.02, 1.2, 0.16)
		b.slab('Tail strip', 'tail', d.w - 2.8, b.mid + 0.14, b.mid + 0.22, b.zr - 0.08, b.zr + 0.02)
		// Over-fenders bolted on in the accent colour
		for (const z of [b.zf + 1.5, b.zr - 1.55]) {
			// An arch around the wheel: a block ahead of it, one behind it and a lip over the tyre
			const rr = d.r + 0.1, lipY = GROUND + 2 * d.r + 0.05
			b.slab('Over-fender', 'accent', 0.2, d.sill + 0.05, lipY + 0.14, z - 1.25, z - rr, { x: b.side + 0.2, m: true })
			b.slab('Over-fender', 'accent', 0.2, d.sill + 0.05, lipY + 0.14, z + rr, z + 1.25, { x: b.side + 0.2, m: true })
			b.slab('Over-fender lip', 'accent', 0.2, lipY, lipY + 0.14, z - rr - 0.05, z + rr + 0.05, { x: b.side + 0.2, m: true })
			for (const dz of [-1.05, 1.05]) b.ball('Rivet', 'chrome', 0.1, [b.side + 0.31, d.belt - 0.15, z + dz], { m: true })
		}
		b.slab('Splitter', 'dark', d.w + 0.2, d.sill - 0.12, d.sill - 0.04, b.zf - 0.25, b.zf + 0.7)
		b.slab('Intake', 'dark', d.w * 0.55, d.sill + 0.12, d.sill + 0.38, b.zf + 0.04, b.zf + 0.3)
		b.ramp('Canard', 'dark', 0.5, d.sill + 0.25, d.sill + 0.4, b.zf + 0.1, b.zf + 0.5, 'F', { x: b.side - 0.2, m: true })
		b.slab('Side skirt', 'dark', 0.14, d.sill - 0.08, d.sill + 0.14, b.zf + 2.6, b.zr - 2.6, { x: b.side + 0.04, m: true })
		for (let i = 0; i < 3; i++) b.slab('Bonnet vent', 'dark', 1.6, d.belt + d.hood, d.belt + d.hood + 0.03, b.zf + 1.4 + i * 0.22, b.zf + 1.52 + i * 0.22)
		b.ramp('Ducktail', 'paint', d.w - 0.4, d.belt + d.trunk, d.belt + d.trunk + 0.22, b.zr - 1.0, b.zr - 0.25, 'R')
		const wy = d.belt + d.trunk + 0.85
		b.slab('Wing', 'accent', d.w - 0.1, wy, wy + 0.1, b.zr - 1.05, b.zr - 0.3)
		b.slab('Wing plate', 'dark', 0.07, wy - 0.25, wy + 0.25, b.zr - 1.1, b.zr - 0.25, { x: d.w / 2 - 0.02, m: true })
		b.bar('Swan neck', 'dark', [1.0, d.belt + d.trunk, b.zr - 0.9], [1.0, wy + 0.1, b.zr - 0.55], 0.1, { m: true })
		b.ramp('Livery', 'accent', 0.04, d.sill + 0.12, d.belt - 0.06, b.zf + 2.2, b.zr - 2.3, 'R', { x: b.side + 0.012, m: true })
		b.slab('Roof scoop', 'dark', 0.9, d.top + 0.12, d.top + 0.3, b.g0 + 0.1, b.g0 + 0.7)
		b.tube('Exhaust', 'chrome', 0.5, 0.38, [-(b.side - 1.0), d.sill + 0.05, b.zr], 'z')
		b.slab('Tow hook', 'red', 0.14, d.sill + 0.0, d.sill + 0.2, b.zf - 0.35, b.zf - 0.05, { x: 1.4 })
		return dress(b, { n: 6, caliper: 'red' })
	}

	// Widebody tuner: huge flares, giant wing on tall uprights, roof scoop, diffuser with fins.
	function widebody() {
		const b = sedan({
			w: 5.5, l: 9.0, r: 0.8, rRear: 0.84, tire: 0.95, tireRear: 1.05, sill: -0.6, belt: 0.46, hood: 0.15, trunk: 0.18,
			cab0: -0.7, cab1: 2.6, top: 1.38, rakeF: 1.4, rakeR: 1.5, inset: 0.6, nose: 'chamfer', tail: 'chamfer',
			lamps: 'none', bumper: 'none', grille: false, tailLamps: false,
		})
		const d = b.d
		const flare = b.side + 0.4
		for (const z of [b.zf + 1.5, b.zr - 1.55]) {
			// The flare opens around the wheel: blocks ahead of and behind it, a lip over it
			const rr = (z > 0 ? d.rRear : d.r) + 0.12, lipY = GROUND + 2 * rr - 0.1
			b.slab('Flare', 'paint', 0.55, d.sill + 0.02, d.belt, z - 1.45, z - rr, { x: flare - 0.27, m: true })
			b.slab('Flare', 'paint', 0.55, d.sill + 0.02, d.belt, z + rr, z + 1.45, { x: flare - 0.27, m: true })
			b.slab('Flare lip', 'paint', 0.55, lipY, lipY + 0.2, z - rr - 0.1, z + rr + 0.1, { x: flare - 0.27, m: true })
			b.ramp('Flare front', 'paint', 0.55, d.sill + 0.02, d.belt, z - 1.85, z - 1.45, 'F', { x: flare - 0.27, m: true })
			b.ramp('Flare rear', 'paint', 0.55, d.sill + 0.02, d.belt, z + 1.45, z + 1.85, 'R', { x: flare - 0.27, m: true })
			b.tube('Wheel spacer', 'dark', 0.24, 0.5, [b.side + 0.29, GROUND + rr - 0.12, z], 'x', { m: true })
						for (const dz of [-1.0, 1.0]) b.ball('Bolt', 'chrome', 0.1, [flare + 0.02, d.belt - 0.1, z + dz], { m: true })
		}
		lampCluster(b, b.side - 0.8, b.mid + 0.02, b.zf + 0.08, 0.95, 0.14, { drl: true })
		tailCluster(b, b.side - 0.8, b.mid + 0.2, b.zr - 0.02, 1.25, 0.18)
		b.slab('Splitter', 'dark', d.w + 0.9, d.sill - 0.14, d.sill - 0.04, b.zf - 0.35, b.zf + 0.8)
		b.slab('Intake', 'dark', d.w * 0.6, d.sill + 0.08, d.sill + 0.4, b.zf + 0.02, b.zf + 0.3)
		b.slab('Intake mesh', 'chrome', d.w * 0.56, d.sill + 0.22, d.sill + 0.26, b.zf - 0.0, b.zf + 0.02)
		b.slab('Bonnet vent', 'dark', 1.8, d.belt + d.hood, d.belt + d.hood + 0.04, b.zf + 1.3, b.zf + 2.0)
		b.slab('Side skirt', 'accent', 0.16, d.sill - 0.1, d.sill + 0.14, b.zf + 2.8, b.zr - 2.8, { x: b.side + 0.25, m: true })
		b.slab('Roof scoop', 'paint', 1.0, d.top + 0.12, d.top + 0.4, b.g0 + 0.2, b.g0 + 1.0)
		b.slab('Roof scoop mouth', 'dark', 0.8, d.top + 0.16, d.top + 0.36, b.g0 + 0.16, b.g0 + 0.22)
		const wy = d.belt + d.trunk + 1.05
		b.slab('Wing', 'dark', d.w + 0.7, wy, wy + 0.12, b.zr - 1.2, b.zr - 0.25)
		b.slab('Wing flap', 'accent', d.w + 0.7, wy + 0.12, wy + 0.2, b.zr - 0.55, b.zr - 0.25)
		b.slab('Wing plate', 'accent', 0.08, wy - 0.35, wy + 0.3, b.zr - 1.3, b.zr - 0.15, { x: (d.w + 0.7) / 2, m: true })
		b.slab('Wing upright', 'dark', 0.12, d.belt + d.trunk, wy, b.zr - 0.9, b.zr - 0.5, { x: 1.3, m: true })
		b.slab('Diffuser', 'dark', d.w - 0.8, d.sill - 0.08, d.sill + 0.24, b.zr - 0.55, b.zr + 0.1)
		for (const x of [-1.2, -0.4, 0.4, 1.2]) b.slab('Diffuser fin', 'dark', 0.06, d.sill - 0.08, d.sill + 0.3, b.zr - 0.55, b.zr + 0.2, { x })
		b.tube('Exhaust', 'chrome', 0.5, 0.32, [0.25, d.sill + 0.12, b.zr], 'z', { m: true })
		b.slab('Number stripe', 'accent', 0.6, d.belt + d.hood, d.belt + d.hood + 0.025, b.zf + 0.9, d.cab0 + 0.3, { x: 0.55 })
		return dress(b, { n: 5, caliper: 'red', face: b.side + 0.17 })
	}

	// ─────────────────────────────── Heavy Hitters ───────────────────────────────

	// Farm tractor: giant rear wheels, small fronts, narrow bonnet, glass cab, exhaust stack.
	function tractor() {
		const w = 5.8, l = 8.2
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2
		const rF = 0.75, rR = 1.55, sill = -0.15, bw = 2.2
		b.slab('Frame', 'dark', bw - 0.4, sill - 0.3, sill + 0.2, zf + 0.4, zr - 1.2)
		rbox(b, 'Bonnet', 'paint', bw, sill, sill + 1.25, zf + 0.3, zf + 4.4, 0.3)
		b.slab('Grille', 'dark', bw - 0.3, sill + 0.15, sill + 1.05, zf + 0.2, zf + 0.32)
		for (let i = 0; i < 5; i++) b.slab('Grille bar', 'chrome', bw - 0.4, sill + 0.25 + i * 0.17, sill + 0.29 + i * 0.17, zf + 0.17, zf + 0.22)
		b.slab('Bonnet stripe', 'accent', 0.06, sill + 0.55, sill + 0.75, zf + 0.5, zf + 4.3, { x: bw / 2 + 0.01, m: true })
		headlamps(b, 'rect', bw / 2 - 0.35, sill + 1.1, zf + 0.2, { w: 0.45, h: 0.2 })
		b.slab('Front weights', 'dark', bw + 0.2, sill - 0.5, sill + 0.1, zf - 0.25, zf + 0.25)
		b.tube('Exhaust stack', 'chrome', 2.0, 0.26, [0.6, sill + 2.1, zf + 3.6], 'y')
		b.tube('Exhaust cap', 'dark', 0.2, 0.32, [0.6, sill + 3.15, zf + 3.6], 'y')
		// Cab on top of the rear axle
		const c0 = zf + 4.4, c1 = zr - 0.7, cb = sill + 1.25, ct = cb + 2.3
		b.slab('Cab floor', 'dark', w - 1.4, sill + 0.2, cb, c0, c1)
		b.slab('Cab glass', 'glass', w - 1.8, cb, ct, c0 + 0.1, c1 - 0.1)
		for (const z of [c0 + 0.1, c1 - 0.1]) b.slab('Cab post', 'paint', 0.14, cb, ct, z - 0.07, z + 0.07, { x: (w - 1.8) / 2, m: true })
		rbox(b, 'Cab roof', 'paint', w - 1.4, ct, ct + 0.25, c0 - 0.2, c1 + 0.1, 0.12)
		b.slab('Beacon', 'amber', 0.3, ct + 0.25, ct + 0.55, c1 - 0.5, c1 - 0.2, { x: 1.4 })
		b.slab('Seat', 'seat', 0.9, cb, cb + 0.9, c1 - 0.9, c1 - 0.4)
		b.tube('Steering wheel', 'dark', 0.08, 0.7, [0, cb + 1.0, c0 + 0.5], 'z', { rot: [-45, 90, 0] })
		// Wheels: big lugged rears under round mudguards, small fronts on a beam axle
		axle(b, { r: rF, t: 0.6, z: zf + 1.2, face: bw / 2 + 0.85, rim: 'accent', axle: true })
		axle(b, { r: rR, t: 1.15, z: zr - 1.7, face: side + 0.05, rim: 'accent', axle: true })
		for (let i = 0; i < 10; i++) {
			const a = i * 36, rad = (a * Math.PI) / 180
			b.add('Tyre lug', 'Box', 'tire', [side - 0.52, GROUND + rR + Math.cos(rad) * rR, zr - 1.7 + Math.sin(rad) * rR], [1.1, 0.25, 0.3], [a + 20, 0, 0], true)
		}
		b.slab('Mudguard', 'paint', 1.3, GROUND + rR * 2 + 0.1, GROUND + rR * 2 + 0.22, zr - 3.2, zr - 0.3, { x: side - 0.6, m: true })
		b.ramp('Mudguard front', 'paint', 1.3, GROUND + rR + 0.6, GROUND + rR * 2 + 0.22, zr - 3.6, zr - 3.2, 'F', { x: side - 0.6, m: true })
		b.slab('Hitch', 'dark', 0.6, sill - 0.2, sill + 0.15, zr - 0.6, zr + 0.2)
		b.slab('Tail light', 'tail', 0.25, cb - 0.1, cb + 0.15, c1 + 0.05, c1 + 0.12, { x: 1.3, m: true })
		return b
	}

	// Dump truck: truck cab with a tipper body that rises at the front, three axles.
	function dump(o = {}) {
		const b = truck({ w: 6.0, l: 10.8, r: 1.0, tire: 0.95, cabLen: 2.3, top: 2.45, lift: 0.25, bumper: 'dark', axR: 10.8 / 2 - 3.5 })
		const d = b.d
		const t0 = b.b0 + 0.05, t1 = b.zr + 0.15, tb = b.wallTop - 0.2, tt = tb + 1.6
		b.slab('Tipper floor', 'dark', d.w - 0.2, tb - 0.15, tb + 0.05, t0, t1)
		b.slab('Tipper side', 'accent', 0.22, tb, tt, t0 + 0.4, t1, { x: d.w / 2 - 0.21, m: true })
		b.ramp('Tipper side front', 'accent', 0.22, tb, tt, t0, t0 + 0.4, 'F', { x: d.w / 2 - 0.21, m: true })
		b.slab('Tipper front', 'accent', d.w - 0.2, tb, tt + 0.5, t0, t0 + 0.25)
		b.ramp('Cab guard', 'accent', d.w - 0.2, tt + 0.3, tt + 0.5, t0 - 1.0, t0, 'F')
		b.slab('Tailgate', 'accent', d.w - 0.6, tb, tt - 0.1, t1 - 0.2, t1)
		for (const z of [t0 + 1.2, t0 + 2.4, t0 + 3.6]) b.slab('Tipper rib', 'dark', 0.08, tb + 0.1, tt, z - 0.08, z + 0.08, { x: d.w / 2 - 0.06, m: true })
		b.slab('Gravel', 'cone', d.w - 0.7, tt - 0.6, tt - 0.2, t0 + 0.4, t1 - 0.4)
		b.slab('Gravel heap', 'cone', d.w - 1.8, tt - 0.25, tt + 0.05, t0 + 1.2, t1 - 1.2)
		hazard(b, d.w - 0.6, tb + 0.1, tb + 0.45, t1 + 0.02, 8)
		b.slab('Marker lights', 'amber', 2.2, b.top + 0.14, b.top + 0.24, b.c1 - 0.05, b.c1 + 0.15)
		wheels(b, { r: d.r, t: d.tire, z: b.zr - 1.25, face: b.face, caliper: 'dark', role: 'chrome' })
		if (o.plow) {
			// Snow plow: a blade angled a few degrees, kept close to the bumper so it stays near the
			// car's collision box (the jam packs cars 4 studs apart), on two arms; beacons on the cab.
			const by = b.sill + 0.5, yaw = 4, t = 0.3, bw = d.w + 0.2, zc = b.zf - 0.5
			const sin = Math.sin((yaw * Math.PI) / 180), cos = Math.cos((yaw * Math.PI) / 180)
			// World position of a point given in the blade's own frame (x across it, z through it).
			const onBlade = (x, z) => [x * cos + z * sin, zc - x * sin + z * cos]
			b.add('Plow blade', 'Box', 'accent', [0, (b.sill - 0.4 + by + 0.8) / 2, zc], [bw, by + 1.2 - b.sill, t], [0, yaw, 0], false)
			b.add('Plow edge', 'Box', 'dark', [0, b.sill - 0.42, zc - 0.05], [bw, 0.16, t], [0, yaw, 0], false)
			for (let i = 0; i < 5; i++) {
				const [x, z] = onBlade(-2.4 + i * 1.2, -t / 2 - 0.02)
				b.add('Blade stripe', 'Box', i % 2 ? 'white' : 'dark', [x, by + 0.3, z], [0.6, 0.4, 0.04], [0, yaw, 0], false)
			}
			for (const xw of [-1.2, 1.2]) {
				const [, z] = onBlade(xw / cos, t / 2)
				b.bar('Plow arm', 'dark', [xw, b.sill + 0.05, z], [xw, b.sill + 0.1, b.zf + 0.4], 0.24)
			}
			b.tube('Beacon', 'amber', 0.4, 0.44, [1.4, b.top + 0.4, b.c1 + 0.4], 'y', { m: true })
		}
		return dressTruck(b, { caliper: 'dark', role: 'chrome' })
	}

	// Armoured cash truck: slab sides covered in rivets, slit windows, roof hatch, bull bar.
	function armored() {
		const b = van({ w: 5.9, l: 9.8, top: 3.1, nose: 1.4, rake: 0.7, cabLen: 1.4, boxRole: 'paint', lamps: 'rect', bumper: 'dark', r: 0.9 })
		const d = b.d
		rbox(b, 'Armour roof', 'paint', d.w, d.top - 0.1, d.top + 0.3, b.c2, b.zr - 0.1, 0.25)
		for (let row = 0; row < 2; row++) {
			for (let i = 0; i < 5; i++) {
				b.ball('Rivet', 'chrome', 0.12, [b.side + 0.03, d.belt + 0.3 + row * 1.7, b.c2 + 0.3 + i * ((b.zr - b.c2 - 0.6) / 4)], { m: true })
			}
		}
		b.slab('Armour panel', 'accent', 0.05, d.belt + 0.6, d.belt + 1.6, b.c2 + 0.4, b.zr - 0.5, { x: b.side + 0.012, m: true })
		b.slab('Gun-slit window', 'glass', 0.05, d.belt + 1.8, d.belt + 1.98, b.c2 + 0.8, b.c2 + 2.0, { x: b.side + 0.016, m: true })
		b.slab('Roof hatch', 'dark', 1.2, d.top + 0.3, d.top + 0.45, b.c2 + 1.0, b.c2 + 2.2)
		for (const y of [d.sill + 0.12, d.belt + 0.4]) b.tube('Bull bar', 'dark', d.w - 0.8, 0.18, [0, y, b.zf - 0.46])
		for (const x of [1.2]) b.slab('Bull bar post', 'dark', 0.22, d.sill, d.belt + 0.55, b.zf - 0.55, b.zf + 0.1, { x, m: true })
		b.slab('Rear doors', 'paint', d.w - 0.5, d.belt + 0.05, d.top - 0.2, b.zr - 0.14, b.zr - 0.04)
		b.slab('Door bar', 'chrome', d.w - 1.0, d.belt + 1.0, d.belt + 1.15, b.zr - 0.05, b.zr + 0.04)
		b.slab('Vault wheel', 'chrome', 0.1, d.belt + 0.8, d.belt + 1.4, b.zr - 0.04, b.zr + 0.05, { x: 0.0 })
		b.tube('Vault dial', 'chrome', 0.1, 0.8, [0, d.belt + 1.6, b.zr], 'z')
		b.slab('Beacon', 'amber', 0.4, d.top + 0.3, d.top + 0.55, b.c2 + 0.1, b.c2 + 0.5, { x: 1.9, m: true })
		return dressVan(b, { caliper: 'dark', role: 'chrome', n: 8 })
	}

	// Six-wheeled off-roader: lifted crew cab, third axle, roll cage, light bar and snorkel.
	function sixWheel() {
		const b = truck({ w: 6.0, l: 11.4, r: 1.1, tire: 1.0, lift: 0.65, top: 2.15, cab0: -2.5, cabLen: 3.4, rakeF: 0.6, bumper: 'dark', lamps: 'round', rim: 'accent', axR: 11.4 / 2 - 3.45 })
		const d = b.d
		wheels(b, { r: d.r, t: d.tire, z: b.zr - 1.1, face: b.face, rim: 'accent', axle: true, caliper: false, role: 'dark' })
		const cz0 = b.b0 + 0.3, cz1 = b.zr - 0.5, cy = b.wallTop + 1.4
		for (const z of [cz0, cz1]) {
			b.tube('Cage hoop', 'dark', d.w - 1.0, 0.22, [0, cy, z])
			b.bar('Cage leg', 'dark', [b.side - 0.5, b.belt, z], [b.side - 0.5, cy, z], 0.22, { m: true, round: true })
		}
		b.bar('Cage rail', 'dark', [b.side - 0.5, cy, cz0], [b.side - 0.5, cy, cz1], 0.2, { m: true, round: true })
		b.tube('Spare', 'tire', 1.0, 2.0, [0, b.belt + 0.56, cz1 - 1.6], 'y')
		b.slab('Light bar', 'dark', b.gw, b.top + 0.18, b.top + 0.42, b.c1 - 0.05, b.c1 + 0.2)
		for (const x of [0.4, 1.2, 2.0]) b.slab('Light pod', 'light', 0.5, b.top + 0.21, b.top + 0.39, b.c1 - 0.08, b.c1 - 0.03, { x: x - 0.05, m: true })
		b.tube('Snorkel', 'dark', 1.9, 0.28, [b.gw / 2 + 0.15, b.belt + 0.95, b.c1 - 0.25], 'y')
		b.slab('Bash plate', 'chrome', d.w - 1.6, b.sill - 0.3, b.sill - 0.05, b.zf - 0.1, b.zf + 1.2)
		b.slab('Winch', 'dark', 1.4, b.sill + 0.0, b.sill + 0.35, b.zf - 0.35, b.zf - 0.05)
		b.slab('Side stripe', 'accent', 0.04, b.sill + 0.3, b.sill + 0.48, b.zf + 0.8, b.zr - 0.4, { x: b.side + 0.012, m: true })
		return dressTruck(b, { caliper: false, role: 'dark', n: 6 })
	}

	// ──────────────────────────────── Future Shock ────────────────────────────────

	// Electric pod: one smooth rounded shell, wraparound glass, light blades, covered wheels.
	function pod() {
		const w = 4.8, l = 6.6
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.5, belt = 0.55, top = 1.9, r = 0.68
		rbox(b, 'Shell', 'paint', w, sill, belt, zf + 0.7, zr - 0.6, 0.4)
		b.tube('Shell nose', 'paint', w - 0.2, belt - sill, [0, (sill + belt) / 2, zf + 0.7])
		b.tube('Shell tail', 'paint', w - 0.2, belt - sill, [0, (sill + belt) / 2, zr - 0.6])
		b.slab('Door', 'paint', w - 0.3, belt, belt + 0.4, zf + 1.4, zr - 1.2)
		rbox(b, 'Glass', 'glass', w - 0.5, belt + 0.4, top, zf + 1.5, zr - 1.3, 0.55)
		b.ramp('Windscreen', 'glass', w - 0.5, belt, top - 0.2, zf + 0.5, zf + 1.5, 'F')
		b.ramp('Rear glass', 'glass', w - 0.5, belt, top - 0.2, zr - 1.3, zr - 0.6, 'R')
		rbox(b, 'Roof', 'paint', w - 0.9, top - 0.05, top + 0.1, zf + 1.3, zr - 1.1, 0.08)
		b.slab('Roof blade', 'accent', 0.8, top + 0.1, top + 0.14, zf + 1.4, zr - 1.2)
		for (const z of [zf + 1.5, (zf + zr) / 2 - 0.1, zr - 1.3]) b.slab('Pillar', 'paint', 0.12, belt + 0.4, top - 0.55, z - 0.08, z + 0.08, { x: (w - 0.5) / 2 + 0.01, m: true })
		b.slab('Front blade', 'light', w - 0.6, belt - 0.12, belt - 0.04, zf + 0.38, zf + 0.46)
		b.slab('Rear blade', 'tail', w - 0.6, belt - 0.12, belt - 0.04, zr - 0.36, zr - 0.28)
		b.slab('Side glow', 'glow', 0.04, sill + 0.1, sill + 0.16, zf + 1.2, zr - 1.2, { x: side + 0.012, m: true })
		b.slab('Charge port', 'glow', 0.04, belt - 0.35, belt - 0.15, zr - 1.1, zr - 0.8, { x: side + 0.014 })
		for (const z of [zf + 1.35, zr - 1.3]) {
			axle(b, { r, t: 0.55, z, face: side + 0.05, fender: { y0: sill }, fenderRise: 0.1, rim: 'accent' })
			b.tube('Aero cover', 'accent', 0.05, r * 1.1, [side + 0.1, GROUND + r, z], 'x', { m: true })
			b.tube('Aero hub', 'dark', 0.05, r * 0.3, [side + 0.13, GROUND + r, z], 'x', { m: true })
		}
		return b
	}

	// Hover car: no wheels. Low lifting body over four glowing pads, twin tail fins, a bubble canopy.
	function hover() {
		const w = 5.6, l = 9.0
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.25, belt = 0.55, top = 1.5
		b.glow = { width: 3.2, length: 6.0, z: 0 }
		rbox(b, 'Hull', 'paint', w - 0.8, sill, belt, zf + 2.0, zr - 0.6, 0.35)
		b.ramp('Nose', 'paint', w - 0.8, sill, belt, zf + 0.2, zf + 2.0, 'F')
		b.ramp('Tail', 'paint', w - 0.8, sill, belt, zr - 0.6, zr, 'R')
		// Side pods with the lift pads under them
		for (const z of [zf + 2.0, zr - 2.2]) {
			b.tube('Pod', 'accent', 2.4, 1.1, [side - 0.55, sill + 0.15, z], 'z', { m: true })
			b.ball('Pod nose', 'accent', 1.1, [side - 0.55, sill + 0.15, z - 1.2], { m: true })
			b.tube('Lift pad', 'dark', 0.2, 1.2, [side - 0.55, sill - 0.45, z], 'y', { m: true })
			b.tube('Lift glow', 'glow', 0.06, 0.9, [side - 0.55, sill - 0.57, z], 'y', { m: true })
		}
		rbox(b, 'Canopy', 'glass', 2.6, belt, top, zf + 2.6, zr - 2.6, 0.5)
		b.ramp('Canopy front', 'glass', 2.6, belt, top - 0.1, zf + 1.6, zf + 2.6, 'F')
		b.ramp('Canopy back', 'glass', 2.6, belt, top - 0.1, zr - 2.6, zr - 1.6, 'R')
		b.slab('Canopy rib', 'accent', 0.2, top - 0.02, top + 0.06, zf + 2.4, zr - 2.4)
		for (const x of [1.1]) {
			b.ramp('Tail fin', 'accent', 0.12, belt, belt + 1.2, zr - 1.9, zr - 0.2, 'F', { x, m: true })
		}
		b.tube('Thruster', 'chrome', 0.8, 0.8, [0.7, belt - 0.1, zr - 0.2], 'z', { m: true })
		b.tube('Thruster glow', 'glow', 0.05, 0.6, [0.7, belt - 0.1, zr + 0.22], 'z', { m: true })
		b.slab('Front blade', 'light', w - 1.8, -0.02, 0.06, zf + 0.8, zf + 0.95)
		b.slab('Rear blade', 'tail', 0.8, belt - 0.13, belt - 0.05, zr - 0.6, zr - 0.5, { x: 1.6, m: true })
		return b
	}

	// Concept hypercar: cab-forward canopy, long tail with a centre fin, light blades, active wing.
	function hyper(o = {}) {
		const w = 6.0, l = 9.6
		const b = new Body(w, l)
		const zf = -l / 2, zr = l / 2, side = w / 2, sill = -0.62, belt = 0.3, top = 1.12
		b.slab('Floor', 'dark', w - 0.4, sill, sill + 0.08, zf + 0.6, zr - 0.3)
		b.ramp('Nose', 'paint', w - 1.2, sill + 0.06, belt - 0.05, zf + 0.1, zf + 2.1, 'F')
		b.slab('Nose sides', 'paint', 0.9, sill + 0.06, belt + 0.05, zf + 0.6, zf + 2.6, { x: side - 0.45, m: true })
		b.ramp('Nose side top', 'paint', 0.9, belt - 0.15, belt + 0.05, zf + 0.2, zf + 0.6, 'F', { x: side - 0.45, m: true })
		rbox(b, 'Tub', 'paint', w, sill + 0.06, belt + 0.1, zf + 2.1, zr - 0.6, 0.25)
		// Teardrop canopy
		rbox(b, 'Canopy', 'glass', w - 2.0, belt + 0.1, top, zf + 3.1, zr - 3.6, 0.38)
		b.ramp('Canopy front', 'glass', w - 2.0, belt + 0.1, top - 0.05, zf + 1.9, zf + 3.1, 'F')
		b.ramp('Canopy tail', 'paint', w - 2.0, belt + 0.1, top - 0.05, zr - 3.6, zr - 1.4, 'R')
		b.slab('Canopy spine', 'accent', 0.3, top - 0.02, top + 0.06, zf + 2.6, zr - 3.0)
		// Haunches over the rear wheels and side intakes
		b.slab('Haunch', 'paint', 1.2, belt + 0.1, belt + 0.45, zr - 3.4, zr - 0.7, { x: side - 0.6, m: true })
		b.ramp('Haunch front', 'paint', 1.2, belt + 0.1, belt + 0.45, zr - 4.2, zr - 3.4, 'F', { x: side - 0.6, m: true })
		b.ramp('Side intake', 'dark', 0.05, sill + 0.2, belt, zr - 4.6, zr - 3.6, 'R', { x: side + 0.012, m: true })
		b.slab('Side blade', 'accent', 0.06, sill + 0.08, sill + 0.24, zf + 2.4, zr - 2.0, { x: side + 0.02, m: true })
		b.ramp('Centre fin', 'accent', 0.1, belt + 0.1, belt + 0.95, zr - 3.0, zr - 0.6, 'F')
		// Light blades front and back
		b.slab('Front blade', 'light', w - 1.4, belt - 0.2, belt - 0.12, zf + 0.6, zf + 0.7)
		b.ramp('Headlamp', 'light', 0.9, belt - 0.05, belt + 0.05, zf + 0.3, zf + 0.75, 'F', { x: side - 0.5, m: true })
		b.slab('Rear blade', 'tail', w - 0.6, belt - 0.05, belt + 0.05, zr - 0.64, zr - 0.56)
		b.slab('Diffuser', 'dark', w - 1.2, sill - 0.08, sill + 0.25, zr - 0.7, zr + 0.05)
		for (const x of [-1.5, -0.75, 0, 0.75, 1.5]) b.slab('Diffuser fin', 'dark', 0.06, sill - 0.08, sill + 0.32, zr - 0.7, zr + 0.15, { x })
		b.slab('Splitter', 'dark', w + 0.1, sill - 0.08, sill + 0.0, zf - 0.15, zf + 1.0)
		const wy = belt + (o.track ? 1.25 : 0.55)
		if (o.track) {
			// Track version: big wing on swan necks, roof scoop, dive planes, livery
			b.slab('Wing', 'dark', w + 0.3, wy, wy + 0.14, zr - 1.4, zr - 0.3)
			b.slab('Wing flap', 'accent', w + 0.3, wy + 0.14, wy + 0.24, zr - 0.7, zr - 0.3)
			b.slab('Wing plate', 'accent', 0.08, wy - 0.4, wy + 0.35, zr - 1.5, zr - 0.2, { x: (w + 0.3) / 2, m: true })
			b.bar('Swan neck', 'dark', [0.9, belt + 0.1, zr - 1.2], [0.9, wy + 0.14, zr - 0.8], 0.12, { m: true })
			b.slab('Roof scoop', 'dark', 0.8, top + 0.0, top + 0.35, zf + 3.4, zf + 4.2)
			b.ramp('Dive plane', 'dark', 0.6, sill + 0.15, sill + 0.35, zf + 0.15, zf + 0.6, 'F', { x: side - 0.3, m: true })
			b.slab('Livery', 'accent', 0.8, belt + 0.09, belt + 0.11, zf + 0.4, zf + 2.0)
			b.tube('Race roundel', 'white', 0.04, 1.0, [side + 0.03, sill + 0.55, zf + 4.4], 'x', { m: true })
		} else {
			b.slab('Active wing', 'accent', w - 1.4, wy, wy + 0.08, zr - 1.2, zr - 0.6)
			b.slab('Wing stalk', 'dark', 0.1, belt + 0.1, wy, zr - 1.0, zr - 0.8, { x: 0.8, m: true })
		}
		b.tube('Exhaust', 'chrome', 0.4, 0.42, [0, sill + 0.4, zr - 0.1], 'z')
		const rF = 0.8, rR = 0.86
		for (const [z, r, t] of [[zf + 1.75, rF, 0.82], [zr - 1.8, rR, 1.0]]) {
			axle(b, { r, t, z, face: side + 0.06, fender: { y0: sill + 0.06 }, fenderRise: 0.08, rim: 'dark' })
			spokes(b, { r, z, face: side + 0.06, role: o.track ? 'accent' : 'chrome', caliper: 'red', n: 7, spokeW: 0.1 })
		}
		return b
	}

	// ─────────────────────── Showroom (game-pass candidates) ───────────────────────

	// Grand tourer: very long bonnet, fastback, chrome window line, quad pipes, lit grille.
	function grand() {
		const b = sedan({
			w: 5.7, l: 10.2, r: 0.84, rRear: 0.88, tire: 0.85, tireRear: 0.95, sill: -0.56, belt: 0.5, hood: 0.18, trunk: 0.16,
			cab0: 0.0, cab1: 3.4, top: 1.48, rakeF: 1.45, rakeR: 1.9, inset: 0.52, nose: 'chamfer', tail: 'round',
			lamps: 'none', bumper: 'none', grille: false, axF: -10.2 / 2 + 1.8, axR: 10.2 / 2 - 1.75,
		})
		const d = b.d
		lampCluster(b, b.side - 0.95, b.mid + 0.04, b.zf + 0.08, 1.0, 0.16, { drl: true })
		b.slab('Grille', 'dark', 2.2, d.sill + 0.12, b.mid - 0.06, b.zf + 0.04, b.zf + 0.14)
		for (let i = 0; i < 3; i++) b.slab('Grille slat', 'chrome', 2.1, d.sill + 0.18 + i * 0.12, d.sill + 0.22 + i * 0.12, b.zf + 0.01, b.zf + 0.06)
		b.slab('Grille glow', 'glow', 2.3, b.mid - 0.06, b.mid - 0.01, b.zf + 0.02, b.zf + 0.14)
		for (let i = 0; i < 6; i++) b.slab('Bonnet louvre', 'dark', 0.5, d.belt + d.hood, d.belt + d.hood + 0.03, b.zf + 1.6 + i * 0.2, b.zf + 1.7 + i * 0.2, { x: 1.2, m: true })
		b.slab('Window line', 'chrome', b.gw + 0.12, d.belt - 0.02, d.belt + 0.04, b.g0 - 0.6, b.g1 + 0.8)
		b.slab('Side vent', 'chrome', 0.05, d.belt - 0.35, d.belt - 0.15, b.zf + 2.4, b.zf + 3.1, { x: b.side + 0.014, m: true })
		b.slab('Side strake', 'accent', 0.04, d.sill + 0.12, d.sill + 0.22, b.zf + 2.4, b.zr - 2.2, { x: b.side + 0.012, m: true })
		b.slab('Tail light bar', 'tail', d.w - 1.0, b.mid + 0.2, b.mid + 0.3, b.zr - 0.1, b.zr + 0.01)
		b.slab('Lip spoiler', 'paint', d.w - 0.8, d.belt + d.trunk, d.belt + d.trunk + 0.12, b.zr - 1.3, b.zr - 0.9)
		b.slab('Diffuser', 'dark', d.w - 1.2, d.sill - 0.08, d.sill + 0.22, b.zr - 0.6, b.zr + 0.05)
		for (const x of [0.65, 1.25]) b.tube('Exhaust', 'chrome', 0.4, 0.28, [x, d.sill + 0.08, b.zr - 0.05], 'z', { m: true })
		b.slab('Splitter', 'dark', d.w + 0.1, d.sill - 0.1, d.sill - 0.02, b.zf - 0.15, b.zf + 0.8)
		return dress(b, { n: 7, spokeW: 0.1, role: 'chrome', caliper: 'accent' })
	}

	// Luxury SUV: tall estate on air suspension, giant chrome grille, roof rails, running boards.
	function luxSuv() {
		const b = truck({ w: 6.0, l: 10.0, r: 1.0, tire: 0.9, lift: 0.15, top: 2.45, cab0: -1.9, rakeF: 0.9, rakeR: 0.35, wagon: true, bumper: 'paint', lamps: 'rect' })
		const d = b.d
		b.slab('Grand grille', 'chrome', 2.6, b.sill + 0.15, b.belt + 0.25, b.zf + 0.02, b.zf + 0.18)
		for (let i = 0; i < 7; i++) b.slab('Grille bar', 'dark', 0.06, b.sill + 0.22, b.belt + 0.18, b.zf - 0.01, b.zf + 0.04, { x: -1.05 + i * 0.35 })
		lampCluster(b, b.side - 0.7, b.mid + 0.3, b.zf + 0.12, 0.9, 0.18, { drl: true })
		b.slab('Fog light', 'light', 0.4, b.sill + 0.0, b.sill + 0.12, b.zf - 0.14, b.zf - 0.08, { x: b.side - 0.8, m: true })
		b.slab('Roof rail', 'chrome', 0.12, b.top + 0.14, b.top + 0.3, b.c1 + 0.3, b.c2 - 0.1, { x: b.gw / 2 - 0.15, m: true })
		b.slab('Running board', 'chrome', 0.5, b.sill - 0.18, b.sill - 0.06, b.axF + 1.1, b.axR - 1.1, { x: b.side + 0.1, m: true })
		b.slab('Chrome belt', 'chrome', 0.04, b.belt - 0.08, b.belt - 0.02, b.zf + 0.5, b.zr - 0.3, { x: b.side + 0.014, m: true })
		b.slab('Lower cladding', 'accent', 0.04, b.sill + 0.05, b.sill + 0.25, b.zf + 0.4, b.zr - 0.3, { x: b.side + 0.012, m: true })
		b.slab('Tail light bar', 'tail', d.w - 1.0, b.belt + 0.1, b.belt + 0.2, b.zr - 0.4, b.zr - 0.3)
		b.slab('Spoiler', 'paint', b.gw, b.top + 0.05, b.top + 0.16, b.zr - 0.6, b.zr - 0.2)
		for (const x of [0.6, 1.2]) b.tube('Exhaust', 'chrome', 0.4, 0.26, [x, b.sill - 0.05, b.zr - 0.05], 'z', { m: true })
		b.slab('Panorama roof', 'glass', b.gw - 0.6, b.top + 0.12, b.top + 0.16, b.c1 + 0.4, b.c2 - 0.6)
		return dressTruck(b, { n: 7, spokeW: 0.11, role: 'chrome', caliper: 'accent' })
	}

	return {
		Cruiser: cruiser, Ambulance: ambulance, Garbage: garbage, Mixer: mixer, FireTruck: fireTruck,
		Bubble: bubble, Finner: finner, Camper: camper, Trike: trike, Roadster: roadster,
		Kei: kei, Drift: drift, Widebody: widebody,
		Tractor: tractor, Dump: () => dump(), Plow: () => dump({ plow: true }), Armored: armored, SixWheel: sixWheel,
		Pod: pod, Hover: hover, Hyper: () => hyper(), Track: () => hyper({ track: true }),
		Grand: grand, LuxSuv: luxSuv,
	}
}
