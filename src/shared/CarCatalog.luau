--!strict
--[[ The car collection, in book order: sets, cars and rarity (design: docs/GARAGE.md).

	With Config.Collection.Enabled a car is won from a crate or bought at the dealership for cash:
		rarity          decides its crate odds (Config.Collection.Crates) and its dealership price
		price = N       overrides the dealership price for this car
		passId = N      a game pass of this experience that also unlocks this one named car
		passOnly = true an exclusive: only its game pass unlocks it. It is in no crate and has no price.
		                Without a passId it is a candidate: drawn by the preview tool, left out of the game.
		power = "Laser" not a car: a ⚡ power (Config.Powers) held as copies like a car, so crates,
		                the dealership, trading, the market and trade-ups all handle it. It is never
		                driven (Garage.equip refuses it), never counts toward a set reward, and the
		                book draws it with CarBody.build's power model (`body` only sizes the view).
		crate = "Tier"  a limited car: only that crate tier gives it (the tier says `exclusive = true`
		                in Config.Collection.Crates). It is sold at the dealership until the tier
		                retires (shared CrateSeasons), and it never counts toward a set reward, so
		                nothing a late player can't get changes how the game plays.
	`cratePool(tier)` lists every car a crate can give with its exact odds; the book shows that list
	before a crate is bought or opened, and the server rolls on the same list.

	`launch` and `minutes` only matter when the collection is switched off: the six `launch` cars are
	then the whole garage and unlock by total playtime.

	`body` names a blueprint in CarBlueprints.luau (designed in tools/car-preview); width, length and
	height come from it. Use permanent ids: players keep their collection when labels or tuning change. ]]
local Blueprints = require(script.Parent.CarBlueprints)
local Config = require(script.Parent.Config)

export type Spec = {
	id: string, label: string, body: string, set: string, rarity: string, finish: string?,
	speed: number, hp: number, width: number, length: number, height: number, color: Color3, accent: Color3,
	price: number?, passId: number?, passOnly: boolean?, minutes: number?, launch: boolean?,
	crate: string?, power: string?,
}
export type CrateEntry = { car: Spec, chance: number } -- chance in percent
export type Set = { id: string, label: string }
export type Rarity = { rank: number, color: Color3 }

local rgb = Color3.fromRGB

local rarities: { [string]: Rarity } = {
	Common = { rank = 1, color = rgb(190, 200, 214) },
	Uncommon = { rank = 2, color = rgb(92, 214, 122) },
	Rare = { rank = 3, color = rgb(74, 160, 255) },
	Epic = { rank = 4, color = rgb(190, 110, 255) },
	Legendary = { rank = 5, color = rgb(255, 190, 60) },
}

local sets: { Set } = {
	{ id = "Regulars", label = "Rush Hour Regulars" },
	{ id = "Weekend", label = "Weekend Warriors" },
	{ id = "Working", label = "Working Stiffs" },
	{ id = "Street", label = "Street Legends" },
	{ id = "Ragers", label = "Road Ragers" },
	{ id = "Golden", label = "Golden Hour" },
	-- The "more cars" expansion (2026-12-03)
	{ id = "NightShift", label = "Night Shift" },
	{ id = "Retro", label = "Retro Rides" },
	{ id = "Neon", label = "Neon Nights" },
	{ id = "Heavy", label = "Heavy Hitters" },
	{ id = "Future", label = "Future Shock" },
	-- Season 1's limited set (2026-12-07): only out of the Green Light Crate.
	{ id = "GreenLight", label = "Green Light" },
	-- Day One (2026-12-07): the Roblox-made vehicle models the game first wore, kept as cars of their own
	-- after Claude's meshes took over their body styles (Landon's ask). Regular crate cars.
	{ id = "DayOne", label = "Day One" },
	{ id = "Showroom", label = "Showroom Exclusives" },
	-- ⚡ Powers (Landon 2026-12-10): items, not cars, held and traded like cars. No set reward.
	{ id = "Powers", label = "Items" }, -- players see "Items" (Landon 2026-12-10); the id stays
}

-- width, length and height are filled in from the blueprint below.
local rows: { any } = {
	-- Rush Hour Regulars: the cars the jam is made of
	{ id = "NightCab", label = "Night Cab", body = "Taxi", set = "Regulars", rarity = "Common", speed = 76, hp = 115,
		color = rgb(255, 198, 33), accent = rgb(32, 34, 45), minutes = 10, launch = true },
	{ id = "ParcelVan", label = "Parcel Rocket", body = "Van", set = "Regulars", rarity = "Common", speed = 68, hp = 150,
		color = rgb(67, 75, 194), accent = rgb(255, 165, 72), minutes = 20, launch = true },
	{ id = "Bean", label = "Beige Bean", body = "Hatch", set = "Regulars", rarity = "Common", finish = "Matte", speed = 74, hp = 90,
		color = rgb(214, 196, 160), accent = rgb(150, 92, 60) },
	{ id = "ShortBus", label = "Short Bus", body = "Bus", set = "Regulars", rarity = "Uncommon", speed = 62, hp = 190,
		color = rgb(255, 186, 26), accent = rgb(30, 30, 34) },

	-- Weekend Warriors
	{ id = "SandFlea", label = "Sand Flea", body = "Buggy", set = "Weekend", rarity = "Common", speed = 82, hp = 70,
		color = rgb(255, 155, 36), accent = rgb(45, 214, 203), minutes = 3, launch = true },
	{ id = "Coastliner", label = "Coastliner", body = "Wagon", set = "Weekend", rarity = "Uncommon", speed = 79, hp = 120,
		color = rgb(52, 195, 180), accent = rgb(255, 224, 172), minutes = 30, launch = true },
	{ id = "Trailbreaker", label = "Trailbreaker", body = "Offroad", set = "Weekend", rarity = "Uncommon", speed = 72, hp = 200,
		color = rgb(210, 79, 48), accent = rgb(251, 209, 104), minutes = 45, launch = true },
	{ id = "MudKing", label = "Mud King", body = "Monster", set = "Weekend", rarity = "Rare", speed = 66, hp = 260,
		color = rgb(58, 168, 74), accent = rgb(255, 150, 30) },

	-- Working Stiffs
	{ id = "HaulBoss", label = "Haul Boss", body = "Pickup", set = "Working", rarity = "Uncommon", speed = 72, hp = 170,
		color = rgb(40, 110, 190), accent = rgb(240, 240, 235) },
	{ id = "SweetTooth", label = "Sweet Tooth", body = "IceCream", set = "Working", rarity = "Rare", speed = 60, hp = 160,
		color = rgb(255, 150, 190), accent = rgb(120, 220, 230) },
	{ id = "TowRage", label = "Tow Rage", body = "Tow", set = "Working", rarity = "Rare", speed = 68, hp = 210,
		color = rgb(250, 200, 40), accent = rgb(230, 60, 40) },
	{ id = "LongStory", label = "Long Story", body = "Limo", set = "Working", rarity = "Epic", speed = 70, hp = 180,
		color = rgb(246, 246, 250), accent = rgb(200, 170, 90) },

	-- Street Legends
	{ id = "Slipstream", label = "Slipstream GT", body = "Coupe", set = "Street", rarity = "Rare", speed = 103, hp = 85,
		color = rgb(122, 81, 239), accent = rgb(153, 249, 210), minutes = 60, launch = true },
	{ id = "Brawler", label = "Brawler", body = "Muscle", set = "Street", rarity = "Rare", finish = "Metallic", speed = 98, hp = 110,
		color = rgb(214, 48, 40), accent = rgb(245, 245, 240) },
	{ id = "Flatline", label = "Flatline", body = "Hotrod", set = "Street", rarity = "Epic", speed = 100, hp = 80,
		color = rgb(28, 28, 34), accent = rgb(255, 120, 20) },
	{ id = "ApexR", label = "Apex R", body = "Super", set = "Street", rarity = "Legendary", finish = "Pearl", speed = 105, hp = 90,
		color = rgb(255, 72, 30), accent = rgb(40, 220, 255) },

	-- Road Ragers
	{ id = "DemoDerby", label = "Demo Derby", body = "Derby", set = "Ragers", rarity = "Uncommon", finish = "Matte", speed = 78, hp = 220,
		color = rgb(150, 160, 170), accent = rgb(230, 120, 40) },
	{ id = "AirHorn", label = "Air Horn", body = "Rig", set = "Ragers", rarity = "Rare", finish = "Metallic", speed = 70, hp = 300,
		color = rgb(30, 90, 160), accent = rgb(240, 200, 60) },
	{ id = "Grudge", label = "Grudge", body = "Blown", set = "Ragers", rarity = "Epic", finish = "Matte", speed = 104, hp = 120,
		color = rgb(22, 22, 26), accent = rgb(210, 30, 30) },
	{ id = "RageRocket", label = "Rage Rocket", body = "Rocket", set = "Ragers", rarity = "Epic", speed = 105, hp = 70,
		color = rgb(226, 40, 40), accent = rgb(255, 200, 40) },

	-- Golden Hour
	{ id = "GoldRush", label = "Gold Rush", body = "Taxi", set = "Golden", rarity = "Epic", finish = "Gold", speed = 84, hp = 130,
		color = rgb(255, 200, 60), accent = rgb(40, 36, 30) },
	{ id = "ChromeBean", label = "Chrome Bean", body = "Hatch", set = "Golden", rarity = "Epic", finish = "Chrome", speed = 86, hp = 100,
		color = rgb(215, 222, 230), accent = rgb(60, 200, 255) },
	{ id = "SunKing", label = "Sun King", body = "Super", set = "Golden", rarity = "Legendary", finish = "Gold", speed = 105, hp = 95,
		color = rgb(255, 196, 50), accent = rgb(255, 255, 255) },
	{ id = "GridlockKing", label = "Gridlock King", body = "Limo", set = "Golden", rarity = "Legendary", finish = "Gold", speed = 80, hp = 240,
		color = rgb(255, 200, 60), accent = rgb(150, 60, 200) },
	-- Night Shift: the city's working vehicles, sirens and all
	{ id = "TrashTalk", label = "Trash Talk", body = "Garbage", set = "NightShift", rarity = "Common", speed = 60, hp = 220,
		color = rgb(46, 140, 80), accent = rgb(235, 235, 225) },
	{ id = "SpeedTrap", label = "Speed Trap", body = "Cruiser", set = "NightShift", rarity = "Uncommon", speed = 84, hp = 140,
		color = rgb(20, 24, 38), accent = rgb(70, 140, 255) },
	{ id = "SirenSong", label = "Siren Song", body = "Ambulance", set = "NightShift", rarity = "Uncommon", speed = 72, hp = 170,
		color = rgb(220, 40, 40), accent = rgb(255, 200, 40) },
	{ id = "SpinCycle", label = "Spin Cycle", body = "Mixer", set = "NightShift", rarity = "Rare", speed = 62, hp = 260,
		color = rgb(245, 130, 30), accent = rgb(240, 240, 235) },
	{ id = "Undercover", label = "Undercover", body = "Cruiser", set = "NightShift", rarity = "Rare", finish = "Matte", speed = 90, hp = 130,
		color = rgb(30, 30, 34), accent = rgb(48, 50, 58) },
	{ id = "HotSeat", label = "Hot Seat", body = "FireTruck", set = "NightShift", rarity = "Epic", speed = 70, hp = 280,
		color = rgb(205, 30, 30), accent = rgb(255, 210, 60) },

	-- Retro Rides
	{ id = "BubbleTrouble", label = "Bubble Trouble", body = "Bubble", set = "Retro", rarity = "Common", speed = 70, hp = 80,
		color = rgb(120, 200, 230), accent = rgb(250, 248, 240) },
	{ id = "TriHard", label = "Tri-Hard", body = "Trike", set = "Retro", rarity = "Common", speed = 72, hp = 75,
		color = rgb(250, 200, 60), accent = rgb(250, 248, 240) },
	{ id = "PeaceWagon", label = "Peace Wagon", body = "Camper", set = "Retro", rarity = "Uncommon", speed = 66, hp = 150,
		color = rgb(80, 170, 150), accent = rgb(255, 140, 60) },
	{ id = "Tailfin", label = "Tailfin", body = "Finner", set = "Retro", rarity = "Rare", speed = 90, hp = 140,
		color = rgb(250, 150, 170), accent = rgb(250, 245, 235) },
	{ id = "SundayBest", label = "Sunday Best", body = "Roadster", set = "Retro", rarity = "Epic", finish = "Metallic", speed = 98, hp = 95,
		color = rgb(20, 90, 60), accent = rgb(240, 230, 200) },
	{ id = "Jukebox", label = "Jukebox", body = "Finner", set = "Retro", rarity = "Legendary", finish = "Pearl", speed = 96, hp = 150,
		color = rgb(80, 220, 230), accent = rgb(255, 90, 170) },

	-- Neon Nights: tuners
	{ id = "Lunchbox", label = "Lunchbox", body = "Kei", set = "Neon", rarity = "Common", speed = 74, hp = 95,
		color = rgb(240, 236, 220), accent = rgb(60, 200, 255) },
	{ id = "Glowstick", label = "Glowstick", body = "Kei", set = "Neon", rarity = "Uncommon", finish = "Pearl", speed = 78, hp = 95,
		color = rgb(170, 255, 90), accent = rgb(255, 60, 200) },
	{ id = "Sideways", label = "Sideways", body = "Drift", set = "Neon", rarity = "Rare", speed = 99, hp = 100,
		color = rgb(245, 245, 245), accent = rgb(255, 60, 90) },
	{ id = "Afterburn", label = "Afterburn", body = "Drift", set = "Neon", rarity = "Epic", finish = "Metallic", speed = 102, hp = 100,
		color = rgb(255, 110, 20), accent = rgb(30, 30, 36) },
	{ id = "Overboost", label = "Overboost", body = "Widebody", set = "Neon", rarity = "Epic", speed = 103, hp = 110,
		color = rgb(110, 40, 220), accent = rgb(60, 255, 200) },
	{ id = "NeonGhost", label = "Neon Ghost", body = "Widebody", set = "Neon", rarity = "Legendary", finish = "Pearl", speed = 105, hp = 110,
		color = rgb(240, 244, 255), accent = rgb(0, 230, 255) },

	-- Heavy Hitters: slow, huge, nearly unbreakable
	{ id = "HayFever", label = "Hay Fever", body = "Tractor", set = "Heavy", rarity = "Common", speed = 52, hp = 240,
		color = rgb(70, 160, 120), accent = rgb(245, 235, 210) },
	{ id = "DumpsterFire", label = "Dumpster Fire", body = "Dump", set = "Heavy", rarity = "Uncommon", speed = 64, hp = 280,
		color = rgb(250, 190, 30), accent = rgb(70, 72, 80) },
	{ id = "PiggyBank", label = "Piggy Bank", body = "Armored", set = "Heavy", rarity = "Rare", speed = 66, hp = 340,
		color = rgb(70, 90, 80), accent = rgb(200, 170, 90) },
	{ id = "SnowProblem", label = "Snow Problem", body = "Plow", set = "Heavy", rarity = "Rare", speed = 62, hp = 300,
		color = rgb(250, 120, 20), accent = rgb(250, 250, 250) },
	{ id = "SixPack", label = "Six Pack", body = "SixWheel", set = "Heavy", rarity = "Epic", finish = "Matte", speed = 80, hp = 300,
		color = rgb(190, 170, 120), accent = rgb(40, 40, 44) },
	{ id = "FortKnocks", label = "Fort Knocks", body = "Armored", set = "Heavy", rarity = "Legendary", finish = "Gold", speed = 72, hp = 400,
		color = rgb(255, 200, 60), accent = rgb(40, 36, 30) },

	-- Future Shock
	{ id = "SmartPill", label = "Smart Pill", body = "Pod", set = "Future", rarity = "Common", speed = 76, hp = 90,
		color = rgb(245, 245, 250), accent = rgb(60, 220, 180) },
	{ id = "Static", label = "Static", body = "Pod", set = "Future", rarity = "Uncommon", finish = "Pearl", speed = 80, hp = 90,
		color = rgb(60, 70, 230), accent = rgb(120, 255, 255) },
	{ id = "FloatPool", label = "Float Pool", body = "Hover", set = "Future", rarity = "Rare", speed = 92, hp = 90,
		color = rgb(240, 240, 248), accent = rgb(255, 90, 60) },
	{ id = "ZeroHour", label = "Zero Hour", body = "Hover", set = "Future", rarity = "Epic", finish = "Metallic", speed = 98, hp = 95,
		color = rgb(20, 22, 30), accent = rgb(255, 40, 120) },
	{ id = "Voltage", label = "Voltage", body = "Hyper", set = "Future", rarity = "Epic", speed = 104, hp = 85,
		color = rgb(250, 230, 40), accent = rgb(20, 20, 26) },
	{ id = "Halo", label = "Halo", body = "Hyper", set = "Future", rarity = "Legendary", finish = "Pearl", speed = 105, hp = 90,
		color = rgb(250, 250, 255), accent = rgb(255, 200, 60) },

	-- ⚡ Powers: the Laser Blaster (LaserService). A Legendary crate item and a dealership buy for cash,
	-- tradeable like a car (Landon 2026-12-10). speed / hp 0: it is never driven.
	{ id = "LaserBlaster", label = "Laser Blaster", body = "Kei", set = "Powers", rarity = "Legendary", power = "Laser",
		speed = 0, hp = 0, color = rgb(232, 44, 60), accent = rgb(90, 240, 255) },
	-- 💣 The Bomb (BombService, Landon 2026-12-10): an Epic power, thrown where you click.
	{ id = "Bomb", label = "Bomb", body = "Kei", set = "Powers", rarity = "Epic", power = "Bomb",
		speed = 0, hp = 0, color = rgb(34, 34, 42), accent = rgb(255, 60, 40) },
	-- 🛢️ The Oil Slick (OilService, Landon 2026-12-10): a Rare power, a puddle dropped behind you.
	{ id = "OilSlick", label = "Oil Slick", body = "Kei", set = "Powers", rarity = "Rare", power = "Oil",
		speed = 0, hp = 0, color = rgb(40, 44, 52), accent = rgb(120, 220, 255) },
	-- 🛢️ The Oil Cannon (OilCannonService, Landon 2026-12-11): an Epic power, aimed and fired like the
	-- Bomb, that leaves an Oil Slick puddle where it lands. Its dealership price sits between Rare and
	-- Epic (Config.Powers.OilCannon), since it is weaker than the Bomb.
	{ id = "OilCannon", label = "Oil Cannon", body = "Kei", set = "Powers", rarity = "Epic", power = "OilCannon",
		price = 6000, speed = 0, hp = 0, color = rgb(70, 76, 92), accent = rgb(150, 110, 255) },
	-- 🛡️ The Force Field (ShieldService, Landon 2026-12-10): the only Common power, immunity to all
	-- the others while you keep pressing it.
	{ id = "ForceField", label = "Force Field", body = "Kei", set = "Powers", rarity = "Common", power = "Shield",
		speed = 0, hp = 0, color = rgb(60, 120, 200), accent = rgb(140, 220, 255) },

	-- Green Light: season 1's limited cars, signal-green liveries on bodies the book already has
	-- (like a skin: the paint is what is rare). Only the Green Light Crate gives them.
	{ id = "GoGetter", label = "Go Getter", body = "Buggy", set = "GreenLight", rarity = "Uncommon", speed = 83, hp = 80,
		color = rgb(40, 210, 90), accent = rgb(24, 26, 30), crate = "GreenLight" },
	{ id = "FreshStart", label = "Fresh Start", body = "Wagon", set = "GreenLight", rarity = "Uncommon", finish = "Pearl", speed = 79, hp = 130,
		color = rgb(150, 235, 180), accent = rgb(250, 252, 248), crate = "GreenLight" },
	{ id = "RightOfWay", label = "Right of Way", body = "Pickup", set = "GreenLight", rarity = "Rare", finish = "Metallic", speed = 76, hp = 190,
		color = rgb(18, 110, 60), accent = rgb(170, 255, 80), crate = "GreenLight" },
	{ id = "JumpStart", label = "Jump Start", body = "Muscle", set = "GreenLight", rarity = "Rare", finish = "Matte", speed = 99, hp = 110,
		color = rgb(22, 24, 28), accent = rgb(70, 255, 120), crate = "GreenLight" },
	{ id = "LaunchDay", label = "Launch Day", body = "Roadster", set = "GreenLight", rarity = "Epic", finish = "Pearl", speed = 101, hp = 95,
		color = rgb(0, 168, 107), accent = rgb(255, 210, 90), crate = "GreenLight" },
	{ id = "GreenWave", label = "Green Wave", body = "Hyper", set = "GreenLight", rarity = "Legendary", finish = "Pearl", speed = 105, hp = 90,
		color = rgb(0, 230, 140), accent = rgb(245, 255, 250), crate = "GreenLight" },

	-- Day One: each wears a Roblox-made vehicle model by car id (CarModels.Cars). The body only gives the
	-- collision box and the part-built fallback, so it is the closest blueprint to the model.
	{ id = "NineToFive", label = "Nine to Five", body = "Taxi", set = "DayOne", rarity = "Uncommon", speed = 76, hp = 115,
		color = rgb(235, 120, 40), accent = rgb(40, 42, 48) },
	{ id = "Carpool", label = "Carpool", body = "Van", set = "DayOne", rarity = "Uncommon", speed = 68, hp = 160,
		color = rgb(240, 240, 236), accent = rgb(60, 120, 200) },
	{ id = "SchoolRun", label = "School Run", body = "Wagon", set = "DayOne", rarity = "Rare", speed = 78, hp = 150,
		color = rgb(40, 90, 180), accent = rgb(230, 230, 225) },
	{ id = "Scout", label = "Scout", body = "Offroad", set = "DayOne", rarity = "Rare", speed = 74, hp = 190,
		color = rgb(240, 110, 170), accent = rgb(40, 40, 44) },
	{ id = "Workhorse", label = "Workhorse", body = "Pickup", set = "DayOne", rarity = "Rare", speed = 72, hp = 180,
		color = rgb(245, 245, 240), accent = rgb(200, 40, 40) },
	{ id = "DuneHopper", label = "Dune Hopper", body = "Buggy", set = "DayOne", rarity = "Epic", speed = 86, hp = 90,
		color = rgb(250, 190, 40), accent = rgb(30, 30, 34) },
	{ id = "RedMist", label = "Red Mist", body = "Coupe", set = "DayOne", rarity = "Legendary", finish = "Pearl", speed = 104, hp = 90,
		color = rgb(210, 30, 36), accent = rgb(30, 30, 34) },
	{ id = "BlueStreak", label = "Blue Streak", body = "Super", set = "DayOne", rarity = "Legendary", finish = "Metallic", speed = 105, hp = 90,
		color = rgb(30, 90, 220), accent = rgb(230, 235, 245) },

	-- Showroom Exclusives: game-pass candidates, faster than any crate car (Landon's call). They stay
	-- out of the game until Landon picks them and a pass id is filled in (see the loop below).
	{ id = "PhantomLane", label = "Phantom Lane", body = "Grand", set = "Showroom", rarity = "Legendary", finish = "Pearl", speed = 110, hp = 120,
		color = rgb(18, 20, 28), accent = rgb(200, 160, 255), passOnly = true },
	{ id = "Overlord", label = "Overlord", body = "LuxSuv", set = "Showroom", rarity = "Legendary", finish = "Metallic", speed = 108, hp = 240,
		color = rgb(240, 240, 236), accent = rgb(200, 170, 100), passOnly = true },
	{ id = "RedlineZero", label = "Redline Zero", body = "Track", set = "Showroom", rarity = "Legendary", speed = 112, hp = 95,
		color = rgb(230, 30, 40), accent = rgb(255, 255, 255), passOnly = true },
	{ id = "Umbra", label = "Umbra", body = "Hyper", set = "Showroom", rarity = "Legendary", finish = "Chrome", speed = 112, hp = 95,
		color = rgb(210, 218, 230), accent = rgb(150, 80, 255), passOnly = true },
}

local enabled = Config.Collection.Enabled
local cars: { Spec } = {}
local byId: { [string]: Spec } = {}
for _, row in rows do
	local blueprint = Blueprints[row.body]
	assert(blueprint, "No blueprint for garage car body: " .. tostring(row.body))
	assert(not byId[row.id], "Duplicate garage car ID: " .. row.id)
	assert(rarities[row.rarity], "Unknown rarity on garage car: " .. row.id)
	if row.crate ~= nil then
		-- A limited car whose crate is misspelt is left out with a warning, not asserted on: the
		-- host script requires this module, so an assert here would stop every car from spawning.
		local tier: any = Config.Collection.Crates.Tiers[row.crate]
		if not (tier and tier.exclusive == true) or row.passOnly then
			warn(string.format("[RoadRage] Garage car %s is left out: crate = %s must name an exclusive tier, and it can't be a game-pass car.", row.id, tostring(row.crate)))
			continue
		end
	end
	row.width, row.length, row.height = blueprint.width, blueprint.length, blueprint.height
	if row.passOnly and not (row.passId and row.passId > 0) then
		-- A pass exclusive whose game pass doesn't exist yet: the preview tool draws it, the game
		-- leaves it out (nothing could unlock it).
		continue
	end
	if enabled then
		row.minutes = nil -- playtime unlocks belong to the switched-off garage only
		row.price = if row.passOnly then nil else row.price or Config.Collection.Dealership.Price[row.rarity]
	else
		row.price = nil
	end
	if enabled or row.launch then
		table.insert(cars, row)
		byId[row.id] = row
	end
end

-- Only sets with at least one car in the game reach the book (Showroom waits for its first pass).
local setById: { [string]: Set } = {}
local liveSets: { Set } = {}
for _, set in sets do
	setById[set.id] = set
	for _, car in cars do
		if car.set == set.id then
			table.insert(liveSets, set)
			break
		end
	end
end

-- Collection score: what the plate over a car and the book's header show.
local function score(owned: { [string]: boolean }): number
	local total = 0
	for _, car in cars do
		if owned[car.id] then
			total += Config.Collection.RarityPoints[car.rarity] or 0
		end
	end
	return total
end

-- Every car a crate tier can give, with its chance in percent, best rarity last. An exclusive tier
-- gives its own limited cars (`crate = "<tier>"`) and nothing else; every other tier gives every
-- car that isn't limited. A tier's list never changes while the game runs: retiring a tier stops it
-- being sold and handed out (CrateSeasons), not what is inside the ones players still hold.
--
-- Roblox wants the odds a player reads to be the odds that are rolled, adding up to exactly 100. So
-- the chances are worked out in whole units of 0.0001%: a rarity's share is split evenly between its
-- cars and the few units an uneven split leaves over go to the first cars by id. Every chance then
-- prints exactly with four decimals and the list always totals 100. A rarity the tier lists must
-- have at least one car, or its share would go nowhere.
local UNITS = 10000 -- units per percent
local pools: { [string]: { CrateEntry } } = {}
local function cratePool(tierId: string): { CrateEntry }
	local cached = pools[tierId]
	if cached then
		return cached
	end
	local pool: { CrateEntry } = {}
	local tier = Config.Collection.Crates.Tiers[tierId]
	if tier and enabled then
		local only: string? = if tier.exclusive == true then tierId else nil
		local byRarity: { [string]: { Spec } } = {}
		for _, car in cars do
			if not car.passOnly and car.crate == only and tier.odds[car.rarity] then
				byRarity[car.rarity] = byRarity[car.rarity] or {}
				table.insert(byRarity[car.rarity], car)
			end
		end
		local total = 0
		for rarity, share in tier.odds do
			local group = byRarity[rarity]
			assert(group and #group > 0, "Crate " .. tierId .. " lists a rarity with no cars: " .. rarity)
			table.sort(group, function(a, b)
				return a.id < b.id
			end)
			local units = math.floor(share * UNITS + 0.5)
			assert(math.abs(units - share * UNITS) < 1e-6, "Crate odds go to four decimals at most: " .. tierId)
			total += units
			local each, extra = units // #group, units % #group
			for index, car in group do
				table.insert(pool, { car = car, chance = (each + (if index <= extra then 1 else 0)) / UNITS })
			end
		end
		assert(total == 100 * UNITS, "Crate odds must add up to 100: " .. tierId)
		table.sort(pool, function(a, b)
			local ra, rb = rarities[a.car.rarity].rank, rarities[b.car.rarity].rank
			if ra ~= rb then
				return ra < rb
			end
			return a.car.id < b.car.id
		end)
	end
	pools[tierId] = pool
	return pool
end
if enabled then
	for _, tierId in Config.Collection.Crates.Order do
		assert(Config.Collection.Crates.Tiers[tierId], "Unknown crate tier in Order: " .. tierId)
		cratePool(tierId) -- fail at startup, not at the first roll
	end
end

-- What one of the host's original cars costs: Config.Collection.OriginalPrices wins over the host's
-- own price, so the originals sit on the same curve as the dealership. Both the host script (which
-- takes the cash) and the book (which shows the price) ask here.
local function originalPrice(id: string, hostPrice: number?): number?
	local price = Config.Collection.OriginalPrices[id]
	return if type(price) == "number" then price else hostPrice
end

return {
	originalPrice = originalPrice,
	order = cars,
	cratePool = cratePool,
	byId = byId,
	sets = if enabled then liveSets else {},
	setById = setById,
	rarities = rarities,
	score = score,
}
