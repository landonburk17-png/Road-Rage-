--!strict
--[[
	WorldPlan: the planned town around the City loop (content only; every number that tunes it is
	in Config.World.Plan). Where WorldCatalog says what is scattered along the jam, this says what
	is laid out on purpose: streets, the rows of lots along them, and the one-off places.

	Who reads it (all on the server):
	  WorldParcels   cuts the streets into legal runs, reserves the land, walks each frontage and
	                 places the specials
	  WorldBuildings / WorldVenues   build one parcel each, by `kind`
	  WorldKit       reads Colors and Palettes

	Everything here is scenery. None of these streets is a RoadNetwork road: nothing drives on
	them, no player can reach them, and they never join the jam, a ramp or a downtown street. They
	only look connected, the way a town looks from a motorway: collectors run off the map edge,
	cul-de-sacs hang off the collectors, and the land inside the loop is reached under the raised
	road (an underpass between two pillar pairs).

	Coordinates are world studs as Vector3(x, 0, z) for Config.Demo.Origin = AuthoredAt and
	Config.Demo.Heading = 0 (-Z is north). WorldParcels moves every point by Origin - AuthoredAt
	and turns it by Heading, so "north", "east", "left" and "right" in the comments are for the
	authored frame. Directions that must survive that turn are stored as vectors or as "left" /
	"right" of a street's own direction, never as compass names.

	Every piece is checked again when the world is built and skipped (with one warning) if it
	clashes, so a plan that no longer matches the road costs scenery, never the build. These
	numbers were checked against RoadLayout.Maps.City as a closed loop (2026-12-03):
	  - nothing at ground level is within 70 studs of an at-grade highway centreline (33 from its
	    barrier), and nothing within 30 of a ramp lane;
	  - the only things under a deck are the two underpasses, each centred between predicted
	    pillar pairs (x = 2340: pillars at z 688 and 747; z = 980: pillars at x 1770 and 1829);
	  - nothing is in the river channel (x 1945..2105) or on the tunnel hill (x 1199..1401,
	    z 420..820), and everything is on the ground tiles (x 1050..3310, z -1410..1230).
	If the highway moves more than about 20 studs, derive this file again.

	To add a street: a Streets entry (and rows of lots as Frontages). To add a place: a Specials
	entry whose `kind` has a builder in WorldBuildings.Kinds or WorldVenues.Kinds.
	Names are plain text: no emoji (they would have to be Emoji 12.0 or older anyway).
]]

local Shared = script.Parent
local Config = require(Shared:WaitForChild("Config"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))

local PLAN = Config.World.Plan

-- How a street stops. "bulb": a turning circle; "open": it runs off the edge of the ground (the
-- point is past the edge on purpose; the builder stops where the ground does); "tee": it ends at
-- the edge of the street named in `joins`; "corner": it turns into that street (the two share the
-- corner point).
export type StreetEnd = { kind: "bulb" | "open" | "tee" | "corner", joins: string? }

-- A stretch of sidewalk. `side` is left or right of the street's own direction (first point to
-- last); `from` / `to` are studs along the centreline from the first point (nil = the whole way).
export type Sidewalk = { side: "left" | "right" | "both", from: number?, to: number? }

export type Street = {
	id: string,
	name: string, -- on the name blade at its junctions
	class: string, -- a key of WorldPlan.Classes
	points: { Vector3 }, -- centreline corners; straight between them
	from: StreetEnd,
	to: StreetEnd,
	sidewalks: { Sidewalk },
	underpass: Vector3?, -- where it passes under the raised highway (searched for a gap between pillars)
	follow: string?, -- slides with this street when that one's underpass moves
}

export type StreetClass = {
	width: number, -- asphalt
	sidewalk: number, -- 0 = never has one
	bulb: boolean, -- a dead end gets a turning circle
	centreLine: boolean, -- one yellow line part per run
}

-- One slot of a frontage's programme.
export type Lot = { kind: string, name: string?, variant: string? }

-- A row of lots along one side of a street. The lot line runs from `from` to `to` (the order the
-- lots are laid out in) and `inward` points from it into the lots, so a parcel's base looks along
-- -inward (at its street).
export type Frontage = {
	id: string,
	street: string?, -- the WorldPlan street it fronts; nil = a downtown street that exists already
	follow: string?, -- slides with this street's underpass
	from: Vector3,
	to: Vector3,
	inward: Vector3, -- unit
	depth: number,
	programme: { Lot }, -- built in this order...
	houses: boolean?, -- ...or true: house lots of Plan.HouseLot to the end (the programme is the lot to repeat)
	startInset: number, -- studs before the first lot (8; 16 at a junction; 26 beside a bulb for houses)
	endInset: number,
	group: string?, -- frontages of one group share a cap (Edge: Plan.EdgeShops in all, in list order)
	gapAt: { street: string, clear: number }?, -- leave this many studs clear each way of where that street meets the lot line
	riverBack: boolean?, -- the lots back onto the river: no back fence
}

-- A one-off place. Fixed ones stand at `at`. Landmark ones are placed from the pivot of that
-- landmark's model in World.Landmarks once it is built: `take` says which of the pivot's
-- coordinates to use (the other comes from `at`), then `offset` is added, or `localOffset` in the
-- landmark's own frame (its LookVector faces the road). They are not reserved ahead of time.
export type Special = {
	id: string,
	kind: string, -- WorldBuildings.Kinds or WorldVenues.Kinds
	name: string?,
	variant: string?,
	at: Vector3?,
	width: number, -- along the parcel's X (the side that fronts the street)
	depth: number,
	face: Vector3?, -- unit: the way the parcel's base looks (at its street). nil with a landmark = the way the landmark faces
	follow: string?,
	landmark: string?,
	take: ("x" | "z" | "xz")?,
	offset: Vector3?,
	localOffset: Vector3?,
	options: { [string]: any }?, -- handed to the builder in spec.options
}

-- A privacy fence with a tree every `treeEvery` studs, between houses and the jam. The builder
-- breaks it where a street crosses.
export type Buffer = { id: string, from: Vector3, to: Vector3, treeEvery: number, follow: string? }

export type Map = { Streets: { Street }, Frontages: { Frontage }, Specials: { Special }, Buffers: { Buffer } }

local WorldPlan = {}

-- The Config.Demo.Origin these coordinates were written for.
WorldPlan.AuthoredAt = Vector3.new(2500, 1, 0)

WorldPlan.Classes = {
	["local"] = { width = PLAN.LocalWidth, sidewalk = PLAN.SidewalkWidth, bulb = true, centreLine = false },
	collector = { width = PLAN.CollectorWidth, sidewalk = PLAN.CollectorSidewalk, bulb = true, centreLine = true },
	rural = { width = PLAN.RuralWidth, sidewalk = 0, bulb = true, centreLine = false },
} :: { [string]: StreetClass }

-- Fence pieces (Wood). A piece stays under 150 long so WorldBuilder never takes it for ground.
WorldPlan.Fence = { height = 7, thickness = 0.6, maxPiece = 146 }

--------------------------------------------------------------------------------------------------
-- Names (plain text)
--------------------------------------------------------------------------------------------------

WorldPlan.Names = {
	Storefronts = WorldCatalog.ShopNames, -- drawn without replacement per frontage
	StripUnits = { "ZIPPER NAILS", "LANE CHANGE LAUNDRY", "PIT STOP PIZZA", "HONK & PAWN", "TAILGATE TACOS", "U-TURN TAILORS" },
	Plazas = { "MERGE MILE PLAZA", "BUMPER SQUARE" },
	BigBox = "MERGE MART",
	DriveThru = "BRAKE FAST BURGER",
	GasStation = "GRIDLOCK GAS",
	Diner = "IDLE DINER",
	GarageSouth = "PARK & HONK",
	GarageNorth = "NORTHSIDE PARKING",
	DriveIn = "STARLITE DRIVE-IN",
	Marquee = "NOW SHOWING: STUCK IN TRAFFIC 2",
	Snacks = "SNACKS",
	BoatRamp = "BOAT RAMP",
	StadiumParking = "STADIUM PARKING",
	FairParking = "FAIR PARKING",
	StaffParking = "STAFF ONLY",
	DonutParking = "DONUT PARKING",
	Stop = "STOP",
	GarageBlade = "P",
	GateJam = "NO ACCESS", -- a gated join's board, read from the jam...
	GateTown = "LOCAL TRAFFIC ONLY", -- ...and from the street behind it
}

--------------------------------------------------------------------------------------------------
-- Colours and variants
--------------------------------------------------------------------------------------------------

-- The catalog's palettes are shared with the scatter, so a planned house is the same family of
-- colours as the rest of the world. Tuned in WorldCatalog, read from here.
WorldPlan.Palettes = {
	House = WorldCatalog.Palettes.House,
	Roof = WorldCatalog.Palettes.Roof,
	Shop = WorldCatalog.Palettes.Shop,
	ParkedCar = WorldCatalog.Palettes.ParkedCar,
	Leaves = WorldCatalog.Palettes.Leaves,
	-- Brick and render for shop bodies (the Shop palette is for awnings, fascias and accents).
	ShopBody = {
		Color3.fromRGB(150, 78, 62),
		Color3.fromRGB(196, 186, 170),
		Color3.fromRGB(120, 96, 84),
		Color3.fromRGB(214, 204, 188),
	},
	Trim = {
		Color3.fromRGB(240, 240, 238),
		Color3.fromRGB(60, 62, 70),
		Color3.fromRGB(222, 214, 196),
	},
}

WorldPlan.Colors = {
	Asphalt = Color3.fromRGB(60, 60, 64),
	Sidewalk = Color3.fromRGB(175, 172, 165),
	Kerb = Color3.fromRGB(160, 158, 152),
	Gravel = Color3.fromRGB(150, 140, 122),
	CentreLine = Color3.fromRGB(235, 200, 60),
	Paint = Color3.fromRGB(235, 235, 230),
	BlueBay = Color3.fromRGB(60, 120, 220),
	Hedge = Color3.fromRGB(60, 110, 55),
	Fence = Color3.fromRGB(125, 92, 62),
	Steel = Color3.fromRGB(95, 98, 105),
	Concrete = Color3.fromRGB(175, 172, 165),
	White = Color3.fromRGB(240, 240, 238),
	StopSign = Color3.fromRGB(200, 40, 40),
	NameBlade = Color3.fromRGB(30, 110, 70),
	WindowDay = Color3.fromRGB(60, 80, 105), -- every window, so day and night match the scatter's
	WindowNight = Color3.fromRGB(255, 214, 140),
	DarkGlass = Color3.fromRGB(28, 32, 40), -- car cabins, shop doors
	LampHead = Color3.fromRGB(210, 210, 200),
	LampNight = Color3.fromRGB(255, 244, 214), -- lot poles and street lamps
	DriveInLampNight = Color3.fromRGB(255, 180, 120), -- dim, so the screen stays the brightest thing
	DeckStripNight = Color3.fromRGB(210, 225, 255), -- parking garage deck lights
	GarageBlade = Color3.fromRGB(40, 90, 200),
	GarageBladeNight = Color3.fromRGB(90, 150, 255),
	DinerStripe = Color3.fromRGB(255, 90, 90),
	Screen = Color3.fromRGB(20, 22, 30), -- the drive-in screen board (as the stadium's)
	ScreenText = Color3.fromRGB(255, 220, 80),
}

-- Relative odds of each look.
WorldPlan.Variants = {
	House = { { name = "Ranch", weight = 45 }, { name = "TwoStorey", weight = 35 }, { name = "Cottage", weight = 20 } },
	Shop = { { name = "Brick", weight = 1 }, { name = "Modern", weight = 1 } }, -- "Diner" is only ever asked for by name
}

--------------------------------------------------------------------------------------------------
-- The City loop
--------------------------------------------------------------------------------------------------

local function at(x: number, z: number): Vector3
	return Vector3.new(x, 0, z)
end

local NORTH, SOUTH, EAST, WEST = Vector3.new(0, 0, -1), Vector3.new(0, 0, 1), Vector3.new(1, 0, 0), Vector3.new(-1, 0, 0)

local BULB: StreetEnd = { kind = "bulb" }
local OPEN: StreetEnd = { kind = "open" }
local function tee(street: string): StreetEnd
	return { kind = "tee", joins = street }
end
local function corner(street: string): StreetEnd
	return { kind = "corner", joins = street }
end

-- The ground tiles end at x 1050 / 3310 and z -1410 / 1230. An open end is written 30 past that,
-- so the last legal sample is the edge itself however the street is sampled.
local EDGE_SOUTH, EDGE_EAST = 1260, 3340 -- (no street runs off the north edge any more: see River Rd)

-- Lot lines sit at the back of the sidewalk.
local LOCAL_LOT = PLAN.LocalWidth / 2 + PLAN.SidewalkWidth -- 17 from a residential centreline
local COLLECTOR_LOT = PLAN.CollectorWidth / 2 + PLAN.CollectorSidewalk -- 20
-- Downtown streets are RoadNetwork roads: one lane each way plus the city sidewalk.
local DOWNTOWN_LOT = Config.Map.LaneWidth + Config.City.SidewalkWidth -- 22

-- Three networks that never meet. Each has a way off the map (or, for River Rd, out to Uptown
-- Exit E's crossing), so none reads as a dead island:
--   east   CommuterAve (off the south edge) with the suburb's cul-de-sacs, the Riverside Blvd
--          frontage road along the south leg, and Donut Ln; Detour Dr (off the east edge) is its
--          own little piece beside the east leg
--   north  River Rd, along the river's east bank, from a turning circle just short of Uptown
--          Exit E (Maps.City puts that ramp across its old line to the north edge, and the ground
--          now runs on past it toward Uptown, so an open end would stop mid-field)
--   lobe   Old Loop Rd (off the south edge), into the land inside the loop's tail under the
--          raised south leg; Maple St reaches Riverbank Ln under the raised descent
-- Frontage roads sit 90 studs from the highway centreline where it is at grade, so with the
-- 6-stud shift WorldParcels gives a bulb beside the jam, even its kerb ring is 70 away. Open country, with no streets: west of the tunnel, and between the river and
-- the tunnel north of the first bridge's approach.
local Streets: { Street } = {
	{
		id = "CommuterAve",
		name = "COMMUTER AVE",
		class = "collector",
		points = { at(2800, -336), at(2800, EDGE_SOUTH) },
		from = tee("RiversideBlvd"),
		to = OPEN,
		sidewalks = { { side = "both", from = 106, to = 1156 } }, -- z -230..820: past the last cul-de-sac it is a country road
	},
	{
		id = "RiversideBlvd",
		name = "RIVERSIDE BLVD",
		class = "collector",
		points = { at(2550, -350), at(3150, -350) },
		from = BULB,
		to = corner("DonutLn"),
		sidewalks = { { side = "right" } }, -- the south side, where the shops are; the north side is the verge to the jam
	},
	{
		id = "DonutLn",
		name = "DONUT LN",
		class = "local",
		points = { at(3150, -350), at(3150, -470) },
		from = corner("RiversideBlvd"),
		to = BULB,
		sidewalks = {},
	},
	{
		id = "BrakeLightLn",
		name = "BRAKE LIGHT LN",
		class = "local",
		points = { at(2786, -140), at(2546, -140) },
		from = tee("CommuterAve"),
		to = BULB,
		sidewalks = { { side = "both" } },
	},
	{
		id = "IdleWay",
		name = "IDLE WAY",
		class = "local",
		points = { at(2786, 60), at(2546, 60) },
		from = tee("CommuterAve"),
		to = BULB,
		sidewalks = { { side = "both" } },
	},
	{
		id = "MapleCt",
		name = "MAPLE CT",
		class = "local",
		-- The bulb's kerb is 97 from the x = 2340 leg, which is at grade here (Plan.PerpClear).
		points = { at(2786, 400), at(2462, 400) },
		from = tee("CommuterAve"),
		to = BULB,
		sidewalks = { { side = "both" } },
	},
	{
		id = "YieldSt",
		name = "YIELD ST",
		class = "local",
		points = { at(2786, 562), at(2460, 562) },
		from = tee("CommuterAve"),
		to = BULB,
		sidewalks = { { side = "both" } },
	},
	{
		id = "MapleSt",
		name = "MAPLE ST",
		class = "local",
		-- z = 717 is the middle of the gap between the pillar pairs at z 688 and 747, where the
		-- deck is about 20 studs up.
		points = { at(2786, 717), at(2208, 717) },
		from = tee("CommuterAve"),
		to = tee("RiverbankLn"),
		sidewalks = { { side = "both", from = 0, to = 356 } }, -- east of x 2430: no sidewalk under the deck
		underpass = at(2340, 717),
	},
	{
		id = "RiverbankLn",
		name = "RIVERBANK LN",
		class = "local",
		points = { at(2196, 340), at(2196, 815) },
		from = BULB,
		to = BULB,
		sidewalks = { { side = "both" } },
	},
	{
		id = "DetourDr",
		name = "DETOUR DR",
		class = "local",
		-- Stops at z -720, short of the donut shop (about z -635), then leaves by the east edge.
		points = { at(3150, -720), at(3150, -1080), at(EDGE_EAST, -1080) },
		from = BULB,
		to = OPEN,
		sidewalks = { { side = "right", from = 30, to = 340 } }, -- the east side, along the shops
	},
	{
		id = "RiverRd",
		name = "RIVER RD",
		class = "rural",
		-- Uptown Exit E's west leg crosses x 2135 at z -1207: the bulb's kerb ring (25) stays 42
		-- studs clear of its lane, more than WorldParcels' RAMP_CLEAR of 30.
		points = { at(2135, -1140), at(2135, 150) },
		from = BULB,
		to = BULB,
		sidewalks = {},
	},
	{
		id = "OldLoopRd",
		name = "OLD LOOP RD",
		class = "rural",
		-- x = 1800 is the middle of the gap between the pillar pairs at x 1770 and 1829 (deck about
		-- 22 up).
		points = { at(1800, EDGE_SOUTH), at(1800, 480) },
		from = OPEN,
		to = BULB,
		sidewalks = {},
		underpass = at(1800, 980),
	},
	{
		id = "BoatRampRd",
		name = "BOAT RAMP RD",
		class = "rural",
		points = { at(1811, 1100), at(1905, 1100) },
		from = tee("OldLoopRd"),
		to = BULB,
		sidewalks = {},
		follow = "OldLoopRd",
	},
}

local Frontages: { Frontage } = {}

local HOUSE: Lot = { kind = "House" }

-- A row of house lots on each side of an east-west residential street at z, from x1 to x2.
local function houseRowsEW(street: string, z: number, x1: number, x2: number, startInset: number, endInset: number, follow: string?)
	for _, side in { -1, 1 } do
		table.insert(Frontages, {
			id = street .. (if side < 0 then "North" else "South"),
			street = street,
			follow = follow,
			from = at(x1, z + side * LOCAL_LOT),
			to = at(x2, z + side * LOCAL_LOT),
			inward = if side < 0 then NORTH else SOUTH,
			depth = PLAN.HouseDepth,
			programme = { HOUSE },
			houses = true,
			startInset = startInset,
			endInset = endInset,
		})
	end
end

-- Commercial rows come first: when the part budget runs short it is houses that are dropped.
-- Riverside Blvd, south side: the shops face the jam across their own parking.
table.insert(Frontages, {
	id = "RiversideW",
	street = "RiversideBlvd",
	from = at(2578, -350 + COLLECTOR_LOT), -- clear of the west bulb
	to = at(2780, -350 + COLLECTOR_LOT), -- CommuterAve's sidewalk
	inward = SOUTH,
	depth = PLAN.CommercialDepth,
	-- The gas station takes the CommuterAve corner. 202 studs holds both at their widest.
	programme = { { kind = "DriveThru", name = WorldPlan.Names.DriveThru }, { kind = "GasStation", name = WorldPlan.Names.GasStation } },
	startInset = 8,
	endInset = 0,
})
table.insert(Frontages, {
	id = "RiversideE",
	street = "RiversideBlvd",
	from = at(2820, -350 + COLLECTOR_LOT),
	to = at(3150, -350 + COLLECTOR_LOT),
	inward = SOUTH,
	depth = 148, -- the big box's lot is deeper than Plan.CommercialDepth
	programme = { { kind = "BigBox", name = WorldPlan.Names.BigBox }, { kind = "StripMall", name = "MERGE MILE PLAZA" } },
	startInset = 16,
	endInset = 0,
})
table.insert(Frontages, {
	id = "Detour",
	street = "DetourDr",
	from = at(3150 + LOCAL_LOT, -1066),
	to = at(3150 + LOCAL_LOT, -750), -- clear of the south bulb
	inward = EAST,
	depth = PLAN.CommercialDepth,
	programme = { { kind = "StripMall", name = "BUMPER SQUARE" }, { kind = "Shop" }, { kind = "Shop" } },
	startInset = 16,
	endInset = 0,
})
-- Storefronts on the outer side of downtown's edge streets: they front a street that is already
-- there, so no new asphalt, and their backs (with the big sign band) face the jam. Each stretch
-- stops 30 studs short of the ramp at its end, and the lots are 66 deep so their rear pads stay
-- 72 studs from the highway centreline. Plan.EdgeShops caps them in this order.
table.insert(Frontages, {
	id = "EdgeE",
	from = at(2900 + DOWNTOWN_LOT, -776), -- Exit 2 comes in along z -807
	to = at(2900 + DOWNTOWN_LOT, -590),
	inward = EAST,
	depth = 66,
	programme = { { kind = "ShopUrban" }, { kind = "ShopUrban" } },
	startInset = 8,
	endInset = 0,
	group = "Edge",
})
table.insert(Frontages, {
	id = "EdgeS",
	from = at(2724, -600 + DOWNTOWN_LOT), -- On-ramp S leaves along x 2693
	to = at(2910, -600 + DOWNTOWN_LOT),
	inward = SOUTH,
	depth = 66,
	programme = { { kind = "ShopUrban" }, { kind = "ShopUrban" } },
	startInset = 8,
	endInset = 0,
	group = "Edge",
})
table.insert(Frontages, {
	id = "EdgeN",
	from = at(2490, -1000 - DOWNTOWN_LOT),
	to = at(2676, -1000 - DOWNTOWN_LOT), -- On-ramp N leaves along x 2707
	inward = NORTH,
	depth = 66,
	programme = { { kind = "ShopUrban" }, { kind = "ShopUrban" } },
	startInset = 8,
	endInset = 0,
	group = "Edge",
})
table.insert(Frontages, {
	id = "EdgeW",
	from = at(2500 - DOWNTOWN_LOT, -742), -- Exit 1 curves in from x 2379 to z -793
	to = at(2500 - DOWNTOWN_LOT, -560),
	inward = WEST,
	depth = 66,
	programme = { { kind = "ShopUrban" }, { kind = "ShopUrban" } },
	startInset = 8,
	endInset = 0,
	group = "Edge",
})

-- The suburb: about 70 house lots. Rows start 16 in from CommuterAve's sidewalk and stop 26 short
-- of a street's end where it has a bulb.
houseRowsEW("BrakeLightLn", -140, 2786, 2546, 16, 26)
houseRowsEW("IdleWay", 60, 2786, 2546, 16, 26)
houseRowsEW("MapleCt", 400, 2786, 2462, 16, 26)
houseRowsEW("YieldSt", 562, 2786, 2460, 16, 26)
-- Maple St has lots only east of x 2430: west of that it runs under the deck. Its rows move with
-- its underpass.
houseRowsEW("MapleSt", 717, 2786, 2430, 16, 8, "MapleSt")
-- Riverbank Ln, inside the loop's tail. The west lots back onto the river; the east lots keep 71
-- studs from the x = 2340 leg and leave room for Maple St to come in.
table.insert(Frontages, {
	id = "RiverbankLnWest",
	street = "RiverbankLn",
	from = at(2196 - LOCAL_LOT, 340),
	to = at(2196 - LOCAL_LOT, 815),
	inward = WEST,
	depth = PLAN.HouseDepth,
	programme = { HOUSE },
	houses = true,
	startInset = 26,
	endInset = 26,
	riverBack = true,
})
table.insert(Frontages, {
	id = "RiverbankLnEast",
	street = "RiverbankLn",
	from = at(2196 + LOCAL_LOT, 340),
	to = at(2196 + LOCAL_LOT, 815),
	inward = EAST,
	depth = PLAN.HouseDepth,
	programme = { HOUSE },
	houses = true,
	startInset = 26,
	endInset = 26,
	gapAt = { street = "MapleSt", clear = 34 },
})

-- Fixed specials first (they are reserved before the landmarks are placed), then the lots that
-- hang off a landmark. Widths run along the side that fronts the street.
local Specials: { Special } = {
	-- Two parking garages on downtown's inner strips, where the jam looks straight at them. The OUT
	-- door is on the left as you face the street (x -15 in the parcel), so a car leaving turns right
	-- into the near lane: PARK & HONK onto E600-1_E (about 130 studs to On-ramp S), NORTHSIDE
	-- onto E1000-2_W (about 143 to On-ramp N).
	{
		id = "GarageSouth",
		kind = "ParkingGarage",
		name = WorldPlan.Names.GarageSouth,
		at = at(2555, -544),
		width = 110,
		depth = 56,
		face = NORTH, -- street z -600
		options = { outDoorX = -15, inDoorX = 15 },
	},
	{
		id = "GarageNorth",
		kind = "ParkingGarage",
		name = WorldPlan.Names.GarageNorth,
		at = at(2835, -1056),
		width = 110,
		depth = 56,
		face = SOUTH, -- street z -1000
		options = { outDoorX = -15, inDoorX = 15 },
	},
	-- The lobe inside the loop's tail, along Old Loop Rd. All four slide with its underpass.
	{
		id = "DriveIn",
		kind = "DriveIn",
		name = WorldPlan.Names.DriveIn,
		at = at(1655, 790),
		width = 230,
		depth = 200,
		-- Looks north at its own screen (the screen stands on the north edge and faces south, at the
		-- raised south leg). The entrance is on the parcel's +X edge: east, to Old Loop Rd.
		face = NORTH,
		follow = "OldLoopRd",
		options = { marquee = WorldPlan.Names.Marquee, entrance = "right" },
	},
	{
		id = "Diner",
		kind = "Shop",
		variant = "Diner",
		name = WorldPlan.Names.Diner,
		at = at(1872, 750), -- 8 studs back from Old Loop Rd: at 1864 the lot edge sat on the road verge and was skipped
		width = 64,
		depth = 100,
		face = WEST,
		follow = "OldLoopRd",
	},
	{
		id = "Farmstead",
		kind = "Farmstead",
		at = at(1735, 555), -- clear of Old Loop Rd's north bulb
		width = 90,
		depth = 80,
		face = EAST,
		follow = "OldLoopRd",
	},
	{
		id = "Marina",
		kind = "Marina",
		name = WorldPlan.Names.BoatRamp,
		at = at(1900, 1160), -- its east edge is 10 studs from the water, so the docks reach out over it
		width = 70,
		depth = 60,
		face = NORTH, -- Boat Ramp Rd's bulb
		follow = "OldLoopRd",
		options = { water = "right" },
	},
	-- Lots that belong to a landmark, so there is no parking without a reason for it.
	{
		id = "StadiumParkingA",
		kind = "ParkingLot",
		variant = "Stadium",
		name = WorldPlan.Names.StadiumParking,
		landmark = "Stadium",
		take = "xz",
		localOffset = Vector3.new(-140, 0, 0), -- beside the stadium, along the road it faces
		width = 110,
		depth = 90,
	},
	{
		id = "StadiumParkingB",
		kind = "ParkingLot",
		variant = "Stadium",
		name = WorldPlan.Names.StadiumParking,
		landmark = "Stadium",
		take = "xz",
		localOffset = Vector3.new(140, 0, 0),
		width = 110,
		depth = 90,
	},
	{
		id = "FairParking",
		kind = "ParkingLot",
		variant = "Single",
		name = WorldPlan.Names.FairParking,
		landmark = "FerrisWheel",
		take = "z",
		at = at(2171, 0), -- River Rd's east verge, level with the wheel
		width = 100,
		depth = 44,
		face = WEST,
	},
	-- No staff car park at the Factory: the factory stands on River Rd's verge itself (x 2154 to
	-- 2218) with its container yard on both sides, so the lot never fitted and was skipped with a
	-- warning on every start (checked in Studio 2026-12-06, level with it and 62 studs either way).
	{
		id = "DonutParking",
		kind = "ParkingLot",
		variant = "Lot",
		name = WorldPlan.Names.DonutParking,
		landmark = "DonutShop",
		take = "z",
		-- x 3166 keeps the pad 71 studs from the highway where it curves in behind the shop.
		at = at(3166, 0),
		offset = Vector3.new(0, 0, 88), -- south of the shop, up to Donut Ln's bulb
		width = 70,
		depth = 80,
		face = SOUTH,
	},
}

local Buffers: { Buffer } = {
	-- Behind Riverbank Ln's east lots, beside the x = 2340 leg (65 studs from its centreline).
	{ id = "RiverbankFence", from = at(2275, 350), to = at(2275, 800), treeEvery = 36 },
	-- Behind Brake Light Ln's north row, between the houses and the shops' rear walls.
	{ id = "BrakeLightFence", from = at(2572, -220), to = at(2786, -220), treeEvery = 36 },
}

-- By Config.Demo.Layout. A layout that isn't here has no plan (scatter only). CityDeadEnd has
-- none on purpose: its road ends north through a tunnel where this plan has River Rd, and the
-- lobe's land isn't inside anything.
-- CityRing (Config.Demo.Layout): the same plan, except that its city streets are two lanes each way,
-- so each half is one lane wider and what fronts a downtown street (the two garages, the edge shops)
-- stands one lane further back, a lane shallower so its back keeps clear of the loop. WorldParcels
-- tests every piece against the real map and leaves out what the Uptown ring or a connector covers.
local WIDER = Config.Map.LaneWidth
local function setBack<T>(list: { T }, pick: (any) -> boolean): { T }
	local out = {}
	for _, entry: any in list do
		if pick(entry) then
			local copy = table.clone(entry)
			-- (Away from the street: a frontage's inward, or opposite the way a special faces.)
			local away: Vector3 = if copy.inward then copy.inward else -(copy.face :: Vector3)
			if copy.from then
				copy.from += away * WIDER
				copy.to += away * WIDER
			end
			if copy.at then
				copy.at += away * (WIDER / 2) -- (a special's at is its centre: front back a lane, back where it was)
			end
			copy.depth -= WIDER
			table.insert(out, copy)
		else
			table.insert(out, entry)
		end
	end
	return out
end

WorldPlan.Maps = {
	City = { Streets = Streets, Frontages = Frontages, Specials = Specials, Buffers = Buffers },
	CityRing = {
		Streets = Streets,
		Frontages = setBack(Frontages, function(frontage)
			return frontage.group == "Edge"
		end),
		Specials = setBack(Specials, function(special)
			return special.kind == "ParkingGarage"
		end),
		Buffers = Buffers,
	},
} :: { [string]: Map }

-- The plan for a layout, or nil.
function WorldPlan.get(layout: string): Map?
	return WorldPlan.Maps[layout]
end

return WorldPlan
