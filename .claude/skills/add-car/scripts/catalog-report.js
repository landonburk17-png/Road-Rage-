// Catalog report for the add-car skill: checks src/shared/CarCatalog.luau against the blueprints and
// Config the way the game will at startup, and prints the numbers the docs quote.
//   node .claude/skills/add-car/scripts/catalog-report.js            the whole collection
//   node .claude/skills/add-car/scripts/catalog-report.js HotDog     also detail these car ids or bodies
//
// Why it exists: CarCatalog checks its rows with assert() when it is first required, so a row with a
// missing body, a repeated id or an unknown rarity stops the whole add-on in Studio, and luau-check
// can't see that. A cloud session has no Studio, so this runs the same checks (and a few balance
// rules from docs/GARAGE.md) in Node. It only reads files; it never edits anything.
// Lines starting with ERROR are what would break the game; WARN is a rule this repo keeps; fix both.
'use strict'
const fs = require('fs')
const path = require('path')

const ROOT = path.resolve(__dirname, '..', '..', '..', '..')
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8')
const want = process.argv.slice(2)
let errors = 0, warnings = 0
const error = (msg) => { errors++; console.log('ERROR ' + msg) }
const warn = (msg) => { warnings++; console.log('WARN  ' + msg) }

// ── Blueprints: from the designs (the source), and what CarBlueprints.luau holds now ──
const { buildAll } = require(path.join(ROOT, 'tools', 'car-preview', 'designs'))
const designs = buildAll()
const built = {}
for (const m of read('src/shared/CarBlueprints.luau').matchAll(/^\t-- (\d+) parts\n\t(\w+) = \{ width = ([\d.]+), length = ([\d.]+), height = ([\d.]+)/gm)) {
	built[m[2]] = { parts: Number(m[1]), width: Number(m[3]), length: Number(m[4]), height: Number(m[5]) }
}

// ── CarCatalog.luau: the sets list and the car rows ──
const catalog = read('src/shared/CarCatalog.luau')
const setsText = (catalog.match(/local sets: \{ Set \} = \{([\s\S]*?)\n\}/) || [])[1] || ''
const sets = [...setsText.matchAll(/\{\s*id\s*=\s*"(\w+)",\s*label\s*=\s*"([^"]+)"/g)].map((m) => ({ id: m[1], label: m[2] }))
const rowsText = (catalog.match(/local rows: \{ any \} = \{([\s\S]*?)\nlocal enabled/) || [])[1] || ''
const cars = []
for (const chunk of rowsText.split(/\{\s*id\s*=/).slice(1)) {
	const str = (k) => (chunk.match(new RegExp('\\b' + k + '\\s*=\\s*"([^"]*)"')) || [])[1]
	const num = (k) => { const m = chunk.match(new RegExp('\\b' + k + '\\s*=\\s*(-?[\\d.]+)')); return m ? Number(m[1]) : undefined }
	const rgb = (k) => { const m = chunk.match(new RegExp('\\b' + k + '\\s*=\\s*rgb\\((\\d+),\\s*(\\d+),\\s*(\\d+)\\)')); return m ? m.slice(1).map(Number) : undefined }
	cars.push({
		id: (chunk.match(/^\s*"([^"]+)"/) || [])[1], label: str('label'), body: str('body'), set: str('set'),
		rarity: str('rarity'), finish: str('finish') || 'Gloss', speed: num('speed'), hp: num('hp'),
		color: rgb('color'), accent: rgb('accent'), price: num('price'), passId: num('passId'),
		passOnly: /\bpassOnly\s*=\s*true/.test(chunk),
		crate: str('crate'), // a limited car: only this exclusive crate tier gives it
	})
}

// ── Config.luau: the numbers the collection depends on ──
const config = read('src/shared/Config.luau')
const cfgNum = (k) => { const m = config.match(new RegExp('\\b' + k + '\\s*=\\s*([\\d.]+)')); return m ? Number(m[1]) : undefined }
const RARITIES = ['Common', 'Uncommon', 'Rare', 'Epic', 'Legendary']
const speedCap = cfgNum('SpeedCap')
const setBonus = cfgNum('SetDriveBonus'), maxBonus = cfgNum('MaxDriveBonus')
const seatsText = (config.match(/SeatsByBody = \{([\s\S]*?)\n\t\},/) || [])[1] || ''
const seats = Object.fromEntries([...seatsText.matchAll(/\b(\w+)\s*=\s*(\d+)/g)].map((m) => [m[1], Number(m[2])]))
const priceText = (config.match(/Dealership = \{\s*Price = \{([^}]*)\}/) || [])[1] || ''
const dealer = Object.fromEntries([...priceText.matchAll(/(\w+)\s*=\s*(\d+)/g)].map((m) => [m[1], Number(m[2])]))
const tiers = []
const tiersText = (config.match(/Tiers = \{([\s\S]*?)\n\t\t\} ::/) || [])[1] || ''
for (const m of tiersText.matchAll(/(\w+) = \{ label = "([^"]+)"([\s\S]*?)odds = \{([^}]*)\}/g)) {
	tiers.push({ id: m[1], label: m[2], exclusive: /\bexclusive\s*=\s*true/.test(m[3]), retires: (m[3].match(/\bretires\s*=\s*"([^"]*)"/) || [])[1],
		odds: Object.fromEntries([...m[4].matchAll(/(\w+)\s*=\s*([\d.]+)/g)].map((o) => [o[1], Number(o[2])])) })
}

// ── What CarCatalog would assert at startup ──
const seen = new Set()
for (const car of cars) {
	if (!car.id) { error('A catalog row has no id.'); continue }
	if (seen.has(car.id)) error(`Duplicate car id ${car.id}: CarCatalog asserts on it and the add-on stops loading.`)
	seen.add(car.id)
	if (!designs[car.body]) error(`${car.id}: body "${car.body}" is not a design in tools/car-preview.`)
	else if (!built[car.body]) error(`${car.id}: body "${car.body}" is designed but not in CarBlueprints.luau. Run node tools/car-preview/build.js.`)
	if (!RARITIES.includes(car.rarity)) error(`${car.id}: unknown rarity "${car.rarity}".`)
	if (!sets.some((s) => s.id === car.set)) error(`${car.id}: set "${car.set}" is not in the sets list, so the book never shows it.`)
	if (car.speed === undefined || car.hp === undefined) error(`${car.id}: needs both speed and hp.`)
	if (!car.color || !car.accent) error(`${car.id}: needs color = rgb(...) and accent = rgb(...).`)
	if (!/^[A-Z][A-Za-z0-9]*$/.test(car.id)) warn(`${car.id}: ids are PascalCase letters and digits (they are saved in players' collections).`)
	if (!['Matte', 'Gloss', 'Metallic', 'Pearl', 'Chrome', 'Gold'].includes(car.finish)) error(`${car.id}: unknown finish "${car.finish}".`)
}
for (const name of Object.keys(designs)) {
	if (!built[name]) error(`Body ${name} is in the designs but not in CarBlueprints.luau. Run node tools/car-preview/build.js.`)
}
for (const name of Object.keys(built)) {
	if (!designs[name]) error(`CarBlueprints.luau has body ${name} that no design makes. Run node tools/car-preview/build.js (never edit CarBlueprints by hand).`)
}

// In the game: pass cars without a pass id are left out; sets with no car in the game are hidden.
const inGame = cars.filter((c) => !c.passOnly || (c.passId && c.passId > 0))
const crateCars = inGame.filter((c) => !c.passOnly)
const liveSets = sets.filter((s) => inGame.some((c) => c.set === s.id))
// Limited cars (`crate`) never count toward a set reward (GarageLedger.completedSets), so a set made
// of them adds no driving bonus.
const crateSets = sets.filter((s) => crateCars.some((c) => c.set === s.id && !c.crate))
// What a tier gives: an exclusive tier its own limited cars, every other tier the cars that aren't limited.
const poolOf = (tier) => crateCars.filter((c) => (tier.exclusive ? c.crate === tier.id : !c.crate))

// ── Balance rules from docs/GARAGE.md and Config ──
for (const car of cars) {
	if (car.speed === undefined) continue
	if (!car.passOnly && speedCap && car.speed >= speedCap) {
		warn(`${car.id}: speed ${car.speed}. Crate cars stay at or under ${speedCap - 1} so tuning (Customize.SpeedCap ${speedCap}) never catches a game-pass car.`)
	}
	if (car.passOnly && speedCap && car.speed <= speedCap) {
		warn(`${car.id}: a game-pass car at speed ${car.speed} is no faster than a tuned crate car (SpeedCap ${speedCap}). Pass cars start at 108.`)
	}
	if (car.passOnly && car.rarity !== 'Legendary') warn(`${car.id}: game-pass cars are Legendary so far.`)
	if (car.passOnly && car.price !== undefined) warn(`${car.id}: a passOnly car has no price (CarCatalog ignores it).`)
}
// Every body has its own seat count so ride-along never puts 4 people in a two-seater.
for (const body of new Set(cars.map((c) => c.body))) {
	if (designs[body] && !seats[body]) warn(`Body ${body} is not in Config.Ride.SeatsByBody, so it seats the default 4. Add it (2 for two-seaters, 3 for single-cab trucks).`)
}
if (maxBonus !== undefined && setBonus !== undefined && crateSets.length * setBonus > maxBonus + 1e-9) {
	warn(`Config.Collection.MaxDriveBonus is ${maxBonus} but ${crateSets.length} crate sets x ${setBonus} = ${(crateSets.length * setBonus).toFixed(2)}. Raise it, or the book promises a bonus the cap swallows.`)
}
for (const tier of tiers) {
	for (const rarity of Object.keys(tier.odds)) {
		if (!poolOf(tier).some((c) => c.rarity === rarity)) error(`Crate ${tier.id} lists ${rarity} but none of its cars has that rarity (CarCatalog asserts on it).`)
	}
	const total = Object.values(tier.odds).reduce((a, b) => a + b, 0)
	if (Math.abs(total - 100) > 1e-9) error(`Crate ${tier.id}: odds add up to ${total}, not 100 (CarCatalog asserts on it).`)
	if (tier.retires !== undefined && !/^\d{4}-\d{2}-\d{2}$/.test(tier.retires)) warn(`Crate ${tier.id}: retires = "${tier.retires}" is not a YYYY-MM-DD date, so it would never retire.`)
	if (tier.exclusive) {
		for (const car of poolOf(tier)) {
			if (tier.odds[car.rarity] === undefined) warn(`${car.id} is a ${car.rarity} limited car, but ${tier.id} gives no ${car.rarity}: nothing can give it.`)
		}
	}
}
for (const car of crateCars) {
	if (car.crate && !tiers.some((t) => t.id === car.crate && t.exclusive)) error(`${car.id}: crate = "${car.crate}" is not an exclusive tier in Config.Collection.Crates.Tiers (CarCatalog asserts on it).`)
}
for (const car of cars) {
	if (car.crate && car.passOnly) error(`${car.id}: a game-pass car can't be a limited crate car (CarCatalog asserts on it).`)
}
for (const name of Object.keys(designs)) {
	if (!cars.some((c) => c.body === name)) console.log(`note  Body ${name} has no catalog car yet (the preview draws it as "(no catalog car)").`)
}

// ── The numbers the docs quote ──
const count = (list, rarity) => list.filter((c) => c.rarity === rarity).length
const candidates = cars.filter((c) => c.passOnly && !(c.passId && c.passId > 0)).length
console.log('')
console.log(`In the game: ${inGame.length} cars in ${liveSets.length} sets` + (candidates ? `, plus ${candidates} game-pass candidates left out until they get a passId` : ''))
console.log(`Crate and dealership cars: ${crateCars.length} in ${crateSets.length} sets: ` + RARITIES.map((r) => `${count(crateCars, r)} ${r}`).join(', '))
console.log(`Body styles: ${Object.keys(designs).length} (${Object.keys(built).length} in CarBlueprints.luau)`)
console.log(`Set bonus: ${crateSets.length} sets x ${setBonus} = ${(crateSets.length * setBonus).toFixed(2)}, MaxDriveBonus ${maxBonus}`)

console.log('\nSets (book order):')
for (const set of sets) {
	const members = cars.filter((c) => c.set === set.id)
	const shown = liveSets.includes(set) ? '' : ' (hidden: no car in the game yet)'
	console.log(`  ${set.label}${shown}: ` + members.map((c) => `${c.label} (${c.passOnly ? 'pass' : c.rarity})`).join(', '))
}

console.log('\nSpeed and HP by rarity, crate cars (min-max):')
for (const r of RARITIES) {
	const list = crateCars.filter((c) => c.rarity === r && c.speed !== undefined)
	if (!list.length) continue
	const span = (k) => `${Math.min(...list.map((c) => c[k]))}-${Math.max(...list.map((c) => c[k]))}`
	console.log(`  ${r.padEnd(9)} speed ${span('speed').padEnd(7)} hp ${span('hp').padEnd(7)} dealership $${dealer[r] ?? '?'}`)
}

console.log('\nPer-car crate odds (each car of a rarity is equally likely):')
for (const tier of tiers) {
	const parts = Object.entries(tier.odds).map(([r, share]) => {
		const n = count(poolOf(tier), r)
		return n ? `${r} ${(share / n).toFixed(4)}% x${n}` : `${r} (no cars!)`
	})
	console.log(`  ${tier.label}${tier.exclusive ? ' (limited' + (tier.retires ? ', retires ' + tier.retires : '') + ')' : ''}: ${parts.join(', ')}`)
}

// Detail for the cars or bodies named on the command line.
for (const name of want) {
	const list = cars.filter((c) => c.id === name || c.body === name)
	const body = built[name] || (list[0] && built[list[0].body])
	console.log(`\n${name}:`)
	if (!list.length && !built[name] && !designs[name]) console.log('  not found as a car id or a body')
	for (const c of list) {
		console.log(`  ${c.id} "${c.label}" body ${c.body}, set ${c.set}, ${c.passOnly ? 'passOnly' : c.rarity}, ${c.finish}, speed ${c.speed}, hp ${c.hp}, seats ${seats[c.body] ?? '4 (default)'}`)
	}
	if (body) {
		const bodyName = built[name] ? name : list[0].body
		console.log(`  body ${bodyName}: width ${body.width}, length ${body.length}, height ${body.height}, ${body.parts} parts`)
	}
}

console.log('\nBody sizes (width x length x height, parts):')
const sizes = Object.entries(built).sort((a, b) => a[1].length - b[1].length)
console.log('  ' + sizes.map(([n, b]) => `${n} ${b.width}x${b.length}x${b.height} ${b.parts}p`).join('; '))

console.log(`\n${errors} error(s), ${warnings} warning(s)`)
process.exit(errors ? 1 : 0)
