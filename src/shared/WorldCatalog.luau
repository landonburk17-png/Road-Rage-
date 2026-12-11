--!strict
--[[
	WorldCatalog: what the world around the jam is made of (content only; numbers are in
	Config.World). WorldBuilder reads the zones and props on the server, and WorldController reads
	the billboard jokes on each device.

	Zones run along the main road, as shares of its length (0 = where it starts, 1 = its end). Every
	scattered prop takes the zone of the nearest stretch of road, so the land between roads gets a
	theme too. Each zone has one landmark, built where it fits on the side with more room.
	A main road that is a loop uses LoopZones instead: there 1 meets 0 at the lap line. Zones never
	wrap, so a zone that straddles the seam is two entries (only one of them with the landmark).

	A prop's `kind` must have a builder in WorldBuilder (PROPS table). Weights are relative.
	To add a zone: add an entry here; to add a prop kind: add a builder and use it in a zone.
	Houses, shops, gas stations and parking lots are not props any more: they are planned parcels
	(shared/WorldPlan, built by WorldBuildings / WorldVenues), so a zone's props are what grows or
	stands between them. ShopNames, Text.GasPrice and the House / Roof / Shop / ParkedCar palettes
	stay here: WorldPlan reads them.
	Text shown in game must use emoji from Emoji 12.0 or older (Roblox draws newer ones as nothing).
]]

export type PropWeight = { kind: string, weight: number }
export type Zone = {
	name: string,
	from: number,
	to: number,
	density: number, -- 0..1, how full the roadside band is
	landmark: string?,
	props: { PropWeight },
}

export type RoadsideEvent = {
	name: string, -- its builder in RoadsideEventController (EVENTS table)
	title: string, -- the note players near it get
	weight: number, -- relative odds
	seconds: number, -- how long it lasts (the builder's timeline fits inside this)
	phases: { string }?, -- DayCycle names it can happen in (nil = any time)
	noWeather: { string }?, -- weathers it never happens in
	onShoulder: boolean?, -- uses the shoulder on one side: the server picks a side clear of other roads
	openSky: boolean?, -- needs open sky above the road (not under an overpass)
	switch: string?, -- a Config.World table whose Enabled = false keeps it out of the random picks
}

local WorldCatalog = {}

WorldCatalog.Zones = {
	{
		name = "Maple Grove", -- suburbs where the jam starts (the houses are WorldPlan's streets)
		from = 0,
		to = 0.14,
		density = 0.45,
		landmark = "WaterTower",
		props = { { kind = "Tree", weight = 6 }, { kind = "Bush", weight = 2 } },
	},
	{
		name = "Honkworks Industrial",
		from = 0.14,
		to = 0.26,
		density = 0.45,
		landmark = "Factory",
		props = {
			{ kind = "Warehouse", weight = 4 },
			{ kind = "Containers", weight = 4 },
			{ kind = "Smokestack", weight = 1 },
			{ kind = "Tree", weight = 1 },
		},
	},
	{
		name = "Gridlock Stadium",
		from = 0.26,
		to = 0.36,
		density = 0.35,
		landmark = "Stadium",
		props = { { kind = "Tree", weight = 4 }, { kind = "Bush", weight = 2 } },
	},
	{
		name = "Merge Mile", -- shops and drive-thrus (WorldPlan's frontage roads); the scatter only plants between them
		from = 0.36,
		to = 0.5,
		density = 0.35,
		landmark = "DonutShop",
		props = { { kind = "Tree", weight = 3 }, { kind = "Bush", weight = 2 } },
	},
	{
		name = "Riverside",
		from = 0.5,
		to = 0.7,
		density = 0.5,
		landmark = "FerrisWheel",
		props = { { kind = "Tree", weight = 7 }, { kind = "Bush", weight = 3 } },
	},
	{
		name = "Slowpoke Farms",
		from = 0.7,
		to = 0.84,
		density = 0.45,
		landmark = "WindFarm",
		props = {
			{ kind = "Field", weight = 6 },
			{ kind = "Barn", weight = 1 },
			{ kind = "Silo", weight = 1 },
			{ kind = "WindTurbine", weight = 1 },
			{ kind = "Tree", weight = 2 },
		},
	},
	{
		name = "Bottleneck Hills", -- pines and rocks round the tunnel
		from = 0.84,
		to = 1,
		density = 0.6,
		landmark = "HillSign",
		props = { { kind = "Pine", weight = 8 }, { kind = "Rock", weight = 3 }, { kind = "Tree", weight = 1 } },
	},
} :: { Zone }

-- The zones of a main road that is a loop (WorldBuilder picks by road.loop). The City loop adds a
-- tail to the old road (a tunnel, a climb to a second river bridge and the descent onto the start),
-- so the shares move. The first seven are the same-named zones above (props, density, landmark) on
-- the same land as before, so every landmark stays where the planned town (shared/WorldPlan) expects
-- it: the plan's streets and lots were laid out round these pivots, and a landmark that moves lands
-- on a street. Zones itself is for open roads.
local function loopZone(name: string, from: number, to: number, keepLandmark: boolean): Zone
	for _, zone in WorldCatalog.Zones do
		if zone.name == name then
			return {
				name = zone.name,
				from = from,
				to = to,
				density = zone.density,
				landmark = if keepLandmark then zone.landmark else nil,
				props = zone.props,
			}
		end
	end
	error("WorldCatalog.LoopZones: no zone named " .. name)
end

WorldCatalog.LoopZones = {
	loopZone("Maple Grove", 0, 0.1215, true), -- from the lap line, up the west side
	loopZone("Honkworks Industrial", 0.1215, 0.2254, true),
	loopZone("Gridlock Stadium", 0.2254, 0.3122, true), -- the north side
	loopZone("Merge Mile", 0.3122, 0.4337, true), -- the east side and the south side
	loopZone("Riverside", 0.4337, 0.6072, true), -- the climb, up to the first bridge
	loopZone("Slowpoke Farms", 0.6072, 0.71, true), -- the first bridge and the land beyond the river
	loopZone("Bottleneck Hills", 0.71, 0.815, true), -- the tunnel: the pines stay round it
	-- Only on the loop: the land inside its tail, along the climb to the second bridge. No landmark:
	-- the drive-in cinema (a WorldPlan special) is what you look at here.
	{
		name = "Starlite Flats",
		from = 0.815,
		to = 0.93,
		density = 0.4,
		landmark = nil,
		props = {
			{ kind = "Tree", weight = 4 },
			{ kind = "Pine", weight = 2 },
			{ kind = "Bush", weight = 3 },
			{ kind = "Field", weight = 2 },
			{ kind = "Rock", weight = 1 },
		},
	},
	-- Maple Grove again: it straddles the seam, so the suburbs run unbroken through the lap line.
	-- No landmark here, or there would be two water towers.
	loopZone("Maple Grove", 0.93, 1, false),
} :: { Zone }

-- Roadside billboards and the stadium screen cycle through these. Fictional brands only.
WorldCatalog.BillboardJokes = {
	"HONK IF YOU'RE LATE 📯",
	"STILL STUCK? SAME",
	"DONUT STOP 🍩 NEXT EXIT (NOT REALLY)",
	"BRAKE FAST DINER ☕ OPEN 24/7",
	"YOUR BOSS IS TYPING...",
	"CHANGING LANES WON'T HELP. TRUST US",
	"SMILE, YOU'RE ON TRAFFIC CAM 📷",
	"THIS SIGN IS MOVING FASTER THAN YOU",
	"HONKWORKS 📯 HORNS SINCE 1987",
	"CONE ZONE AHEAD 🚧 PROBABLY",
	"CALL YOUR MOM. YOU HAVE TIME",
	"ROAD RAGE CITY • POP: STUCK",
	"WINDOW DOWN? SAY HI 👋",
	"FAST LANE IS NOT A LOUNGE",
	"PIT STOP PIZZA 🍕 ETA: TUESDAY",
	"RAGE RESPONSIBLY 😡",
	"GRIDLOCK GYM 💪 YOU'RE ALREADY SITTING",
	"MERGE MART: ZIPPER SALE ALL WEEK",
}

-- Shop signs on Merge Mile.
WorldCatalog.ShopNames = {
	"BRAKE FAST DINER",
	"HONK HARDWARE",
	"MERGE MART",
	"PIT STOP PIZZA",
	"CONE ZONE",
	"GRIDLOCK GYM",
	"LATE AGAIN LAUNDRY",
	"BUMPER PARTS",
	"DETOUR DELI",
	"YIELD YOGURT",
}

-- What the landmarks say.
WorldCatalog.Text = {
	WaterTower = "MAPLE GROVE",
	Factory = "HONKWORKS",
	StadiumScreen = "GO CONES! 🚧",
	DonutShop = "DONUT STOP 🍩",
	HillSign = "ROAD RAGE CITY",
	GasPrice = "GAS 💢 9.99",
}

-- Colours the props pick from.
WorldCatalog.Palettes = {
	House = {
		Color3.fromRGB(236, 224, 196),
		Color3.fromRGB(176, 205, 222),
		Color3.fromRGB(222, 186, 160),
		Color3.fromRGB(196, 222, 182),
		Color3.fromRGB(240, 240, 235),
		Color3.fromRGB(230, 200, 120),
	},
	Roof = {
		Color3.fromRGB(150, 60, 50),
		Color3.fromRGB(70, 75, 90),
		Color3.fromRGB(110, 80, 60),
		Color3.fromRGB(60, 95, 120),
	},
	Leaves = {
		Color3.fromRGB(70, 135, 60),
		Color3.fromRGB(95, 150, 60),
		Color3.fromRGB(55, 115, 65),
		Color3.fromRGB(120, 160, 70),
		Color3.fromRGB(200, 120, 50), -- a few autumn trees
	},
	Container = {
		Color3.fromRGB(190, 60, 45),
		Color3.fromRGB(40, 100, 170),
		Color3.fromRGB(230, 170, 40),
		Color3.fromRGB(60, 140, 90),
		Color3.fromRGB(120, 120, 125),
	},
	Shop = {
		Color3.fromRGB(240, 90, 80),
		Color3.fromRGB(60, 150, 230),
		Color3.fromRGB(250, 190, 60),
		Color3.fromRGB(120, 200, 110),
		Color3.fromRGB(190, 110, 220),
	},
	Crop = {
		Color3.fromRGB(214, 190, 90),
		Color3.fromRGB(120, 170, 70),
		Color3.fromRGB(150, 110, 70),
		Color3.fromRGB(200, 210, 110),
	},
	ParkedCar = {
		Color3.fromRGB(200, 40, 40),
		Color3.fromRGB(240, 240, 240),
		Color3.fromRGB(30, 30, 35),
		Color3.fromRGB(50, 90, 180),
		Color3.fromRGB(170, 170, 175),
		Color3.fromRGB(240, 200, 50),
	},
}

-- Roadside events: something happening beside the jam near a player, the same for everyone who's
-- there (RoadsideEventService picks them, RoadsideEventController builds and animates them on each
-- device). Each one is a thing to point at and talk about while you're stuck.
WorldCatalog.Events = {
	{ name = "Breakdown", title = "🔧 BREAKDOWN ON THE SHOULDER", weight = 4, seconds = 62, onShoulder = true },
	{ name = "PoliceChase", title = "🚨 POLICE CHASE!", weight = 3, seconds = 22, onShoulder = true },
	{ name = "Cow", title = "🐄 COW ON THE LOOSE!", weight = 3, seconds = 60, onShoulder = true },
	{
		name = "Parade",
		title = "🎉 PARADE ON THE SHOULDER",
		weight = 2,
		seconds = 130,
		phases = { "MORNING RUSH", "MIDDAY", "EVENING RUSH" },
		noWeather = { "Rain", "Storm" },
		onShoulder = true,
	},
	{
		name = "UFO",
		title = "🛸 UFO OVER THE ROAD!",
		weight = 3,
		seconds = 42,
		phases = { "NIGHT JAM" },
		onShoulder = true,
		openSky = true,
	},
	{
		-- A parody of the famous slow-speed TV chase (no real names, people or brands).
		name = "SlowChase",
		title = "📺 LIVE: THE SLOW CHASE!",
		weight = 3,
		seconds = 80,
		onShoulder = true,
		openSky = true, -- the news chopper hangs over it
		switch = "SlowChase",
	},
	{
		name = "Balloons",
		title = "🎈 HOT-AIR BALLOONS",
		weight = 3,
		seconds = 150,
		phases = { "MORNING RUSH" },
		noWeather = { "Rain", "Storm", "Fog" },
		openSky = true,
	},
} :: { RoadsideEvent }

-- The parade's banner (one per parade).
WorldCatalog.ParadeBanners = {
	"HAPPY HONK DAY",
	"NATIONAL MERGE WEEK",
	"LANE 3 APPRECIATION DAY",
	"SLOW AND STEADY PARADE",
	"FESTIVAL OF BRAKE LIGHTS",
	"CONE DAY 🚧",
}

-- The signs the Slow Chase's fans hold up (one each). Emoji 12.0 or older only.
WorldCatalog.SlowChaseSigns = {
	"GO SUV GO!",
	"HONK IF YOU'RE SLOW",
	"SLOW AND STEADY!",
	"5 MPH OF FAME",
	"WE ❤️ THE SHOULDER",
	"FASTER THAN MY LANE",
	"WORTH THE WAIT",
	"KEEP ON CRAWLING",
}

-- The zone at a share of the main road's length. `zones` is the list to look in (LoopZones for a
-- loop); nil = Zones.
function WorldCatalog.zoneAt(fraction: number, zones: { Zone }?): Zone
	local list = zones or WorldCatalog.Zones
	for _, zone in list do
		if fraction >= zone.from and fraction < zone.to then
			return zone
		end
	end
	return list[#list]
end

return WorldCatalog
