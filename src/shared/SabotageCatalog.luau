--[[
	SabotageCatalog: everything players can buy or earn.

	Fields
	  id            unique key (also used for tokens and cooldowns)
	  kind          "Sabotage" | "Boost" | "Defense" | "Chaos" (shop grouping)
	  target        "Player" (pick someone) | "Self" | "Server"
	  effect        handler name in SabotageService.Effects ("client" = a visual/physics effect
	                played by EffectsController on the victim's machine, named by params.clientEffect)
	  params.physics  "spin" | "speedCap" | "push". For cars the SERVER simulates (like Road_Rage_V2's)
	                the physics part runs on the server through VehicleService.applyServerPhysics
	  productId     Developer Product id from Creator Hub. 0 = not created yet (Robux button hidden)
	  robuxPrice    shown until the live price loads; the purchase prompt always shows the real price
	  cashPrice     the free, earnable path. Keep everything earnable (nil = Robux only)
	  (bundles)     a Robux product for several at once lives in Config.Sabotage.Bundles[id]
	  cooldown      seconds before the same buyer can use it again
	  blockable     Insurance blocks it and bounces it back (default: true for Player targets)
	  revengeAllowed  can be used as a free revenge on whoever just sabotaged you
	  announce      shows in everyone's kill feed (default true)
	  requiresRoad  target (or buyer) must be on a road (default true). false = works anywhere
	                the target is driving, e.g. Road_Rage_V2's free-roam city
	  maxRange      studs; a "Player" item only reaches targets this close. Leader/Ahead/Behind then
	                mean "the nearest driver in range"
	  serverCooldown  seconds before ANYONE in the server can use it again
	  mergedOnly    hidden and refused until Config.Economy.Unified is on (the ported CHAOS abilities)
	  needsHost     name of a hook the host game registers through HostBridge (e.g. "destroyCar")

	Add items with the /add-sabotage skill so the anti-grief guardrails stay intact.
]]

local Items = {}

local function define(item)
	item.params = item.params or {}
	item.productId = item.productId or 0
	item.cooldown = item.cooldown or 20
	if item.blockable == nil then
		item.blockable = item.target == "Player"
	end
	if item.revengeAllowed == nil then
		item.revengeAllowed = false
	end
	if item.announce == nil then
		item.announce = true
	end
	if item.requiresRoad == nil then
		item.requiresRoad = true
	end
	item.mergedOnly = item.mergedOnly == true
	assert(item.requiresRoad or item.target ~= "Player" or item.maxRange, item.id .. ": off-road Player items need a maxRange")
	table.insert(Items, item)
	return item
end

-- SABOTAGE: hits another player ---------------------------------------------------------

define({
	id = "MudSplat",
	name = "Mud Splat",
	emoji = "🟤",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Mud", duration = 6 },
	robuxPrice = 15,
	cashPrice = 150,
	cooldown = 15,
	revengeAllowed = true,
	description = "Splatters your target's windshield with mud for 6 seconds.",
})

define({
	id = "HighBeams",
	name = "High Beams",
	emoji = "🔦",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Brights", duration = 5 },
	robuxPrice = 15,
	cashPrice = 150,
	cooldown = 15,
	revengeAllowed = true,
	description = "Blinds your target with flickering high beams for 5 seconds.",
})

define({
	id = "FlipOut",
	name = "Flip Out",
	emoji = "🙃",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "FlipCam", duration = 5 },
	robuxPrice = 25,
	cashPrice = 300,
	cooldown = 30,
	revengeAllowed = true,
	description = "Turns your target's camera upside-down for 5 seconds.",
})

define({
	id = "ClownHorn",
	name = "Clown Horn",
	emoji = "🤡",
	kind = "Sabotage",
	target = "Player",
	effect = "clownHorn",
	params = { duration = 120 },
	robuxPrice = 10,
	cashPrice = 100,
	cooldown = 20,
	revengeAllowed = true,
	description = "Your target's horn honks like a clown for 2 minutes. Harmless. Humiliating.",
})

define({
	id = "GrandmaConvoy",
	name = "Grandma Convoy",
	emoji = "👵",
	kind = "Sabotage",
	target = "Player",
	effect = "convoy",
	params = { personality = "SundayDriver", count = 5, distance = 70, duration = 30 },
	robuxPrice = 35,
	cashPrice = 400,
	cooldown = 25,
	revengeAllowed = true,
	description = "Five Sunday Drivers pull out right in front of your target.",
})

define({
	id = "OilSlick",
	name = "Oil Slick",
	emoji = "🛢️",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Spinout", physics = "spin" },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 30,
	description = "Your target hits an oil slick and spins out.",
})

define({
	id = "FlatTire",
	name = "Flat Tire",
	emoji = "📌",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "FlatTire", physics = "speedCap", duration = 8, maxSpeed = 30 },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 30,
	description = "Your target limps along at low speed for 8 seconds.",
})

define({
	id = "SurpriseRoadwork",
	name = "Surprise Roadwork",
	emoji = "🚧",
	kind = "Sabotage",
	target = "Player",
	effect = "construction",
	params = { length = 180, duration = 25 },
	robuxPrice = 49,
	cashPrice = 500,
	cooldown = 40,
	description = "Closes your target's lane with cones just ahead of them.",
})

define({
	id = "TruckWall",
	name = "Truck Wall",
	emoji = "🚛",
	kind = "Sabotage",
	target = "Player",
	effect = "convoy",
	params = {
		personality = "Truck",
		count = 1,
		allLanes = true,
		distance = 90,
		duration = 25,
		speedFactor = 0.3,
		noLaneChange = true,
	},
	robuxPrice = 99,
	cashPrice = 1200,
	cooldown = 60,
	description = "Semi trucks crawl side-by-side across every lane in front of your target.",
})

define({
	id = "CarSwap",
	name = "Car Swap",
	emoji = "🔀",
	kind = "Sabotage",
	target = "Player",
	effect = "swap",
	robuxPrice = 149,
	cashPrice = 2000,
	cooldown = 120,
	description = "Instantly swap places with a player who is ahead of you.",
})

-- Ported from Road_Rage_V2's CHAOS menu (Brake and EMP became EMP; Spin is Oil Slick).
-- Hidden until Config.Economy.Unified is on. They keep CHAOS's 180-stud range and work in free roam.

define({
	id = "EMP",
	name = "EMP",
	emoji = "⚡",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "EMP", physics = "speedCap", maxSpeed = 3, duration = 4 },
	robuxPrice = 25,
	cashPrice = 250,
	cooldown = 25,
	revengeAllowed = true,
	requiresRoad = false,
	maxRange = 180,
	mergedOnly = true,
	description = "Fries the engine of a driver within 180 studs. They stall for 4 seconds.",
})

define({
	id = "Launch",
	name = "Launch",
	emoji = "🦘",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Launch", physics = "launch", launchSpeed = 75 },
	robuxPrice = 25,
	cashPrice = 300,
	cooldown = 30,
	revengeAllowed = true,
	requiresRoad = false,
	maxRange = 180,
	mergedOnly = true,
	description = "Sends a driver within 180 studs flying into the air.",
})

define({
	id = "Explode",
	name = "Explode",
	emoji = "💣",
	kind = "Sabotage",
	target = "Player",
	effect = "explode",
	robuxPrice = 99,
	cashPrice = 1200,
	cooldown = 60,
	requiresRoad = false,
	maxRange = 180,
	mergedOnly = true,
	needsHost = "destroyCar",
	description = "Blows up the car of a driver within 180 studs. They respawn in a couple of seconds.",
})

-- BOOST: helps yourself -------------------------------------------------------------------

define({
	id = "Nitro",
	name = "Nitro",
	emoji = "🔥",
	kind = "Boost",
	target = "Self",
	effect = "client",
	params = { clientEffect = "Nitro", physics = "push", boost = 90, duration = 1.6 },
	robuxPrice = 25,
	cashPrice = 250,
	cooldown = 10,
	announce = false,
	description = "A big burst of speed.",
})

define({
	id = "Siren",
	name = "Siren",
	emoji = "🚨",
	kind = "Boost",
	target = "Self",
	effect = "siren",
	params = { duration = 10 },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 45,
	description = "Traffic in your lane pulls over for 10 seconds.",
})

define({
	id = "Airlift",
	name = "Airlift",
	emoji = "🚁",
	kind = "Boost",
	target = "Self",
	effect = "helicopter",
	params = { distance = 300 },
	robuxPrice = 99,
	cashPrice = 1500,
	cooldown = 90,
	description = "A helicopter drops you 300 studs further up the road.",
})

-- DEFENSE ----------------------------------------------------------------------------------

define({
	id = "Insurance",
	name = "Insurance",
	emoji = "🛡️",
	kind = "Defense",
	target = "Self",
	effect = "insurance",
	-- Harder to get since 2026-12-05: 1,000 Bolts each, or the Robux bundle (Config.Sabotage.Bundles,
	-- several at once). No single-item Robux product: keep productId 0.
	cashPrice = 1000,
	cooldown = 2,
	announce = false,
	description = "Blocks the next sabotage AND bounces it back at the attacker. Stacks.",
})

-- CHAOS: affects the whole server ------------------------------------------------------------

define({
	id = "RushHour",
	name = "Rush Hour",
	emoji = "🚗",
	kind = "Chaos",
	target = "Server",
	effect = "rushHour",
	params = { multiplier = 1.8, duration = 60 },
	robuxPrice = 199,
	cashPrice = 5000,
	cooldown = 180,
	description = "Floods the whole highway with extra traffic for 60 seconds. Everyone sees who did it.",
})

define({
	id = "FreightTrain",
	name = "Freight Train",
	emoji = "🚂",
	kind = "Chaos",
	target = "Server",
	effect = "train",
	params = { duration = 20, ahead = 160 },
	robuxPrice = 149,
	cashPrice = 2500,
	cooldown = 120,
	description = "A freight train blocks the road in front of the leader for 20 seconds. If YOU lead, it blocks everyone behind you.",
})

define({
	id = "Nuke",
	name = "Server Nuke",
	emoji = "☢️",
	kind = "Chaos",
	target = "Server",
	effect = "nuke",
	params = { warning = 5 },
	robuxPrice = 199,
	cashPrice = 6000,
	cooldown = 300,
	serverCooldown = 180,
	mergedOnly = true,
	needsHost = "destroyCar",
	description = "5-second countdown, then every car in the server explodes. Insurance, new players and anyone just hit are spared. Every victim gets free revenge on you.",
})

-- Indexes ---------------------------------------------------------------------------------

local ById = {}
local ByProductId = {}
for order, item in Items do
	item.order = order
	assert(not ById[item.id], "Duplicate catalog id " .. item.id)
	ById[item.id] = item
	if item.productId ~= 0 then
		assert(not ByProductId[item.productId], "Duplicate productId on " .. item.id)
		ByProductId[item.productId] = item
	end
end

return {
	Items = Items,
	ById = ById,
	ByProductId = ByProductId,
	Kinds = { "Sabotage", "Boost", "Defense", "Chaos" },
}
