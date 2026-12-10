--[[
	WorldParcels: lays the planned town (shared/WorldPlan) onto the real map. A helper for
	WorldBuilder, which calls it twice during the world build:

	  WorldParcels.reserve(ctx)   before the landmarks: finds a gap between pillars for each
	                              underpass, cuts every street into the stretches that are legal on
	                              this map, and lists the land the plan wants (streets, bulbs,
	                              frontage strips, fixed specials) as rectangles
	  WorldParcels.contains(x, z, r)   is this spot on reserved land? WorldBuilder's `fits` asks, so
	                              landmarks, billboards, the rail line and the scatter stay off it
	  WorldParcels.fill(ctx)      after the river: builds the streets, the one-off places, the rows
	                              of lots and the street dressing, and remembers them so the hills
	                              keep off

	It decides WHERE; WorldBuildings.Kinds / WorldVenues.Kinds build WHAT (one parcel each, from
	WorldKit parts). The only things built here are streets, bulbs, junction signs, barricades,
	kerb trees, street lamps, buffer fences and the pocket park.

	Nothing is trusted from the plan: every street sample, bulb and parcel is tested against the
	world as it stands (ground, decks, pillars, the river, other people's builds, the jam road, the
	ramps and downtown's lanes) and is cut or skipped when it clashes, so a plan that no longer
	matches the road costs scenery and never the build.

	Rules this module keeps (see "Jam-road rule" below):
	  - Streets are scenery. None is a RoadNetwork road, nothing drives on them, and none touches
	    the jam, a ramp or a downtown lane.
	  - No planned asphalt within Plan.Verge of an at-grade jam barrier, and no street end or bulb
	    pointing at one closer than Plan.PerpClear.
	    The one exception is a gated join (Plan.Joins, "Gated joins" below): a stub from a street
	    end up to 1 stud outside the barrier, closed by a boom gate, only where the jam is at grade
	    and the barrier is whole in front of it. It never opens the barrier.
	  - Publishes the streets as built (SideStreets on RoadRageWorld) for StreetTrafficController's
	    local cars. Nothing per car goes over the network.
	  - Pads are not solid (Kit.pad), so a car launched off the road rolls over a street on the
	    real ground and the auto-rejoin still finds it.
	  - Its own Random (Plan.Seed): the plan never reshuffles the scatter.

	`ctx` is WorldBuilder's view of the build:
	  worldFolder   Workspace.RoadRage.World
	  dataFolder    ReplicatedStorage.RoadRageWorld (River* attributes; may be nil)
	  groundY       the ground's top
	  samples       main road centreline samples { s, position, forward, right, feature }
	  half          half the main road's width, shoulders included
	  mainRoad      RoadNetwork.getMainRoad()
	  groundAt(x, z, nearY)   boxBlocked(cframe, size)   ownClash(x, z, r)   remember(x, z, r)
	  nearForeign(point, r)   yieldSometimes()
	  rayParams     optional: WorldBuilder's RaycastParams (else this module makes its own)

	Must not require WorldBuilder, TrafficService or CityService (TrafficService requires
	WorldBuilder, which requires this). RoadNetwork is fine: it requires only shared modules.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))
local Kit = require(script.Parent:WaitForChild("WorldKit"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local WorldBuildings = require(script.Parent:WaitForChild("WorldBuildings"))
local WorldVenues = require(script.Parent:WaitForChild("WorldVenues"))

local WorldParcels = {}

local PLAN = Config.World.Plan
local COLORS = WorldPlan.Colors
local PALETTES = WorldPlan.Palettes

local SAMPLE_STEP = 8 -- studs between the points a street is tested at
local MIN_RUN = 40 -- a legal stretch shorter than this isn't worth a street
local PAD_THICKNESS = 0.6
local MAX_PART = 2000 -- parts can be at most 2048 studs long
local RESERVE_MARGIN = 6 -- `contains` grows every rectangle by the asker's radius plus this
local AT_GRADE = 1.5 -- a jam-road sample less than this above the ground is "at grade" (the asphalt is 0.3 up)
local PARALLEL = math.cos(math.rad(20)) -- a street within 20 degrees of the jam road "runs beside" it
local BARRIER_PAST_SHOULDER = 1 -- the jam's barrier stands this far outside the shoulder
local RAMP_CLEAR = 30 -- street asphalt keeps this far from a ramp lane...
local DOWNTOWN_CLEAR = 26 -- ...and from a downtown street lane (their sidewalk ends at 22)
local KERB_RING = 5 -- a bulb's concrete ring is this much wider than its asphalt
local BULB_SHIFT = 6 -- a bulb beside the jam moves this far away from it, so its ring clears the verge
local BULB_PULL = 26 -- a cut street's bulb sits this far back from where the street had to stop
local UNDERPASS_CUT = 50 -- with no gap between pillars, the street stops this far short on both sides
local UNDERPASS_SPAN = 45 -- half the stretch the underpass search already proved clear
local UNDERPASS_STEP = 8 -- the search slides this much at a time
local EW_DROP = 0.03 -- east-west asphalt sits this much lower than north-south, so junctions never z-fight
local MISS_STEP, MAX_MISSES = 12, 4 -- the frontage walker's retry
local POCKET_PARKS = 3 -- at most this many vacant lots become a park
local REMEMBER_PITCH, REMEMBER_RADIUS = 20, 14 -- a parcel is remembered as circles, for the hills
-- The part budget's drop order, as shares of Plan.MaxParts: lot cars first, then kerb and yard
-- trees, then driveway cars, then the houses still to come. Streets and specials are built first
-- and are never cut.
local LEAN_AT = PLAN.LeanAt

--------------------------------------------------------------------------------------------------
-- State (one build's worth; `reserve` starts it again)
--------------------------------------------------------------------------------------------------

type Rect = { c: Vector3, u: Vector3, v: Vector3, hl: number, hw: number, street: string? }

local state = {
	ready = false,
	reserved = {} :: { Rect }, -- what `contains` answers from
	built = {} :: { Rect }, -- streets, bulbs and parcels that exist: plan-against-plan overlap
	streets = {} :: { [string]: any },
	order = {} :: { any },
	slides = {} :: { [string]: Vector3 },
	skipped = 0,
	parts = 0,
	cars = 0,
	runs = 0,
	kinds = {} :: { [string]: number },
	groups = {} :: { [string]: number },
	parks = 0,
	names = {} :: { string },
	broken = {} :: { [string]: boolean },
	remembered = {} :: { Rect },
	frontages = {} :: { any },
	joins = {} :: { any }, -- gated stubs to the jam (planJoins)
}

local ctx: any = nil
local rng = Random.new(PLAN.Seed)
local groundY = 0
local rayParams: RaycastParams = RaycastParams.new()
local origin = Config.Demo.Origin
local rotation = CFrame.new()
local gradeSamples: { any } = {} -- the jam road's at-grade samples
local rampSegments: { { Vector3 } } = {}
local downtownSegments: { { Vector3 } } = {}
local rivers: { { a: Vector3, b: Vector3, half: number, endless: boolean } } = {}

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

-- A plan point (authored for WorldPlan.AuthoredAt, heading 0) on this map, at y = 0.
local function place(p: Vector3): Vector3
	return flat(origin + rotation:VectorToWorldSpace(p - WorldPlan.AuthoredAt))
end

local function turn(v: Vector3): Vector3
	return flat(rotation:VectorToWorldSpace(v))
end

local function rightOf(dir: Vector3): Vector3
	return dir:Cross(Vector3.yAxis)
end

local function yield()
	if ctx and ctx.yieldSometimes then
		ctx.yieldSometimes()
	end
end

local function note(text: string)
	warn("[RoadRage] World: " .. text)
end

--------------------------------------------------------------------------------------------------
-- Rectangles
--------------------------------------------------------------------------------------------------

-- A rectangle on the ground: centre, unit vector along its length, half length and half width.
local function rect(centre: Vector3, along: Vector3, halfLength: number, halfWidth: number, street: string?): Rect
	local u = flat(along).Unit
	return { c = flat(centre), u = u, v = Vector3.new(-u.Z, 0, u.X), hl = halfLength, hw = halfWidth, street = street }
end

local function rectHas(r: Rect, x: number, z: number, grow: number): boolean
	local dx, dz = x - r.c.X, z - r.c.Z
	return math.abs(dx * r.u.X + dz * r.u.Z) <= r.hl + grow and math.abs(dx * r.v.X + dz * r.v.Z) <= r.hw + grow
end

-- Do two turned rectangles overlap by more than `slack`? (Separating axes: four of them in 2-D.)
local function rectsOverlap(a: Rect, b: Rect, slack: number): boolean
	local offset = b.c - a.c
	for _, axis in { a.u, a.v, b.u, b.v } do
		local ra = a.hl * math.abs(a.u:Dot(axis)) + a.hw * math.abs(a.v:Dot(axis))
		local rb = b.hl * math.abs(b.u:Dot(axis)) + b.hw * math.abs(b.v:Dot(axis))
		if math.abs(offset:Dot(axis)) > ra + rb - slack then
			return false
		end
	end
	return true
end

local function segmentDistance(p: Vector3, a: Vector3, b: Vector3): number
	local ab = b - a
	local lengthSq = ab.X * ab.X + ab.Z * ab.Z
	local t = if lengthSq < 1e-6 then 0 else math.clamp(((p.X - a.X) * ab.X + (p.Z - a.Z) * ab.Z) / lengthSq, 0, 1)
	local dx, dz = p.X - a.X - ab.X * t, p.Z - a.Z - ab.Z * t
	return math.sqrt(dx * dx + dz * dz)
end

--------------------------------------------------------------------------------------------------
-- Reading the world
--------------------------------------------------------------------------------------------------

-- The same test as WorldBuilder's `isGround` (which is private to it): Terrain that isn't water,
-- or a big flat part. Keep the two in step.
local function isGround(inst: Instance, material: Enum.Material?): boolean
	if inst:IsA("Terrain") then
		return material ~= Enum.Material.Water
	end
	if inst:IsA("BasePart") then
		if inst.Name == "River" or inst.Material == Enum.Material.Glass or inst.Material == Enum.Material.Water then
			return false
		end
		local size = inst.Size
		return size.X >= 150 and size.Z >= 150 and size.Y <= 40 and math.abs(inst.CFrame.UpVector.Y) > 0.99
	end
	return false
end

-- The ground under a point, looking only a little way down from just above it. Streets use this
-- and not ctx.groundAt, whose ray starts in the sky and stops on the deck of an underpass.
local function groundBelow(x: number, z: number): Vector3?
	local hit = workspace:Raycast(Vector3.new(x, groundY + 10, z), Vector3.new(0, -30, 0), rayParams)
	if hit and isGround(hit.Instance, hit.Material) and math.abs(hit.Position.Y - groundY) <= 3 then
		return hit.Position
	end
	return nil
end

-- Open ground seen from the sky (nothing overhead), level with the rest.
local function openGround(x: number, z: number): Vector3?
	local hit = ctx.groundAt(x, z, groundY)
	if hit and math.abs(hit.Y - groundY) <= 3 then
		return hit
	end
	return nil
end

local function nearestSample(list: { any }, p: Vector3): (any, number)
	local best, bestSq = nil, math.huge
	for _, sample in list do
		local dx, dz = sample.position.X - p.X, sample.position.Z - p.Z
		local sq = dx * dx + dz * dz
		if sq < bestSq then
			best, bestSq = sample, sq
		end
	end
	return best, math.sqrt(bestSq)
end

local function laneDistance(segments: { { Vector3 } }, p: Vector3): number
	local best = math.huge
	for _, segment in segments do
		best = math.min(best, segmentDistance(p, segment[1], segment[2]))
	end
	return best
end

-- How far a point is outside the river channel (negative: in the water).
local function riverGap(p: Vector3): number
	local best = math.huge
	for _, river in rivers do
		local d
		if river.endless then
			local axis = (river.b - river.a).Unit
			local offset = p - river.a
			d = (offset - axis * offset:Dot(axis)).Magnitude
		else
			d = segmentDistance(p, river.a, river.b)
		end
		best = math.min(best, d - river.half)
	end
	return best
end

local function readWorld()
	groundY = ctx.groundY or (Config.Demo.Origin.Y - 0.3)
	origin = Config.Demo.Origin
	rotation = CFrame.Angles(0, -math.rad(Config.Demo.Heading or 0), 0)

	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	if ctx.rayParams then
		rayParams = ctx.rayParams
	else
		-- The same things WorldBuilder's rays ignore: cars and people are not the world.
		local exclude = {}
		for _, name in { "TrafficCars", "SurpriseRoadwork", "FreightTrain" } do
			local found = root and root:FindFirstChild(name)
			if found then
				table.insert(exclude, found)
			end
		end
		local rageCars = workspace:FindFirstChild("RageCars")
		if rageCars then
			table.insert(exclude, rageCars)
		end
		for _, player in Players:GetPlayers() do
			if player.Character then
				table.insert(exclude, player.Character)
			end
		end
		rayParams = RaycastParams.new()
		rayParams.FilterType = Enum.RaycastFilterType.Exclude
		rayParams.FilterDescendantsInstances = exclude
		rayParams.IgnoreWater = false
	end

	-- "At grade" is read from the sample's height, not its feature: a stretch the road dips
	-- under another road on is still on the ground with a barrier beside it. A bridge is never
	-- at grade (its towers are caught by the box test).
	gradeSamples = {}
	for _, sample in ctx.samples do
		if sample.position.Y - groundY < AT_GRADE and sample.feature ~= "bridge" then
			table.insert(gradeSamples, sample)
		end
	end

	rampSegments, downtownSegments = {}, {}
	for _, road in RoadNetwork.getRoads() do
		local into = if road.kind == "ramp" then rampSegments elseif road.kind == "street" then downtownSegments else nil
		if into then
			for _, lane in road.lanes do
				local points = lane.path.points
				for i = 1, #points - 1 do
					table.insert(into, { flat(points[i]), flat(points[i + 1]) })
				end
			end
		end
	end

	-- The river. WorldBuilder publishes RiverA / RiverB / RiverWidth when it carries the river
	-- across the map, but that step runs after `reserve`, so until then the demo's River parts
	-- are read as endless channels (which is what they are about to become).
	rivers = {}
	local data = ctx.dataFolder
	local a, b, width = data and data:GetAttribute("RiverA"), data and data:GetAttribute("RiverB"), data and data:GetAttribute("RiverWidth")
	if typeof(a) == "Vector3" and typeof(b) == "Vector3" and typeof(width) == "number" and (b - a).Magnitude > 1 then
		table.insert(rivers, { a = flat(a), b = flat(b), half = width / 2, endless = false })
	else
		local scenery = root and root:FindFirstChild("DemoScenery")
		if scenery then
			for _, inst in scenery:GetDescendants() do
				if inst:IsA("BasePart") and inst.Name == "River" then
					local axis = flat(inst.CFrame.RightVector).Unit
					local centre = flat(inst.Position)
					table.insert(rivers, { a = centre - axis * inst.Size.X / 2, b = centre + axis * inst.Size.X / 2, half = inst.Size.Z / 2, endless = true })
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Jam-road rule
--------------------------------------------------------------------------------------------------
-- Measured from the jam road's centreline, at grade only (raised road is covered by the box
-- tests, which see its pillars and embankments):
--   a street running beside it   asphalt edge at least Verge from the barrier
--   a street pointing at it      every point at least PerpClear from the barrier
--   a bulb                       its kerb ring at least Verge from the barrier, and when its
--                                street points at the road, its asphalt at least PerpClear

local function barrier(): number
	return ctx.half + BARRIER_PAST_SHOULDER
end

local function streetClearOfJam(p: Vector3, dir: Vector3, width: number): boolean
	local sample, d = nearestSample(gradeSamples, p)
	if not sample then
		return true
	end
	if math.abs(flat(sample.forward):Dot(dir)) >= PARALLEL then
		return d >= barrier() + PLAN.Verge + width / 2
	end
	return d >= barrier() + PLAN.PerpClear
end

local function bulbClearOfJam(centre: Vector3, dir: Vector3): boolean
	local sample, d = nearestSample(gradeSamples, centre)
	if not sample then
		return true
	end
	if d - (PLAN.BulbRadius + KERB_RING) < barrier() + PLAN.Verge then
		return false
	end
	if math.abs(flat(sample.forward):Dot(dir)) < PARALLEL and d - PLAN.BulbRadius < barrier() + PLAN.PerpClear then
		return false
	end
	return true
end

-- Where a bulb at `point` on a street along `dir` should stand: moved sideways, away from the jam
-- road, when the street runs beside it and the kerb ring would otherwise reach into the verge.
local function bulbCentre(point: Vector3, dir: Vector3): Vector3
	local sample, d = nearestSample(gradeSamples, point)
	if sample and math.abs(flat(sample.forward):Dot(dir)) >= PARALLEL and d - (PLAN.BulbRadius + KERB_RING) < barrier() + PLAN.Verge then
		local side = rightOf(dir)
		local away = flat(point - sample.position):Dot(side)
		return point + side * (if away >= 0 then BULB_SHIFT else -BULB_SHIFT)
	end
	return point
end

local function bulbFree(centre: Vector3, dir: Vector3): boolean
	local reach = PLAN.BulbRadius + KERB_RING
	-- Plan.RiverClear is for centrelines; a bulb only needs its ring out of the water.
	if not bulbClearOfJam(centre, dir) or riverGap(centre) < math.max(PLAN.RiverClear, reach + 2) then
		return false
	end
	if laneDistance(rampSegments, centre) < RAMP_CLEAR + reach or laneDistance(downtownSegments, centre) < DOWNTOWN_CLEAR + reach then
		return false
	end
	local side = rightOf(dir)
	for _, offset in { Vector3.zero, dir * reach, -dir * reach, side * reach, -side * reach } do
		if not groundBelow(centre.X + offset.X, centre.Z + offset.Z) then
			return false
		end
	end
	if ctx.nearForeign(Vector3.new(centre.X, groundY, centre.Z), reach) then
		return false
	end
	local box = CFrame.lookAt(Vector3.new(centre.X, groundY + 3.5, centre.Z), Vector3.new(centre.X + dir.X, groundY + 3.5, centre.Z + dir.Z))
	return not ctx.boxBlocked(box, Vector3.new(reach * 2 + 2, 6, reach * 2 + 2))
end

--------------------------------------------------------------------------------------------------
-- Streets: underpasses and legal runs
--------------------------------------------------------------------------------------------------

-- Finds a place for a street to pass under the raised jam road: tall enough, and between pillar
-- pairs. Tries the planned spot, then slides along the road a little each way. Returns how far
-- the street (and everything that follows it) moves, or nil when there is no gap.
local function findUnderpass(def, class): Vector3?
	local at = place(def.underpass)
	local points = def.points
	-- The street's direction where it crosses: the segment nearest the underpass point.
	local dir, bestDistance = nil, math.huge
	for i = 1, #points - 1 do
		local a, b = place(points[i]), place(points[i + 1])
		local d = segmentDistance(at, a, b)
		if d < bestDistance then
			bestDistance, dir = d, (b - a).Unit
		end
	end
	local anchor = nearestSample(ctx.samples, at)
	if not (anchor and dir) then
		return nil
	end
	local along = flat(anchor.forward).Unit
	local offsets = { 0 }
	for slide = UNDERPASS_STEP, PLAN.UnderpassSlide, UNDERPASS_STEP do
		table.insert(offsets, slide)
		table.insert(offsets, -slide)
	end
	for _, offset in offsets do
		local spot = at + along * offset
		local deck = nearestSample(ctx.samples, spot)
		if deck and deck.position.Y - groundY >= PLAN.UnderpassClear + 2 then
			local y = groundY + 0.5 + PLAN.UnderpassClear / 2
			local box = CFrame.lookAt(Vector3.new(spot.X, y, spot.Z), Vector3.new(spot.X + dir.X, y, spot.Z + dir.Z))
			if not ctx.boxBlocked(box, Vector3.new(class.width + 4, PLAN.UnderpassClear, UNDERPASS_SPAN * 2)) then
				return along * offset
			end
		end
		yield()
	end
	return nil
end

-- May street asphalt lie at this point of a segment?
local function legalAt(street, segment, t: number): boolean
	local p = segment.a + segment.dir * t
	local width = street.class.width
	if street.underAt then
		local fromUnderpass = (p - street.underAt).Magnitude
		if street.underOk == false and fromUnderpass < UNDERPASS_CUT then
			return false
		end
	end
	if not streetClearOfJam(p, segment.dir, width) then
		return false
	end
	if riverGap(p) < PLAN.RiverClear then
		return false
	end
	if laneDistance(rampSegments, p) < RAMP_CLEAR or laneDistance(downtownSegments, p) < DOWNTOWN_CLEAR then
		return false
	end
	local side = rightOf(segment.dir) * (width / 2)
	if not (groundBelow(p.X, p.Z) and groundBelow(p.X + side.X, p.Z + side.Z) and groundBelow(p.X - side.X, p.Z - side.Z)) then
		return false
	end
	if ctx.nearForeign(Vector3.new(p.X, groundY, p.Z), width / 2) then
		return false
	end
	-- Inside a proven underpass the big box already looked (and the deck above is meant to be there).
	local proven = street.underOk and (p - street.underAt).Magnitude <= UNDERPASS_SPAN
	if not proven then
		local y = groundY + 0.5 + 3
		local box = CFrame.lookAt(Vector3.new(p.X, y, p.Z), Vector3.new(p.X + segment.dir.X, y, p.Z + segment.dir.Z))
		if ctx.boxBlocked(box, Vector3.new(width, 6, SAMPLE_STEP)) then
			return false
		end
	end
	return true
end

-- Cuts one segment into runs of legal samples. A run is { t0, t1, cut0, cut1 }: distances along
-- the segment, and whether each end is where the street had to stop (not where it was planned to).
local function cutRuns(street, segment)
	local runs = {}
	local ts = {}
	local t = 0
	while t < segment.length - 0.01 do
		table.insert(ts, t)
		t += SAMPLE_STEP
	end
	table.insert(ts, segment.length)
	local start: number? = nil
	local last = 0
	local function close()
		if start then
			local run = { t0 = start, t1 = last, cut0 = start > 0.01, cut1 = last < segment.length - 0.01, ext0 = 0, ext1 = 0 }
			-- A cut end is somewhere inside the next step: walk it out a stud at a time.
			if run.cut0 then
				while run.t0 - 1 >= 0 and legalAt(street, segment, run.t0 - 1) do
					run.t0 -= 1
				end
			end
			if run.cut1 then
				while run.t1 + 1 <= segment.length and legalAt(street, segment, run.t1 + 1) do
					run.t1 += 1
				end
			end
			if run.t1 - run.t0 >= MIN_RUN then
				table.insert(runs, run)
			end
			start = nil
		end
	end
	for _, at in ts do
		if legalAt(street, segment, at) then
			start = start or at
			last = at
		else
			close()
		end
		yield()
	end
	close()
	return runs
end

local function reserveRect(r: Rect)
	table.insert(state.reserved, r)
end

-- Returns the bulb, or nil when there is no room for one.
local function addBulb(street, point: Vector3, dir: Vector3, planned: boolean): any
	local centre = bulbCentre(point, dir)
	if street.class.bulb and bulbFree(centre, dir) then
		local bulb = { centre = centre, point = point, dir = dir }
		table.insert(street.bulbs, bulb)
		local square = rect(centre, dir, PLAN.BulbRadius + KERB_RING + 1, PLAN.BulbRadius + KERB_RING + 1, street.def.id)
		reserveRect(square)
		table.insert(state.built, square)
		return bulb
	end
	if planned then
		state.skipped += 1
	end
	return nil
end

local function addBarricade(street, point: Vector3, dir: Vector3): any
	local barricade = { point = point, dir = dir }
	table.insert(street.barricades, barricade)
	return barricade
end

-- What a run's end is, for the gated joins and the side-street traffic (SideStreets): "corner"
-- (it carries on into the next piece), "tee", "open" (off the ground's edge), "bulb" or
-- "barricade". `point` is the end of the centreline, `outward` the way out of the run.
local function setEnd(run, e: number, kind: string, point: Vector3, outward: Vector3, extra: any?)
	local info = { kind = kind, point = point, outward = outward, bulb = extra and extra.centre and extra or nil, barricade = if extra and not extra.centre then extra else nil }
	if e == 0 then
		run.end0 = info
	else
		run.end1 = info
	end
end

-- Resolves one street: where its points are on this map, which stretches are legal, and how each
-- stretch ends.
local function resolveStreet(def)
	local class = WorldPlan.Classes[def.class]
	if not class then
		note("street " .. def.id .. " has no class " .. tostring(def.class) .. ", so it's skipped")
		state.skipped += 1
		return
	end
	local street = {
		def = def,
		class = class,
		points = {},
		segments = {},
		bulbs = {},
		barricades = {},
		half = class.width / 2 + class.sidewalk,
		underAt = nil :: Vector3?,
		underOk = nil :: boolean?,
	}
	local slide = Vector3.zero
	if def.underpass then
		local found = findUnderpass(def, class)
		street.underOk = found ~= nil
		if found then
			slide = found
			if found.Magnitude > 0.01 then
				print(string.format("[RoadRage] World: %s's underpass slid %.0f studs to clear the pillars", def.id, found.Magnitude))
			end
		else
			note("no underpass for " .. def.id)
			state.skipped += 1
		end
		state.slides[def.id] = slide
		street.underAt = place(def.underpass) + slide
	elseif def.follow then
		slide = state.slides[def.follow] or Vector3.zero
	end
	street.slide = slide
	for _, p in def.points do
		table.insert(street.points, place(p) + slide)
	end

	local startS = 0
	for i = 1, #street.points - 1 do
		local a, b = street.points[i], street.points[i + 1]
		local length = (b - a).Magnitude
		if length > 1 then
			local authored = def.points[i + 1] - def.points[i]
			local segment = {
				a = a,
				dir = (b - a).Unit,
				length = length,
				startS = startS,
				first = i == 1,
				last = i == #street.points - 1,
				eastWest = math.abs(authored.X) > math.abs(authored.Z),
				runs = {},
			}
			segment.runs = cutRuns(street, segment)
			table.insert(street.segments, segment)
			startS += length
		end
	end
	street.length = startS
	state.streets[def.id] = street
	table.insert(state.order, street)
end

-- Decides how every run ends (planned end, corner, or a cut) and reserves the land.
local function finishStreet(street)
	local def = street.def
	local width = street.class.width
	for _, segment in street.segments do
		for index, run in segment.runs do
			for _, e in { 0, 1 } do
				local cut = if e == 0 then run.cut0 else run.cut1
				local outward = if e == 0 then -segment.dir else segment.dir
				local atStreetEnd = if e == 0 then segment.first else segment.last
				local plannedEnd = if e == 0 then def.from else def.to
				local endPoint = segment.a + segment.dir * (if e == 0 then run.t0 else run.t1)
				if not cut then
					if not atStreetEnd then
						-- A corner inside the street: carry the pad on to the outer edge of the next piece.
						if e == 0 then
							run.ext0 = width / 2
						else
							run.ext1 = width / 2
						end
						setEnd(run, e, "corner", endPoint, outward)
					elseif plannedEnd.kind == "bulb" then
						local bulb = addBulb(street, endPoint, outward, true)
						if bulb then
							setEnd(run, e, "bulb", endPoint, outward, bulb)
						else
							setEnd(run, e, "barricade", endPoint, outward, addBarricade(street, endPoint, outward))
						end
					elseif plannedEnd.kind == "corner" then
						-- Carry the pad on to the outer edge of the street it turns into.
						local joined = plannedEnd.joins and state.streets[plannedEnd.joins]
						local other = joined and joined.class
						local extend = (if other then other.width else width) / 2
						if e == 0 then
							run.ext0 = extend
						else
							run.ext1 = extend
						end
						setEnd(run, e, "corner", endPoint, outward)
					elseif plannedEnd.kind == "tee" then
						if e == 0 then
							run.tee0 = true
						else
							run.tee1 = true
						end
						setEnd(run, e, "tee", endPoint, outward)
					else
						setEnd(run, e, "open", endPoint, outward)
					end
				else
					-- The street had to stop here. Where it was meant to run off the map anyway, the
					-- ground's edge is its end. Anywhere else it gets a bulb when there is room for one
					-- a little way back, or a barricade.
					local firstOrLast = if e == 0 then index == 1 else index == #segment.runs
					local offMap = atStreetEnd and plannedEnd.kind == "open" and firstOrLast
					if offMap then
						setEnd(run, e, "open", endPoint, outward)
					else
						local length = run.t1 - run.t0
						local placed = false
						if length >= MIN_RUN + BULB_PULL then
							local t = if e == 0 then run.t0 + BULB_PULL else run.t1 - BULB_PULL
							local bulb = addBulb(street, segment.a + segment.dir * t, outward, false)
							if bulb then
								if e == 0 then
									run.t0 = t
								else
									run.t1 = t
								end
								placed = true
								setEnd(run, e, "bulb", bulb.point, outward, bulb)
							end
						end
						if not placed then
							setEnd(run, e, "barricade", endPoint, outward, addBarricade(street, endPoint, outward))
						end
					end
				end
			end
			local from, to = run.t0 - run.ext0, run.t1 + run.ext1
			local centre = segment.a + segment.dir * ((from + to) / 2)
			local strip = rect(centre, segment.dir, (to - from) / 2, street.half, def.id)
			run.rect = strip
			reserveRect(strip)
			table.insert(state.built, strip)
			state.runs += 1
		end
	end
end

--------------------------------------------------------------------------------------------------
-- reserve / contains
--------------------------------------------------------------------------------------------------

local function slideOf(follow: string?): Vector3
	return if follow then (state.slides[follow] or Vector3.zero) else Vector3.zero
end

-- A frontage on this map: its lot line, the way its lots go back from it, and its strip of land.
local function resolveFrontage(def)
	local slide = slideOf(def.follow)
	local from, to = place(def.from) + slide, place(def.to) + slide
	local inward = turn(def.inward).Unit
	local length = (to - from).Magnitude
	local along = (to - from).Unit
	return {
		def = def,
		from = from,
		along = along,
		inward = inward,
		length = length,
		strip = rect((from + to) / 2 + inward * (def.depth / 2), along, length / 2, def.depth / 2),
	}
end

local function specialRect(def, centre: Vector3, face: Vector3): Rect
	return rect(centre, rightOf(face), def.width / 2, def.depth / 2)
end

--------------------------------------------------------------------------------------------------
-- Gated joins
--------------------------------------------------------------------------------------------------
-- Landon (2026-12-04): every road should look like it connects to the main loop. A street end
-- (a bulb, a barricade or an open end) that points at an at-grade stretch of the jam within
-- Joins.Reach gets a short stub of scenery asphalt up to just outside the jam's barrier, closed
-- by a boom gate with a NO ACCESS board. That is the one narrow exception to the jam-road rule:
-- the stub may come up to the barrier's outer face, but never onto the shoulder or the asphalt,
-- and only where the jam is on the ground with no deck, bridge or tunnel within Joins.GradeRadius
-- and no ramp or city lane near the stub. The barrier itself is never touched: before a stub is
-- kept, rays from its tip must hit a Barrier part across its whole width, so the wall stays whole
-- and a stub is a dead end that only looks like a slip road. Stubs are pads (not solid) and are
-- not RoadNetwork roads, like every plan street.

local JOINS = PLAN.Joins
local GATE_STRIPE = 3 -- studs per red or white stripe of a gate's arm
local GATE_SIDE = 4.5 -- the sign post stands this far outside the stub's edge: the land a join takes

-- The jam road's samples a stub may end against: on the ground, with no feature, and with every
-- raised or featured sample (deck, bridge, tunnel) more than Joins.GradeRadius away.
local joinable: { any } = {}

local function findJoinable()
	joinable = {}
	local high = {}
	for _, sample in ctx.samples do
		if sample.feature ~= nil or sample.position.Y - groundY >= AT_GRADE then
			table.insert(high, sample)
		end
	end
	local r2 = JOINS.GradeRadius * JOINS.GradeRadius
	for _, sample in ctx.samples do
		if sample.feature == nil and sample.position.Y - groundY < AT_GRADE then
			local clear = true
			for _, other in high do
				local dx, dz = other.position.X - sample.position.X, other.position.Z - sample.position.Z
				if dx * dx + dz * dz < r2 then
					clear = false
					break
				end
			end
			if clear then
				table.insert(joinable, sample)
			end
		end
		yield()
	end
end

-- Studs from the jam road's centreline (any height: a deck overhead counts too). Square to the
-- nearest sample where it can be, so a point beside a straight isn't overestimated.
local function jamGap(p: Vector3): number
	local sample, d = nearestSample(ctx.samples, p)
	if not sample then
		return math.huge
	end
	local offset = flat(p - sample.position)
	if math.abs(offset:Dot(sample.forward)) <= 6 then
		return math.abs(offset:Dot(sample.right))
	end
	return d
end

local function isFrontageStrip(r: Rect): boolean
	for _, frontage in state.frontages do
		if frontage.strip == r then
			return true
		end
	end
	return false
end

-- Tries one street end. Silent when the end simply doesn't point at a joinable stretch close
-- enough; one warning when it does but the stub would clash with something.
local function tryJoin(street, info)
	local def = street.def
	local bulb = info.bulb
	local start: Vector3 = flat(if bulb then bulb.centre else info.point)
	local width = math.min(street.class.width, JOINS.Width)
	local outerFace = barrier() + 1 -- the barrier is 2 studs thick, centred on barrier()
	local target = nearestSample(joinable, start)
	if not target then
		return
	end
	-- Straight at the jam: the foot of the perpendicular from the street end to the road there.
	local offset = flat(target.position) - start
	local foot = flat(target.position) - target.forward * offset:Dot(target.forward)
	local toFoot = foot - start
	local distance = toFoot.Magnitude
	if distance < 1 then
		return
	end
	local dir = toFoot / distance
	local cone = math.rad(if bulb then JOINS.BulbCone else JOINS.EndCone)
	if dir:Dot(info.outward) < math.cos(cone) or math.abs(dir:Dot(target.forward)) > math.sin(math.rad(JOINS.Skew)) then
		return
	end
	local fromT = if bulb then PLAN.BulbRadius else 0
	local endT = distance - outerFace - JOINS.EndGap
	if endT > JOINS.Reach or endT - (if bulb then PLAN.BulbRadius + KERB_RING else 0) < JOINS.MinStub then
		return
	end

	local function clash(why: string)
		state.skipped += 1
		note(string.format("the gated join from %s to the jam is skipped: %s", def.id, why))
	end
	local side = rightOf(dir)
	-- A curve can bring a corner of the tip closer than its middle: back off until both clear.
	local backed = 0
	while backed < 12 do
		local tip = start + dir * endT
		if jamGap(tip + side * (width / 2)) >= outerFace + 0.5 and jamGap(tip - side * (width / 2)) >= outerFace + 0.5 then
			break
		end
		endT -= 1
		backed += 1
	end
	if backed >= 12 then
		return clash("its corners would reach the barrier")
	end
	-- Backing off shortens the stub: it must still be long enough to read as a street.
	if endT - (if bulb then PLAN.BulbRadius + KERB_RING else 0) < JOINS.MinStub then
		return clash("it would be too short once clear of the barrier")
	end

	local ts = {}
	local t = fromT
	while t < endT do
		table.insert(ts, t)
		t += SAMPLE_STEP
	end
	table.insert(ts, endT)
	for _, at in ts do
		local p = start + dir * at
		local gap = jamGap(p)
		if gap < outerFace + 0.5 then
			return clash("it would cross the jam road")
		elseif riverGap(p) < PLAN.RiverClear then
			return clash("it would cross the river")
		elseif laneDistance(rampSegments, p) < RAMP_CLEAR then
			return clash("a ramp is too close")
		elseif laneDistance(downtownSegments, p) < DOWNTOWN_CLEAR then
			return clash("a city street is too close")
		end
		local edge = side * (width / 2)
		if not (groundBelow(p.X, p.Z) and groundBelow(p.X + edge.X, p.Z + edge.Z) and groundBelow(p.X - edge.X, p.Z - edge.Z)) then
			return clash("it isn't all on open ground")
		end
		if ctx.nearForeign(Vector3.new(p.X, groundY, p.Z), width / 2) then
			return clash("another build is too close")
		end
		-- The last few studs stand against the barrier itself, which the box would find; the rays
		-- below look there instead.
		if gap - outerFace > SAMPLE_STEP / 2 + 2 then
			local y = groundY + 0.5 + 3
			local box = CFrame.lookAt(Vector3.new(p.X, y, p.Z), Vector3.new(p.X + dir.X, y, p.Z + dir.Z))
			if ctx.boxBlocked(box, Vector3.new(width + GATE_SIDE * 2, 6, SAMPLE_STEP)) then
				return clash("something stands in the way")
			end
		end
		yield()
	end

	-- The barrier must be there, whole, right across the stub (and the gate posts): a gap would be
	-- a way off the jam. A ramp's join or the tunnel mouth leaves one, and a stub never goes there.
	local tip = start + dir * endT
	local rayY = target.position.Y + 1.5 -- the barrier stands 3 studs on the road's surface
	for _, lateral in { 0, width / 2 + 1, -(width / 2 + 1), width / 2 + GATE_SIDE, -(width / 2 + GATE_SIDE) } do
		local from = Vector3.new(tip.X, rayY, tip.Z) + side * lateral
		-- The tip may have backed off the barrier (above): reach that much further to find it.
		local hit = workspace:Raycast(from, dir * (JOINS.EndGap + backed + 5), rayParams)
		if not (hit and hit.Instance.Name == "Barrier") then
			-- No barrier there at all (the stub's own centre ray finds none): the road is on an
			-- embankment or a deck here, so this end simply doesn't point at a joinable stretch.
			-- That is the silent case, like an end that points nowhere near the jam.
			if lateral == 0 then
				return
			end
			return clash("the jam's barrier isn't whole in front of it")
		end
	end

	-- Plan land: another street, bulb or stub, or a one-off place, is a clash. A row of lots isn't:
	-- the walker skips the lot the stub crosses (parcelBlocked sees it in state.built).
	local id = def.id .. "/gate"
	local land = rect(start + dir * ((fromT + endT) / 2), dir, (endT - fromT) / 2, width / 2 + GATE_SIDE, id)
	for _, built in state.built do
		if built.street ~= def.id and rectsOverlap(land, built, 0.5) then
			return clash("it would cross " .. (built.street or "a parcel"))
		end
	end
	for _, reserved in state.reserved do
		if reserved.street == nil and not isFrontageStrip(reserved) and rectsOverlap(land, reserved, 0.5) then
			return clash("it would cross one of the plan's places")
		end
	end

	local join = { street = street, start = start, dir = dir, fromT = fromT, endT = endT, width = width, bulb = bulb }
	info.join = join
	if info.barricade then
		info.barricade.joined = true -- the gate closes this end instead
	end
	reserveRect(land)
	table.insert(state.built, land)
	table.insert(state.joins, join)
end

local function planJoins()
	state.joins = {}
	if not (JOINS and JOINS.Enabled) then
		return
	end
	findJoinable()
	if #joinable == 0 then
		return
	end
	for _, street in state.order do
		for _, segment in street.segments do
			for _, run in segment.runs do
				for _, info in { run.end0, run.end1 } do
					if info and (info.kind == "bulb" or info.kind == "barricade" or info.kind == "open") then
						tryJoin(street, info)
					end
				end
			end
		end
	end
end

-- Works out, before anything else is built, which land the plan takes. Safe to call when there is
-- no plan for this map (it then reserves nothing and `fill` builds nothing).
function WorldParcels.reserve(context)
	ctx = context
	state.ready = false
	state.reserved, state.built, state.remembered = {}, {}, {}
	state.streets, state.order, state.slides = {}, {}, {}
	state.skipped, state.parts, state.cars, state.runs, state.parks = 0, 0, 0, 0, 0
	state.kinds, state.groups, state.broken = {}, {}, {}
	state.names = {}
	state.frontages = {}
	state.joins = {}
	if ctx.dataFolder then
		ctx.dataFolder:SetAttribute("SideStreets", nil) -- written again by `fill`; none from an older build
	end
	local map = WorldPlan.get(Config.Demo.Layout)
	if not (PLAN.Enabled and map) then
		return
	end
	if not (ctx.samples and #ctx.samples > 0 and ctx.half and ctx.groundAt and ctx.boxBlocked and ctx.nearForeign) then
		note("the plan was handed no road samples, so no streets or parcels are built")
		return
	end
	rng = Random.new(PLAN.Seed)
	readWorld()

	-- Streets with an underpass first: the ones that follow them need to know how far they slid.
	for _, def in map.Streets do
		if def.underpass then
			resolveStreet(def)
		end
	end
	for _, def in map.Streets do
		if not def.underpass then
			resolveStreet(def)
		end
	end
	for _, street in state.order do
		finishStreet(street)
		yield()
	end
	for _, def in map.Frontages do
		local frontage = resolveFrontage(def)
		table.insert(state.frontages, frontage)
		reserveRect(frontage.strip)
	end
	for _, def in map.Specials do
		-- Lots that hang off a landmark can't be reserved: the landmark isn't placed yet.
		if def.at and not def.landmark and def.face then
			reserveRect(specialRect(def, place(def.at) + slideOf(def.follow), turn(def.face).Unit))
		end
	end
	-- Last, so a stub can see every street, bulb, row of lots and fixed place it must keep off.
	planJoins()
	state.ready = true
end

-- Is a circle of radius r at (x, z) on land the plan has reserved? False until `reserve` has run.
function WorldParcels.contains(x: number, z: number, r: number): boolean
	if not state.ready then
		return false
	end
	local grow = r + RESERVE_MARGIN
	for _, reserved in state.reserved do
		if rectHas(reserved, x, z, grow) then
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------------------------
-- Building streets
--------------------------------------------------------------------------------------------------

local function countParts(inst: Instance): number
	local n = if inst:IsA("BasePart") then 1 else 0
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then
			n += 1
		end
	end
	return n
end

local function leanLevel(): number
	local level = 0
	for i, share in LEAN_AT do
		if state.parts >= PLAN.MaxParts * share then
			level = i
		end
	end
	return level
end

-- A strip of ground cover along a direction: `from` and `to` are distances along `dir` from
-- `start`, `lateral` the offset to its right. Split so no part passes the engine's size limit.
local function strip(parent: Instance, name: string, start: Vector3, dir: Vector3, from: number, to: number, lateral: number, width: number, top: number, color: Color3, material: Enum.Material, wet: boolean)
	local pieces = math.max(1, math.ceil((to - from) / MAX_PART))
	local each = (to - from) / pieces
	for k = 1, pieces do
		local mid = from + each * (k - 0.5)
		local centre = start + dir * mid + rightOf(dir) * lateral
		local at = Vector3.new(centre.X, groundY + top - PAD_THICKNESS / 2, centre.Z)
		local pad = Kit.pad(parent, name, Vector3.new(width, PAD_THICKNESS, each), CFrame.lookAt(at, at + dir), color, material)
		if wet then
			CollectionService:AddTag(pad, Kit.Tags.Wet)
		end
	end
end

-- Sidewalk gaps: where another street tees into this one, its mouth must stay open on that side.
-- Returns { { from, to, side } } in distance along this street (side 1 = right).
local function junctionGaps(street): { any }
	local gaps = {}
	for _, other in state.order do
		if other ~= street then
			for _, e in { "from", "to" } do
				local ending = other.def[e]
				if ending.kind == "tee" and ending.joins == street.def.id then
					local point = if e == "from" then other.points[1] else other.points[#other.points]
					for _, segment in street.segments do
						local offset = point - segment.a
						local t = offset:Dot(segment.dir)
						local sideways = offset:Dot(rightOf(segment.dir))
						if t >= -1 and t <= segment.length + 1 and math.abs(sideways) <= street.half + 2 then
							local reach = other.class.width / 2 + other.class.sidewalk
							table.insert(gaps, { from = segment.startS + t - reach, to = segment.startS + t + reach, side = if sideways >= 0 then 1 else -1 })
						end
					end
				end
			end
		end
	end
	return gaps
end

-- The pieces of [from, to] left once the gaps on this side are taken out.
local function minusGaps(from: number, to: number, gaps: { any }, side: number): { { number } }
	local pieces = { { from, to } }
	for _, gap in gaps do
		if gap.side == side then
			local nextPieces = {}
			for _, piece in pieces do
				if gap.to <= piece[1] or gap.from >= piece[2] then
					table.insert(nextPieces, piece)
				else
					if gap.from - piece[1] > 1 then
						table.insert(nextPieces, { piece[1], gap.from })
					end
					if piece[2] - gap.to > 1 then
						table.insert(nextPieces, { gap.to, piece[2] })
					end
				end
			end
			pieces = nextPieces
		end
	end
	return pieces
end

local function buildBulb(model: Model, street, bulb)
	local radius = PLAN.BulbRadius
	local sidewalk = street.class.sidewalk > 0
	local ringTop = groundY + PLAN.SidewalkTop - 0.01 -- a hair under the sidewalks it meets
	local ring = Kit.cylinder(model, "Kerb", PAD_THICKNESS, (radius + KERB_RING) * 2, CFrame.new(bulb.centre.X, ringTop - PAD_THICKNESS, bulb.centre.Z), if sidewalk then COLORS.Sidewalk else COLORS.Gravel, Enum.Material.Concrete)
	ring.CanCollide = false
	ring.CastShadow = false
	-- The asphalt has to lie on top of the ring to be seen at all, so a bulb is a kerb's height
	-- above its street. The throat carries the street up onto it across the ring.
	local discTop = groundY + PLAN.SidewalkTop + 0.02
	local disc = Kit.cylinder(model, "Asphalt", PAD_THICKNESS, radius * 2, CFrame.new(bulb.centre.X, discTop - PAD_THICKNESS, bulb.centre.Z), COLORS.Asphalt, Enum.Material.Asphalt)
	disc.CanCollide = false
	disc.CastShadow = false
	CollectionService:AddTag(disc, Kit.Tags.Wet)
	local reach = radius + KERB_RING + 1
	local mid = bulb.point - bulb.dir * (reach / 2)
	local at = Vector3.new(mid.X, discTop - 0.005 - PAD_THICKNESS / 2, mid.Z)
	local throat = Kit.pad(model, "Asphalt", Vector3.new(street.class.width, PAD_THICKNESS, reach), CFrame.lookAt(at, at + bulb.dir), COLORS.Asphalt, Enum.Material.Asphalt)
	CollectionService:AddTag(throat, Kit.Tags.Wet)
end

-- Three parts across a street that stops for no reason a driver could see.
local function buildBarricade(model: Model, street, barricade)
	local span = street.class.width - 4
	local base = CFrame.lookAt(Vector3.new(barricade.point.X, groundY, barricade.point.Z), Vector3.new(barricade.point.X + barricade.dir.X, groundY, barricade.point.Z + barricade.dir.Z))
	Kit.detail(Kit.part(model, "Barricade", Vector3.new(span, 1.6, 0.4), base * CFrame.new(0, 3, 0), COLORS.StopSign))
	for _, side in { -1, 1 } do
		Kit.detail(Kit.part(model, "BarricadePost", Vector3.new(0.5, 4, 0.5), base * CFrame.new(side * (span / 2 - 1), 2, 0), COLORS.White))
	end
end

-- A stop sign on the leg that gives way, with the street's name blade on the same post.
local function buildTeeSign(model: Model, street, point: Vector3, into: Vector3)
	local spot = point - into * 4 + rightOf(into) * (street.class.width / 2 + 2)
	local base = CFrame.lookAt(Vector3.new(spot.X, groundY, spot.Z), Vector3.new(spot.X - into.X, groundY, spot.Z - into.Z))
	Kit.detail(Kit.cylinder(model, "SignPost", 9, 0.4, base, COLORS.Steel, Enum.Material.Metal))
	-- The board's front looks back up the leg, at whoever is driving toward the junction.
	local board = Kit.detail(Kit.part(model, "StopSign", Vector3.new(2.6, 2.6, 0.2), base * CFrame.new(0, 6.2, -0.3), COLORS.StopSign))
	Kit.sign(board, Enum.NormalId.Front, WorldPlan.Names.Stop)
	local blade = Kit.detail(Kit.part(model, "NameBlade", Vector3.new(8, 1.3, 0.2), base * CFrame.new(0, 8.6, 0) * CFrame.Angles(0, math.rad(90), 0), COLORS.NameBlade))
	Kit.sign(blade, Enum.NormalId.Front, street.def.name)
	Kit.sign(blade, Enum.NormalId.Back, street.def.name)
end

local function buildStreet(folder: Instance, street)
	local def = street.def
	local class = street.class
	local model = Kit.model(def.id)
	local gaps = junctionGaps(street)
	for _, segment in street.segments do
		local top = PLAN.StreetTop - (if segment.eastWest then EW_DROP else 0)
		for _, run in segment.runs do
			strip(model, "Asphalt", segment.a, segment.dir, run.t0 - run.ext0, run.t1 + run.ext1, 0, class.width, top, COLORS.Asphalt, Enum.Material.Asphalt, true)
			if class.centreLine then
				local mid = segment.a + segment.dir * ((run.t0 + run.t1) / 2)
				local at = Vector3.new(mid.X, groundY + top + 0.03, mid.Z)
				local pieces = math.max(1, math.ceil((run.t1 - run.t0) / MAX_PART))
				for k = 1, pieces do
					local each = (run.t1 - run.t0) / pieces
					local centre = at + segment.dir * (each * (k - 0.5) - (run.t1 - run.t0) / 2)
					Kit.detail(Kit.part(model, "CentreLine", Vector3.new(0.5, 0.06, each), CFrame.lookAt(centre, centre + segment.dir), COLORS.CentreLine))
				end
			end
			if class.sidewalk > 0 then
				local runFrom, runTo = segment.startS + run.t0, segment.startS + run.t1
				for _, walk in def.sidewalks do
					local from = math.max(runFrom, walk.from or -math.huge)
					local to = math.min(runTo, walk.to or math.huge)
					if to - from > 1 then
						for _, side in { -1, 1 } do
							if walk.side == "both" or (walk.side == "right") == (side == 1) then
								for _, piece in minusGaps(from, to, gaps, side) do
									strip(model, "Sidewalk", segment.a, segment.dir, piece[1] - segment.startS, piece[2] - segment.startS, side * (class.width / 2 + class.sidewalk / 2), class.sidewalk, PLAN.SidewalkTop, COLORS.Sidewalk, Enum.Material.Concrete, false)
								end
							end
						end
					end
				end
			end
			if run.tee0 then
				buildTeeSign(model, street, segment.a + segment.dir * run.t0, -segment.dir)
			end
			if run.tee1 then
				buildTeeSign(model, street, segment.a + segment.dir * run.t1, segment.dir)
			end
			yield()
		end
	end
	for _, bulb in street.bulbs do
		buildBulb(model, street, bulb)
	end
	for _, barricade in street.barricades do
		if not barricade.joined then -- a gated join closes that end instead
			buildBarricade(model, street, barricade)
		end
	end
	if #model:GetChildren() == 0 then
		model:Destroy()
		return
	end
	model.Parent = folder
	state.parts += countParts(model)
end

-- A closed boom gate across a stub, just short of the jam's barrier: the arm down in red and
-- white, a red lamp on its tip that glows at night, and a board that reads NO ACCESS to the jam
-- and LOCAL TRAFFIC ONLY back up the stub. All detail parts: the barrier behind it is the wall.
local function buildGate(model: Model, at: Vector3, dir: Vector3, width: number)
	local top = groundY + PLAN.StreetTop
	local base = CFrame.lookAt(Vector3.new(at.X, top, at.Z), Vector3.new(at.X + dir.X, top, at.Z + dir.Z))
	local hinge = width / 2 + 1
	-- The housing the arm pivots on stands on the right as you drive up to the gate.
	Kit.detail(Kit.part(model, "GateHousing", Vector3.new(1.8, 3.6, 1.8), base * CFrame.new(hinge, 1.8, 0), COLORS.White))
	Kit.detail(Kit.part(model, "GateRest", Vector3.new(0.6, 2.9, 0.6), base * CFrame.new(-hinge, 1.45, 0), COLORS.Steel, Enum.Material.Metal))
	local span = hinge * 2
	local count = math.max(2, math.ceil(span / GATE_STRIPE))
	local each = span / count
	for k = 1, count do
		Kit.detail(Kit.part(model, "GateArm", Vector3.new(each, 0.5, 0.5), base * CFrame.new(hinge - each * (k - 0.5), 3.15, 0), if k % 2 == 1 then COLORS.StopSign else COLORS.White))
	end
	local lamp = Kit.detail(Kit.part(model, "GateLamp", Vector3.new(0.6, 0.6, 0.6), base * CFrame.new(-hinge + 0.3, 3.7, 0), COLORS.StopSign))
	Kit.glow(lamp, COLORS.StopSign)
	local post = base * CFrame.new(hinge + 3, 0, 0)
	Kit.detail(Kit.cylinder(model, "SignPost", 7.5, 0.4, post, COLORS.Steel, Enum.Material.Metal))
	-- The board's front looks along the stub at the jam, so drivers stuck there read it.
	local board = Kit.detail(Kit.part(model, "GateSign", Vector3.new(7, 2.6, 0.2), post * CFrame.new(0, 6, 0), COLORS.StopSign))
	Kit.sign(board, Enum.NormalId.Front, WorldPlan.Names.GateJam)
	Kit.sign(board, Enum.NormalId.Back, WorldPlan.Names.GateTown)
end

-- One gated join: the stub's asphalt (carried over a bulb's kerb ring like the street's own
-- throat) and its gate.
local function buildJoin(folder: Instance, join)
	local model = Kit.model(join.street.def.id .. "Gate")
	local stubFrom = 0
	if join.bulb then
		local reach = PLAN.BulbRadius + KERB_RING + 1
		strip(model, "Asphalt", join.start, join.dir, PLAN.BulbRadius - 1, reach, 0, join.width, PLAN.SidewalkTop + 0.015, COLORS.Asphalt, Enum.Material.Asphalt, true)
		stubFrom = reach
	end
	-- A hair under the streets, so where it meets one the two never z-fight.
	strip(model, "Asphalt", join.start, join.dir, stubFrom, join.endT, 0, join.width, PLAN.StreetTop - 0.01, COLORS.Asphalt, Enum.Material.Asphalt, true)
	buildGate(model, join.start + join.dir * (join.endT - JOINS.GateBack), join.dir, join.width)
	model.Parent = folder
	state.parts += countParts(model)
end

-- Is this point on a stretch of that street that was really built?
local function onStreet(id: string?, point: Vector3, grow: number): boolean
	for _, built in state.built do
		if built.street and (id == nil or built.street == id) and rectHas(built, point.X, point.Z, grow) then
			return true
		end
	end
	return false
end

--------------------------------------------------------------------------------------------------
-- Parcels
--------------------------------------------------------------------------------------------------

local function zoneAt(point: Vector3): string?
	local road = ctx.mainRoad or RoadNetwork.getMainRoad()
	local sample = nearestSample(ctx.samples, point)
	if not (road and sample and road.length > 0) then
		return nil
	end
	local share = sample.s / road.length
	local zones = if road.loop then WorldCatalog.LoopZones else WorldCatalog.Zones
	for _, zone in zones do
		if share >= zone.from and share <= zone.to then
			return zone.name
		end
	end
	return nil
end

-- Can a parcel w wide and d deep stand on `base`? Returns nil, or why not.
local function parcelBlocked(base: CFrame, w: number, d: number): string?
	local centre = base.Position
	local own = rect(centre, base.RightVector, w / 2, d / 2)
	-- Lot lines touch (a lot starts where the sidewalk ends), so half a stud of slack.
	for _, built in state.built do
		if rectsOverlap(own, built, 0.5) then
			return "it overlaps " .. (built.street or "another parcel")
		end
	end
	-- A stud inside the edge: a probe on the lot line itself can land on the sidewalk next door.
	local hx, hz = w / 2 - 1, d / 2 - 1
	for _, ix in { -1, 0, 1 } do
		for _, iz in { -1, 0, 1 } do
			local p = base * Vector3.new(ix * hx, 0, iz * hz)
			if not openGround(p.X, p.Z) then
				return "it isn't all on open ground"
			end
		end
	end
	if ctx.boxBlocked(base * CFrame.new(0, 15, 0), Vector3.new(w - 1, 30, d - 1)) then
		return "something stands on it"
	end
	if ctx.ownClash then
		for _, offset in { Vector3.zero, Vector3.new(w / 4, 0, 0), Vector3.new(-w / 4, 0, 0), Vector3.new(0, 0, d / 4), Vector3.new(0, 0, -d / 4) } do
			local p = base * offset
			if ctx.ownClash(p.X, p.Z, 12) then
				return "scenery is already there"
			end
		end
	end
	if ctx.nearForeign(centre, math.sqrt(w * w + d * d) / 2) then
		return "it is too close to another build"
	end
	return nil
end

local function kindOf(name: string)
	return WorldBuildings.Kinds[name] or WorldVenues.Kinds[name]
end

-- The base of a parcel centred at `centre` (flat) looking along `face` at its street.
local function baseAt(centre: Vector3, face: Vector3): CFrame
	local at = Vector3.new(centre.X, groundY, centre.Z)
	return CFrame.lookAt(at, at + flat(face))
end

-- A shop name nobody else in the plan has yet (the list starts over when it runs out).
local function storefrontName(): string?
	if #state.names == 0 then
		for _, name in WorldPlan.Names.Storefronts do
			table.insert(state.names, name)
		end
	end
	if #state.names == 0 then
		return nil
	end
	return table.remove(state.names, rng:NextInteger(1, #state.names))
end

-- Takes parked cars (Kit.car: a body, then its cabin) out of a parcel: all of them when
-- `keep` is 0, or the ones past `keep`. Returns how many are left.
local function trimCars(model: Model, keep: number): number
	local kept = 0
	local dropping = false
	for _, d in model:GetDescendants() do
		if d.Name == "ParkedCar" then
			dropping = kept >= keep
			if dropping then
				d:Destroy()
			else
				kept += 1
			end
		elseif d.Name == "ParkedCarCabin" and dropping then
			d:Destroy()
		end
	end
	return kept
end

-- Builds one parcel and books it. `spec` is the builders' contract ({ w, d, name, variant, zone,
-- options }) plus two hints a builder may use and may ignore: `lean` (0..4, how far into the part
-- budget's drop order the build is) and `carsLeft` (parked cars still allowed). Both are enforced
-- here afterwards, so a builder that ignores them can't break the budget.
local function buildParcel(folder: Instance, kindName: string, id: string, base: CFrame, spec): boolean
	local kind = kindOf(kindName)
	if not kind or state.broken[kindName] then
		if not kind and not state.broken[kindName] then
			state.broken[kindName] = true
			note("no builder for parcel kind " .. kindName)
		end
		return false
	end
	local lean = leanLevel()
	local house = kindName == "House"
	spec.zone = spec.zone or zoneAt(base.Position)
	spec.lean = lean
	-- Houses come last, so the end of the budget is held back for their driveways: the car parks
	-- built before them can't leave every street of houses with empty drives.
	spec.carsLeft = math.max(0, PLAN.MaxParkedCars - state.cars - (if house then 0 else PLAN.DrivewayReserve))
	local model = Kit.model(kindName)
	local ok, err = pcall(kind.build, model, base, spec, rng)
	if not ok then
		state.broken[kindName] = true
		note("the " .. kindName .. " builder failed, so it's skipped: " .. tostring(err))
		model:Destroy()
		return false
	end
	-- Lot cars go first, driveway cars third; and never more cars than the plan allows.
	local allowed = spec.carsLeft
	if (not house and lean >= 1) or (house and lean >= 3) then
		allowed = 0
	end
	state.cars += trimCars(model, allowed)
	model:SetAttribute("PlanId", id)
	if spec.zone then
		model:SetAttribute("Zone", spec.zone)
	end
	model.Parent = folder
	state.parts += countParts(model)
	state.kinds[kindName] = (state.kinds[kindName] or 0) + 1
	local own = rect(base.Position, base.RightVector, spec.w / 2, spec.d / 2)
	table.insert(state.built, own)
	table.insert(state.remembered, own)
	yield()
	return true
end

local function tree(parent: Instance, base: CFrame, trunk: number, crown: number)
	Kit.detail(Kit.cylinder(parent, "Trunk", trunk, 1.2, base, COLORS.Fence, Enum.Material.Wood))
	Kit.detail(Kit.ball(parent, "Leaves", crown, base * CFrame.new(0, trunk + crown * 0.3, 0), Kit.pick(PALETTES.Leaves, rng), Enum.Material.Grass))
end

-- A vacant house lot turned into a little park: three trees, a bench, a path and a low sign.
local function buildPocketPark(folder: Instance, base: CFrame, w: number, d: number, name: string)
	local model = Kit.model("PocketPark")
	local path = Kit.pad(model, "Path", Vector3.new(3, 0.5, math.min(40, d - 8)), base * CFrame.new(0, 0.05, 0), COLORS.Gravel, Enum.Material.Sand)
	path.CanQuery = false
	for _, spot in { Vector3.new(-w * 0.28, 0, -d * 0.2), Vector3.new(w * 0.3, 0, 0), Vector3.new(-w * 0.22, 0, d * 0.28) } do
		tree(model, base * CFrame.new(spot) * CFrame.Angles(0, rng:NextNumber(0, math.pi), 0), rng:NextNumber(6, 9), rng:NextNumber(9, 12))
	end
	-- The bench faces the path.
	Kit.detail(Kit.part(model, "Bench", Vector3.new(1.6, 1.4, 6), base * CFrame.new(4, 0.7, 4), COLORS.Fence, Enum.Material.WoodPlanks))
	local board = Kit.detail(Kit.part(model, "ParkSign", Vector3.new(10, 2.4, 0.5), base * CFrame.new(w * 0.2, 1.6, -d / 2 + 4), COLORS.NameBlade))
	Kit.sign(board, Enum.NormalId.Front, name)
	model:SetAttribute("Zone", zoneAt(base.Position))
	model.Parent = folder
	state.parts += countParts(model)
	state.kinds.PocketPark = (state.kinds.PocketPark or 0) + 1
	state.parks += 1
	local own = rect(base.Position, base.RightVector, w / 2, d / 2)
	table.insert(state.built, own)
	table.insert(state.remembered, own)
end

local function buildSmall(folder: Instance, name: string, build: (Model) -> ())
	local model = Kit.model(name)
	build(model)
	model.Parent = folder
	state.parts += countParts(model)
end

--------------------------------------------------------------------------------------------------
-- Specials
--------------------------------------------------------------------------------------------------

local function specialSpec(def)
	return { w = def.width, d = def.depth, name = def.name, variant = def.variant, options = def.options }
end

local function placeSpecial(folder: Instance, def, centre: Vector3, face: Vector3)
	local base = baseAt(centre, face)
	local why = parcelBlocked(base, def.width, def.depth)
	if why then
		note(string.format("skipped %s (%s at %.0f, %.0f): %s", def.id, def.kind, centre.X, centre.Z, why))
		state.skipped += 1
		return
	end
	if not buildParcel(folder, def.kind, def.id, base, specialSpec(def)) then
		state.skipped += 1
	end
end

-- Where a lot that belongs to a landmark goes, from that landmark's pivot.
local function landmarkSpot(def): (Vector3?, Vector3?)
	local landmarks = ctx.worldFolder and ctx.worldFolder:FindFirstChild("Landmarks")
	local model = landmarks and landmarks:FindFirstChild(def.landmark)
	if not (model and model:IsA("Model")) then
		return nil, nil
	end
	local pivot = model:GetPivot()
	local centre = flat(pivot.Position)
	if def.take ~= "xz" and def.at then
		-- "x" and "z" are the plan's axes, so read the pivot in the plan's frame.
		local authored = rotation:VectorToObjectSpace(pivot.Position - origin) + WorldPlan.AuthoredAt
		local x = if def.take == "x" then authored.X else def.at.X
		local z = if def.take == "z" then authored.Z else def.at.Z
		centre = place(Vector3.new(x, 0, z))
	end
	if def.offset then
		centre += turn(def.offset)
	end
	if def.localOffset then
		-- In the landmark's own frame, taken from the way it faces: a landmark's pivot can be tipped
		-- (the stadium's X axis points up), so its own axes can't be trusted to be level.
		local look = flat(pivot.LookVector)
		if look.Magnitude > 1e-3 then
			look = look.Unit
			local right = look:Cross(Vector3.yAxis)
			centre += right * def.localOffset.X - look * def.localOffset.Z
		end
	end
	local face = if def.face then turn(def.face) else flat(pivot.LookVector)
	if face.Magnitude < 1e-3 then
		return nil, nil
	end
	return centre + slideOf(def.follow), face.Unit
end

local function buildSpecials(folder: Instance, map)
	-- Fixed places first: their land was reserved, so nothing has taken it.
	for _, def in map.Specials do
		if not def.landmark then
			if def.at and def.face then
				placeSpecial(folder, def, place(def.at) + slideOf(def.follow), turn(def.face).Unit)
			else
				note("special " .. def.id .. " has no place or facing, so it's skipped")
				state.skipped += 1
			end
		end
	end
	for _, def in map.Specials do
		if def.landmark then
			local centre, face = landmarkSpot(def)
			if centre and face then
				placeSpecial(folder, def, centre, face)
			else
				-- No landmark, no car park: parking with nothing to park for is what this plan removes.
				note("skipped " .. def.id .. ": there is no " .. def.landmark .. " landmark to put it beside")
				state.skipped += 1
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Frontages
--------------------------------------------------------------------------------------------------

-- The lot whose street-side edge runs from `at` to `at + w` along the lot line.
local function lotBase(frontage, at: number, w: number, d: number): CFrame
	local centre = frontage.from + frontage.along * (at + w / 2) + frontage.inward * (d / 2)
	return baseAt(centre, -frontage.inward)
end

-- Does the street this frontage is on exist opposite the lot? (A run that was cut leaves a row
-- of lots facing grass.) Downtown's edge frontages have no plan street and always pass.
local function facesStreet(frontage, at: number, w: number): boolean
	local id = frontage.def.street
	local street = id and state.streets[id]
	if not id then
		return true
	end
	if not street then
		return false
	end
	local onLine = frontage.from + frontage.along * (at + w / 2)
	return onStreet(id, onLine - frontage.inward * (street.half + 1), 0)
end

local function walkCommercial(folder: Instance, frontage)
	local def = frontage.def
	local cursor = def.startInset
	local stop = frontage.length - def.endInset
	for _, lot in def.programme do
		if def.group and (state.groups[def.group] or 0) >= PLAN.EdgeShops then
			break
		end
		local kind = kindOf(lot.kind)
		if not kind then
			note("no builder for parcel kind " .. lot.kind)
			state.skipped += 1
			continue
		end
		-- A deep strip doesn't stretch a shallow lot; a shallow strip gets what it has.
		local d = math.min(def.depth, kind.depth)
		local at = cursor
		local placed = false
		for _ = 0, MAX_MISSES do
			local room = stop - at + 0.01
			if room < kind.width[1] then
				break
			end
			local w = rng:NextInteger(kind.width[1], math.max(kind.width[1], math.min(kind.width[2], math.floor(room))))
			local base = lotBase(frontage, at, w, d)
			if facesStreet(frontage, at, w) and not parcelBlocked(base, w, d) then
				local name = lot.name
				if not name and (lot.kind == "Shop" or lot.kind == "ShopUrban") then
					name = storefrontName()
				end
				if buildParcel(folder, lot.kind, def.id, base, { w = w, d = d, name = name, variant = lot.variant }) then
					cursor = at + w + PLAN.LotGap
					placed = true
					if def.group then
						state.groups[def.group] = (state.groups[def.group] or 0) + 1
					end
				end
				break
			end
			at += MISS_STEP
			yield()
		end
		if not placed then
			state.skipped += 1
		end
	end
end

-- Lamps and kerb trees stand on the sidewalk at lot boundaries (driveways are inside the lots).
local function dressBoundary(folder: Instance, frontage, street, at: number, index: number, offset: number)
	if street.class.sidewalk <= 0 then
		return
	end
	local kerb = frontage.from + frontage.along * at - frontage.inward * (street.class.sidewalk - 1.2)
	if not onStreet(frontage.def.street, kerb, 0) then
		return
	end
	local base = baseAt(kerb, -frontage.inward) * CFrame.new(0, PLAN.SidewalkTop, 0)
	if (index + offset) % PLAN.StreetLampEvery == 0 then
		buildSmall(folder, "StreetLamp", function(model)
			Kit.lightPole(model, base, 14)
		end)
	elseif index % 2 == 1 and leanLevel() < 2 then
		buildSmall(folder, "KerbTree", function(model)
			tree(model, base, 6, 8)
		end)
	end
end

local function walkHouses(folder: Instance, frontage, frontageIndex: number)
	local def = frontage.def
	local lot = def.programme[1]
	local street = def.street and state.streets[def.street]
	if not (lot and street) then
		state.skipped += 1
		return
	end
	local d = def.depth
	local spans = { { def.startInset, frontage.length - def.endInset } }
	-- Leave the mouth of a street that comes in through this row.
	if def.gapAt then
		local other = state.streets[def.gapAt.street]
		if other then
			local best, bestDistance = nil, math.huge
			for _, point in { other.points[1], other.points[#other.points] } do
				local offset = point - frontage.from
				local sideways = math.abs(offset:Dot(frontage.inward))
				if sideways < bestDistance then
					best, bestDistance = offset:Dot(frontage.along), sideways
				end
			end
			if best then
				local first = spans[1]
				spans = { { first[1], math.min(first[2], best - def.gapAt.clear) }, { math.max(first[1], best + def.gapAt.clear), first[2] } }
			end
		end
	end
	local boundary = 0
	for _, span in spans do
		local room = span[2] - span[1]
		local count = math.floor(room / PLAN.HouseLot + 1e-3)
		if count >= 1 then
			-- The remainder is spread over the lots, so the row ends where the stretch does.
			local w = room / count
			for k = 1, count do
				local at = span[1] + (k - 1) * w
				local base = lotBase(frontage, at, w, d)
				local vacant = rng:NextNumber() < PLAN.Vacancy
				local parkRoll = rng:NextNumber()
				if facesStreet(frontage, at, w) and not parcelBlocked(base, w, d) then
					if vacant then
						if state.parks < POCKET_PARKS and parkRoll < 0.5 then
							buildPocketPark(folder, base, w, d, street.def.name .. " PARK")
						else
							buildSmall(folder, "LotTree", function(model)
								tree(model, base * CFrame.new(rng:NextNumber(-8, 8), 0, rng:NextNumber(-8, 8)), rng:NextNumber(7, 10), rng:NextNumber(10, 13))
							end)
							table.insert(state.remembered, rect(base.Position, base.RightVector, w / 2, d / 2))
						end
					elseif leanLevel() >= 4 then
						state.skipped += 1 -- over the part budget: the houses still to come are what gives
					else
						local options = if def.riverBack then { riverBack = true } else nil
						if not buildParcel(folder, lot.kind, def.id, base, { w = w, d = d, name = lot.name, variant = lot.variant, options = options }) then
							state.skipped += 1
						end
					end
				else
					state.skipped += 1
				end
				dressBoundary(folder, frontage, street, at, boundary, frontageIndex)
				boundary += 1
				yield()
			end
			dressBoundary(folder, frontage, street, span[1] + count * w, boundary, frontageIndex)
			boundary += 1
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Buffers
--------------------------------------------------------------------------------------------------

-- A privacy fence with trees along it, between houses and the jam. Broken wherever a street
-- crosses, anything stands in the way or the ground ends.
local function buildBuffer(folder: Instance, def)
	local slide = slideOf(def.follow)
	local from, to = place(def.from) + slide, place(def.to) + slide
	local length = (to - from).Magnitude
	if length < 4 then
		return
	end
	local dir = (to - from).Unit
	local fence = WorldPlan.Fence
	local model = Kit.model(def.id)
	local function free(t: number): boolean
		local p = from + dir * t
		if not openGround(p.X, p.Z) then
			return false
		end
		for _, built in state.built do
			if rectHas(built, p.X, p.Z, 2) then
				return false
			end
		end
		return true
	end
	local function piece(a: number, b: number)
		local count = math.max(1, math.ceil((b - a) / fence.maxPiece))
		local each = (b - a) / count
		for k = 1, count do
			local mid = from + dir * (a + each * (k - 0.5))
			local at = Vector3.new(mid.X, groundY + fence.height / 2, mid.Z)
			local part = Kit.part(model, "Fence", Vector3.new(fence.thickness, fence.height, each), CFrame.lookAt(at, at + dir), COLORS.Fence, Enum.Material.Wood)
			part.CastShadow = false
		end
	end
	local start: number? = nil
	local step = 4
	local t = 0
	while t <= length do
		if free(t) then
			start = start or t
		elseif start then
			if t - step - start >= 8 then
				piece(start, t - step)
			end
			start = nil
		end
		t += step
	end
	if start and length - start >= 8 then
		piece(start, length)
	end
	-- Trees on the side away from the jam, so from the road they stand behind the fence.
	local sample = nearestSample(ctx.samples, (from + to) / 2)
	local side = rightOf(dir)
	if sample and flat(sample.position - (from + to) / 2):Dot(side) > 0 then
		side = -side
	end
	if leanLevel() < 2 then
		local s = def.treeEvery / 2
		while s < length do
			local p = from + dir * s + side * 4
			if free(s) and openGround(p.X, p.Z) and not WorldParcels.contains(p.X, p.Z, -RESERVE_MARGIN) then
				tree(model, CFrame.new(p.X, groundY, p.Z) * CFrame.Angles(0, rng:NextNumber(0, math.pi), 0), rng:NextNumber(7, 10), rng:NextNumber(9, 12))
			end
			s += def.treeEvery
		end
	end
	if #model:GetChildren() == 0 then
		model:Destroy()
		state.skipped += 1
		return
	end
	model.Parent = folder
	state.parts += countParts(model)
end

--------------------------------------------------------------------------------------------------
-- SideStreets: the streets as built, for the visual traffic on each device
--------------------------------------------------------------------------------------------------
-- StreetTrafficController drives local cars along these. One attribute on RoadRageWorld, written
-- once: pieces separated by ";", each "width,end0,end1,x,y,z,x,y,z,..." with the centreline at the
-- asphalt's top. End codes (keep in step with the controller):
--   0 turn   the street stops (a tee, a barricade): cars turn round short of the end
--   1 bulb   the last point is a bulb's centre: cars circle it
--   2 gate   the last point is a gated join's arm: cars stop there, wait, then turn back
--   3 open   the street runs off the ground's edge: cars fade out, turn, and fade back in
-- Runs that meet at a corner (inside a street, or two streets that turn into each other) are one
-- piece. Nothing here is a RoadNetwork road and nothing in it ever reaches the jam.

local END_TURN, END_BULB, END_GATE, END_OPEN = 0, 1, 2, 3

local function lifted(p: Vector3, top: number): Vector3
	return Vector3.new(p.X, groundY + top, p.Z)
end

-- The points past a run's end (in driving order, away from the run) and the end's code.
local function endPath(info, top: number): ({ Vector3 }, number)
	local path = {}
	local join = info.join
	if info.bulb then
		table.insert(path, lifted(info.bulb.centre, PLAN.SidewalkTop + 0.02))
	end
	if join then
		if join.bulb then
			table.insert(path, lifted(join.start + join.dir * (PLAN.BulbRadius + KERB_RING + 1), PLAN.SidewalkTop + 0.02))
		end
		table.insert(path, lifted(join.start + join.dir * (join.endT - JOINS.GateBack), PLAN.StreetTop))
		return path, END_GATE
	end
	if info.bulb then
		return path, END_BULB
	elseif info.kind == "open" then
		return path, END_OPEN
	end
	return path, END_TURN
end

local function sideStreetPieces(): { any }
	local pieces = {}
	for _, street in state.order do
		for _, segment in street.segments do
			local top = PLAN.StreetTop - (if segment.eastWest then EW_DROP else 0)
			for _, run in segment.runs do
				if run.end0 and run.end1 then
					local points = {}
					local before, kind0 = endPath(run.end0, top)
					for i = #before, 1, -1 do
						table.insert(points, before[i])
					end
					table.insert(points, lifted(segment.a + segment.dir * run.t0, top))
					table.insert(points, lifted(segment.a + segment.dir * run.t1, top))
					local after, kind1 = endPath(run.end1, top)
					for _, p in after do
						table.insert(points, p)
					end
					table.insert(pieces, {
						width = street.class.width,
						points = points,
						kinds = { kind0, kind1 },
						corner = { run.end0.kind == "corner" and not run.end0.join, run.end1.kind == "corner" and not run.end1.join },
					})
				end
			end
		end
	end
	-- Join pieces that meet at a corner, end to end, until none do.
	local function reversed(piece)
		local points = {}
		for i = #piece.points, 1, -1 do
			table.insert(points, piece.points[i])
		end
		return { width = piece.width, points = points, kinds = { piece.kinds[2], piece.kinds[1] }, corner = { piece.corner[2], piece.corner[1] } }
	end
	local merged = true
	while merged do
		merged = false
		for i, a in pieces do
			for j, b in pieces do
				if i ~= j then
					for _, ea in { 1, 2 } do
						for _, eb in { 1, 2 } do
							local pa = if ea == 1 then a.points[1] else a.points[#a.points]
							local pb = if eb == 1 then b.points[1] else b.points[#b.points]
							if not merged and a.corner[ea] and b.corner[eb] and flat(pa - pb).Magnitude <= 2 then
								local first = if ea == 2 then a else reversed(a) -- its corner end last
								local second = if eb == 1 then b else reversed(b) -- its corner end first
								local points = table.clone(first.points)
								for k = 2, #second.points do
									table.insert(points, second.points[k])
								end
								pieces[i] = {
									width = math.min(a.width, b.width), -- the narrower street's lanes fit both
									points = points,
									kinds = { first.kinds[1], second.kinds[2] },
									corner = { first.corner[1], second.corner[2] },
								}
								table.remove(pieces, j)
								merged = true
							end
						end
					end
				end
				if merged then
					break
				end
			end
			if merged then
				break
			end
		end
	end
	return pieces
end

local function publishSideStreets()
	local data = ctx.dataFolder
	if not data then
		return
	end
	local list = {}
	for _, piece in sideStreetPieces() do
		local fields = { string.format("%.1f", piece.width), tostring(piece.kinds[1]), tostring(piece.kinds[2]) }
		for _, p in piece.points do
			table.insert(fields, string.format("%.1f,%.2f,%.1f", p.X, p.Y, p.Z))
		end
		table.insert(list, table.concat(fields, ","))
	end
	-- The scenery streets between city blocks (DemoMapBuilder, Maps.CityFreeway), already in this
	-- format, so the same local cars drive them.
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local demo = root and root:FindFirstChild("DemoScenery")
	local city = demo and demo:GetAttribute("CitySideStreets")
	if typeof(city) == "string" and city ~= "" then
		table.insert(list, city)
	end
	data:SetAttribute("SideStreets", table.concat(list, ";"))
end

--------------------------------------------------------------------------------------------------
-- fill
--------------------------------------------------------------------------------------------------

-- Tells WorldBuilder's footprint grid what stands where, as circles (that is all it knows), so
-- the hills and anything placed later keep off. Circles stay small: `ownClash` only looks 60
-- studs past the asker's own radius.
local function rememberAll()
	if not ctx.remember then
		return
	end
	for _, parcel in state.remembered do
		local nu = math.max(1, math.ceil(parcel.hl * 2 / REMEMBER_PITCH))
		local nv = math.max(1, math.ceil(parcel.hw * 2 / REMEMBER_PITCH))
		for i = 1, nu do
			for j = 1, nv do
				local p = parcel.c + parcel.u * (-parcel.hl + parcel.hl * 2 * (i - 0.5) / nu) + parcel.v * (-parcel.hw + parcel.hw * 2 * (j - 0.5) / nv)
				ctx.remember(p.X, p.Z, REMEMBER_RADIUS)
			end
		end
	end
	for _, built in state.built do
		if built.street then
			local radius = built.hw + 4
			local count = math.max(1, math.ceil(built.hl * 2 / 16))
			for i = 0, count do
				local p = built.c + built.u * (-built.hl + built.hl * 2 * i / count)
				ctx.remember(p.X, p.Z, radius)
			end
		end
	end
end

-- Builds everything `reserve` found room for. Does nothing when there is no plan.
function WorldParcels.fill(context)
	ctx = context or ctx
	if not (state.ready and ctx and ctx.worldFolder) then
		return
	end
	local map = WorldPlan.get(Config.Demo.Layout)
	if not map then
		return
	end
	-- The river has been carried across the map since `reserve`: read where it really ended.
	readWorld()

	local streets = Instance.new("Folder")
	streets.Name = "Streets"
	streets.Parent = ctx.worldFolder
	local parcels = Instance.new("Folder")
	parcels.Name = "Parcels"
	parcels.Parent = ctx.worldFolder

	-- Each piece on its own: one that errors is reported and skipped, and the rest of the town
	-- still builds (the parcel builders are already guarded one by one in buildParcel).
	local function guarded(what: string, fn, ...)
		local ok, err = pcall(fn, ...)
		if not ok then
			state.skipped += 1
			note(what .. " failed, so it's skipped: " .. tostring(err))
		end
	end
	for _, street in state.order do
		guarded("street " .. street.def.id, buildStreet, streets, street)
	end
	local joins = 0
	for _, join in state.joins do
		local before = state.parts
		guarded("the gated join from " .. join.street.def.id, buildJoin, streets, join)
		if state.parts > before then
			joins += 1
		end
	end
	guarded("publishing the side streets", publishSideStreets)
	guarded("the one-off places", buildSpecials, parcels, map)
	-- In the plan's order: commercial rows first, so when the part budget runs short it is the
	-- houses still to come that are dropped.
	for index, frontage in state.frontages do
		if frontage.def.houses then
			guarded("the row of lots " .. frontage.def.id, walkHouses, parcels, frontage, index)
		else
			guarded("the row of lots " .. frontage.def.id, walkCommercial, parcels, frontage)
		end
	end
	for _, def in map.Buffers do
		guarded("buffer " .. def.id, buildBuffer, streets, def)
		yield()
	end
	guarded("remembering the plan", rememberAll)

	local names = {}
	for name in state.kinds do
		table.insert(names, name)
	end
	table.sort(names)
	local list = {}
	for _, name in names do
		table.insert(list, state.kinds[name] .. " " .. name)
	end
	print(string.format("[RoadRage] World plan: %d street runs, %d gated joins, parcels: %s; %d pieces skipped, %d parked cars, %d parts", state.runs, joins, if #list > 0 then table.concat(list, ", ") else "none", state.skipped, state.cars, state.parts))
	if state.parts > PLAN.MaxParts then
		note(string.format("the plan built %d parts, over Plan.MaxParts (%d)", state.parts, PLAN.MaxParts))
	end
end

return WorldParcels
