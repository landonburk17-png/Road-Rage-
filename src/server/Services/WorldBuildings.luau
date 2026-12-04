--[[
	WorldBuildings: builds one planned parcel: a shop and its car park, a strip mall, a gas
	station, a drive-thru, the big box store, a house on its lot, a car park that belongs to a
	landmark. A helper for WorldParcels, which decides where each parcel goes (shared/WorldPlan)
	and calls the builder for its kind.

	Why it exists: the scattered shops were a box with a sign. Each kind here is a small place
	instead: a facade with windows, a door and an awning, a rear with a service door and a
	dumpster, plant on the roof, and its own marked car park with cars in it. Seen from the jam,
	that is the difference between "scenery" and "a town".

	The parcel frame, the same for every builder here and in WorldVenues:
	  base   a CFrame on the ground at the middle of the parcel, LookVector toward its street
	  -Z     toward the street (the lot line is at z = -spec.d / 2)
	  +X     to the right as you face the street
	  spec   { w, d, name, variant, zone, options }: the parcel's size along X and Z, the name for
	         its signs (nil: the builder picks), the look (nil: the builder rolls one), the zone's
	         name, and an `options` table (the special's from WorldPlan, or WorldParcels' own)
	  rng    the plan's Random; a builder never uses any other

	Kinds[kind] = { width = { min, max }, depth = n, build = function(model, base, spec, rng) end }
	`width` is the range the frontage walker picks a lot width from, `depth` the lot depth the
	builder was designed for (it copes with the spec.d it is given: downtown's edge lots are 66
	deep, not 70). `build` parents its parts to `model` and returns how many parked cars it placed;
	WorldParcels names and parents the model.

	WorldParcels also sets two hints on the spec, which are obeyed here: `lean` (0..4, how far into
	the part budget's drop order the build is: 1 no lot cars, 2 no yard trees, 3 no driveway cars)
	and `carsLeft` (parked cars the plan still allows). Without `carsLeft` (the sampler, a test)
	this module keeps its own count against Plan.MaxParkedCars. No one car park takes more than
	Plan.LotCarCap, so the big lots built first can't starve the rest.

	Lot life: lotKit marks its pad for LotLifeController (Kit.markLot: tag RoadRageLot, the stalls a
	car can back out of and the driveway it leaves by), and gives each parked car LotStall. Each
	device near the lot then has a car drive off now and then, and another pull in, locally.

	spec.options this module reads (all optional; the same switches by hand):
	  lotCars = false       no parked cars in a car park (or a number: at most that many)
	  trees = false         no yard tree on a house lot
	  drivewayCars = false  no car on a house's driveway
	  cars = false          both kinds of car off
	  backFence = false     (or riverBack = true) a house lot that backs onto the river
	  apronReach = n        studs from the lot line out to the street's asphalt (the sidewalk width)

	Heights are above the ground top: asphalt pads at Plan.StreetTop, walks at Plan.SidewalkTop.
	Solid parts are the building bodies only. Everything else is detail (no collision, no shadow),
	and all car park markings are paint on the pad (Kit.paint), so a 150-stall lot's lines cost no
	parts. Night: windows glow by Plan.WindowGlow odds, sign strips and canopy lights always, and a
	board that carries text never glows (Neon washes the letters out). Nothing is a RoadRageLamp.

	Must not require WorldBuilder, TrafficService or CityService (TrafficService requires
	WorldBuilder, which requires WorldParcels, which requires this).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))
local Kit = require(script.Parent:WaitForChild("WorldKit"))

local WorldBuildings = {}

local PLAN = Config.World.Plan
local COLORS = WorldPlan.Colors
local PALETTES = WorldPlan.Palettes
local NAMES = WorldPlan.Names

local MAT = Enum.Material

local STREET_TOP = PLAN.StreetTop
local WALK_TOP = PLAN.SidewalkTop
local STALL_W = PLAN.StallWidth
local STALL_D = PLAN.StallDepth
local AISLE = PLAN.AisleWidth

-- The bands of a commercial lot, back from the lot line: hedge, car park, storefront walk,
-- building, rear service strip.
local HEDGE_BAND = 4
local WALK_DEPTH = 6
local REAR_BAND = 4
local PAD_THICKNESS = 0.6
local APRON_WIDTH = 16
local END_MARGIN = 5 -- pad edge to the first stall: room for an end island
local CAR_SPACING = 14.5 -- nose to tail in a queue (a parked car is 13 long)

-- The standard shop building (Shop and ShopUrban share it).
local SHOP_W, SHOP_H, SHOP_D = 44, 14, 30

-- Colours that are the same on every parcel (the varying ones come from WorldPlan.Palettes).
local SIGN_BOARD = Color3.fromRGB(38, 40, 48) -- dark, so white letters read by day and by night
local SERVICE_DOOR = Color3.fromRGB(92, 95, 102)
local DUMPSTER = Color3.fromRGB(44, 86, 62)
local ROOF_UNIT = Color3.fromRGB(188, 190, 194)
local PLANTER = Color3.fromRGB(128, 118, 106)
local STAINLESS = Color3.fromRGB(205, 210, 216)
local CANOPY_WHITE = Color3.fromRGB(236, 236, 232)
local SAFETY_YELLOW = COLORS.CentreLine
local GARDEN_GREEN = Color3.fromRGB(52, 110, 76)
local TRUNK = Color3.fromRGB(110, 80, 55)
local BIG_BOX_BODY = Color3.fromRGB(226, 224, 216)
local BIG_BOX_BRAND = PALETTES.Shop[2] -- the blue: stripe, sign strip and pylon header all match

export type ParcelSpec = {
	w: number,
	d: number,
	name: string?,
	variant: string?,
	zone: string?,
	options: { [string]: any }?,
}

--------------------------------------------------------------------------------------------------
-- Small helpers
--------------------------------------------------------------------------------------------------

-- A solid box. `y` is its underside above the frame (so a body standing on the ground is y = 0).
local function solid(model: Instance, frame: CFrame, name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.part(model, name, Vector3.new(sx, sy, sz), frame * CFrame.new(x, y + sy / 2, z), color, material)
end

-- The same box as something you only look at.
local function deco(model: Instance, frame: CFrame, name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.detail(solid(model, frame, name, sx, sy, sz, x, y, z, color, material))
end

-- Flat ground cover whose top is `top` above the frame.
local function ground(model: Instance, frame: CFrame, name: string, sx: number, sz: number, x: number, top: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.pad(model, name, Vector3.new(sx, PAD_THICKNESS, sz), frame * CFrame.new(x, top - PAD_THICKNESS / 2, z), color, material)
end

-- Text on a board. TextScaled stops at 100 px, so the pixel density is chosen from the height of
-- one line: a tall board gets fewer pixels per stud and its letters still fill it.
local function letter(board: BasePart, faces: { Enum.NormalId }, text: string, lineHeight: number, color: Color3?)
	local pixels = math.clamp(math.floor(96 / lineHeight), 4, 16)
	for _, face in faces do
		Kit.sign(board, face, text, color, nil, nil, pixels)
	end
end

local FRONT = { Enum.NormalId.Front }
local BACK = { Enum.NormalId.Back }
local BOTH = { Enum.NormalId.Front, Enum.NormalId.Back }

local function option(spec: ParcelSpec, key: string): any
	local options = spec.options
	if options then
		return options[key]
	end
	return nil
end

local function rollVariant(kind: string, rng: Random): string
	local list = WorldPlan.Variants[kind]
	local total = 0
	for _, entry in list do
		total += entry.weight
	end
	local roll = rng:NextNumber() * total
	for _, entry in list do
		roll -= entry.weight
		if roll <= 0 then
			return entry.name
		end
	end
	return list[1].name
end

-- A copy of `list` in random order (so names and colours can be dealt without repeats).
local function shuffled<T>(list: { T }, rng: Random): { T }
	local copy = table.clone(list)
	for i = #copy, 2, -1 do
		local j = rng:NextInteger(1, i)
		copy[i], copy[j] = copy[j], copy[i]
	end
	return copy
end

-- Storefront names are dealt from one bag, so two shops side by side never share a name. It
-- refills when it runs out.
local nameBag: { string } = {}
local function storefrontName(rng: Random): string
	if #nameBag == 0 then
		nameBag = shuffled(NAMES.Storefronts, rng)
	end
	return table.remove(nameBag) :: string
end

-- A tree or a bush: one ball, plus a trunk when it is a tree.
local function bush(model: Instance, frame: CFrame, x: number, y: number, z: number, diameter: number, color: Color3?)
	Kit.detail(Kit.ball(model, "Bush", diameter, frame * CFrame.new(x, y + diameter * 0.4, z), color or COLORS.Hedge, MAT.Grass))
end

local function tree(model: Instance, frame: CFrame, x: number, z: number, rng: Random)
	local height = rng:NextNumber(6, 9)
	Kit.detail(Kit.cylinder(model, "Trunk", height, 1.4, frame * CFrame.new(x, 0, z), TRUNK, MAT.Wood))
	local crown = rng:NextNumber(9, 12)
	Kit.detail(Kit.ball(model, "Leaves", crown, frame * CFrame.new(x, height + crown * 0.3, z), Kit.pick(PALETTES.Leaves, rng), MAT.Grass))
end

-- A planter box with a bush in it (2 parts).
local function planter(model: Instance, frame: CFrame, x: number, y: number, z: number)
	deco(model, frame, "Planter", 3, 1.6, 3, x, y, z, PLANTER, MAT.Concrete)
	bush(model, frame, x, y + 1.2, z, 3)
end

--------------------------------------------------------------------------------------------------
-- Parked cars: one budget for the whole plan
--------------------------------------------------------------------------------------------------

local CARS_IDLE_RESET = 10 -- seconds without a build before the count starts again

local carsPlaced = 0
local lastHouseColor: Color3? = nil
local lastBuildAt = 0

-- Starts a fresh build: the parked-car count, the name bag and the "previous house" colour.
-- WorldParcels may call it at the top of a fill. It also happens by itself when nothing has been
-- built for a while, because the Edit preview can be rebuilt many times in one Studio session
-- and a count that never reset would leave every later build without cars.
function WorldBuildings.reset()
	carsPlaced = 0
	lastHouseColor = nil
	nameBag = {}
end

local function touch()
	local now = os.clock()
	if now - lastBuildAt > CARS_IDLE_RESET then
		WorldBuildings.reset()
	end
	lastBuildAt = now
end

local takenBySpec: { [any]: number } = setmetatable({}, { __mode = "k" }) :: any

-- How many of `want` cars this parcel may place, and counts them. `key` is the spec.options
-- switch for this kind of car ("lotCars" or "drivewayCars").
local function takeCars(spec: ParcelSpec, key: string, want: number): number
	if option(spec, "cars") == false then
		return 0
	end
	local limit = option(spec, key)
	if limit == false then
		return 0
	elseif typeof(limit) == "number" then
		want = math.min(want, limit)
	end
	-- WorldParcels' hints: `lean` is how far into the drop order the build is (1: no lot cars,
	-- 3: no driveway cars) and `carsLeft` is its own count of what the plan still allows. It trims
	-- afterwards anyway; obeying here saves building cars only to destroy them.
	local lean = (spec :: any).lean or 0
	if lean >= (if key == "lotCars" then 1 else 3) then
		return 0
	end
	local left = (spec :: any).carsLeft
	if typeof(left) == "number" then
		-- Several calls can come from one parcel (a queue, then the lot), so count what this
		-- spec has taken. The hint itself is left alone: WorldParcels reads it again afterwards.
		local taken = takenBySpec[spec] or 0
		local n = math.max(0, math.min(want, left - taken))
		takenBySpec[spec] = taken + n
		return n
	end
	local n = math.max(0, math.min(want, PLAN.MaxParkedCars - carsPlaced))
	carsPlaced += n
	return n
end

-- A parked car. `heading` is 1 for nose toward +Z (away from the street) and -1 for toward it.
-- Returns the car's body and cabin.
local function parkCar(model: Instance, frame: CFrame, x: number, z: number, heading: number, rng: Random): (Part, Part)
	local yaw = (if heading > 0 then math.pi else 0) + math.rad(rng:NextNumber(-3, 3))
	return Kit.car(model, frame * CFrame.new(x, STREET_TOP, z) * CFrame.Angles(0, yaw, 0), rng)
end

--------------------------------------------------------------------------------------------------
-- Paint
--------------------------------------------------------------------------------------------------

-- A painted arrow at (x, z) pointing along (dx, dz), one of which is 0: a shaft and a stepped
-- head, as rectangles (paint can't draw a triangle).
local function arrow(rects: { { any } }, x: number, z: number, dx: number, dz: number)
	local function piece(along: number, length: number, across: number)
		if dx ~= 0 then
			table.insert(rects, { x + dx * along, z, length, across })
		else
			table.insert(rects, { x, z + dz * along, across, length })
		end
	end
	piece(-1, 6, 0.6)
	piece(2.6, 1.2, 3)
	piece(3.7, 1, 1.9)
	piece(4.5, 0.8, 0.8)
end

--------------------------------------------------------------------------------------------------
-- lotKit: the car park every commercial parcel shares
--------------------------------------------------------------------------------------------------

local CAR_HALF_WIDTH = 3.25 -- a parked car is 6.5 wide (WorldKit.car)
local LIFE_MIN_AISLE = 14 -- studs behind a stall a car needs to back out and turn
local LIFE_GATE_OUT = 2 -- studs past the pad's front edge where a leaving car fades out

--[[
	Marks a lotKit pad for lot life (Kit.markLot; LotLifeController drives the cars on each device).
	A stall is listed when a car can back out of it into open asphalt (the aisle behind it, or the
	pad's own edge) and then reach a driveway without passing through another row: the line from
	the aisle to the pad's front at the driveway's x must cross no stall that can hold a car or a
	cart corral. Driveway gaps and blue bays are empty, so they don't block. Lot coordinates in,
	the pad's own frame out. Returns { [stall] = its index in the marked list }.
]]
local function markLotLife(pad: BasePart, padX: number, padD: number, rowInfo: { any }, allStalls: { any }, free: { any }, aprons: { number }): { [any]: number }
	local index: { [any]: number } = {}
	if not Config.World.LotLife.Enabled or #aprons == 0 then
		return index
	end
	-- Things a car can't drive through: stalls that may hold a car, and the cart corrals.
	local obstacles = {}
	for _, stall in allStalls do
		if not stall.blue then
			table.insert(obstacles, stall)
		end
	end
	local function clearLine(x: number, z1: number, z2: number): boolean
		local lo, hi = math.min(z1, z2), math.max(z1, z2)
		for _, o in obstacles do
			if math.abs(o.x - x) < STALL_W / 2 + CAR_HALF_WIDTH + 0.5 and o.z + STALL_D / 2 > lo and o.z - STALL_D / 2 < hi then
				return false
			end
		end
		return true
	end
	local stalls, gates = {}, {}
	local gateOf: { [number]: number } = {}
	for _, stall in free do
		-- The aisle is behind the stall (cars park nose in): open asphalt up to the next row that
		-- way, or to the pad's edge.
		local back = -stall.nose
		local tail = stall.z + back * STALL_D / 2
		local room = if back > 0 then padD - tail else tail
		for _, info in rowInfo do
			local edge = info.z - back * STALL_D / 2 -- the near edge of that row
			if info.z ~= stall.z and (edge - tail) * back > -0.01 then
				room = math.min(room, (edge - tail) * back)
			end
		end
		if room >= LIFE_MIN_AISLE then
			local aisle = tail + back * room / 2
			-- The nearest driveway with a clear run from the aisle to the front of the pad.
			local order = table.clone(aprons)
			table.sort(order, function(a, b)
				return math.abs(a - stall.x) < math.abs(b - stall.x)
			end)
			for _, apronX in order do
				if clearLine(apronX, aisle, 0) then
					local key = math.round(apronX * 10)
					if not gateOf[key] then
						table.insert(gates, { apronX - padX, -padD / 2 - LIFE_GATE_OUT })
						gateOf[key] = #gates
					end
					table.insert(stalls, { stall.x - padX, stall.z - padD / 2, stall.nose, aisle - padD / 2, gateOf[key] })
					index[stall] = #stalls
					break
				end
			end
		end
	end
	Kit.markLot(pad, stalls, gates)
	return index
end

--[[
	Lays the car park at the front of a parcel: the asphalt pad and its paint (stall lines, row
	heads, aisle arrows, blue bays, a zebra to the door), driveway aprons through the hedge, light
	poles, end islands, cart corrals, a pylon sign and parked cars. Returns how many cars it
	placed.

	"Lot coordinates" below are x in the parcel frame and z in studs back from the pad's front
	edge. `opts` (everything optional):
	  hedge = false        no hedge band; the pad starts `margin` (default 0) behind the lot line
	  padDepth, padWidth, padX   the pad (default: two rows and an aisle, the parcel's width)
	  rows       { { z, nose, x1?, x2? } }: stall rows by their centre z; nose -1 points at the
	             street, 1 away from it (default: one row each side of one aisle)
	  aprons     { x }: driveways through the hedge (default one in the middle)
	  apronReach studs from the lot line to the street's asphalt
	  keepClear  { { x1, x2, z1?, z2? } }: no stalls here (a driveway, a booth, a queue lane)
	  zebra      { x, z1, z2 }: a crossing to the door; stalls under it are left out
	  doorX      where the building's door is: the blue bays go nearest to it
	  blueBays   how many (default one per 12 stalls)
	  islands    how many row-end islands (default 0), from the row nearest the building
	  poles      how many light poles (default one per 60 studs of width); poleRows = { z }
	  corrals    how many cart corrals (default 0), in row `corralRow` (default the last)
	  pylon      { text, x?, tall?, header?, lines?, color? }: the sign at the lot line
	  maxCars, fill        cap and share of stalls with a car (default Plan.CarFill; never over Plan.LotCarCap)
	  life = false         no lot life: nothing on this pad drives about (a forecourt with pumps or
	                       a drive-thru lane in the way of the aisles)
	  arrows     { { x, z, dx, dz } } (default: two in the first aisle); paint = extra rects
	             { x, z, w, d, color? } in lot coordinates
]]
function WorldBuildings.lotKit(model: Model, base: CFrame, spec: ParcelSpec, opts: { [string]: any }?, rng: Random?): number
	touch()
	local o = opts or {}
	local random: Random = rng or Random.new(PLAN.Seed)
	local w, d = spec.w, spec.d
	local front = -d / 2
	local band = if o.hedge == false then (o.margin or 0) else HEDGE_BAND
	local padW = o.padWidth or w
	local padX = o.padX or 0
	local padD = o.padDepth or (STALL_D * 2 + AISLE)
	local padFront = front + band
	local aprons: { number } = o.aprons or { 0 }
	local reach = o.apronReach or option(spec, "apronReach") or PLAN.CollectorSidewalk

	local pad = ground(model, base, "Asphalt", padW, padD, padX, STREET_TOP, padFront + padD / 2, COLORS.Asphalt, MAT.Asphalt)
	CollectionService:AddTag(pad, Kit.Tags.Wet)

	-- Lot coordinates to the parcel frame.
	local function onLot(x: number, y: number, z: number): CFrame
		return base * CFrame.new(x, y, padFront + z)
	end

	-- Stalls ----------------------------------------------------------------------------------
	local rows = o.rows or { { z = STALL_D / 2, nose = -1 }, { z = padD - STALL_D / 2, nose = 1 } }
	local zebra = o.zebra
	local rowInfo = {} -- per row: its stalls, and where the painted row starts and ends
	local allStalls = {}
	for index, row in rows do
		local x1 = row.x1 or (padX - padW / 2 + END_MARGIN)
		local x2 = row.x2 or (padX + padW / 2 - END_MARGIN)
		local count = math.max(0, math.floor((x2 - x1) / STALL_W))
		local left = (x1 + x2) / 2 - count * STALL_W / 2
		local info = { z = row.z, nose = row.nose, left = left, right = left + count * STALL_W, stalls = {} }
		for i = 1, count do
			local x = left + (i - 0.5) * STALL_W
			local blocked = false
			-- A driveway comes in through the row nearest the street.
			if row.z < STALL_D then
				for _, apronX in aprons do
					if math.abs(x - apronX) < (APRON_WIDTH + STALL_W) / 2 then
						blocked = true
					end
				end
			end
			for _, clear in o.keepClear or {} do
				if x > clear[1] - STALL_W / 2 and x < clear[2] + STALL_W / 2 and row.z >= (clear[3] or -math.huge) and row.z <= (clear[4] or math.huge) then
					blocked = true
				end
			end
			if zebra and math.abs(x - zebra.x) < STALL_W * 0.8 and row.z > zebra.z1 and row.z < zebra.z2 then
				blocked = true
			end
			local stall = { x = x, z = row.z, nose = row.nose, row = index, blocked = blocked, used = false }
			table.insert(info.stalls, stall)
			if not blocked then
				table.insert(allStalls, stall)
			end
		end
		table.insert(rowInfo, info)
	end

	-- Blue bays: nearest the door, in the row nearest the building.
	local under = {} -- filled rectangles, painted first so the lines go over them
	local blueCount = o.blueBays or (if #allStalls >= 8 then math.max(1, math.floor(#allStalls / 12)) else 0)
	if blueCount > 0 and #rowInfo > 0 then
		local doorX = o.doorX or (zebra and zebra.x) or padX
		local nearest = {}
		for _, stall in rowInfo[#rowInfo].stalls do
			if not stall.blocked then
				table.insert(nearest, stall)
			end
		end
		table.sort(nearest, function(a, b)
			return math.abs(a.x - doorX) < math.abs(b.x - doorX)
		end)
		for i = 1, math.min(blueCount, #nearest) do
			nearest[i].used = true
			nearest[i].blue = true
			table.insert(under, { nearest[i].x, nearest[i].z, STALL_W - 1, STALL_D - 1, COLORS.BlueBay })
		end
	end

	-- Cart corrals take a stall each, spread along their row.
	local corrals = o.corrals or 0
	if corrals > 0 and #rowInfo > 0 then
		local info = rowInfo[math.clamp(o.corralRow or #rowInfo, 1, #rowInfo)]
		local open = {}
		for _, stall in info.stalls do
			if not stall.blocked and not stall.used then
				table.insert(open, stall)
			end
		end
		for k = 1, math.min(corrals, #open) do
			local stall = open[math.clamp(math.round(#open * k / (corrals + 1)), 1, #open)]
			if not stall.used then
				stall.used = true
				stall.corral = true
				local rack = Kit.detail(Kit.part(model, "CartCorral", Vector3.new(STALL_W - 2, 3.4, STALL_D - 3), onLot(stall.x, STREET_TOP + 1.7, stall.z), COLORS.Steel, MAT.DiamondPlate))
				rack.Transparency = 0.45 -- reads as rails, for one part
				letter(rack, BOTH, "CARTS", 2.4)
			end
		end
	end

	-- Paint -----------------------------------------------------------------------------------
	local rects = {}
	local function toPad(x: number, z: number, sx: number, sz: number, color: Color3?)
		table.insert(rects, { x - padX, z - padD / 2, sx, sz, color })
	end
	for _, rect in under do
		toPad(rect[1], rect[2], rect[3], rect[4], rect[5])
	end
	for _, info in rowInfo do
		local drawn = {} -- one line between two stalls, not two
		local runStart: number? = nil
		local headZ = info.z + info.nose * (STALL_D / 2 - 0.3)
		local function closeRun(x: number)
			if runStart then
				toPad((runStart + x) / 2, headZ, x - runStart, 0)
				runStart = nil
			end
		end
		for _, stall in info.stalls do
			if stall.blocked then
				closeRun(stall.x - STALL_W / 2)
			else
				runStart = runStart or (stall.x - STALL_W / 2)
				for _, edge in { stall.x - STALL_W / 2, stall.x + STALL_W / 2 } do
					local key = math.round(edge * 10)
					if not drawn[key] then
						drawn[key] = true
						toPad(edge, info.z, 0, STALL_D)
					end
				end
			end
		end
		closeRun(info.right)
	end
	if zebra then
		for z = zebra.z1 + 1.5, zebra.z2 - 1, 2.8 do
			toPad(zebra.x, z, 6, 1.2)
		end
	end
	local arrows = o.arrows
	if not arrows and #rows >= 2 then
		-- One each way in the first aisle.
		local z = (rows[1].z + rows[2].z) / 2
		arrows = { { padX - padW / 4, z - 4, 1, 0 }, { padX + padW / 4, z + 4, -1, 0 } }
	end
	local arrowRects = {}
	for _, a in arrows or {} do
		arrow(arrowRects, a[1], a[2], a[3], a[4])
	end
	for _, rect in arrowRects do
		toPad(rect[1], rect[2], rect[3], rect[4])
	end
	for _, rect in o.paint or {} do
		toPad(rect[1], rect[2], rect[3], rect[4], rect[5])
	end
	Kit.paint(pad, rects)

	-- Aprons and hedges ------------------------------------------------------------------------
	local apronDepth = reach + band
	if apronDepth > 0.5 then
		for _, apronX in aprons do
			-- A hair above the sidewalk it crosses, so the two never flicker.
			ground(model, base, "Apron", APRON_WIDTH, apronDepth, apronX, WALK_TOP + 0.02, front + (band - reach) / 2, COLORS.Concrete, MAT.Concrete)
		end
	end
	if o.hedge ~= false then
		local cuts = table.clone(aprons)
		table.sort(cuts)
		local from = -w / 2 + 1
		local function hedge(to: number)
			if to - from >= 6 then
				deco(model, base, "Hedge", to - from, 2.5, 3, (from + to) / 2, 0, front + 2, COLORS.Hedge, MAT.Grass)
			end
		end
		for _, apronX in cuts do
			hedge(apronX - APRON_WIDTH / 2 - 1)
			from = apronX + APRON_WIDTH / 2 + 1
		end
		hedge(w / 2 - 1)
	end

	-- Light poles: at the street edge they lean in over the lot, so the jam sees a lit car park.
	local poleRows: { number } = o.poleRows or { -0.6 }
	local poles = o.poles or math.max(1, math.floor(w / 60))
	local perRow = {}
	for i = 1, poles do
		local index = (i - 1) % #poleRows + 1
		perRow[index] = (perRow[index] or 0) + 1
	end
	for index, count in perRow do
		local z = poleRows[index]
		for k = 1, count do
			local x = padX - padW / 2 + padW * (k - 0.5) / count
			if z < 1 then
				-- Not in a driveway.
				for _, apronX in aprons do
					if math.abs(x - apronX) < APRON_WIDTH / 2 + 2 then
						x = apronX + (APRON_WIDTH / 2 + 3) * (if x >= apronX then 1 else -1)
					end
				end
			end
			local turn = if z < padD / 2 then math.pi else 0
			Kit.lightPole(model, onLot(x, 0, z) * CFrame.Angles(0, turn, 0), 22)
		end
	end

	-- End islands: a kerb and a bush at the ends of the rows nearest the building.
	local islands = o.islands or 0
	for index = #rowInfo, 1, -1 do
		local info = rowInfo[index]
		for _, side in { -1, 1 } do
			if islands > 0 and #info.stalls > 0 then
				islands -= 1
				local x = if side < 0 then info.left - 2.5 else info.right + 2.5
				Kit.detail(Kit.part(model, "Island", Vector3.new(4, 0.5, STALL_D - 1), onLot(x, STREET_TOP + 0.25, info.z), COLORS.Kerb, MAT.Concrete))
				bush(model, base, x, STREET_TOP + 0.3, padFront + info.z, 3.4)
			end
		end
	end

	-- Pylon sign, in the hedge at the lot line. The board faces the street and the building, so
	-- the jam across the street reads it square on.
	local pylon = o.pylon
	if pylon then
		local x = pylon.x or (w / 2 - 7)
		local z = front + 2
		local accent = pylon.color or SIGN_BOARD
		if pylon.tall then
			deco(model, base, "PylonPole", 2, 30, 1.4, x, 0, z, COLORS.Steel, MAT.Metal)
			local header = deco(model, base, "PylonHeader", 16, 5, 1.8, x, 25, z, accent)
			letter(header, BOTH, pylon.header or pylon.text, 4)
			local lines: { string } = pylon.lines or { pylon.text }
			local board = deco(model, base, "PylonBoard", 16, 13, 1.6, x, 11.5, z, SIGN_BOARD)
			letter(board, BOTH, table.concat(lines, "\n"), 13 / #lines)
			Kit.glow(deco(model, base, "PylonStrip", 16, 0.5, 2, x, 30, z, accent), accent)
		else
			Kit.detail(Kit.cylinder(model, "PylonPole", 20, 1.2, base * CFrame.new(x, 0, z), COLORS.Steel, MAT.Metal))
			local board = deco(model, base, "PylonBoard", 12, 6, 1, x, 14, z, SIGN_BOARD)
			letter(board, BOTH, pylon.text, 5)
			Kit.glow(deco(model, base, "PylonStrip", 12, 0.4, 1.2, x, 20, z, pylon.strip or COLORS.White), pylon.strip)
		end
	end

	-- Cars ------------------------------------------------------------------------------------
	local free = {}
	for _, stall in allStalls do
		if not stall.used then
			table.insert(free, stall)
		end
	end
	local share = o.fill or random:NextNumber(PLAN.CarFill[1], PLAN.CarFill[2])
	-- LotCarCap: the plan's budget is shared and the big lots come first, so none may take it all.
	local want = math.min(math.round(#free * share), o.maxCars or #free, PLAN.LotCarCap)
	local cars = takeCars(spec, "lotCars", want)
	local lifeIndex = if o.life == false then {} else markLotLife(pad, padX, padD, rowInfo, allStalls, free, aprons)
	free = shuffled(free, random)
	for i = 1, cars do
		local body, cabin = parkCar(model, base, free[i].x, padFront + free[i].z, free[i].nose, random)
		local index = lifeIndex[free[i]]
		if index then
			Kit.lotCar(index, body, cabin)
		end
	end
	return cars
end

--------------------------------------------------------------------------------------------------
-- The shop building (Shop, its three looks, and ShopUrban)
--------------------------------------------------------------------------------------------------

-- Builds the 44 x 14 x 30 shop on `b` (on the ground at the middle of its footprint, front -Z).
-- `o`: rearBand = { width, height } (the rear sign; bigger when the rear is what the jam sees),
-- rearGlow (a strip over it), dumpster = false, rearDoorX. Returns the accent colour.
local function shopBuilding(model: Model, b: CFrame, variant: string, name: string, rng: Random, o: { [string]: any }): Color3
	local fz = -SHOP_D / 2 -- the front wall
	local rz = SHOP_D / 2
	local accent = Kit.pick(PALETTES.Shop, rng)
	local trim = Kit.pick(PALETTES.Trim, rng)

	if variant == "Diner" then
		-- A stainless roadside diner: rounded front corners, one long window, a red stripe that
		-- glows all the way round, and its name on a blade standing on the roof.
		accent = COLORS.DinerStripe
		solid(model, b, "Body", SHOP_W, SHOP_H, SHOP_D, 0, 0, 0, STAINLESS, MAT.Metal)
		deco(model, b, "Cornice", SHOP_W + 1, 1, SHOP_D + 1, 0, SHOP_H, 0, COLORS.Steel, MAT.Metal)
		for _, side in { -1, 1 } do
			Kit.detail(Kit.cylinder(model, "Corner", SHOP_H, 5, b * CFrame.new(side * (SHOP_W / 2 - 0.6), 0, fz + 0.6), STAINLESS, MAT.Metal))
		end
		Kit.glow(deco(model, b, "Stripe", SHOP_W + 1, 0.6, SHOP_D + 1, 0, 9, 0, accent), accent)
		Kit.window(model, b * CFrame.new(0, 5.5, fz - 0.1), Vector3.new(34, 5, 0.3), rng, 1)
		deco(model, b, "Door", 5, 8, 0.3, 0, 0, fz - 0.25, COLORS.DarkGlass, MAT.Glass)
		deco(model, b, "DoorCanopy", 9, 0.4, 4, 0, 8.3, fz - 2, accent, MAT.Metal)
		local blade = deco(model, b, "RoofSign", 28, 5, 1, 0, SHOP_H + 1, fz + 4, SIGN_BOARD)
		letter(blade, BOTH, name, 4.4)
		Kit.glow(deco(model, b, "SignStrip", 28, 0.4, 1.3, 0, SHOP_H + 6, fz + 4, accent), accent)
	elseif variant == "Modern" then
		-- Rendered box, one big pane, a flat steel canopy and a tall coloured fin.
		solid(model, b, "Body", SHOP_W, SHOP_H, SHOP_D, 0, 0, 0, PALETTES.ShopBody[rng:NextInteger(1, 2) * 2], MAT.Concrete)
		deco(model, b, "Cornice", SHOP_W + 1, 0.8, SHOP_D + 1, 0, SHOP_H, 0, PALETTES.Trim[2], MAT.Metal)
		Kit.window(model, b * CFrame.new(2, 5.5, fz - 0.1), Vector3.new(30, 9, 0.3), rng, 0.9)
		deco(model, b, "Door", 5, 8, 0.3, 2, 0, fz - 0.3, COLORS.DarkGlass, MAT.Glass)
		deco(model, b, "Canopy", 40, 0.5, 5, 1, 10.4, fz - 2.5, COLORS.Steel, MAT.Metal)
		deco(model, b, "Fin", 3, SHOP_H + 4, 1.8, -SHOP_W / 2 + 2.5, 0, fz - 0.9, accent)
		local fascia = deco(model, b, "Fascia", 28, 2.9, 0.5, 4, 11, fz - 0.25, SIGN_BOARD)
		letter(fascia, FRONT, name, 2.6)
		Kit.glow(deco(model, b, "SignStrip", 40, 0.25, 0.3, 1, 10.15, fz - 4.85, accent), accent)
	else
		-- Brick main-street shop: pilasters, two display windows, a door with a transom under a
		-- sloped fabric awning, and the name on a fascia below the cornice.
		solid(model, b, "Body", SHOP_W, SHOP_H, SHOP_D, 0, 0, 0, PALETTES.ShopBody[rng:NextInteger(0, 1) * 2 + 1], MAT.Brick)
		deco(model, b, "Cornice", SHOP_W + 1, 1.6, SHOP_D + 1, 0, SHOP_H, 0, trim)
		for _, side in { -1, 1 } do
			deco(model, b, "Pilaster", 1.2, SHOP_H, 1.2, side * (SHOP_W / 2 - 0.6), 0, fz - 0.4, trim)
			Kit.window(model, b * CFrame.new(side * 12, 5.5, fz - 0.1), Vector3.new(14, 7, 0.3), rng)
		end
		deco(model, b, "Door", 5, 8, 0.3, 0, 0, fz - 0.15, COLORS.DarkGlass, MAT.Glass)
		deco(model, b, "Transom", 6, 1, 0.5, 0, 8, fz - 0.25, accent)
		-- Tilted so its street edge hangs lower, shading the windows.
		Kit.detail(Kit.part(model, "Awning", Vector3.new(40, 0.4, 5), b * CFrame.new(0, 9.4, fz - 2.4) * CFrame.Angles(math.rad(-20), 0, 0), accent, MAT.Fabric))
		deco(model, b, "Valance", 40, 1.2, 0.2, 0, 7.4, fz - 4.75, COLORS.White, MAT.Fabric)
		local fascia = deco(model, b, "Fascia", 30, 3.3, 0.5, 0, 10.3, fz - 0.25, SIGN_BOARD)
		letter(fascia, FRONT, name, 3)
		Kit.glow(deco(model, b, "SignStrip", 30, 0.3, 0.3, 0, 13.65, fz - 0.4, accent), accent)
	end

	-- The rear: what a shop really looks like from behind, and what the jam sees of the ones that
	-- back onto it.
	local rear = o.rearBand or { 24, 3 }
	deco(model, b, "RearDoor", 4, 7, 0.2, o.rearDoorX or 14, 0, rz + 0.1, SERVICE_DOOR, MAT.Metal)
	local band = deco(model, b, "RearSign", rear[1], rear[2], 0.3, 0, 9, rz + 0.15, SIGN_BOARD)
	letter(band, BACK, name, rear[2] - 0.4)
	if o.rearGlow then
		Kit.glow(deco(model, b, "RearStrip", rear[1], 0.3, 0.3, 0, 9 + rear[2] + 0.1, rz + 0.3, accent), accent)
	end
	if o.dumpster ~= false then
		deco(model, b, "Dumpster", 6, 4, 3.4, -14, 0, rz + 2, DUMPSTER, MAT.Metal)
	end
	deco(model, b, "RoofUnit", 5, 3, 5, 8, SHOP_H, 4, ROOF_UNIT, MAT.Metal)
	deco(model, b, "Vent", 2, 2, 2, -10, SHOP_H, -5, COLORS.Steel, MAT.Metal)
	return accent
end

local function buildShop(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local variant = spec.variant or rollVariant("Shop", rng)
	local name = spec.name or (if variant == "Diner" then NAMES.Diner else storefrontName(rng))
	local w, d = spec.w, spec.d
	local front = -d / 2
	-- The car park takes what the building, its walk and the two strips leave.
	local padD = math.max(STALL_D + AISLE, d - HEDGE_BAND - WALK_DEPTH - SHOP_D - REAR_BAND)
	local wallZ = front + HEDGE_BAND + padD + WALK_DEPTH
	local b = base * CFrame.new(0, 0, wallZ + SHOP_D / 2)
	local accent = shopBuilding(model, b, variant, name, rng, {})

	-- The storefront walk, with planters and a bench under a window.
	ground(model, base, "Walk", SHOP_W + 2, WALK_DEPTH, 0, WALK_TOP, wallZ - WALK_DEPTH / 2, COLORS.Sidewalk, MAT.Concrete)
	planter(model, base, -19.5, WALK_TOP, wallZ - 2.2)
	planter(model, base, 19.5, WALK_TOP, wallZ - 2.2)
	deco(model, base, "Bench", 6, 1.4, 1.6, 11, WALK_TOP, wallZ - 1.2, COLORS.Fence, MAT.Wood)

	local rows = { { z = STALL_D / 2, nose = -1 } }
	if padD >= STALL_D * 2 + AISLE then
		table.insert(rows, { z = padD - STALL_D / 2, nose = 1 })
	end
	return WorldBuildings.lotKit(model, base, spec, {
		padDepth = padD,
		rows = rows,
		aprons = { -w / 2 + 20 },
		doorX = 0,
		zebra = if #rows == 2 then { x = 0, z1 = STALL_D, z2 = padD } else nil,
		poles = 1,
		pylon = { text = name, strip = accent },
	}, rng)
end

-- A storefront on a downtown street: the same shop built up to the sidewalk, parking behind it
-- reached by a side drive. Its back faces the jam, so the rear sign is the big one and it is lit.
local function buildShopUrban(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local variant = spec.variant or rollVariant("Shop", rng)
	local name = spec.name or storefrontName(rng)
	local w, d = spec.w, spec.d
	local front = -d / 2
	local driveW = 22
	local setback = 2
	local shopX = -w / 2 + 2 + SHOP_W / 2
	local wallZ = front + setback
	local b = base * CFrame.new(shopX, 0, wallZ + SHOP_D / 2)
	shopBuilding(model, b, variant, name, rng, { rearBand = { 30, 4 }, rearGlow = true, dumpster = false, rearDoorX = 16 })
	planter(model, base, shopX - 19.5, 0, wallZ - 1)

	-- Side drive and rear pad (two pads: an L in one part would be a slab under the shop).
	local rearZ = wallZ + SHOP_D + 2
	local rearD = math.clamp(d / 2 - 2 - rearZ, 20, 30)
	local driveX = w / 2 - 1 - driveW / 2
	local drive = ground(model, base, "Asphalt", driveW, rearZ - front, driveX, STREET_TOP, (front + rearZ) / 2, COLORS.Asphalt, MAT.Asphalt)
	CollectionService:AddTag(drive, Kit.Tags.Wet)
	local padW = w - 4
	local pad = ground(model, base, "Asphalt", padW, rearD, 0, STREET_TOP - 0.02, rearZ + rearD / 2, COLORS.Asphalt, MAT.Asphalt)
	CollectionService:AddTag(pad, Kit.Tags.Wet)

	-- Four stalls nose in to the rear wall, and an arrow up the drive.
	local stalls = {}
	local rects = {}
	local stallZ = -rearD / 2 + STALL_D / 2
	for i = 0, 4 do
		local x = shopX - 2 * STALL_W + i * STALL_W
		table.insert(rects, { x, stallZ, 0, STALL_D })
		if i < 4 then
			table.insert(stalls, x + STALL_W / 2)
		end
	end
	table.insert(rects, { shopX, stallZ - STALL_D / 2 + 0.3, 4 * STALL_W, 0 })
	Kit.paint(pad, rects)
	local driveRects = {}
	arrow(driveRects, 0, 0, 0, 1)
	Kit.paint(drive, driveRects)

	deco(model, base, "Dumpster", 6, 4, 3.4, w / 2 - 6, 0, rearZ + rearD - 2.5, DUMPSTER, MAT.Metal)
	Kit.lightPole(model, base * CFrame.new(-w / 2 + 3, 0, rearZ + rearD - 1.5), 22)

	local cars = takeCars(spec, "lotCars", 2)
	stalls = shuffled(stalls, rng)
	for i = 1, cars do
		parkCar(model, base, stalls[i], rearZ + STALL_D / 2, -1, rng)
	end
	return cars
end

--------------------------------------------------------------------------------------------------
-- Strip mall
--------------------------------------------------------------------------------------------------

local function buildStripMall(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local plaza = spec.name or Kit.pick(NAMES.Plazas, rng)
	local w, d = spec.w, spec.d
	local front = -d / 2
	local bodyW, bodyH, bodyD = 132, 16, 30
	local units = 4
	local unitW = bodyW / units
	local padD = math.max(STALL_D * 2 + AISLE, d - HEDGE_BAND - WALK_DEPTH - bodyD - REAR_BAND)
	local wallZ = front + HEDGE_BAND + padD + WALK_DEPTH
	local b = base * CFrame.new(0, 0, wallZ + bodyD / 2)
	local fz, rz = -bodyD / 2, bodyD / 2
	local trim = Kit.pick(PALETTES.Trim, rng)
	local tenants = shuffled(NAMES.StripUnits, rng)
	local accents = shuffled(PALETTES.Shop, rng)
	local anchor = 2 -- the unit with the raised front
	local anchorX = -bodyW / 2 + (anchor - 0.5) * unitW

	solid(model, b, "Body", bodyW, bodyH, bodyD, 0, 0, 0, PALETTES.ShopBody[rng:NextInteger(1, 2) * 2], MAT.Concrete)
	deco(model, b, "Cornice", bodyW + 1, 1.2, bodyD + 1, 0, bodyH, 0, trim)
	deco(model, b, "AnchorFront", unitW + 1, 6, bodyD + 1, anchorX, bodyH, 0, PALETTES.ShopBody[1], MAT.Brick)
	deco(model, b, "AnchorCap", unitW + 2, 1, bodyD + 2, anchorX, bodyH + 6, 0, trim)

	-- The covered walkway along the whole front.
	solid(model, b, "Canopy", bodyW, 0.6, 7, 0, 11, fz - 3.5, trim, MAT.Metal)
	Kit.glow(deco(model, b, "CanopyLight", bodyW - 4, 0.2, 0.6, 0, 10.8, fz - 5, COLORS.White), COLORS.LampNight)
	for i = 0, 4 do
		deco(model, b, "Column", 1, 11, 1, -bodyW / 2 + 0.5 + i * (bodyW - 1) / 4, 0, fz - 6, trim)
	end

	local names = {}
	for i = 1, units do
		local x = -bodyW / 2 + (i - 0.5) * unitW
		local name = tenants[i]
		table.insert(names, name)
		Kit.window(model, b * CFrame.new(x - 4.5, 5.5, fz - 0.1), Vector3.new(22, 8, 0.3), rng)
		deco(model, b, "Door", 5, 8, 0.3, x + 11, 0, fz - 0.15, COLORS.DarkGlass, MAT.Glass)
		-- Above the canopy, where the jam can read it. The anchor's goes on its raised front.
		local fascia
		if i == anchor then
			fascia = deco(model, b, "Fascia", 28, 3.6, 0.5, x, bodyH + 1.4, fz - 0.75, accents[i])
		else
			fascia = deco(model, b, "Fascia", 26, 3, 0.5, x, 12, fz - 0.25, accents[i])
		end
		letter(fascia, FRONT, name, 2.8)
		if i < units then
			deco(model, b, "Pilaster", 1.2, bodyH, 1.2, x + unitW / 2, 0, fz - 0.3, trim)
		end
	end

	ground(model, base, "Walk", bodyW + 2, WALK_DEPTH + 1, 0, WALK_TOP, wallZ - (WALK_DEPTH + 1) / 2, COLORS.Sidewalk, MAT.Concrete)
	planter(model, base, -unitW, WALK_TOP, wallZ - 5)
	planter(model, base, unitW, WALK_TOP, wallZ - 5)
	deco(model, base, "Bench", 6, 1.4, 1.6, 0, WALK_TOP, wallZ - 1.2, COLORS.Fence, MAT.Wood)

	for _, x in { -50, 14, 50 } do
		deco(model, b, "RoofUnit", 6, 3, 6, x, bodyH, 4, ROOF_UNIT, MAT.Metal)
	end
	for _, x in { -unitW, unitW } do
		deco(model, b, "RearDoor", 4, 7, 0.2, x, 0, rz + 0.1, SERVICE_DOOR, MAT.Metal)
	end
	deco(model, b, "Dumpster", 6, 4, 3.4, 0, 0, rz + 2, DUMPSTER, MAT.Metal)
	deco(model, b, "DumpsterScreen", 0.6, 6, 3.8, 4.5, 0, rz + 2, PLANTER, MAT.Concrete)
	local rear = deco(model, b, "RearSign", 40, 4, 0.3, 0, 10, rz + 0.15, SIGN_BOARD)
	letter(rear, BACK, plaza, 3.4)

	return WorldBuildings.lotKit(model, base, spec, {
		padDepth = padD,
		aprons = { -w / 4, w / 4 },
		doorX = anchorX,
		zebra = { x = anchorX, z1 = STALL_D, z2 = padD },
		islands = 2,
		poles = 2,
		corrals = 2,
		corralRow = 1,
		pylon = { tall = true, header = plaza, text = plaza, lines = names, color = accents[5] or accents[1] },
	}, rng)
end

--------------------------------------------------------------------------------------------------
-- Gas station
--------------------------------------------------------------------------------------------------

local function buildGasStation(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local name = spec.name or NAMES.GasStation
	local w, d = spec.w, spec.d
	local front = -d / 2
	local accent = Kit.pick(PALETTES.Shop, rng)
	local storeW, storeH, storeD = 40, 12, 22
	local padD = d - HEDGE_BAND - storeD - REAR_BAND - 4 -- a 4-stud walk in front of the store
	local padFront = front + HEDGE_BAND
	local storeFront = padFront + padD + 4

	-- The canopy over two pump islands, between the street and the store.
	local c = base * CFrame.new(0, 0, padFront + 28)
	local canopyY = 15
	solid(model, c, "Canopy", 44, 1.5, 26, 0, canopyY, 0, CANOPY_WHITE, MAT.Metal)
	deco(model, c, "CanopyBand", 44.5, 0.7, 26.5, 0, canopyY + 0.4, 0, accent)
	-- The underside is one lit panel: at night the forecourt is the brightest thing on the block.
	Kit.glow(deco(model, c, "CanopyLight", 40, 0.2, 22, 0, canopyY - 0.2, 0, COLORS.White), COLORS.LampNight)
	for _, side in { -1, 1 } do
		local x = side * 11
		deco(model, c, "PumpIsland", 3, 0.6, 20, x, STREET_TOP, 0, COLORS.Kerb, MAT.Concrete)
		for _, z in { -5, 5 } do
			deco(model, c, "Pump", 2, 5, 1.5, x, STREET_TOP + 0.6, z, accent, MAT.Metal)
			deco(model, c, "Column", 1.5, canopyY, 1.5, x, 0, z * 1.8, CANOPY_WHITE, MAT.Metal)
		end
	end

	-- The store, at the back of the lot.
	local s = base * CFrame.new(0, 0, storeFront + storeD / 2)
	local fz = -storeD / 2
	solid(model, s, "Body", storeW, storeH, storeD, 0, 0, 0, PALETTES.ShopBody[2], MAT.Concrete)
	deco(model, s, "Cornice", storeW + 1, 1, storeD + 1, 0, storeH, 0, accent)
	Kit.window(model, s * CFrame.new(0, 5, fz - 0.1), Vector3.new(30, 6, 0.3), rng, 1)
	deco(model, s, "Door", 5, 8, 0.3, 0, 0, fz - 0.25, COLORS.DarkGlass, MAT.Glass)
	local fascia = deco(model, s, "Fascia", 30, 2.8, 0.5, 0, 8.8, fz - 0.25, SIGN_BOARD)
	letter(fascia, FRONT, name, 2.5)
	Kit.glow(deco(model, s, "SignStrip", 30, 0.3, 0.3, 0, 11.65, fz - 0.4, accent), accent)
	deco(model, s, "RoofUnit", 5, 3, 5, 8, storeH, 2, ROOF_UNIT, MAT.Metal)
	local ice = deco(model, s, "IceBox", 4, 5, 2.4, -16, WALK_TOP, fz - 1.4, COLORS.White, MAT.Metal)
	letter(ice, FRONT, "ICE", 2.5, COLORS.BlueBay)
	deco(model, s, "PropaneCage", 4, 5, 2, 16, WALK_TOP, fz - 1.2, COLORS.Steel, MAT.DiamondPlate)
	ground(model, base, "Walk", storeW + 2, 4, 0, WALK_TOP, storeFront - 2, COLORS.Sidewalk, MAT.Concrete)
	local rear = deco(model, s, "RearSign", 24, 3, 0.3, 0, 7.5, storeD / 2 + 0.15, SIGN_BOARD)
	letter(rear, BACK, name, 2.6)
	deco(model, s, "Dumpster", 6, 4, 3.4, -13, 0, storeD / 2 + 2, DUMPSTER, MAT.Metal)

	-- Price pylon at the corner, and an air post at the edge of the forecourt.
	local px, pz = w / 2 - 4, front + 2
	Kit.detail(Kit.cylinder(model, "PylonPole", 14, 1.2, base * CFrame.new(px, 0, pz), COLORS.Steel, MAT.Metal))
	local board = deco(model, base, "PriceBoard", 10, 8, 1, px - 1, 12, pz, SIGN_BOARD)
	letter(board, BOTH, WorldCatalog.Text.GasPrice, 3.5)
	Kit.glow(deco(model, base, "PylonTopper", 10, 2, 1.2, px - 1, 20, pz, accent), accent)
	deco(model, base, "AirPost", 1.4, 5, 1.4, -w / 2 + 5, STREET_TOP, padFront + 30, COLORS.BlueBay, MAT.Metal)

	-- Two cars filling up.
	local pumpCars = takeCars(spec, "lotCars", 2)
	local bays = { -17.5, 4.5 }
	for i = 1, pumpCars do
		parkCar(model, c, bays[i], rng:NextNumber(-3, 3), if rng:NextNumber() < 0.5 then 1 else -1, rng)
	end

	local inX, outX = -(w / 2 - 16), w / 2 - 24
	local parked = WorldBuildings.lotKit(model, base, spec, {
		padDepth = padD,
		-- One short row nose in to the store; the forecourt itself is open asphalt.
		rows = { { z = padD - STALL_D / 2, nose = 1, x1 = -25, x2 = 25 } },
		keepClear = { { -1, 1 } },
		blueBays = 1,
		doorX = -10,
		aprons = { inX, outX },
		arrows = { { inX, 7, 0, 1 }, { outX, 7, 0, -1 } },
		poles = 2,
		maxCars = 3, -- the pumps have cars of their own
		life = false, -- the pump islands stand in the aisle
	}, rng)
	return pumpCars + parked
end

--------------------------------------------------------------------------------------------------
-- Drive-thru
--------------------------------------------------------------------------------------------------

local function buildDriveThru(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local name = spec.name or NAMES.DriveThru
	local w, d = spec.w, spec.d
	local front = -d / 2
	local back = d / 2
	local accent = Kit.pick(PALETTES.Shop, rng)
	local bodyW, bodyH, bodyD = 30, 12, 40
	local padD = d - HEDGE_BAND - 2
	local padFront = front + HEDGE_BAND
	local bx = -w / 2 + 6 + bodyW / 2
	local bz = back - 8 - bodyD / 2
	local b = base * CFrame.new(bx, 0, bz)
	local fz = -bodyD / 2

	solid(model, b, "Body", bodyW, bodyH, bodyD, 0, 0, 0, PALETTES.ShopBody[4], MAT.Concrete)
	deco(model, b, "Cornice", bodyW + 1, 1, bodyD + 1, 0, bodyH, 0, SIGN_BOARD)
	Kit.glow(deco(model, b, "Stripe", bodyW + 0.4, 0.8, bodyD + 0.4, 0, 10.4, 0, accent), accent)
	-- The tower at the front corner carries the logo above the roofline.
	solid(model, b, "Tower", 8, 18, 8, -bodyW / 2 + 4, 0, fz - 0.5, accent, MAT.Concrete)
	local logo = deco(model, b, "Logo", 7.4, 5, 0.3, -bodyW / 2 + 4, 12.4, fz - 4.6, SIGN_BOARD)
	letter(logo, FRONT, (string.gsub(name, " ", "\n")), 1.6)

	Kit.window(model, b * CFrame.new(6, 5, fz - 0.1), Vector3.new(16, 7, 0.3), rng, 1)
	deco(model, b, "Door", 4, 8, 0.3, -5, 0, fz - 0.15, COLORS.DarkGlass, MAT.Glass)
	for _, z in { -6, 9 } do
		Kit.window(model, b * CFrame.new(-bodyW / 2 - 0.1, 5.5, z), Vector3.new(0.3, 5, 8), rng)
	end

	-- The lane runs up the right side of the building, behind a kerb, and out toward the street.
	local laneX = bx + bodyW / 2 + 6
	local kerbX = bx + bodyW / 2 + 12.5
	deco(model, base, "LaneKerb", 1, 0.5, 60, kerbX, STREET_TOP, back - 32, COLORS.Kerb, MAT.Concrete)
	-- Four cars nose to tail: the one at the front has its food, the second is at the window.
	local queueFront = back - 60 + 6.5
	local windowZ = queueFront + CAR_SPACING
	Kit.window(model, base * CFrame.new(bx + bodyW / 2 + 0.1, 5, windowZ), Vector3.new(0.3, 4, 5), rng, 1)
	deco(model, base, "WindowAwning", 3, 0.4, 7, bx + bodyW / 2 + 1.5, 7.6, windowZ, accent, MAT.Fabric)
	local menuZ = queueFront + CAR_SPACING * 3 - 3
	deco(model, base, "MenuPost", 0.6, 3, 0.6, kerbX + 0.6, STREET_TOP, menuZ, COLORS.Steel, MAT.Metal)
	local menu = deco(model, base, "MenuBoard", 0.5, 5, 6, kerbX + 0.6, STREET_TOP + 3, menuZ, SIGN_BOARD)
	letter(menu, { Enum.NormalId.Left }, "BURGER 9.99\nFRIES 4.99\nRAGE SHAKE 6.99", 1.5)
	deco(model, base, "Speaker", 1, 4.5, 1, kerbX + 0.4, STREET_TOP, menuZ + 6, SIGN_BOARD, MAT.Metal)
	local barZ = back - 3
	for _, x in { laneX - 6.2, laneX + 6.2 } do
		deco(model, base, "ClearancePost", 0.6, 10, 0.6, x, 0, barZ, SAFETY_YELLOW, MAT.Metal)
	end
	local bar = deco(model, base, "ClearanceBar", 13, 1.2, 0.5, laneX, 9.4, barZ, SAFETY_YELLOW, MAT.Metal)
	letter(bar, BOTH, "CLEARANCE 9 FT", 1.1, SIGN_BOARD)

	-- Patio in front: two tables under umbrellas.
	local wallZ = bz + fz
	for _, x in { bx + 1, bx + 10 } do
		local t = base * CFrame.new(x, STREET_TOP, wallZ - 5)
		Kit.detail(Kit.cylinder(model, "Table", 2.6, 3.6, t, COLORS.White))
		Kit.detail(Kit.cylinder(model, "UmbrellaPole", 7.4, 0.3, t, COLORS.Steel, MAT.Metal))
		Kit.detail(Kit.cylinder(model, "Umbrella", 0.4, 8, t * CFrame.new(0, 7.2, 0), accent, MAT.Fabric))
	end

	deco(model, b, "RoofUnit", 5, 3, 5, 4, bodyH, 6, ROOF_UNIT, MAT.Metal)
	deco(model, b, "RoofUnit", 4, 2.5, 4, -3, bodyH, -8, ROOF_UNIT, MAT.Metal)
	deco(model, b, "Dumpster", 6, 4, 3.4, -6, 0, bodyD / 2 + 3, DUMPSTER, MAT.Metal)
	local rear = deco(model, b, "RearSign", 24, 3, 0.3, 0, 7, bodyD / 2 + 0.15, SIGN_BOARD)
	letter(rear, BACK, name, 2.6)

	local queue = takeCars(spec, "lotCars", 4)
	for i = 1, queue do
		parkCar(model, base, laneX + rng:NextNumber(-0.4, 0.4), queueFront + (i - 1) * CAR_SPACING, -1, rng)
	end

	-- Lot coordinates for the paint: the lane's arrows, and a line along its building side.
	local laneTop = back - 60 - padFront
	local inX, outX = -w / 2 + 18, w / 2 - 26
	local parked = WorldBuildings.lotKit(model, base, spec, {
		padDepth = padD,
		rows = { { z = STALL_D / 2, nose = -1 } },
		aprons = { inX, outX },
		arrows = {
			{ -w / 4, STALL_D + AISLE / 2 - 4, 1, 0 },
			{ w / 4, STALL_D + AISLE / 2 + 4, -1, 0 },
			{ laneX, laneTop - 6, 0, -1 },
			{ kerbX + 9, laneTop + 30, 0, 1 }, -- the way round to the back of the queue
		},
		paint = { { kerbX + 1.2, laneTop + 30, 0, 60, SAFETY_YELLOW } },
		blueBays = 1,
		doorX = bx - 5,
		poles = 1,
		life = false, -- the drive-thru lane and its queue share the pad
		pylon = { text = name, strip = accent },
	}, rng)
	return queue + parked
end

--------------------------------------------------------------------------------------------------
-- Big box store
--------------------------------------------------------------------------------------------------

local function buildBigBox(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local name = spec.name or NAMES.BigBox
	local w, d = spec.w, spec.d
	local front = -d / 2
	local back = d / 2
	local bodyW, bodyH = math.min(140, w - 8), 24
	-- Rows 18, aisle 20, rows 18 + 18 back to back, and a 20 fire lane along the storefront.
	local padD = STALL_D * 3 + AISLE * 2
	local wallZ = front + HEDGE_BAND + padD + WALK_DEPTH
	-- The back 10 studs are a stock-room wing on the left and a dock court on the right, so the
	-- trailer has somewhere to stand inside the lot.
	local wingD = 10
	local bodyD = math.max(20, back - wingD - wallZ)
	local b = base * CFrame.new(0, 0, wallZ + bodyD / 2)
	local fz, rz = -bodyD / 2, bodyD / 2

	solid(model, b, "Body", bodyW, bodyH, bodyD, 0, 0, 0, BIG_BOX_BODY, MAT.Concrete)
	deco(model, b, "Stripe", bodyW + 1, 3, bodyD + 1, 0, 18.5, 0, BIG_BOX_BRAND)
	local wingW = bodyW - 48
	local wingX = -bodyW / 2 + wingW / 2
	solid(model, b, "StockRoom", wingW, bodyH, wingD, wingX, 0, rz + wingD / 2, BIG_BOX_BODY, MAT.Concrete)

	-- The entrance portal stands taller than the box and carries the name.
	solid(model, b, "Portal", 36, 28, 8, 0, 0, fz - 2, BIG_BOX_BRAND, MAT.Concrete)
	Kit.window(model, b * CFrame.new(0, 5, fz - 6.1), Vector3.new(20, 10, 0.3), rng, 1)
	local board = deco(model, b, "SignBoard", 30, 8, 0.6, 0, 16, fz - 6.2, SIGN_BOARD)
	letter(board, FRONT, name, 7)
	Kit.glow(deco(model, b, "SignStrip", 30, 0.5, 0.5, 0, 24.6, fz - 6.3, COLORS.White), COLORS.LampNight)
	deco(model, b, "Bollards", 30, 2.6, 0.6, 0, STREET_TOP, fz - 9, SAFETY_YELLOW, MAT.Metal)
	ground(model, base, "Walk", bodyW, WALK_DEPTH, 0, WALK_TOP, wallZ - WALK_DEPTH / 2, COLORS.Sidewalk, MAT.Concrete)

	-- Garden centre on the right: a fenced yard under a shade roof.
	local gw, gd = 36, 12
	local gx = bodyW / 2 - gw / 2
	local g = b * CFrame.new(gx, 0, fz - gd / 2)
	local function fence(sx: number, sz: number, x: number, z: number)
		local panel = deco(model, g, "GardenFence", sx, 6, sz, x, STREET_TOP, z, GARDEN_GREEN, MAT.Metal)
		panel.Transparency = 0.35 -- mesh, for one part
	end
	fence(14, 0.4, -11, -gd / 2)
	fence(14, 0.4, 11, -gd / 2)
	fence(0.4, gd, -gw / 2, 0)
	fence(0.4, gd, gw / 2, 0)
	deco(model, g, "ShadeRoof", gw + 1, 0.5, gd + 1, 0, 9, 0, GARDEN_GREEN, MAT.Fabric)
	local sign = deco(model, g, "GardenSign", 16, 2.4, 0.4, 0, 9.5, -gd / 2 - 0.5, SIGN_BOARD)
	letter(sign, FRONT, "GARDEN CENTRE", 2)
	bush(model, g, -9, STREET_TOP, 1, 4, Kit.pick(PALETTES.Leaves, rng))
	bush(model, g, 8, STREET_TOP, 0, 4.5, Kit.pick(PALETTES.Leaves, rng))

	-- The rear: dock doors on the stock room, and a trailer backed up to its side in the court.
	for i = 1, 3 do
		deco(model, b, "DockDoor", 10, 10, 0.3, wingX - wingW / 2 + wingW * i / 4, 4, rz + wingD + 0.15, SERVICE_DOOR, MAT.Metal)
	end
	local courtX = wingX + wingW / 2
	deco(model, b, "Trailer", 34, 9.5, 8, courtX + 17.5, 4, rz + wingD / 2, COLORS.White, MAT.Metal)
	deco(model, b, "TrailerChassis", 30, 3.5, 7, courtX + 18.5, 0.5, rz + wingD / 2, SIGN_BOARD, MAT.Metal)
	for i = 1, 4 do
		deco(model, b, "RoofUnit", 6, 3, 6, -bodyW / 2 + bodyW * (i - 0.5) / 4, bodyH, 3, ROOF_UNIT, MAT.Metal)
	end

	local spine = STALL_D * 2 + AISLE
	return WorldBuildings.lotKit(model, base, spec, {
		padDepth = padD,
		rows = {
			{ z = STALL_D / 2, nose = -1 },
			{ z = spine - STALL_D / 2, nose = 1 },
			{ z = spine + STALL_D / 2, nose = -1 },
		},
		aprons = { -w / 4, w / 4 },
		doorX = 0,
		zebra = { x = 0, z1 = spine + STALL_D, z2 = padD },
		arrows = {
			{ -w / 4, STALL_D + AISLE / 2 - 4, 1, 0 },
			{ w / 4, STALL_D + AISLE / 2 + 4, -1, 0 },
			{ -w / 4, padD - AISLE / 2 + 4, -1, 0 },
			{ w / 4 - 20, padD - AISLE / 2 - 4, 1, 0 },
		},
		islands = 4,
		poles = 4,
		poleRows = { -0.6, spine },
		corrals = 3,
		corralRow = 2,
		pylon = { tall = true, header = name, text = name, lines = { "OPEN 24 HOURS", "GARDEN CENTRE", "ZIPPER SALE" }, color = BIG_BOX_BRAND },
	}, rng)
end

--------------------------------------------------------------------------------------------------
-- House
--------------------------------------------------------------------------------------------------

local GARAGE_W, GARAGE_H, GARAGE_D = 12, 8, 20
local HOUSE_D = 20

local function buildHouse(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local variant = spec.variant or rollVariant("House", rng)
	local w, d = spec.w, spec.d
	local front = -d / 2
	local back = d / 2

	-- Never the colour of the house before it, so a row reads as separate homes.
	local color = Kit.pick(PALETTES.House, rng)
	if color == lastHouseColor then
		local index = table.find(PALETTES.House, color) or 1
		color = PALETTES.House[index % #PALETTES.House + 1]
	end
	lastHouseColor = color
	local roofColor = Kit.pick(PALETTES.Roof, rng)
	local doorColor = Kit.pick(PALETTES.Shop, rng)

	-- The house sits a little off square and a little off the building line, like real ones.
	local jitter = rng:NextNumber(-1.5, 1.5)
	local facade = front + PLAN.HouseSetback + jitter
	local cz = facade + HOUSE_D / 2
	local h = base * CFrame.new(0, 0, cz) * CFrame.Angles(0, math.rad(rng:NextNumber(-2, 2)), 0)
	local fz = -HOUSE_D / 2 -- the facade, in the house's own frame

	local function frontWindow(x: number, y: number, width: number)
		Kit.window(model, h * CFrame.new(x, y, fz - 0.1), Vector3.new(width, 4.5, 0.3), rng)
	end
	local function frontDoor(x: number)
		deco(model, h, "Door", 3.5, 7, 0.3, x, 0.6, fz - 0.15, doorColor)
	end
	-- The garage wing: 4 studs forward of the facade, its gable turned to face the street.
	local function garage(x: number)
		solid(model, h, "Garage", GARAGE_W, GARAGE_H, GARAGE_D, x, 0, -4, color)
		Kit.gable(model, h * CFrame.new(x, GARAGE_H, -4) * CFrame.Angles(0, math.rad(90), 0), GARAGE_D - 0.2, GARAGE_W, roofColor)
		deco(model, h, "GarageDoor", 10, 6.5, 0.2, x, 0.3, fz - 4.1, COLORS.White)
	end

	local driveX: number
	local driveStart: number -- where the driveway begins (lot frame z)
	local carZ: number
	if variant == "TwoStorey" then
		local bw, bh, bx = 22, 18, -7
		solid(model, h, "Body", bw, bh, HOUSE_D, bx, 0, 0, color)
		Kit.gable(model, h * CFrame.new(bx, bh, 0), bw - 0.2, HOUSE_D, roofColor)
		garage(10)
		deco(model, h, "PorchRoof", 12, 0.5, 5, bx, 8.5, fz - 2.5, roofColor, MAT.Slate)
		for _, x in { bx - 5.5, bx + 5.5 } do
			deco(model, h, "PorchPost", 0.6, 8.5, 0.6, x, 0, fz - 4.5, COLORS.White)
		end
		frontDoor(bx)
		frontWindow(bx - 7, 5, 4)
		frontWindow(bx + 7, 5, 4)
		frontWindow(bx - 5.5, 13.5, 5)
		frontWindow(bx + 5.5, 13.5, 5)
		driveX, driveStart, carZ = 10, facade - 4, facade - 4 - 6.8
	elseif variant == "Cottage" then
		local bw, bh, bx = 22, 10, -4
		solid(model, h, "Body", bw, bh, HOUSE_D, bx, 0, 0, color)
		Kit.gable(model, h * CFrame.new(bx, bh, 0), bw - 0.2, HOUSE_D, roofColor)
		deco(model, h, "PorchRoof", 10, 0.5, 5, bx, 8, fz - 2.5, roofColor, MAT.Slate)
		for _, x in { bx - 4.5, bx + 4.5 } do
			deco(model, h, "PorchPost", 0.6, 8, 0.6, x, 0, fz - 4.5, COLORS.White)
		end
		frontDoor(bx)
		frontWindow(bx - 7, 5, 4)
		frontWindow(bx + 7, 5, 4)
		-- A carport instead of a garage: a flat roof off the side wall on two posts.
		deco(model, h, "CarportRoof", 12, 0.5, HOUSE_D - 2, 13, 8, 0, roofColor, MAT.Slate)
		for _, z in { -8, 8 } do
			deco(model, h, "CarportPost", 0.6, 8, 0.6, 18.4, 0, z, COLORS.White)
		end
		driveX, driveStart, carZ = 13, cz + HOUSE_D / 2 - 1, cz
	else -- Ranch
		local bw, bh, bx = 26, 10, -6
		solid(model, h, "Body", bw, bh, HOUSE_D, bx, 0, 0, color)
		Kit.gable(model, h * CFrame.new(bx, bh, 0), bw - 0.2, HOUSE_D, roofColor)
		garage(13)
		frontDoor(bx + 4)
		deco(model, h, "Stoop", 6, 0.6, 4, bx + 4, 0, fz - 2, COLORS.Concrete, MAT.Concrete)
		frontWindow(bx - 6.5, 5.5, 6)
		frontWindow(bx + 10, 5.5, 4)
		if rng:NextNumber() < 0.5 then
			deco(model, h, "Chimney", 3, 9, 3, bx - 8, bh - 1, 3, PALETTES.ShopBody[1], MAT.Brick)
		end
		driveX, driveStart, carZ = 13, facade - 4, facade - 4 - 6.8
	end

	-- Driveway: from the garage across the sidewalk to the kerb. A hair above the sidewalk.
	local reach = option(spec, "apronReach") or PLAN.SidewalkWidth
	local driveEnd = front - reach - 1
	ground(model, base, "Driveway", 10, driveStart - driveEnd, driveX, WALK_TOP + 0.02, (driveStart + driveEnd) / 2, COLORS.Concrete, MAT.Concrete)

	-- Mailbox at the kerb, beside the driveway.
	local mx, mz = driveX - 7, front - reach + 0.8
	deco(model, base, "MailboxPost", 0.4, 3.2, 0.4, mx, WALK_TOP, mz, COLORS.Fence, MAT.Wood)
	deco(model, base, "Mailbox", 1, 1.1, 2, mx, WALK_TOP + 3.2, mz, if rng:NextNumber() < 0.5 then SIGN_BOARD else COLORS.White, MAT.Metal)

	-- Each lot builds its back fence and its right-hand fence only, so neighbours share one. A
	-- lot that backs onto the river keeps its view.
	local fence = WorldPlan.Fence
	if option(spec, "backFence") ~= false and not option(spec, "riverBack") then
		deco(model, base, "Fence", w, 5, fence.thickness, 0, 0, back - fence.thickness / 2, COLORS.Fence, MAT.WoodPlanks)
	end
	deco(model, base, "Fence", fence.thickness, 5, 26, w / 2 - fence.thickness / 2, 0, back - 13, COLORS.Fence, MAT.WoodPlanks)

	bush(model, base, -15 + rng:NextNumber(-2, 2), 0, facade - 2.2, 3.5)
	if rng:NextNumber() < 0.5 then
		deco(model, base, "Bin", 2, 3.2, 2, driveX + 7.5, 0, cz - 2, DUMPSTER)
	else
		deco(model, base, "AirCon", 3, 2.5, 3, -10, 0, cz + HOUSE_D / 2 + 2, ROOF_UNIT, MAT.Metal)
	end
	-- Roll the dice even when the tree or car is switched off, so shedding parts doesn't change
	-- how the rest of the street looks.
	local wantsTree = rng:NextNumber() < 0.6
	local treeX, treeFront = rng:NextNumber(-17, -6), rng:NextNumber() < 0.35
	if wantsTree and option(spec, "trees") ~= false and ((spec :: any).lean or 0) < 2 then
		tree(model, base, treeX, if treeFront then front + 6 else back - 9, rng)
	end
	local cars = 0
	if rng:NextNumber() < 0.35 then
		cars = takeCars(spec, "drivewayCars", 1)
		if cars > 0 then
			parkCar(model, base, driveX, carZ, if rng:NextNumber() < 0.7 then 1 else -1, rng)
		end
	end
	return cars
end

--------------------------------------------------------------------------------------------------
-- A car park that belongs to a landmark
--------------------------------------------------------------------------------------------------

-- Variants: "Single" (one row and an aisle), "Stadium" (three rows, two aisles, a pay booth) and
-- "Lot" (the ordinary two rows). The rows are chosen to fit the depth it is given.
local function buildParkingLot(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	touch()
	local variant = spec.variant or "Lot"
	local name = spec.name or "PARKING"
	local w, d = spec.w, spec.d
	local front = -d / 2
	local margin = 2
	local room = d - margin * 2

	local rows
	local padD
	local threeRowAisle = (room - STALL_D * 3) / 2
	if variant == "Single" or room < STALL_D * 2 + 16 then
		-- The aisle is on the street side, the row against the back.
		padD = math.min(room, STALL_D + AISLE + 6)
		rows = { { z = padD - STALL_D / 2, nose = 1 } }
	elseif threeRowAisle >= 16 then
		local aisle = math.min(threeRowAisle, AISLE)
		padD = STALL_D * 3 + aisle * 2
		rows = {
			{ z = STALL_D / 2, nose = -1 },
			{ z = STALL_D + aisle + STALL_D / 2, nose = 1 },
			{ z = STALL_D * 2 + aisle + STALL_D / 2, nose = -1 },
		}
	else
		local aisle = math.min(room - STALL_D * 2, AISLE + 6)
		padD = STALL_D * 2 + aisle
		rows = { { z = STALL_D / 2, nose = -1 }, { z = padD - STALL_D / 2, nose = 1 } }
	end

	local stadium = variant == "Stadium"
	local aprons = if stadium then { -w / 4, w / 4 } else { 0 }
	local keepClear = nil
	if stadium then
		-- A pay booth beside the first way in.
		local bx = -w / 4 + APRON_WIDTH / 2 + 5
		local accent = Kit.pick(PALETTES.Shop, rng)
		local booth = deco(model, base, "PayBooth", 5, 7, 5, bx, STREET_TOP, front + margin + 5, COLORS.White)
		letter(booth, FRONT, "PAY HERE", 1.4, SIGN_BOARD)
		deco(model, base, "PayBoothRoof", 6.5, 0.5, 6.5, bx, STREET_TOP + 7, front + margin + 5, accent)
		keepClear = { { bx - 3, bx + 3, 0, STALL_D } }
	end

	-- A low sign at the street edge says whose car park it is.
	local sx = if stadium then 0 else -w / 2 + 16
	local sz = front + 1
	for _, side in { -1, 1 } do
		deco(model, base, "SignPost", 0.6, 7.5, 0.6, sx + side * 10, 0, sz, COLORS.Steel, MAT.Metal)
	end
	local board = deco(model, base, "SignBoard", 21, 4, 0.5, sx, 3.5, sz, COLORS.GarageBlade)
	letter(board, BOTH, name, 3.4)

	-- The street has no sidewalk here (a rural road, or none at all beside the stadium), so the
	-- apron is only the lip across the margin unless the plan says how far the asphalt is.
	return WorldBuildings.lotKit(model, base, spec, {
		hedge = false,
		margin = margin,
		padDepth = padD,
		rows = rows,
		aprons = aprons,
		apronReach = option(spec, "apronReach") or (if stadium then 0 else 4),
		keepClear = keepClear,
		islands = 2,
		poles = 2,
		-- With one row the aisle is at the street, so the poles stand behind the cars.
		poleRows = { if #rows == 1 then padD + 0.6 else -0.6 },
	}, rng)
end

--------------------------------------------------------------------------------------------------
-- Kinds
--------------------------------------------------------------------------------------------------

-- Lot sizes: the walker and the plan's stretches are sized for these.
WorldBuildings.Kinds = {
	Shop = { width = { 60, 68 }, depth = PLAN.CommercialDepth, build = buildShop },
	ShopUrban = { width = { 70, 70 }, depth = 70, build = buildShopUrban },
	StripMall = { width = { 144, 148 }, depth = PLAN.CommercialDepth, build = buildStripMall },
	GasStation = { width = { 92, 100 }, depth = PLAN.CommercialDepth, build = buildGasStation },
	DriveThru = { width = { 76, 84 }, depth = PLAN.CommercialDepth, build = buildDriveThru },
	BigBox = { width = { 148, 148 }, depth = 148, build = buildBigBox },
	House = { width = { PLAN.HouseLot, PLAN.HouseLot }, depth = PLAN.HouseDepth, build = buildHouse },
	-- Attached lots take their size from the WorldPlan special, not from a walker.
	ParkingLot = { width = { 70, 110 }, depth = 80, build = buildParkingLot },
}

-- One of each kind and look in a row along +X from `origin`, lot lines on origin's X axis, all
-- facing -Z, for screenshots. Run it from the command bar on open ground, never in a live game.
function WorldBuildings.sampler(parent: Instance, origin: CFrame)
	WorldBuildings.reset()
	local rng = Random.new(PLAN.Seed)
	local list = {
		{ kind = "House", variant = "Ranch" },
		{ kind = "House", variant = "TwoStorey" },
		{ kind = "House", variant = "Cottage" },
		{ kind = "Shop", variant = "Brick" },
		{ kind = "Shop", variant = "Modern" },
		{ kind = "Shop", variant = "Diner", name = NAMES.Diner },
		{ kind = "ShopUrban" },
		{ kind = "StripMall" },
		{ kind = "GasStation" },
		{ kind = "DriveThru" },
		{ kind = "BigBox" },
		{ kind = "ParkingLot", variant = "Single", name = NAMES.FairParking, w = 100, d = 44 },
		{ kind = "ParkingLot", variant = "Stadium", name = NAMES.StadiumParking, w = 110, d = 90 },
		{ kind = "ParkingLot", variant = "Lot", name = NAMES.DonutParking, w = 70, d = 80 },
	}
	local x = 0
	for _, entry in list do
		local kind = WorldBuildings.Kinds[entry.kind]
		local w, d = entry.w or kind.width[2], entry.d or kind.depth
		local model = Kit.model(entry.kind)
		kind.build(model, origin * CFrame.new(x + w / 2, 0, d / 2), { w = w, d = d, name = entry.name, variant = entry.variant, zone = "Sampler" }, rng)
		model.Parent = parent
		x += w + PLAN.LotGap
	end
end

return WorldBuildings
