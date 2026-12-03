// Renders the collection cars to PNG sheets without Roblox Studio (headless Chromium + three.js).
//   node tools/car-preview/preview.js            every car in src/shared/CarCatalog.luau
//   node tools/car-preview/preview.js Taxi Bus   only these body styles or car ids
// Output: tools/car-preview/out/sheet-N.png. Setup once: cd tools/car-preview && npm install --ignore-scripts
// (Playwright comes with the cloud container; elsewhere: npm install playwright.)
//
// It draws the same boxes, wedges, cylinders and balls CarBody.luau creates, with flat colours.
// Roblox lighting, reflections and neon glow are NOT reproduced: use it to judge shape and colour,
// then check the real thing in Studio.
'use strict'
const fs = require('fs')
const path = require('path')
const { chromium } = require('playwright')
const { buildAll, GROUND } = require('./designs')

const ROOT = path.join(__dirname, '..', '..')
const want = process.argv.slice(2)

// Reads id, label, body, rarity and colours out of CarCatalog.luau (one car per `{ id = ... }` row).
function readCatalog() {
	const text = fs.readFileSync(path.join(ROOT, 'src', 'shared', 'CarCatalog.luau'), 'utf8')
	const cars = []
	for (const chunk of text.split(/\{\s*id\s*=/).slice(1)) {
		const str = (key) => (chunk.match(new RegExp(key + '\\s*=\\s*"([^"]+)"')) || [])[1]
		const rgb = (key) => {
			const m = chunk.match(new RegExp(key + '\\s*=\\s*rgb\\((\\d+),\\s*(\\d+),\\s*(\\d+)\\)'))
			return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null
		}
		const id = (chunk.match(/^\s*"([^"]+)"/) || [])[1]
		if (id) cars.push({ id, label: str('label'), body: str('body'), rarity: str('rarity') || '', finish: str('finish') || 'Gloss', color: rgb('color'), accent: rgb('accent') })
	}
	return cars
}

async function main() {
	const bodies = buildAll()
	let cars = readCatalog().filter((c) => bodies[c.body])
	const listed = new Set(cars.map((c) => c.body))
	for (const name of Object.keys(bodies)) {
		if (!listed.has(name)) cars.push({ id: name, label: '(no catalog car)', body: name, rarity: '', finish: 'Gloss', color: [200, 60, 50], accent: [245, 245, 240] })
	}
	if (want.length) cars = cars.filter((c) => want.includes(c.id) || want.includes(c.body))
	const payload = cars.map((c) => {
		const body = bodies[c.body]
		let top = 0
		for (const r of body.rows) top = Math.max(top, r.pos[1] + Math.max(...r.size) / 2) // rough: only to back the camera off tall bodies
		return { ...c, rows: body.rows, length: body.length, width: body.width, glow: body.glow, height: top - GROUND }
	})

	const browser = await chromium.launch({ args: ['--use-gl=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] })
	const page = await browser.newPage({ viewport: { width: 1640, height: 900 }, deviceScaleFactor: 1 })
	await page.route('http://preview.local/**', (route) => {
		const name = new URL(route.request().url()).pathname.slice(1)
		if (name === '') return route.fulfill({ contentType: 'text/html', body: '<body style="margin:0;background:#1b2130"></body>' })
		route.fulfill({ contentType: 'text/javascript', path: path.join(__dirname, 'node_modules', 'three', 'build', name) })
	})
	await page.goto('http://preview.local/')
	page.on('console', (m) => console.log('[page]', m.text()))
	const perSheet = 6
	fs.mkdirSync(path.join(__dirname, 'out'), { recursive: true })
	for (let s = 0; s * perSheet < payload.length; s++) {
		const batch = payload.slice(s * perSheet, (s + 1) * perSheet)
		await page.evaluate(draw, { cars: batch, ground: GROUND })
		const file = path.join(__dirname, 'out', `sheet-${s + 1}.png`)
		await page.locator('#sheet').screenshot({ path: file })
		console.log(file, batch.map((c) => c.id).join(', '))
	}
	await browser.close()
}

// Runs in the page.
async function draw({ cars, ground }) {
	const THREE = await import('http://preview.local/three.module.js')
	const TW = 410, TH = 270, COLS = 4
	const rowsN = Math.ceil((cars.length * 2) / COLS)
	document.body.innerHTML = ''
	const sheet = document.createElement('div')
	sheet.id = 'sheet'
	sheet.style.cssText = `position:relative;width:${TW * COLS}px;height:${TH * rowsN}px;font:600 13px sans-serif;color:#fff`
	document.body.appendChild(sheet)
	const canvas = document.createElement('canvas')
	sheet.appendChild(canvas)
	const renderer = new THREE.WebGLRenderer({ canvas, antialias: true, preserveDrawingBuffer: true })
	renderer.setSize(TW * COLS, TH * rowsN)
	renderer.setScissorTest(true)

	const FIXED = {
		dark: 0x1d212e, glass: 0x20303c, chrome: 0xd3dae2, light: 0xfff6d0, tail: 0xf23a3e, tire: 0x15171c,
		rim: 0xbecdd8, white: 0xf4f1e6, amber: 0xffb02e, red: 0xe2362f, seat: 0x3a2a22, cone: 0xd9a35e,
	}
	const FINISH = { Matte: [0.9, 0], Gloss: [0.45, 0.1], Metallic: [0.3, 0.5], Pearl: [0.22, 0.35], Chrome: [0.08, 1], Gold: [0.15, 1] }
	const wedge = new THREE.BufferGeometry()
	// Roblox WedgePart in a unit box: full bottom, full back (+Z), slope from bottom-front to top-back.
	const v = [[-0.5, -0.5, -0.5], [0.5, -0.5, -0.5], [-0.5, -0.5, 0.5], [0.5, -0.5, 0.5], [-0.5, 0.5, 0.5], [0.5, 0.5, 0.5]]
	const tris = [[0, 1, 3], [0, 3, 2], [2, 3, 5], [2, 5, 4], [0, 4, 5], [0, 5, 1], [0, 2, 4], [1, 5, 3]]
	wedge.setAttribute('position', new THREE.Float32BufferAttribute(tris.flat().flatMap((i) => v[i]), 3))
	wedge.computeVertexNormals()
	const box = new THREE.BoxGeometry(1, 1, 1)
	const cyl = new THREE.CylinderGeometry(0.5, 0.5, 1, 28).rotateZ(Math.PI / 2) // along X, like Roblox
	const ball = new THREE.SphereGeometry(0.5, 24, 16)
	const rad = Math.PI / 180

	cars.forEach((car, index) => {
		const scene = new THREE.Scene()
		scene.background = new THREE.Color(0x232b3d)
		scene.add(new THREE.HemisphereLight(0xdfe8ff, 0x6a6660, 1.6))
		const sun = new THREE.DirectionalLight(0xfff2dc, 1.9)
		sun.position.set(-6, 10, -7)
		scene.add(sun)
		const fill = new THREE.DirectionalLight(0xbfd0ff, 0.7)
		fill.position.set(7, 4, 8)
		scene.add(fill)
		const floor = new THREE.Mesh(new THREE.CircleGeometry(9, 48).rotateX(-Math.PI / 2), new THREE.MeshStandardMaterial({ color: 0x2e374c, roughness: 1 }))
		floor.position.y = ground - 0.01
		scene.add(floor)
		const colour = (role) => {
			if (role === 'paint') return new THREE.Color().setRGB(...car.color.map((c) => c / 255), THREE.SRGBColorSpace)
			if (role === 'accent' || role === 'glow') return new THREE.Color().setRGB(...car.accent.map((c) => c / 255), THREE.SRGBColorSpace)
			return new THREE.Color(FIXED[role] === undefined ? 0xff00ff : FIXED[role])
		}
		const material = (role) => {
			if (role === 'light' || role === 'tail' || role === 'glow' || role === 'amber') return new THREE.MeshBasicMaterial({ color: colour(role) })
			const [rough, metal] = role === 'paint' ? FINISH[car.finish] || FINISH.Gloss : role === 'chrome' || role === 'rim' ? [0.2, 0.7] : role === 'glass' ? [0.1, 0.3] : [0.7, 0]
			return new THREE.MeshStandardMaterial({ color: colour(role), roughness: rough, metalness: metal * 0.6 })
		}
		for (const row of car.rows) {
			for (const flip of row.mirror ? [1, -1] : [1]) {
				const geo = { Box: box, Wedge: wedge, Cyl: cyl, Ball: ball }[row.shape]
				const mesh = new THREE.Mesh(geo, material(row.role))
				const s = row.size
				if (row.shape === 'Cyl') { const d = Math.min(s[1], s[2]); mesh.scale.set(s[0], d, d) }
				else if (row.shape === 'Ball') { const d = Math.min(...s); mesh.scale.set(d, d, d) }
				else mesh.scale.set(s[0], s[1], s[2])
				mesh.position.set(row.pos[0] * flip, row.pos[1], row.pos[2])
				mesh.rotation.set(row.rot[0] * rad, row.rot[1] * rad * flip, row.rot[2] * rad * flip, 'XYZ')
				scene.add(mesh)
			}
		}
		// Epic and Legendary underglow, the same plate CarBody.luau adds (dark accents glow in the paint colour).
		if (car.rarity === 'Epic' || car.rarity === 'Legendary') {
			const g = car.glow || { width: car.width * 0.78, length: car.length * 0.7, z: 0 }
			const dim = Math.max(...car.accent) < 128
			const plate = new THREE.Mesh(box, new THREE.MeshBasicMaterial({ color: new THREE.Color().setRGB(...(dim ? car.color : car.accent).map((c) => c / 255), THREE.SRGBColorSpace) }))
			plate.scale.set(g.width, 0.06, g.length)
			plate.position.set(0, ground + 0.22, g.z)
			scene.add(plate)
		}
		for (const view of [0, 1]) {
			const tile = index * 2 + view
			const x = (tile % COLS) * TW, y = Math.floor(tile / COLS) * TH
			const cam = new THREE.PerspectiveCamera(30, TW / TH, 0.1, 200)
			const dist = Math.max(car.length, 8, (car.height - 1.4) * 2.2) * 1.75 // same as GarageView
			const a = view === 0 ? -0.62 : Math.PI - 0.75
			const focus = new THREE.Vector3(0, 0.5, 0)
			cam.position.set(Math.sin(a) * dist, dist * (view === 0 ? 0.3 : 0.42), -Math.cos(a) * dist)
			cam.lookAt(focus)
			const gy = TH * rowsN - y - TH
			renderer.setViewport(x, gy, TW, TH)
			renderer.setScissor(x, gy, TW, TH)
			renderer.render(scene, cam)
			if (view === 0) {
				const tag = document.createElement('div')
				tag.textContent = `${car.id}  ·  ${car.body}  ·  ${car.rarity}  ·  ${car.finish}`
				tag.style.cssText = `position:absolute;left:${x + 8}px;top:${y + 6}px;text-shadow:0 1px 2px #000`
				sheet.appendChild(tag)
			}
		}
	})
}

main().catch((err) => { console.error(err); process.exit(1) })
