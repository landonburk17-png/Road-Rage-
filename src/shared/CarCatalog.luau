--!strict
--[[ The car collection, in book order: sets, cars and rarity (design: docs/GARAGE.md).

	With Config.Collection.Enabled a car is won from a crate or bought at the dealership for cash:
		rarity          decides its crate odds (Config.Collection.Crates) and its dealership price
		price = N       overrides the dealership price for this car
		passId = N      a game pass of this experience that also unlocks this one named car
		passOnly = true an exclusive: only its game pass unlocks it. It is in no crate and has no price.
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
}

local enabled = Config.Collection.Enabled
local cars: { Spec } = {}
local byId: { [string]: Spec } = {}
for _, row in rows do
	local blueprint = Blueprints[row.body]
	assert(blueprint, "No blueprint for garage car body: " .. tostring(row.body))
	assert(not byId[row.id], "Duplicate garage car ID: " .. row.id)
	assert(rarities[row.rarity], "Unknown rarity on garage car: " .. row.id)
	row.width, row.length, row.height = blueprint.width, blueprint.length, blueprint.height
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

local setById: { [string]: Set } = {}
for _, set in sets do
	setById[set.id] = set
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

-- Every car a crate tier can give, with its chance in percent, best rarity last.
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
		local byRarity: { [string]: { Spec } } = {}
		for _, car in cars do
			if not car.passOnly and tier.odds[car.rarity] then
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

return {
	order = cars,
	cratePool = cratePool,
	byId = byId,
	sets = if enabled then sets else {},
	setById = setById,
	rarities = rarities,
	score = score,
}
