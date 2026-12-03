--!strict
--[[ The car collection, in book order: sets, cars, rarity and how each car is earned.

	Every car has an earnable path (docs/GARAGE.md). A row sets ONE of these unlock rules:
		minutes = N                 total playtime
		price = N                   cash, always for sale
		price = N, dealer = true    cash, but only on days the daily lot stocks it
		streak = N                  log in N days in a row
		stat = { key, goal }        lifetime count: honks, chats, commutes, sabotages
		spots = N                   spot N different collection cars driven by other players
		sets = N                    complete N sets
		cars = N                    own N collection cars
	passId (a game pass of this experience) is an optional extra way in. It always sells one named
	car: there are no crates or paid random items. Pass cars are checked live and never saved.

	`body` names a blueprint in CarBlueprints.luau (designed in tools/car-preview); width, length and
	height come from it. Use permanent ids: players keep their collection when labels or tuning change.
	`launch` marks the six cars that existed before the collection (the only ones offered when
	Config.Collection.Enabled is false). ]]
local Blueprints = require(script.Parent.CarBlueprints)
local Config = require(script.Parent.Config)

export type Spec = {
	id: string, label: string, body: string, set: string, rarity: string, finish: string?,
	speed: number, hp: number, width: number, length: number, height: number, color: Color3, accent: Color3,
	minutes: number?, price: number?, dealer: boolean?, streak: number?,
	stat: { key: string, goal: number }?, spots: number?, sets: number?, cars: number?,
	passId: number?, launch: boolean?,
}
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
		color = rgb(214, 196, 160), accent = rgb(150, 92, 60), price = 1500 },
	{ id = "ShortBus", label = "Short Bus", body = "Bus", set = "Regulars", rarity = "Uncommon", speed = 62, hp = 190,
		color = rgb(255, 186, 26), accent = rgb(30, 30, 34), stat = { key = "commutes", goal = 3 } },

	-- Weekend Warriors
	{ id = "SandFlea", label = "Sand Flea", body = "Buggy", set = "Weekend", rarity = "Common", speed = 82, hp = 70,
		color = rgb(255, 155, 36), accent = rgb(45, 214, 203), minutes = 3, launch = true },
	{ id = "Coastliner", label = "Coastliner", body = "Wagon", set = "Weekend", rarity = "Uncommon", speed = 79, hp = 120,
		color = rgb(52, 195, 180), accent = rgb(255, 224, 172), minutes = 30, launch = true },
	{ id = "Trailbreaker", label = "Trailbreaker", body = "Offroad", set = "Weekend", rarity = "Uncommon", speed = 72, hp = 200,
		color = rgb(210, 79, 48), accent = rgb(251, 209, 104), minutes = 45, launch = true },
	{ id = "MudKing", label = "Mud King", body = "Monster", set = "Weekend", rarity = "Rare", speed = 66, hp = 260,
		color = rgb(58, 168, 74), accent = rgb(255, 150, 30), price = 9000, dealer = true },

	-- Working Stiffs
	{ id = "HaulBoss", label = "Haul Boss", body = "Pickup", set = "Working", rarity = "Uncommon", speed = 72, hp = 170,
		color = rgb(40, 110, 190), accent = rgb(240, 240, 235), price = 3500 },
	{ id = "SweetTooth", label = "Sweet Tooth", body = "IceCream", set = "Working", rarity = "Rare", speed = 60, hp = 160,
		color = rgb(255, 150, 190), accent = rgb(120, 220, 230), stat = { key = "chats", goal = 15 } },
	{ id = "TowRage", label = "Tow Rage", body = "Tow", set = "Working", rarity = "Rare", speed = 68, hp = 210,
		color = rgb(250, 200, 40), accent = rgb(230, 60, 40), price = 9500, dealer = true },
	{ id = "LongStory", label = "Long Story", body = "Limo", set = "Working", rarity = "Epic", speed = 70, hp = 180,
		color = rgb(246, 246, 250), accent = rgb(200, 170, 90), price = 20000, dealer = true },

	-- Street Legends
	{ id = "Slipstream", label = "Slipstream GT", body = "Coupe", set = "Street", rarity = "Rare", speed = 103, hp = 85,
		color = rgb(122, 81, 239), accent = rgb(153, 249, 210), minutes = 60, launch = true },
	{ id = "Brawler", label = "Brawler", body = "Muscle", set = "Street", rarity = "Rare", finish = "Metallic", speed = 98, hp = 110,
		color = rgb(214, 48, 40), accent = rgb(245, 245, 240), price = 7500 },
	{ id = "Flatline", label = "Flatline", body = "Hotrod", set = "Street", rarity = "Epic", speed = 100, hp = 80,
		color = rgb(28, 28, 34), accent = rgb(255, 120, 20), price = 18000, dealer = true },
	{ id = "ApexR", label = "Apex R", body = "Super", set = "Street", rarity = "Legendary", finish = "Pearl", speed = 105, hp = 90,
		color = rgb(255, 72, 30), accent = rgb(40, 220, 255), minutes = 600 },

	-- Road Ragers: earned by playing the game the loud way
	{ id = "DemoDerby", label = "Demo Derby", body = "Derby", set = "Ragers", rarity = "Uncommon", finish = "Matte", speed = 78, hp = 220,
		color = rgb(150, 160, 170), accent = rgb(230, 120, 40), stat = { key = "sabotages", goal = 5 } },
	{ id = "AirHorn", label = "Air Horn", body = "Rig", set = "Ragers", rarity = "Rare", finish = "Metallic", speed = 70, hp = 300,
		color = rgb(30, 90, 160), accent = rgb(240, 200, 60), stat = { key = "honks", goal = 1000 } },
	{ id = "Grudge", label = "Grudge", body = "Blown", set = "Ragers", rarity = "Epic", finish = "Matte", speed = 104, hp = 120,
		color = rgb(22, 22, 26), accent = rgb(210, 30, 30), stat = { key = "sabotages", goal = 40 } },
	{ id = "RageRocket", label = "Rage Rocket", body = "Rocket", set = "Ragers", rarity = "Epic", speed = 105, hp = 70,
		color = rgb(226, 40, 40), accent = rgb(255, 200, 40), streak = 7 },

	-- Golden Hour: trophies for collecting itself
	{ id = "GoldRush", label = "Gold Rush", body = "Taxi", set = "Golden", rarity = "Epic", finish = "Gold", speed = 84, hp = 130,
		color = rgb(255, 200, 60), accent = rgb(40, 36, 30), spots = 12 },
	{ id = "ChromeBean", label = "Chrome Bean", body = "Hatch", set = "Golden", rarity = "Epic", finish = "Chrome", speed = 86, hp = 100,
		color = rgb(215, 222, 230), accent = rgb(60, 200, 255), sets = 2 },
	{ id = "SunKing", label = "Sun King", body = "Super", set = "Golden", rarity = "Legendary", finish = "Gold", speed = 105, hp = 95,
		color = rgb(255, 196, 50), accent = rgb(255, 255, 255), sets = 4 },
	{ id = "GridlockKing", label = "Gridlock King", body = "Limo", set = "Golden", rarity = "Legendary", finish = "Gold", speed = 80, hp = 240,
		color = rgb(255, 200, 60), accent = rgb(150, 60, 200), cars = 20 },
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

return {
	order = cars,
	byId = byId,
	sets = if enabled then sets else {},
	setById = setById,
	rarities = rarities,
	score = score,
}
