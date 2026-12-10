--[[
	DemoMapBuilder: the first time the game runs without Workspace.RoadRage.Roads, this builds the
	demo map from shared/RoadLayout (Config.Demo.Layout), so traffic works in any place.

	The City map (default): one long jammed highway that wraps around a small downtown on all four
	sides, then flies back over its own start, crosses a river on a cable bridge, runs through a
	lit tunnel, and comes back east over a second bridge onto its own start: a closed loop (the
	RoadSpec's `loop`; the road gets the Loop attribute and its last waypoints sit on its first).
	CityDeadEnd is the same road ending north of the tunnel. Exits and on-ramps tie the highway to
	the downtown streets, which have sidewalks, buildings and traffic lights. The Winding and
	Straight maps are the older single-road layouts.

	A loop needs no special geometry: the strips pair each sample with the next, so the last part
	ends at the seam (s = 0, mid-straight at ground level) where the first begins. Only distances
	measured along the road (pillars over a lower stretch, the clearance check, dashes, signs)
	know that the end of the list is next to its start.

	It writes what a hand-built map has (see README > Map setup):
	  Workspace.RoadRage.Roads.<Road>.Lane1..LaneN   waypoint folders, plus road attributes:
	      Kind (Highway / Ramp / Street), Main, Loop, Next, NextLane, Signals, Gate, Features, SpeedLimit,
	      District (ramps and streets: the RoadSpec's district, "Downtown" when it has none)
	  Workspace.RoadRage.CitySignals                  traffic-light heads (CityService runs them)
	  Workspace.RoadRage.ExitGates                    boom gates on the exits (CityService)
	A two-way street becomes two one-lane roads, <street>_N and <street>_S (or _E and _W).

	A ramp may leave or join the main road on either side (Uptown's ramps use its left shoulder): the
	gate goes where the edge that touched the main road has a barrier again, and the EXIT sign stands
	on the side the ramp leaves from, naming the ramp's district (Config.City.Districts[...].Sign).

	Every lane of a road gets a waypoint at the same centreline samples, so RoadNetwork can give the
	lanes one shared distance axis. Straight runs merge into single long parts to keep the part
	count low. Barriers, walls and sidewalks leave gaps wherever another road joins at the same
	level (ramps peeling off, streets meeting), so roads connect without hand-placed openings.

	City blocks (downtown and Uptown) are four quadrants each: a tower, a pocket park, or (one per
	block, Config.City.CarParks) a surface car park beside a tower, opening onto the street in front,
	with WorldKit's parked cars in it and its stalls marked for lot life (LotLifeController). The
	car parks roll their own Random, so the towers come out exactly as they always have.

	Set Config.Demo.BuildIfMissing = false once your own roads are set up.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local RoadLayout = require(Shared:WaitForChild("RoadLayout"))
-- For the city car parks: the plan's parked car, paint and tags, so a city car park looks like the
-- town's. WorldKit requires only shared modules, so there is no cycle.
local Kit = require(script.Parent:WaitForChild("WorldKit"))

local DemoMapBuilder = {}

local DEMO = Config.Demo
local CITY = Config.City
local LANE_WIDTH = Config.Map.LaneWidth
local ASPHALT = Color3.fromRGB(48, 48, 52)
local CONCRETE = Color3.fromRGB(170, 170, 165)
local DARK_CONCRETE = Color3.fromRGB(110, 110, 108)
local SIDEWALK = Color3.fromRGB(190, 188, 180)
local GRASS = Color3.fromRGB(86, 140, 70)
local STEEL = Color3.fromRGB(90, 90, 95)
local BRIDGE_RED = Color3.fromRGB(196, 72, 40)
local SIGN_GREEN = Color3.fromRGB(20, 110, 60)
local YELLOW_PAINT = Color3.fromRGB(240, 200, 40)
local WHITE = Color3.new(1, 1, 1)
local RAISED = 0.5 -- studs above the ground before a stretch counts as raised (gets a deck)
local PILLAR_MIN = 8 -- below this, raised road sits on a solid embankment instead of pillars
local COLLINEAR = 0.99999 -- direction dot product above which neighbouring chunks merge into one part
local MAX_PART = 2000 -- Roblox parts are at most 2048 studs long
local SAME_LEVEL = 6 -- studs: roads closer than this in height meet (junction) rather than stack
local CELL = 64 -- spatial index cell size
local DEFAULT_DISTRICT = "Downtown" -- a ramp, street or block whose RoadSpec has no district

-- A district's Config entry, or nil when Config doesn't list it (a hand-made name): callers fall
-- back to the plain City numbers, so an unknown district still builds like downtown.
local function districtConfig(name: string?)
	local districts = CITY.Districts
	return districts and districts[name or DEFAULT_DISTRICT]
end

-- The rivers of the map being built: { part, axis (unit, along the water), origin, low, high
-- (the part's ends along axis, from origin), width }. A road that crosses the same channel twice
-- (the City loop's two bridges) shares one River part. Cleared at the top of buildIfMissing.
local rivers = {}

local function part(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function decor(p: BasePart)
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
end

local function sign(target: BasePart, face: Enum.NormalId, text: string, color: Color3?): TextLabel
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = color or WHITE
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = target
	return label
end

--------------------------------------------------------------------------------------------------
-- Sampling helpers
--------------------------------------------------------------------------------------------------

local function offsetPoint(sample, lateral: number, up: number): Vector3
	return sample.position + sample.right * lateral + Vector3.yAxis * up
end

-- Interpolated centreline frame at distance s (LookVector = along the road, RightVector = right).
-- `length`: pass a loop road's length and s is taken round the ring (s - 140 before the seam is
-- near the road's end, not clamped to its start).
local function frameAt(samples, s: number, length: number?): CFrame
	if length then
		s %= length
	end
	local lo, hi = 1, #samples
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if samples[mid].s <= s then
			lo = mid
		else
			hi = mid
		end
	end
	local a, b = samples[lo], samples[hi]
	local t = if b.s > a.s then math.clamp((s - a.s) / (b.s - a.s), 0, 1) else 0
	local position = a.position:Lerp(b.position, t)
	local forward = a.forward:Lerp(b.forward, t).Unit
	return CFrame.lookAt(position, position + forward)
end

-- Segment i joins samples[i] and samples[i + 1]. Returns runs of consecutive segments that pass
-- `include`, as { first, last } segment indices.
local function runs(samples, include: ((number) -> boolean)?)
	local list = {}
	local current = nil
	for i = 1, #samples - 1 do
		if include == nil or include(i) then
			if current and current[2] == i - 1 then
				current[2] = i
			else
				current = { i, i }
				table.insert(list, current)
			end
		end
	end
	return list
end

--[[
	A strip of parts following the road at a fixed sideways offset: asphalt, barriers, walls, roofs.
	spec = { name, lateral, top (height of the strip's top above the road), width, thickness, color,
	         material, include (segment filter), decor (no collision), transparency }
	Collinear chunks merge into one part. Each part is as long as the longer of its two edges (plus
	a hair), so curves have no gaps on the outside; the overlap on the inside is the same surface.
]]
local function strip(parent: Instance, samples, spec)
	local lateral, top, width = spec.lateral or 0, spec.top or 0, spec.width
	for _, run in runs(samples, spec.include) do
		local i = run[1]
		while i <= run[2] do
			-- Grow j while the next chunk points the same way.
			local a = offsetPoint(samples[i], lateral, top)
			local j = i
			local dir = (offsetPoint(samples[i + 1], lateral, top) - a).Unit
			while j + 1 <= run[2] do
				local p1 = offsetPoint(samples[j + 1], lateral, top)
				local p2 = offsetPoint(samples[j + 2], lateral, top)
				if (p2 - p1).Unit:Dot(dir) < COLLINEAR or (p2 - a).Magnitude > MAX_PART then
					break
				end
				j += 1
			end
			local b = offsetPoint(samples[j + 1], lateral, top)
			local edgeA = (offsetPoint(samples[j + 1], lateral - width / 2, top) - offsetPoint(samples[i], lateral - width / 2, top)).Magnitude
			local edgeB = (offsetPoint(samples[j + 1], lateral + width / 2, top) - offsetPoint(samples[i], lateral + width / 2, top)).Magnitude
			local length = math.max(edgeA, edgeB, (b - a).Magnitude) + 0.3
			local centre = (a + b) / 2
			local cframe = CFrame.lookAt(centre, b) * CFrame.new(0, -spec.thickness / 2, 0)
			local p = part(parent, spec.name, Vector3.new(width, spec.thickness, length), cframe, spec.color, spec.material)
			if spec.decor then
				decor(p)
			end
			if spec.transparency then
				p.Transparency = spec.transparency
			end
			i = j + 1
		end
	end
end

local function segmentHeight(samples, i: number): number
	return (samples[i].height + samples[i + 1].height) / 2
end

local function segmentFeature(samples, i: number): string?
	-- A segment belongs to the piece its end sample came from.
	return samples[i + 1].feature
end

--------------------------------------------------------------------------------------------------
-- Where roads meet: a spatial index of every road's centreline segments
--------------------------------------------------------------------------------------------------

local function cellKey(x: number, z: number): string
	return math.floor(x / CELL) .. ":" .. math.floor(z / CELL)
end

local function buildIndex(builts)
	local cells = {}
	for _, built in builts do
		local pad = built.outerHalf + 10
		local samples = built.samples
		for i = 1, #samples - 1 do
			local a, b = samples[i].position, samples[i + 1].position
			local x0, x1 = math.min(a.X, b.X) - pad, math.max(a.X, b.X) + pad
			local z0, z1 = math.min(a.Z, b.Z) - pad, math.max(a.Z, b.Z) + pad
			for cx = math.floor(x0 / CELL), math.floor(x1 / CELL) do
				for cz = math.floor(z0 / CELL), math.floor(z1 / CELL) do
					local key = cx .. ":" .. cz
					local list = cells[key]
					if not list then
						list = {}
						cells[key] = list
					end
					table.insert(list, { built = built, i = i })
				end
			end
		end
	end
	return cells
end

-- Horizontal distance from a point to segment a-b, and how far along it (0..1) the closest point is.
local function flatDistance(point: Vector3, a: Vector3, b: Vector3): (number, number)
	local abx, abz = b.X - a.X, b.Z - a.Z
	local apx, apz = point.X - a.X, point.Z - a.Z
	local lenSq = abx * abx + abz * abz
	local t = if lenSq > 0 then math.clamp((apx * abx + apz * abz) / lenSq, 0, 1) else 0
	local dx, dz = apx - abx * t, apz - abz * t
	return math.sqrt(dx * dx + dz * dz), t
end

-- Is `point` on another road's asphalt (widened by `extra`) at about the same height?
local function onOtherRoad(cells, self, point: Vector3, extra: number): boolean
	for _, entry in cells[cellKey(point.X, point.Z)] or {} do
		local other = entry.built
		if other ~= self then
			local a, b = other.samples[entry.i].position, other.samples[entry.i + 1].position
			local d, t = flatDistance(point, a, b)
			if d < other.asphaltHalf + extra and math.abs(point.Y - (a.Y + (b.Y - a.Y) * t)) < SAME_LEVEL then
				return true
			end
		end
	end
	return false
end

-- Is any road (at any height, sidewalks included) within `extra` studs of this ground point?
local function nearAnyRoad(cells, point: Vector3, extra: number): boolean
	for _, entry in cells[cellKey(point.X, point.Z)] or {} do
		local other = entry.built
		local d = flatDistance(point, other.samples[entry.i].position, other.samples[entry.i + 1].position)
		if d < other.outerHalf + extra then
			return true
		end
	end
	return false
end

-- Is there a lower stretch of road (this one further along, or another) under this point? Keeps
-- pillars out of underpasses and streets.
local function overLowerRoad(cells, self, point: Vector3, fromS: number, height: number): boolean
	for _, entry in cells[cellKey(point.X, point.Z)] or {} do
		local other = entry.built
		local sample = other.samples[entry.i]
		local ds = math.abs(sample.s - fromS)
		if self.loop then
			ds = math.min(ds, self.length - ds) -- the stretch just past the seam is this same stretch
		end
		if (other ~= self or ds > 80) and sample.height < height - 10 then
			local d = flatDistance(point, sample.position, other.samples[entry.i + 1].position)
			if d < other.outerHalf + 6 then
				return true
			end
		end
	end
	return false
end

-- One flag per sample: does this side's edge (lateral studs from the centre) run into another
-- road at the same level? Barriers, walls and sidewalks leave a gap there.
local function edgeBlocked(cells, built, lateral: number, extra: number): { boolean }
	local blocked = {}
	for i, sample in built.samples do
		blocked[i] = onOtherRoad(cells, built, offsetPoint(sample, lateral, 0), extra)
	end
	return blocked
end

local function openWhere(blocked: { boolean }, also: ((number) -> boolean)?)
	return function(i: number): boolean
		if blocked[i] or blocked[i + 1] then
			return false
		end
		return also == nil or also(i)
	end
end

--------------------------------------------------------------------------------------------------
-- Highway scenery: supports, tunnel, bridge
--------------------------------------------------------------------------------------------------

local function buildSupports(parent: Instance, cells, built, groundY: number)
	local samples = built.samples
	local roadWidth = built.asphaltHalf * 2
	-- Concrete deck under any raised road.
	strip(parent, samples, {
		name = "Deck",
		top = -1,
		width = roadWidth + 2,
		thickness = 3,
		color = DARK_CONCRETE,
		material = Enum.Material.Concrete,
		include = function(i)
			return segmentHeight(samples, i) > RAISED
		end,
	})
	-- Low stretches (ramp ends) sit on a solid embankment.
	for i = 1, #samples - 1 do
		local h = segmentHeight(samples, i)
		if h > RAISED and h < PILLAR_MIN then
			local a, b = samples[i].position, samples[i + 1].position
			local centre = (a + b) / 2
			local thickness = h + 2
			local cframe = CFrame.lookAt(centre, b) * CFrame.new(0, -4 - thickness / 2 + 1, 0)
			part(parent, "Embankment", Vector3.new(roadWidth, thickness, (b - a).Magnitude + 0.3), cframe, CONCRETE, Enum.Material.Concrete)
		end
	end
	-- Pillar pairs under high stretches (the bridge has its own towers).
	local nextS = 0
	for _, sample in samples do
		if sample.height >= PILLAR_MIN and sample.s >= nextS and sample.feature ~= "bridge" then
			nextS = sample.s + DEMO.PillarSpacing
			for _, side in { -1, 1 } do
				local top = offsetPoint(sample, side * (built.asphaltHalf - 6), -4)
				if not overLowerRoad(cells, built, top, sample.s, sample.height) then
					local height = top.Y - groundY + 2
					part(parent, "Pillar", Vector3.new(5, height, 5), CFrame.new(top.X, top.Y - height / 2, top.Z), CONCRETE, Enum.Material.Concrete)
				end
			end
		end
	end
end

local function buildTunnel(parent: Instance, samples, roadWidth: number)
	local th = DEMO.TunnelHeight
	local function inTunnel(i)
		return segmentFeature(samples, i) == "tunnel"
	end
	for _, side in { -1, 1 } do
		strip(parent, samples, {
			name = "TunnelWall",
			lateral = side * (roadWidth / 2 + 1.5),
			top = th,
			width = 3,
			thickness = th + 1,
			color = DARK_CONCRETE,
			material = Enum.Material.Concrete,
			include = inTunnel,
		})
	end
	strip(parent, samples, { name = "TunnelRoof", top = th + 3, width = roadWidth + 6, thickness = 3, color = DARK_CONCRETE, material = Enum.Material.Concrete, include = inTunnel })
	strip(parent, samples, { name = "Hill", top = th + 19, width = roadWidth + 130, thickness = 16, color = GRASS, material = Enum.Material.Grass, include = inTunnel })
	strip(parent, samples, { name = "HillTop", top = th + 33, width = roadWidth + 50, thickness = 14, color = Color3.fromRGB(110, 105, 95), material = Enum.Material.Slate, include = inTunnel })

	-- Ceiling lights, and a portal (with a sign) at each end.
	for _, run in runs(samples, inTunnel) do
		local fromS, toS = samples[run[1]].s, samples[run[2] + 1].s
		for s = fromS + 10, toS - 10, 30 do
			local cframe = frameAt(samples, s) * CFrame.new(0, th - 0.3, 0)
			local lamp = part(parent, "TunnelLight", Vector3.new(2, 0.4, 8), cframe, Color3.fromRGB(255, 220, 160), Enum.Material.Neon)
			decor(lamp)
			local light = Instance.new("PointLight")
			light.Range = 30
			light.Brightness = 1.6
			light.Color = Color3.fromRGB(255, 214, 160)
			light.Parent = lamp
		end
		for _, ending in { { s = fromS, label = "🚇 TUNNEL" }, { s = toS, label = nil } } do
			local cframe = frameAt(samples, ending.s)
			local sideWidth = 65
			for _, side in { -1, 1 } do
				local x = side * (roadWidth / 2 + 3 + sideWidth / 2)
				part(parent, "Portal", Vector3.new(sideWidth, th + 30, 4), cframe * CFrame.new(x, (th + 30) / 2 - 1, 0), CONCRETE, Enum.Material.Concrete)
			end
			local lintel = part(parent, "PortalTop", Vector3.new(roadWidth + 6, 28, 4), cframe * CFrame.new(0, th + 14, 0), CONCRETE, Enum.Material.Concrete)
			if ending.label then
				sign(lintel, Enum.NormalId.Back, ending.label)
			end
		end
	end
end

local function buildBridge(parent: Instance, samples, roadWidth: number, groundY: number)
	local function onBridge(i)
		return segmentFeature(samples, i) == "bridge"
	end
	for _, run in runs(samples, onBridge) do
		local fromS, toS = samples[run[1]].s, samples[run[2] + 1].s
		local towerHeight = 44
		local towerS = { fromS + 25, toS - 25 }
		local tops = { [-1] = {}, [1] = {} }
		for k, s in towerS do
			local cframe = frameAt(samples, s)
			for _, side in { -1, 1 } do
				local base = cframe * CFrame.new(side * (roadWidth / 2 + 5), 0, 0)
				local bottomY = groundY - 2
				local height = base.Position.Y + towerHeight - bottomY
				part(parent, "Tower", Vector3.new(5, height, 5), CFrame.new(base.Position.X, bottomY + height / 2, base.Position.Z), BRIDGE_RED, Enum.Material.Metal)
				tops[side][k] = base.Position + Vector3.new(0, towerHeight, 0)
			end
			local beam = part(parent, "TowerBeam", Vector3.new(roadWidth + 13, 4, 4), cframe * CFrame.new(0, towerHeight - 2, 0), BRIDGE_RED, Enum.Material.Metal)
			decor(beam)
		end
		-- Main cables sag between the towers, with hangers down to the deck edge.
		for _, side in { -1, 1 } do
			local a, b = tops[side][1], tops[side][2]
			local sag = towerHeight - 7
			local function cablePoint(t: number): Vector3
				return a:Lerp(b, t) - Vector3.new(0, sag * 4 * t * (1 - t), 0)
			end
			local pieces = 16
			for k = 0, pieces - 1 do
				local p1, p2 = cablePoint(k / pieces), cablePoint((k + 1) / pieces)
				local cable = part(parent, "Cable", Vector3.new(0.8, 0.8, (p2 - p1).Magnitude + 0.4), CFrame.lookAt((p1 + p2) / 2, p2), BRIDGE_RED, Enum.Material.Metal)
				decor(cable)
			end
			local span = towerS[2] - towerS[1]
			for d = 16, span - 16, 16 do
				local t = d / span
				local top = cablePoint(t)
				local deckY = frameAt(samples, towerS[1] + d).Position.Y + 3
				if top.Y - deckY > 1 then
					local hanger = part(parent, "Hanger", Vector3.new(0.4, top.Y - deckY, 0.4), CFrame.new(top.X, (top.Y + deckY) / 2, top.Z), STEEL, Enum.Material.Metal)
					decor(hanger)
				end
			end
		end
		-- The river runs across under the middle of the bridge.
		if DEMO.BuildGround then
			local mid = frameAt(samples, (fromS + toS) / 2)
			local across = Vector3.new(mid.RightVector.X, 0, mid.RightVector.Z).Unit
			local centre = Vector3.new(mid.Position.X, groundY - 0.3, mid.Position.Z)
			-- A second bridge over the same channel grows the river that is already there: two
			-- overlapping sheets of water flicker, and WorldBuilder.extendRiver (and the boats)
			-- follow the one part named River.
			local joined = false
			for _, river in rivers do
				local offset = centre - river.origin
				local along = offset:Dot(river.axis)
				local sideways = (offset - river.axis * along).Magnitude
				if math.abs(river.axis:Dot(across)) > 0.95 and sideways < river.width / 2 then
					local low, high = math.min(river.low, along - 500), math.max(river.high, along + 500)
					if high - low <= MAX_PART then
						river.low, river.high = low, high
						river.part.Size = Vector3.new(high - low, 1, river.width)
						river.part.CFrame = CFrame.fromMatrix(river.origin + river.axis * ((low + high) / 2), river.axis, Vector3.yAxis)
						joined = true
						break
					end
				end
			end
			if not joined then
				local width = math.min(160, toS - fromS - 80)
				local riverCFrame = CFrame.fromMatrix(centre, across, Vector3.yAxis)
				local water = part(parent, "River", Vector3.new(1000, 1, width), riverCFrame, Color3.fromRGB(45, 120, 185), Enum.Material.Glass)
				water.Transparency = 0.15
				water.Reflectance = 0.2
				water.CanCollide = false
				table.insert(rivers, { part = water, axis = across, origin = centre, low = -500, high = 500, width = width })
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Roads by kind
--------------------------------------------------------------------------------------------------

-- Concrete barrier + invisible wall along both sides, with gaps where another road joins.
local function barriers(parent: Instance, cells, built, also: ((number) -> boolean)?)
	local blockedBySide = {}
	for _, side in { -1, 1 } do
		local lateral = side * (built.asphaltHalf + 1)
		local blocked = edgeBlocked(cells, built, lateral, 1.5)
		blockedBySide[side] = blocked
		strip(parent, built.samples, {
			name = "Barrier",
			lateral = lateral,
			top = 3,
			width = 2,
			thickness = 3,
			color = CONCRETE,
			material = Enum.Material.Concrete,
			include = openWhere(blocked),
		})
		strip(parent, built.samples, {
			name = "InvisibleWall",
			lateral = lateral,
			top = DEMO.WallHeight,
			width = 2,
			thickness = DEMO.WallHeight - 3,
			color = WHITE,
			transparency = 1,
			include = openWhere(blocked, also),
		})
	end
	return blockedBySide
end

local function edgeLines(parent: Instance, cells, built)
	for _, side in { -1, 1 } do
		local lateral = side * built.lanesWidth / 2
		strip(parent, built.samples, {
			name = "EdgeLine",
			lateral = lateral,
			top = 0.05,
			width = 0.6,
			thickness = 0.1,
			color = if side < 0 then YELLOW_PAINT else WHITE,
			decor = true,
			include = openWhere(edgeBlocked(cells, built, lateral, -0.5)),
		})
	end
end

local function buildHighway(parent: Instance, cells, built, groundY: number)
	local samples = built.samples
	strip(parent, samples, { name = "Asphalt", width = built.asphaltHalf * 2, thickness = 1, color = ASPHALT, material = Enum.Material.Asphalt })
	barriers(parent, cells, built, function(i)
		return segmentFeature(samples, i) ~= "tunnel" -- the tunnel walls do that job
	end)
	edgeLines(parent, cells, built)
	-- Dashed lane dividers.
	local length = samples[#samples].s
	for i = 1, built.lanes - 1 do
		local x = -built.lanesWidth / 2 + i * LANE_WIDTH
		if built.loop then
			-- A whole number of dashes round the ring, so the pattern has no odd gap at the seam.
			local count = math.floor(length / 40)
			for k = 0, count - 1 do
				local s = (k + 0.5) * length / count
				local dash = part(parent, "Dash", Vector3.new(0.5, 0.1, 12), frameAt(samples, s) * CFrame.new(x, 0.03, 0), WHITE)
				decor(dash)
			end
		else
			for s = 10, length - 10, 40 do
				local dash = part(parent, "Dash", Vector3.new(0.5, 0.1, 12), frameAt(samples, s) * CFrame.new(x, 0.03, 0), WHITE)
				decor(dash)
			end
		end
	end
	buildSupports(parent, cells, built, groundY)
	buildTunnel(parent, samples, built.asphaltHalf * 2)
	buildBridge(parent, samples, built.asphaltHalf * 2, groundY)
end

-- Returns where an exit's gate goes: just past the point where the ramp has left the highway
-- (the edge that ran along it has a barrier again), so nobody can drive around it; and that edge's
-- side (-1 left, 1 right). A ramp on the highway's right shoulder touches it with its left edge, one
-- on the left shoulder with its right edge, so the side is whichever edge ran into another road for
-- more of the ramp's first 70% (the end may be an intersection on either side). A tie keeps the
-- left edge, which is what every ramp used before ramps could be on the left.
local function buildRamp(parent: Instance, cells, built): (number, number)
	local samples = built.samples
	strip(parent, samples, { name = "Asphalt", width = built.asphaltHalf * 2, thickness = 1, color = ASPHALT, material = Enum.Material.Asphalt })
	local blocked = barriers(parent, cells, built)
	edgeLines(parent, cells, built)
	local length = samples[#samples].s
	-- Dashed lane dividers on a multi-lane ramp, spaced like the loop's.
	for i = 1, built.lanes - 1 do
		local x = -built.lanesWidth / 2 + i * LANE_WIDTH
		for s = 10, length - 10, 40 do
			local dash = part(parent, "Dash", Vector3.new(0.5, 0.1, 12), frameAt(samples, s) * CFrame.new(x, 0.03, 0), WHITE)
			decor(dash)
		end
	end
	local lastJoined = { [-1] = 0, [1] = 0 }
	local count = { [-1] = 0, [1] = 0 }
	for i, sample in samples do
		if sample.s > length * 0.7 then
			break
		end
		for _, side in { -1, 1 } do
			if blocked[side][i] then
				lastJoined[side] = sample.s
				count[side] += 1
			end
		end
	end
	local side = if count[1] > count[-1] then 1 else -1
	-- The gate goes past the end of the run of contact that starts at the ramp's start, wherever
	-- that ends: a short ramp (Uptown Exit E, 300 studs) can still be beside the highway past 70% of
	-- its length. Two clear samples in a row end the run, so one odd sample doesn't. The 70% window
	-- above only picks the side (the far end may meet an intersection on either side).
	local joined, seen, clear = 0, false, 0
	for i, sample in samples do
		if blocked[side][i] then
			joined, seen, clear = sample.s, true, 0
		elseif seen then
			clear += 1
			if clear >= 2 then
				break
			end
		end
	end
	if not seen then
		joined = lastJoined[side]
	end
	return math.clamp(joined + 14, 20, math.max(20, length - 45)), side
end

-- A concrete barrier and its invisible wall in a straight line from a to b (the joins between
-- barrier runs that strip() can't make: nose walls, gores, ramps meeting end to end).
local function wallBetween(parent: Instance, a: Vector3, b: Vector3)
	local flat = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	if flat.Magnitude <= 1 then
		return
	end
	local length = flat.Magnitude + 2
	local middle = (a + b) / 2
	local facing = CFrame.lookAt(middle, middle + flat)
	part(parent, "Barrier", Vector3.new(2, 3, length), facing * CFrame.new(0, 1.5, 0), CONCRETE, Enum.Material.Concrete)
	local wall = part(parent, "InvisibleWall", Vector3.new(2, DEMO.WallHeight - 3, length), facing * CFrame.new(0, 3 + (DEMO.WallHeight - 3) / 2, 0), WHITE)
	wall.Transparency = 1
end

-- Is `point` on this one road's asphalt (widened by `extra`) at about the same height?
local function onRoad(cells, road, point: Vector3, extra: number): boolean
	for _, entry in cells[cellKey(point.X, point.Z)] or {} do
		if entry.built == road then
			local a, b = road.samples[entry.i].position, road.samples[entry.i + 1].position
			local d, t = flatDistance(point, a, b)
			if d < road.asphaltHalf + extra and math.abs(point.Y - (a.Y + (b.Y - a.Y) * t)) < SAME_LEVEL then
				return true
			end
		end
	end
	return false
end

-- Where a ramp's edge stops running along the highway (an exit peeling off, or an on-ramp
-- arriving), its barrier and the highway's each stop at their last clear sample. Along a shallow
-- divergence those ends sit up to a sample apart lengthwise, and a wide ramp (Uptown's four-lane
-- links) leaves a car-sized hole there, upstream of any gate. A short wall closes the gore.
local function goreWalls(parent: Instance, cells, builts, ramp)
	local samples = ramp.samples
	for _, side in { -1, 1 } do
		local lateral = side * (ramp.asphaltHalf + 1)
		local blocked = edgeBlocked(cells, ramp, lateral, 1.5) -- as barriers() has it
		for k = 1, #samples - 1 do
			if blocked[k] ~= blocked[k + 1] then
				local inside = if blocked[k] then k else k + 1
				local dir = if blocked[k] then 1 else -1
				local insidePoint = offsetPoint(samples[inside], lateral, 0)
				for _, highway in builts do
					if highway.kind == "highway" and onRoad(cells, highway, insidePoint, 1.5) then
						-- Where this ramp's barrier run starts: the first two clear samples in a row.
						local j = inside + dir
						while samples[j + dir] and (blocked[j] or blocked[j + dir]) and math.abs(j - inside) < 5 do
							j += dir
						end
						if samples[j + dir] and not blocked[j] and not blocked[j + dir] then
							local a = offsetPoint(samples[j], lateral, 0)
							-- The nearest end of a highway barrier run on the side the ramp is on.
							local hs = highway.samples
							local nearest, nearestDistance = nil, math.huge
							for _, sample in hs do
								local d = Vector3.new(a.X - sample.position.X, 0, a.Z - sample.position.Z).Magnitude
								if d < nearestDistance then
									nearest, nearestDistance = sample, d
								end
							end
							local hside = if (a - nearest.position):Dot(nearest.right) >= 0 then 1 else -1
							highway.edgeCache = highway.edgeCache or {}
							local hlateral = hside * (highway.asphaltHalf + 1)
							local hb = highway.edgeCache[hside] or edgeBlocked(cells, highway, hlateral, 1.5)
							highway.edgeCache[hside] = hb
							local b, best = nil, 45
							for i = 1, #hs - 1 do
								if not hb[i] and not hb[i + 1] then
									for _, e in { if hb[i - 1] then i else nil, if hb[i + 2] then i + 1 else nil } do
										local point = offsetPoint(hs[e], hlateral, 0)
										local d = Vector3.new(point.X - a.X, 0, point.Z - a.Z).Magnitude
										if d < best and math.abs(point.Y - a.Y) < SAME_LEVEL then
											b, best = point, d
										end
									end
								end
							end
							-- Never across anyone's asphalt (the line runs through the gore between them).
							local clear = b ~= nil and best > 1.5
							if clear then
								for t = 1, 9 do
									local point = a:Lerp(b :: Vector3, t / 10)
									for _, entry in cells[cellKey(point.X, point.Z)] or {} do
										local other = entry.built
										local p1, p2 = other.samples[entry.i].position, other.samples[entry.i + 1].position
										local d, u = flatDistance(point, p1, p2)
										if d < other.asphaltHalf - 0.5 and math.abs(point.Y - (p1.Y + (p2.Y - p1.Y) * u)) < SAME_LEVEL then
											clear = false
										end
									end
								end
							end
							if clear then
								wallBetween(parent, a, b :: Vector3)
							end
						end
						break
					end
				end
			end
		end
	end
end

-- Where a ramp starts (an exit) or ends (an on-ramp) on the highway's shoulder, the highway's
-- barrier has a gap and the ramp's own barrier only starts at its edge: a nose wall joins the two,
-- so nobody can slip off the end of the ramp onto the grass and drive into downtown that way.
local function noseWalls(parent: Instance, cells, builts, ramp)
	for _, atStart in { true, false } do
		local endSample = if atStart then ramp.samples[1] else ramp.samples[#ramp.samples]
		for _, highway in builts do
			if highway.kind == "highway" then
				local nearest, nearestDistance = nil, math.huge
				for _, sample in highway.samples do
					local offset = sample.position - endSample.position
					local distance = Vector3.new(offset.X, 0, offset.Z).Magnitude
					if distance < nearestDistance and math.abs(offset.Y) < SAME_LEVEL then
						nearest, nearestDistance = sample, distance
					end
				end
				if nearest and nearestDistance < highway.asphaltHalf + ramp.asphaltHalf + 4 then
					local side = if (endSample.position - nearest.position):Dot(nearest.right) >= 0 then 1 else -1
					-- From the ramp's outer edge back to the highway's barrier line: upstream of an
					-- exit's start, downstream of an on-ramp's end, where the barrier is whole again.
					local a = offsetPoint(endSample, side * (ramp.asphaltHalf + 1), 0)
					-- (On a loop, 30 studs back from just past the seam is near the end of the list.)
					-- A wider ramp (Uptown's four-lane links) gets a longer wall at the same angle, so
					-- it tapers into the loop instead of ending square across the shoulder.
					local reach = 30 * math.max(1, ramp.asphaltHalf / (CITY.RampShoulder + LANE_WIDTH / 2))
					local frame = frameAt(highway.samples, nearest.s + (if atStart then -reach else reach), if highway.loop then highway.length else nil)
					local b = frame.Position + frame.RightVector * side * (highway.asphaltHalf + 1)
					local flat = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
					-- Two ramps can meet end to end on one shoulder (Uptown On-ramp W ends where the
					-- Uptown Fork starts): there the wall would cut across the other ramp, which has
					-- its own barriers, so leave it out.
					local acrossRamp = false
					for k = 1, 9 do
						local point = a:Lerp(b, k / 10)
						for _, entry in cells[cellKey(point.X, point.Z)] or {} do
							local other = entry.built
							if other ~= ramp and other.kind == "ramp" then
								local p1, p2 = other.samples[entry.i].position, other.samples[entry.i + 1].position
								local d, t = flatDistance(point, p1, p2)
								if d < other.asphaltHalf and math.abs(point.Y - (p1.Y + (p2.Y - p1.Y) * t)) < SAME_LEVEL then
									acrossRamp = true
								end
							end
						end
					end
					if flat.Magnitude > 1 and not acrossRamp then
						wallBetween(parent, a, b)
					elseif acrossRamp and not atStart then
						-- Neither road has an outer barrier where they meet (each one's edge lies on the
						-- other's asphalt there): join them along that outer edge, the one away from the
						-- highway, from this ramp's barrier 24 studs before its end to the next one's
						-- 24 studs after its start.
						for _, other in builts do
							local start = other.samples[1]
							if other ~= ramp and other.kind == "ramp" and (start.position - endSample.position).Magnitude < 2 then
								local away = endSample.position - nearest.position
								local outer = if endSample.right:Dot(away) >= 0 then 1 else -1
								local otherOuter = if start.right:Dot(away) >= 0 then 1 else -1
								local length = ramp.samples[#ramp.samples].s
								local from = frameAt(ramp.samples, math.max(0, length - 24))
								local to = frameAt(other.samples, math.min(24, other.samples[#other.samples].s))
								wallBetween(
									parent,
									from.Position + from.RightVector * outer * (ramp.asphaltHalf + 1),
									to.Position + to.RightVector * otherOuter * (other.asphaltHalf + 1)
								)
							end
						end
					end
				end
			end
		end
	end
end

--[[
	A city street is as closed as the loop (Config.City.StreetRails, Landon 2026-12-05: "the player
	should feel trapped in traffic at all times"): a steel railing along both kerbs and a concrete
	median down the middle, each with an invisible wall up to Demo.WallHeight, open only where
	another street or a ramp meets this one. So a car can't mount the sidewalk, cut through a car
	park or a plaza, or pull into the oncoming lane to pass the queue: it goes with the traffic, and
	turns only at a crossing. A street end that meets no other road (the edge of a city) is walled
	across too.

	All of it is in the garage collision group (Kit.garageGroup): solid to players, nothing to NPC
	cars, so a car leaving a parking garage over the kerb, or rounding a corner past a median's end,
	is never snagged by it.
]]
local function railPart(p: BasePart, group: string, visible: boolean)
	if visible then
		decor(p)
	else
		p.Transparency = 1
		p.CanQuery = false
		p.CanTouch = false
	end
	p.CollisionGroup = group
end

local function streetRails(parent: Instance, cells, built)
	local samples = built.samples
	local half = built.asphaltHalf
	local group = Kit.garageGroup()
	local folder = parent:FindFirstChild("CityRails")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "CityRails"
		folder.Parent = parent
	end
	local holder = Instance.new("Folder")
	holder.Name = built.name or "Street"
	local wallHeight = DEMO.WallHeight
	local function addStrip(spec, visible: boolean)
		local scratch = Instance.new("Folder")
		strip(scratch, samples, spec)
		for _, child in scratch:GetChildren() do
			railPart(child :: BasePart, group, visible)
			child.Parent = holder
		end
		scratch:Destroy()
	end
	local function posts(include, lateral: number)
		for _, run in runs(samples, include) do
			local from, to = samples[run[1]].s, samples[run[2] + 1].s
			for s = from + 1, to - 1, CITY.RailPostSpacing do
				local p = part(holder, "RailPost", Vector3.new(0.35, 3.4, 0.35), frameAt(samples, s) * CFrame.new(lateral, 1.7, 0), STEEL, Enum.Material.Metal)
				railPart(p, group, true)
			end
		end
	end
	-- Kerb railings (open where the sidewalk is: the same gaps, give or take a stud, so the rails of
	-- two crossing streets nearly meet at the corner and leave no hole a car fits through).
	for _, side in { -1, 1 } do
		local lateral = side * (half + 0.6)
		local open = openWhere(edgeBlocked(cells, built, lateral, 1))
		for _, top in { 3.2, 1.9 } do
			addStrip({ name = "Railing", lateral = lateral, top = top, width = 0.35, thickness = 0.35, color = STEEL, material = Enum.Material.Metal, include = open }, true)
		end
		posts(open, lateral)
		addStrip({ name = "InvisibleWall", lateral = lateral, top = wallHeight, width = 1, thickness = wallHeight, color = WHITE, include = open }, false)
	end
	-- Median: open across a crossing, with room for the cars turning there.
	local medianOpen = openWhere(edgeBlocked(cells, built, 0, CITY.MedianGap))
	addStrip({ name = "Median", lateral = 0, top = 1.1, width = 1.4, thickness = 1.3, color = CONCRETE, material = Enum.Material.Concrete, include = medianOpen }, true)
	addStrip({ name = "InvisibleWall", lateral = 0, top = wallHeight, width = 1.4, thickness = wallHeight, color = WHITE, include = medianOpen }, false)
	-- A dead end (nothing ahead past the asphalt) is walled across.
	for _, at in { { samples[1], -1 }, { samples[#samples], 1 } } do
		local sample, dir = at[1], at[2]
		local ahead = sample.position + sample.forward * dir * (half + 2)
		if not onOtherRoad(cells, built, ahead, 0) then
			local edge = sample.position + sample.forward * dir * (half + 0.5)
			local a, b = edge - sample.right * (half + 1), edge + sample.right * (half + 1)
			local flat = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
			local middle = (a + b) / 2
			local facing = CFrame.lookAt(middle, middle + flat)
			local rail = part(holder, "Railing", Vector3.new(0.35, 0.35, flat.Magnitude), facing * CFrame.new(0, 3.2, 0), STEEL, Enum.Material.Metal)
			railPart(rail, group, true)
			local wall = part(holder, "InvisibleWall", Vector3.new(1, wallHeight, flat.Magnitude), facing * CFrame.new(0, wallHeight / 2, 0), WHITE)
			railPart(wall, group, false)
		end
	end
	holder.Parent = folder
end

local function buildStreet(parent: Instance, cells, built)
	local samples = built.samples
	local half = built.asphaltHalf
	strip(parent, samples, { name = "Asphalt", width = half * 2, thickness = 1, color = ASPHALT, material = Enum.Material.Asphalt })
	-- Square pads at both ends fill the outside corner where two streets end at the same corner.
	for _, sample in { samples[1], samples[#samples] } do
		part(parent, "Asphalt", Vector3.new(half * 2, 1, half * 2), CFrame.lookAt(sample.position, sample.position + sample.forward) * CFrame.new(0, -0.5, 0), ASPHALT, Enum.Material.Asphalt)
	end
	-- Raised sidewalks, open wherever another street or a ramp meets this one.
	for _, side in { -1, 1 } do
		local lateral = side * (half + CITY.SidewalkWidth / 2)
		strip(parent, samples, {
			name = "Sidewalk",
			lateral = lateral,
			top = 0.6,
			width = CITY.SidewalkWidth,
			thickness = 1.6,
			color = SIDEWALK,
			material = Enum.Material.Concrete,
			include = openWhere(edgeBlocked(cells, built, lateral, CITY.SidewalkWidth / 2)),
		})
	end
	-- Double yellow centre line, broken across intersections.
	local centreOpen = openWhere(edgeBlocked(cells, built, 0, 1))
	for _, offset in { -0.4, 0.4 } do
		strip(parent, samples, { name = "CentreLine", lateral = offset, top = 0.05, width = 0.3, thickness = 0.1, color = YELLOW_PAINT, decor = true, include = centreOpen })
	end
	if CITY.StreetRails then
		streetRails(parent, cells, built)
	end
end

--------------------------------------------------------------------------------------------------
-- Downtown: intersections, traffic lights, gates, buildings
--------------------------------------------------------------------------------------------------

-- 2D intersections between two roads' centrelines: { { sa, sb } } (distances along each).
local function crossings(a, b)
	local found = {}
	local sa, sb = a.samples, b.samples
	for i = 1, #sa - 1 do
		local p, p2 = sa[i].position, sa[i + 1].position
		local rx, rz = p2.X - p.X, p2.Z - p.Z
		for j = 1, #sb - 1 do
			local q, q2 = sb[j].position, sb[j + 1].position
			local qx, qz = q2.X - q.X, q2.Z - q.Z
			local denom = rx * qz - rz * qx
			if math.abs(denom) > 1e-6 then
				local wx, wz = q.X - p.X, q.Z - p.Z
				local t = (wx * qz - wz * qx) / denom
				local u = (wx * rz - wz * rx) / denom
				if t >= -1e-4 and t <= 1 + 1e-4 and u >= -1e-4 and u <= 1 + 1e-4 then
					local s1 = sa[i].s + (sa[i + 1].s - sa[i].s) * t
					local s2 = sb[j].s + (sb[j + 1].s - sb[j].s) * u
					local duplicate = false
					for _, f in found do
						if math.abs(f[1] - s1) < 1 then
							duplicate = true
						end
					end
					if not duplicate then
						table.insert(found, { s1, s2 })
					end
				end
			end
		end
	end
	return found
end

local function compass(v: Vector3): string
	if math.abs(v.X) > math.abs(v.Z) then
		return if v.X > 0 then "E" else "W"
	end
	return if v.Z < 0 then "N" else "S"
end

local OPPOSITE = { N = "S", S = "N", E = "W", W = "E" }

-- A traffic light head on a pole, on the right of the approaching lane, facing the drivers.
-- CityService finds it by the SignalGroup attribute and lights Red / Amber / Green.
local function signalHead(folder: Instance, stopPoint: Vector3, travel: Vector3, right: Vector3, sideOffset: number, group: string)
	local model = Instance.new("Model")
	model.Name = "Signal"
	model:SetAttribute("SignalGroup", group)
	local base = stopPoint + right * sideOffset
	part(model, "Pole", Vector3.new(0.8, 16, 0.8), CFrame.new(base + Vector3.new(0, 8, 0)), STEEL, Enum.Material.Metal)
	local headPosition = base + Vector3.new(0, 14, 0) - right * 2.2
	local head = CFrame.lookAt(headPosition, headPosition - travel) -- LookVector faces the drivers
	part(model, "Arm", Vector3.new(0.5, 0.5, 2.6), CFrame.lookAt(base + Vector3.new(0, 15.6, 0) - right * 1.1, base + Vector3.new(0, 15.6, 0) - right * 3), STEEL, Enum.Material.Metal)
	part(model, "Housing", Vector3.new(2, 5.8, 1.4), head, Color3.fromRGB(25, 25, 28))
	for i, name in { "Red", "Amber", "Green" } do
		local lamp = part(model, name, Vector3.new(1.4, 1.4, 0.3), head * CFrame.new(0, 3.6 - i * 1.8, -0.75), Color3.fromRGB(40, 40, 40))
		decor(lamp)
	end
	for _, p in model:GetChildren() do
		if p:IsA("BasePart") and p.Name ~= "Pole" then
			decor(p)
		end
	end
	model.Parent = folder
end

local function stopLine(parent: Instance, point: Vector3, travel: Vector3)
	local line = part(parent, "StopLine", Vector3.new(LANE_WIDTH - 2, 0.1, 1.2), CFrame.lookAt(point + Vector3.new(0, 0.05, 0), point + Vector3.new(0, 0.05, 0) + travel), WHITE)
	decor(line)
end

-- Boom gate across an exit ramp. CityService swings the arm up when the exit opens. The arm is only
-- the picture: an invisible Block across the whole ramp is what stops cars (a car's only collider
-- can be a low, flat chassis that would slide right under an arm).
-- `outer` is the side away from the highway (1 = right, for a ramp on its right shoulder), where the
-- post and board stand.
local function buildGate(folder: Instance, built, gateS: number, outer: number)
	local frame = frameAt(built.samples, gateS)
	local half = built.asphaltHalf
	local model = Instance.new("Model")
	model.Name = built.name .. " Gate"
	model:SetAttribute("Road", built.name)
	part(model, "Post", Vector3.new(1.6, 4.6, 1.6), frame * CFrame.new(outer * (half + 2), 2.3, 0), WHITE, Enum.Material.Metal)
	local armLength = half * 2 + 3
	local arm = part(model, "Arm", Vector3.new(armLength, 0.8, 0.8), frame * CFrame.new(outer * (half + 2 - armLength / 2), 3.4, 0), Color3.fromRGB(220, 40, 40))
	decor(arm)
	local block = part(model, "Block", Vector3.new(half * 2 + 2, 8, 1), frame * CFrame.new(0, 4, 0), WHITE)
	block.Transparency = 1
	block.CanQuery = false
	block.CanTouch = false
	local board = part(model, "Board", Vector3.new(7, 3, 0.4), frame * CFrame.new(outer * (half + 2), 7, 0), Color3.fromRGB(150, 25, 25))
	decor(board)
	sign(board, Enum.NormalId.Back, "⛔ CLOSED")
	model.Parent = folder
end

-- A green exit sign beside the highway, ahead of where the exit peels off, on `side` (1 = right,
-- -1 = left: the side the exit leaves from). `s` is where it would like to stand; if another road
-- is there (Uptown On-ramp W comes in on the same shoulder just before the Uptown Fork), it moves
-- further back, or a little closer, to the first clear spot. On raised road the posts reach down to
-- the ground instead of hanging in the air.
-- `eitherSide`: when no spot on `side` is clear, try the other side of the road before falling back
-- (a city's ring, whose right shoulder can be taken by an on-ramp merging where its exit is signed).
local function exitSign(parent: Instance, cells, highway, s: number, side: number, text: string, groundY: number, eitherSide: boolean?)
	local x = side * (highway.asphaltHalf + 6)
	local frame
	local found = false
	for _, trySide in (if eitherSide then { side, -side } else { side }) do
		local tryX = trySide * (highway.asphaltHalf + 6)
		for _, shift in { 0, -40, 40, -80, -120, -160 } do
			-- An open road keeps the sign off its very start; on a loop "before s = 0" is the end of the lap.
			local at = if highway.loop then (s + shift) % highway.length else math.max(20, s + shift)
			local candidate = frameAt(highway.samples, at)
			local clear = true
			for _, dx in { -5, 0, 5 } do
				local point = candidate * CFrame.new(tryX + dx, 0, 0)
				if onOtherRoad(cells, highway, point.Position, 3) then
					clear = false
				end
			end
			frame = frame or candidate -- nowhere clear: where it always stood
			if clear then
				frame, x, found = candidate, tryX, true
				break
			end
		end
		if found then
			break
		end
	end
	local raised = math.max(0, frame.Position.Y - groundY)
	local postHeight = 14 + raised
	part(parent, "SignPost", Vector3.new(1, postHeight, 1), frame * CFrame.new(x - 5, 14 - postHeight / 2, 0), STEEL, Enum.Material.Metal)
	part(parent, "SignPost", Vector3.new(1, postHeight, 1), frame * CFrame.new(x + 5, 14 - postHeight / 2, 0), STEEL, Enum.Material.Metal)
	local board = part(parent, "ExitSign", Vector3.new(14, 5, 0.6), frame * CFrame.new(x, 13, 0), SIGN_GREEN)
	board.CanCollide = false
	sign(board, Enum.NormalId.Back, text)
end

local BUILDING_COLORS = {
	Color3.fromRGB(196, 189, 172),
	Color3.fromRGB(150, 160, 175),
	Color3.fromRGB(170, 120, 95),
	Color3.fromRGB(95, 105, 120),
	Color3.fromRGB(215, 205, 180),
	Color3.fromRGB(120, 140, 150),
}
local BILLBOARDS = { "HONK IF YOU'RE LATE 📯", "DONUTS 🍩 NEXT EXIT", "WORK 🏢 THAT WAY", "STILL STUCK? SAME" }

-- Is a street (not the highway or a ramp) within `extra` studs of this ground point? `extra` must
-- stay under the index's 10-stud padding.
local function nearStreet(cells, point: Vector3, extra: number): boolean
	for _, entry in cells[cellKey(point.X, point.Z)] or {} do
		local other = entry.built
		if other.kind == "street" then
			local d = flatDistance(point, other.samples[entry.i].position, other.samples[entry.i + 1].position)
			if d < other.outerHalf + extra then
				return true
			end
		end
	end
	return false
end

local CAR_PARK_TOP = 0.2 -- the pad's top above the street's surface (a park is 0.6, a sidewalk 0.6)
local CAR_PARK_THICKNESS = 0.6
local CAR_PARK_INSET = 3 -- quadrant edge to the pad, as the parks and towers leave
local KERB_HEIGHT, KERB_WIDTH = 0.5, 1
local CAR_PARK_MIN_AISLE = 16 -- below this between the rows, a car park only has its back row
local CAR_PARK_GATE_OUT = 2 -- studs past the pad's front where lot life fades a leaving car out

--[[
	A surface car park on one city quadrant (Config.City.CarParks), beside a tower. `frame` is on
	the street's surface at the quadrant's centre, LookVector toward the street it opens onto;
	`across` and `deep` are the pad's size along the frame's X and Z. Two rows nose in to the kerbs
	with the aisle between them, a gap in the front kerb (and the front row) to the street, and
	parked cars at CarParks.Fill. Stall lines are paint on the pad (WorldKit.paint, no parts), the
	pad is RoadRageWet and RoadRageLot (lot life), the parked cars are WorldKit's. Only the pad is
	solid, and it is flat: the kerbs and cars are detail, like the plan's car parks. Its own Random
	`rng`, so the skyline's sequence never moves. Returns the number of parts it made.
]]
local function buildCarPark(parent: Instance, cells, frame: CFrame, across: number, deep: number, rng: Random): number
	local PLAN = Config.World.Plan
	local cfg = CITY.CarParks
	local stallW, stallD = PLAN.StallWidth, PLAN.StallDepth
	local gap = cfg.EntranceWidth
	local model = Instance.new("Model")
	model.Name = "CarPark"

	local pad = part(model, "LotAsphalt", Vector3.new(across, CAR_PARK_THICKNESS, deep), frame * CFrame.new(0, CAR_PARK_TOP - CAR_PARK_THICKNESS / 2, 0), ASPHALT, Enum.Material.Asphalt)
	pad.CastShadow = false
	CollectionService:AddTag(pad, Kit.Tags.Wet)

	-- Kerbs round the edge, open in the middle of the front for the way in.
	local function kerb(sx: number, sz: number, x: number, z: number)
		if sx > 0.5 and sz > 0.5 then
			decor(part(model, "Kerb", Vector3.new(sx, KERB_HEIGHT, sz), frame * CFrame.new(x, CAR_PARK_TOP + KERB_HEIGHT / 2, z), SIDEWALK, Enum.Material.Concrete))
		end
	end
	kerb(across, KERB_WIDTH, 0, deep / 2 - KERB_WIDTH / 2)
	for _, side in { -1, 1 } do
		-- Between the back and front kerbs, so no two kerb tops overlap and flicker.
		kerb(KERB_WIDTH, deep - 2 * KERB_WIDTH, side * (across / 2 - KERB_WIDTH / 2), 0)
		local piece = across / 2 - gap / 2 - KERB_WIDTH
		kerb(piece, KERB_WIDTH, side * (gap / 2 + piece / 2), -deep / 2 + KERB_WIDTH / 2)
	end
	-- The driveway: concrete from the pad's front edge out to the sidewalk (never onto it).
	local reach = 0
	for step = 1, 20 do
		local probe = frame * Vector3.new(0, 0, -deep / 2 - step * 0.5)
		if nearAnyRoad(cells, probe, 0) then
			break
		end
		reach = step * 0.5
	end
	if reach >= 1 then
		local apron = part(model, "Apron", Vector3.new(gap, 0.3, reach), frame * CFrame.new(0, 0.15, -deep / 2 - reach / 2), CONCRETE, Enum.Material.Concrete)
		decor(apron)
	end

	-- Stalls: a back row nose to the back kerb and, room allowing, a front row nose to the front
	-- kerb, both backing into the aisle between them. The front row leaves the way in open.
	local inner = across - 2 * KERB_WIDTH - 4 -- a little room at each end of a row
	local count = math.max(0, math.floor(inner / stallW))
	local left = -count * stallW / 2
	local backZ = deep / 2 - KERB_WIDTH - stallD / 2
	local frontZ = -deep / 2 + KERB_WIDTH + stallD / 2
	local twoRows = (backZ - frontZ) - stallD >= CAR_PARK_MIN_AISLE
	local aisleZ = if twoRows then (backZ + frontZ) / 2 else (backZ - stallD / 2 + (-deep / 2 + KERB_WIDTH)) / 2
	local rows = { { z = backZ, nose = 1 } }
	if twoRows then
		table.insert(rows, { z = frontZ, nose = -1 })
	end
	local stalls = {}
	local rects = {}
	for _, row in rows do
		local lineZ = row.z + row.nose * (stallD / 2 - 0.3)
		local runStart: number? = nil
		for i = 1, count do
			local x = left + (i - 0.5) * stallW
			local open = row.nose < 0 and math.abs(x) < gap / 2 + stallW / 2 - 1
			if open then
				if runStart then
					table.insert(rects, { (runStart + x - stallW / 2) / 2, lineZ, x - stallW / 2 - runStart, 0 })
					runStart = nil
				end
			else
				runStart = runStart or (x - stallW / 2)
				table.insert(stalls, { x = x, z = row.z, nose = row.nose })
				for _, edge in { x - stallW / 2, x + stallW / 2 } do
					table.insert(rects, { edge, row.z, 0, stallD })
				end
			end
		end
		if runStart then
			table.insert(rects, { (runStart + left + count * stallW) / 2, lineZ, left + count * stallW - runStart, 0 })
		end
	end
	-- An arrow in at the gap (a shaft and a head, as rectangles: paint can't draw a triangle).
	table.insert(rects, { 0, -deep / 2 + 6, 0.6, 6 })
	table.insert(rects, { 0, -deep / 2 + 9.6, 3, 1.2 })
	table.insert(rects, { 0, -deep / 2 + 10.7, 1.9, 1 })
	Kit.paint(pad, rects)

	-- Parked cars, and the marks lot life reads (every stall backs into the aisle, which runs
	-- straight to the way in).
	local marked = {}
	for i, stall in stalls do
		marked[i] = { stall.x, stall.z, stall.nose, aisleZ, 1 }
	end
	if Config.World.LotLife.Enabled then
		Kit.markLot(pad, marked, { { 0, -deep / 2 - CAR_PARK_GATE_OUT } })
	end
	local order = table.create(#stalls)
	for i = 1, #stalls do
		order[i] = i
	end
	for i = #order, 2, -1 do
		local j = rng:NextInteger(1, i)
		order[i], order[j] = order[j], order[i]
	end
	local cars = math.round(#stalls * rng:NextNumber(cfg.Fill[1], cfg.Fill[2]))
	for k = 1, cars do
		local index = order[k]
		local stall = stalls[index]
		local yaw = (if stall.nose > 0 then math.pi else 0) + math.rad(rng:NextNumber(-3, 3))
		local body, cabin = Kit.car(model, frame * CFrame.new(stall.x, CAR_PARK_TOP, stall.z) * CFrame.Angles(0, yaw, 0), rng)
		Kit.lotCar(index, body, cabin)
	end
	model.Parent = parent
	local parts = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			parts += 1
		end
	end
	return parts
end

local function buildDowntown(parent: Instance, cells, blocks, place: (Vector3) -> Vector3, rotation: CFrame, groundY: number)
	local rng = Random.new(CITY.BuildingSeed)
	local carParks = CITY.CarParks
	-- Car parks roll their own dice, so choosing them never moves the skyline's sequence.
	local lotRng = Random.new(CITY.BuildingSeed + (if carParks then carParks.SeedOffset else 0))
	local margin = LANE_WIDTH + CITY.SidewalkWidth + 4 -- street half width + sidewalk + a gap
	local billboard = 0
	local carParkCount, carParkParts = 0, 0
	for _, block in blocks do
		-- Each block's district sets its skyline. Downtown (or a block with no district) reads
		-- City.BuildingHeight, so downtown's draws from rng are the same as ever; Uptown's blocks come
		-- after downtown's in the list, so they only continue the sequence.
		local districtName = block.district or DEFAULT_DISTRICT
		local district = districtConfig(districtName)
		local heights = if district and districtName ~= DEFAULT_DISTRICT then district.BuildingHeight else CITY.BuildingHeight
		local x1, z1, x2, z2 = block[1] + margin, block[2] + margin, block[3] - margin, block[4] - margin
		local lotW, lotD = (x2 - x1) / 2, (z2 - z1) / 2

		-- First every quadrant's dice, in exactly the order (and number) the skyline has always
		-- drawn them: a park or a tower, and the tower's size, colour, glass and billboard.
		local quads = {}
		for lx = 0, 1 do
			for lz = 0, 1 do
				local cx, cz = x1 + lotW * (lx + 0.5), z1 + lotD * (lz + 0.5)
				local q: { [string]: any } = { lx = lx, lz = lz, cx = cx, cz = cz, centre = place(Vector3.new(cx, 0, cz)) }
				local radius = math.sqrt(lotW * lotW + lotD * lotD) / 2
				if not nearAnyRoad(cells, q.centre, radius - math.min(lotW, lotD) / 2 + 1) then
					if rng:NextNumber() < 0.18 then
						q.kind = "park"
						q.trees = {}
						for _ = 1, 3 do
							table.insert(q.trees, Vector3.new(rng:NextNumber(-0.3, 0.3) * lotW, 0, rng:NextNumber(-0.3, 0.3) * lotD))
						end
					else
						q.kind = "tower"
						q.w = (lotW - 6) * rng:NextNumber(0.75, 1)
						q.d = (lotD - 6) * rng:NextNumber(0.75, 1)
						q.h = rng:NextNumber(heights[1], heights[2])
						q.color = BUILDING_COLORS[rng:NextInteger(1, #BUILDING_COLORS)]
						q.material = if rng:NextNumber() < 0.35 then Enum.Material.Glass else Enum.Material.Concrete
						if billboard < #BILLBOARDS and q.h > 60 and rng:NextNumber() < 0.5 then
							billboard += 1
							q.billboard = BILLBOARDS[billboard]
						end
					end
				end
				table.insert(quads, q)
			end
		end

		-- Then the car parks: a tower without a billboard (so no joke goes missing) with another
		-- tower beside it (sharing an edge), and a street on one of its outer sides to open onto.
		-- The side along the neighbour's frontage comes first, so the tower and its car park face
		-- the same street.
		if carParks and carParks.Enabled then
			local function towerAt(lx: number, lz: number)
				for _, q in quads do
					if q.lx == lx and q.lz == lz and q.kind == "tower" then
						return q
					end
				end
				return nil
			end
			local candidates = {}
			for _, q in quads do
				if q.kind == "tower" and not q.billboard and not q.keep then
					table.insert(candidates, q)
				end
			end
			for i = #candidates, 2, -1 do
				local j = lotRng:NextInteger(1, i)
				candidates[i], candidates[j] = candidates[j], candidates[i]
			end
			local made = 0
			for _, q in candidates do
				if made >= carParks.PerBlock then
					break
				end
				if q.keep or q.kind ~= "tower" then
					continue -- another car park's tower, so it stays one
				end
				local besideX = towerAt(1 - q.lx, q.lz) -- across the block's middle in x
				local besideZ = towerAt(q.lx, 1 - q.lz)
				local sides = {}
				local xSide: { [string]: any } = { dir = Vector3.new(if q.lx == 0 then -1 else 1, 0, 0), half = lotW / 2, across = lotD - 6, deep = lotW - 6 }
				local zSide: { [string]: any } = { dir = Vector3.new(0, 0, if q.lz == 0 then -1 else 1), half = lotD / 2, across = lotW - 6, deep = lotD - 6 }
				if besideX then
					zSide.neighbour = besideX
					table.insert(sides, zSide) -- the neighbour is along x: both front the z street
				end
				if besideZ then
					xSide.neighbour = besideZ
					table.insert(sides, xSide)
				end
				for _, side in sides do
					local look = rotation:VectorToWorldSpace(side.dir)
					local probe = q.centre + look * (side.half + 2)
					-- Under 150 studs on a side, or WorldBuilder takes the pad for ground.
					if side.across < 150 and side.deep < 150 and nearStreet(cells, probe, 6) then
						q.kind = "carpark"
						q.frame = CFrame.lookAt(q.centre, q.centre + look)
						q.across, q.deep = side.across, side.deep
						side.neighbour.keep = true
						made += 1
						break
					end
				end
			end
		end

		-- Build.
		for _, q in quads do
			local centre = q.centre
			if q.kind == "park" then
				part(parent, "Park", Vector3.new(lotW - 6, 0.6, lotD - 6), CFrame.new(centre + Vector3.new(0, 0.3, 0)) * rotation, GRASS, Enum.Material.Grass)
				for _, offset in q.trees do
					local base = place(Vector3.new(q.cx, 0, q.cz) + offset)
					part(parent, "Trunk", Vector3.new(1.2, 8, 1.2), CFrame.new(base + Vector3.new(0, 4, 0)), Color3.fromRGB(105, 75, 50), Enum.Material.Wood)
					local leaves = part(parent, "Leaves", Vector3.new(9, 9, 9), CFrame.new(base + Vector3.new(0, 10, 0)), Color3.fromRGB(60, 120, 55), Enum.Material.Grass)
					leaves.Shape = Enum.PartType.Ball
				end
			elseif q.kind == "carpark" then
				local ok, result = pcall(buildCarPark, parent, cells, q.frame, q.across, q.deep, lotRng)
				if ok then
					carParkCount += 1
					carParkParts += result
				else
					warn("[RoadRage] DemoMapBuilder: a city car park failed, so it's skipped: " .. tostring(result))
				end
			elseif q.kind == "tower" then
				local w, d, h, material = q.w, q.d, q.h, q.material
				local body = part(parent, "Building", Vector3.new(w, h, d), CFrame.new(centre + Vector3.new(0, h / 2, 0)) * rotation, q.color, material)
				-- On the tower itself: scenery code reads DemoScenery's direct children by name
				-- (window lights, wet roads), so the parts can't move into per-district models.
				body:SetAttribute("District", districtName)
				if material == Enum.Material.Glass then
					body.Reflectance = 0.15
				end
				-- Dark window bands and a roof cap, so towers don't read as plain boxes.
				for band = 1, math.floor(h / 14) do
					local y = band * 14 - 5
					local strip_ = part(parent, "Windows", Vector3.new(w + 0.4, 3, d + 0.4), CFrame.new(centre + Vector3.new(0, y, 0)) * rotation, Color3.fromRGB(40, 55, 75), Enum.Material.Glass)
					strip_.Reflectance = 0.3
					decor(strip_)
				end
				part(parent, "Roof", Vector3.new(w - 2, 2, d - 2), CFrame.new(centre + Vector3.new(0, h + 1, 0)) * rotation, DARK_CONCRETE, Enum.Material.Concrete)
				if q.billboard then
					local boardCFrame = CFrame.new(centre + Vector3.new(0, h + 8, 0)) * rotation
					local board = part(parent, "Billboard", Vector3.new(math.min(w - 2, 34), 10, 0.6), boardCFrame, Color3.fromRGB(240, 235, 220))
					decor(board)
					sign(board, Enum.NormalId.Front, q.billboard, Color3.fromRGB(30, 30, 30))
					sign(board, Enum.NormalId.Back, q.billboard, Color3.fromRGB(30, 30, 30))
				end
			end
		end
	end
	if carParkCount > 0 then
		print(string.format("[RoadRage] City car parks: %d (%d parts)", carParkCount, carParkParts))
	end
end

--[[
	Scenery streets between city blocks (RoadLayout's sceneryGrids, Maps.CityFreeway): every inner line
	of each grid, as asphalt with a double yellow line and a sidewalk on each block side. Nothing here
	is a RoadNetwork road: no NPC, lane or player ever uses it (the freeway's barriers keep players
	off), so it is all decor except the asphalt and sidewalks, which are flat pads under 150 studs
	wide (WorldBuilder never takes them for open ground). A line stops 26 studs short of any road
	(its sidewalk 4 studs clear of that road's edge), so it never touches the freeway or a connector.
	Writes two attributes on `parent` for the clients' ambient life, read by WorldBuilder.describe
	and WorldParcels: CityWalks (the sidewalks, Sidewalks' "x,y,z,x,y,z;..." format) and
	CitySideStreets (whole lines, SideStreets' "width,end0,end1,x,y,z,..." format, both ends turns).
]]
local SCENERY_HALF = LANE_WIDTH -- two lanes, like a city street
local SCENERY_CLEAR = SCENERY_HALF + CITY.SidewalkWidth + 4 -- studs from a road's outer edge
local SCENERY_STEP = 4

-- Is every road at least `extra` studs (past its sidewalks or shoulder) from this ground point? Looks
-- in the neighbouring index cells too: `extra` here is more than the index's 10-stud padding.
local function clearOfRoads(cells, point: Vector3, extra: number): boolean
	local cx, cz = math.floor(point.X / CELL), math.floor(point.Z / CELL)
	for dx = -1, 1 do
		for dz = -1, 1 do
			for _, entry in cells[(cx + dx) .. ":" .. (cz + dz)] or {} do
				local other = entry.built
				local d = flatDistance(point, other.samples[entry.i].position, other.samples[entry.i + 1].position)
				if d < other.outerHalf + extra then
					return false
				end
			end
		end
	end
	return true
end

local function sceneryStreets(parent: Instance, cells, grids, place: (Vector3) -> Vector3, groundY: number)
	local walks, pieces = {}, {}
	local parts = 0
	local function slab(name: string, a: Vector3, b: Vector3, width: number, top: number, thickness: number, color: Color3, material: Enum.Material?, isDecor: boolean)
		local length = (b - a).Magnitude
		if length < 1 then
			return
		end
		local centre = (a + b) / 2
		local cframe = CFrame.lookAt(centre, b) * CFrame.new(0, top - thickness / 2, 0)
		local p = part(parent, name, Vector3.new(width, thickness, length), cframe, color, material)
		if isDecor then
			decor(p)
		end
		parts += 1
	end
	-- One grid line from layout point a to b (crossings: distances along it where another line
	-- crosses, for the sidewalks' breaks). Built only where it's clear of every road.
	local function line(a2: Vector3, b2: Vector3, crossings: { number })
		local a, b = place(a2), place(b2)
		a, b = Vector3.new(a.X, groundY, a.Z), Vector3.new(b.X, groundY, b.Z)
		local length = (b - a).Magnitude
		local dir = (b - a).Unit
		local right = dir:Cross(Vector3.yAxis).Unit
		-- The clear stretches.
		local runList, from = {}, nil
		local t = 0
		while true do
			local clear = clearOfRoads(cells, a + dir * t, SCENERY_CLEAR)
			if clear and not from then
				from = t
			elseif not clear and from then
				table.insert(runList, { from, t - SCENERY_STEP })
				from = nil
			end
			if t >= length then
				break
			end
			t = math.min(length, t + SCENERY_STEP)
		end
		if from then
			table.insert(runList, { from, length })
		end
		for _, run in runList do
			local t0, t1 = run[1], run[2]
			if t1 - t0 >= 40 then
				local p0, p1 = a + dir * t0, a + dir * t1
				slab("Asphalt", p0, p1, SCENERY_HALF * 2, 0, 1, ASPHALT, Enum.Material.Asphalt, false)
				for _, offset in { -0.4, 0.4 } do
					slab("CentreLine", p0 + right * offset, p1 + right * offset, 0.3, 0.05, 0.1, YELLOW_PAINT, nil, true)
				end
				-- Sidewalks block side by block side, broken where another line crosses.
				local stops = { t0 }
				for _, c in crossings do
					if c > t0 + 1 and c < t1 - 1 then
						table.insert(stops, c)
					end
				end
				table.insert(stops, t1)
				table.sort(stops)
				local gap = SCENERY_HALF + CITY.SidewalkWidth
				for k = 1, #stops - 1 do
					local s0 = stops[k] + (if k > 1 then gap else 0)
					local s1 = stops[k + 1] - (if k + 1 < #stops then gap else 0)
					if s1 - s0 > 10 then
						for _, side in { -1, 1 } do
							local lateral = side * (SCENERY_HALF + CITY.SidewalkWidth / 2)
							local w0, w1 = a + dir * s0 + right * lateral, a + dir * s1 + right * lateral
							slab("Sidewalk", w0, w1, CITY.SidewalkWidth, 0.6, 1.6, SIDEWALK, Enum.Material.Concrete, false)
							local y = groundY + 0.4
							table.insert(walks, string.format("%.1f,%.1f,%.1f,%.1f,%.1f,%.1f", w0.X, y, w0.Z, w1.X, y, w1.Z))
						end
					end
				end
				table.insert(pieces, string.format("%.1f,0,0,%.1f,%.2f,%.1f,%.1f,%.2f,%.1f", SCENERY_HALF * 2, p0.X, groundY, p0.Z, p1.X, groundY, p1.Z))
			end
		end
	end
	for _, grid in grids do
		local avenues, streets = grid.avenues, grid.streets
		local x1, x2 = avenues[1], avenues[#avenues]
		local zSouth, zNorth = streets[1], streets[#streets]
		for i = 2, #avenues - 1 do
			local crossings = {}
			for j = 2, #streets - 1 do
				table.insert(crossings, math.abs(streets[j] - zSouth))
			end
			line(Vector3.new(avenues[i], 0, zSouth), Vector3.new(avenues[i], 0, zNorth), crossings)
		end
		for j = 2, #streets - 1 do
			local crossings = {}
			for i = 2, #avenues - 1 do
				table.insert(crossings, avenues[i] - x1)
			end
			line(Vector3.new(x1, 0, streets[j]), Vector3.new(x2, 0, streets[j]), crossings)
		end
	end
	parent:SetAttribute("CityWalks", table.concat(walks, ";"))
	parent:SetAttribute("CitySideStreets", table.concat(pieces, ";"))
	if parts > 0 then
		print(string.format("[RoadRage] City scenery streets: %d lines (%d parts)", #pieces, parts))
	end
end

local function buildGround(parent: Instance, builts, groundY: number)
	local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
	for _, built in builts do
		for _, sample in built.samples do
			minX, maxX = math.min(minX, sample.position.X), math.max(maxX, sample.position.X)
			minZ, maxZ = math.min(minZ, sample.position.Z), math.max(maxZ, sample.position.Z)
		end
	end
	minX, maxX, minZ, maxZ = minX - 250, maxX + 250, minZ - 250, maxZ + 250
	local tile = 2000 -- parts can be at most 2048 studs on a side
	for x = minX, maxX, tile do
		for z = minZ, maxZ, tile do
			local sx, sz = math.min(tile, maxX - x), math.min(tile, maxZ - z)
			part(parent, "Ground", Vector3.new(sx, 4, sz), CFrame.new(x + sx / 2, groundY - 0.3 - 2, z + sz / 2), GRASS, Enum.Material.Grass)
		end
	end
end

-- Warns about stretches that cross with too little height between them (a layout mistake).
-- Roads that meet at the same level are junctions, which is fine.
local function checkClearance(cells, builts)
	for _, built in builts do
		if built.kind == "highway" then
			for i = 1, #built.samples, 2 do
				local sample = built.samples[i]
				for _, entry in cells[cellKey(sample.position.X, sample.position.Z)] or {} do
					local other = entry.built
					local o = other.samples[entry.i]
					local ds = math.abs(o.s - sample.s)
					if built.loop then
						-- The descent just before the seam is the neighbour of the first samples, not
						-- another stretch crossing them.
						ds = math.min(ds, built.length - ds)
					end
					if other ~= built or ds > built.asphaltHalf * 6 then
						local d = flatDistance(sample.position, o.position, other.samples[entry.i + 1].position)
						local gap = math.abs(sample.height - o.height)
						if d < built.asphaltHalf + other.asphaltHalf and gap > 2 and gap < DEMO.MinRoadGap then
							warn(string.format(
								"[RoadRage] RoadLayout: %s at %d studs crosses %s with only %.1f studs of height between them",
								built.name, math.floor(sample.s), other.name, gap
							))
							return
						end
					end
				end
			end
		end
	end
end

-- "bridge:1012-1332;tunnel:4900-5574;raised:..." Raised road with no other feature is "raised",
-- so freight trains (which need open ground) stay off ramps and overpasses.
local function featureOf(sample): string?
	return sample.feature or (if sample.height > RAISED then "raised" else nil)
end

local function featureString(samples): string
	local parts = {}
	local current, fromS = nil, 0
	for i = 2, #samples + 1 do
		local sample = samples[i]
		local feature = if sample then featureOf(sample) else nil
		if feature ~= current then
			if current then
				table.insert(parts, string.format("%s:%d-%d", current, math.floor(fromS), math.ceil(samples[i - 1].s)))
			end
			current = feature
			fromS = samples[i - 1].s
		end
	end
	return table.concat(parts, ";")
end

--------------------------------------------------------------------------------------------------
-- Lane waypoints and road models
--------------------------------------------------------------------------------------------------

-- Waypoints only where the road bends or changes slope (the same samples for every lane).
local function keepMask(samples): { boolean }
	local keep = {}
	for i, sample in samples do
		if i == 1 or i == #samples then
			keep[i] = true
		else
			local d1 = (sample.position - samples[i - 1].position).Unit
			local d2 = (samples[i + 1].position - sample.position).Unit
			keep[i] = d1:Dot(d2) < COLLINEAR
		end
	end
	return keep
end

local function writeLane(road: Instance, laneName: string, samples, keep: { boolean }, lateral: number, reverse: boolean)
	local lane = Instance.new("Folder")
	lane.Name = laneName
	local index = 1
	local from, to, step = 1, #samples, 1
	if reverse then
		from, to, step = #samples, 1, -1
	end
	for i = from, to, step do
		if keep[i] then
			local waypoint = part(lane, tostring(index), Vector3.new(1, 1, 1), CFrame.new(offsetPoint(samples[i], lateral, 0.5)), Color3.fromRGB(0, 255, 120))
			decor(waypoint)
			waypoint.Transparency = 0.5
			index += 1
		end
	end
	lane.Parent = road
end

local function newRoad(folder: Instance, name: string, kind: string, speedLimit: number?): Model
	local road = Instance.new("Model")
	road.Name = name
	road:SetAttribute("Kind", kind)
	road:SetAttribute("SpeedLimit", speedLimit or Config.Map.DefaultSpeedLimit)
	road.Parent = folder
	return road
end

local function signalString(list): string?
	if #list == 0 then
		return nil
	end
	local parts = {}
	for _, entry in list do
		table.insert(parts, string.format("%.1f:%s", entry.s, entry.group))
	end
	return table.concat(parts, ";")
end

--------------------------------------------------------------------------------------------------
-- Build
--------------------------------------------------------------------------------------------------

function DemoMapBuilder.buildIfMissing(): boolean
	if not DEMO.BuildIfMissing then
		return false
	end
	local existingRoot = workspace:FindFirstChild(Config.Map.RootFolderName)
	if existingRoot and existingRoot:FindFirstChild(Config.Map.RoadsFolderName) then
		return false
	end

	local mapName = DEMO.Layout or "City"
	local map = RoadLayout.Maps[mapName]
	if not map then
		warn("[RoadRage] Config.Demo.Layout = \"" .. tostring(mapName) .. "\" isn't in RoadLayout.Maps; using City")
		mapName = "City"
		map = RoadLayout.Maps.City
	end
	table.clear(rivers)
	local origin = DEMO.Origin
	local groundY = origin.Y
	local rotation = CFrame.Angles(0, -math.rad(DEMO.Heading or 0), 0)
	local function place(relative: Vector3): Vector3
		return origin + rotation:VectorToWorldSpace(relative)
	end

	-- 1) Every road's centreline.
	local builts = {}
	for _, spec in map.roads do
		local start, heading, pieces
		if spec.points then
			start, heading, pieces = RoadLayout.fromPoints(spec.points, spec.radius)
		else
			start, heading, pieces = spec.start or Vector3.zero, spec.heading or 0, spec.pieces
		end
		local startWorld = place(Vector3.new(start.X, 0, start.Z))
		local kind = spec.kind
		-- A loop: only a highway (ramps and streets hand cars on at their ends), and only when the
		-- points really come back onto their start. Anything else is built as an open road.
		local wantLoop = spec.loop == true
		if wantLoop and kind ~= "highway" then
			warn(string.format("[RoadRage] RoadLayout: %s: only a highway can be a loop", spec.name))
			wantLoop = false
		end
		if wantLoop and spec.points then
			local reason = RoadLayout.checkLoop(spec.points, spec.radius)
			if reason then
				warn(string.format("[RoadRage] RoadLayout: %s can't be a loop: %s", spec.name, reason))
				wantLoop = false
			end
		end
		local samples, closed = RoadLayout.sample(pieces, startWorld, heading + (DEMO.Heading or 0), DEMO.Step, start.Y, wantLoop)
		for _, sample in samples do
			sample.height = sample.position.Y - groundY
		end
		local lanes = if kind == "street" then 2 else (spec.lanes or DEMO.Lanes)
		local lanesWidth = lanes * LANE_WIDTH
		-- A ramp of more than one lane is a road like the loop (Uptown's four-lane links): it gets the
		-- loop's shoulder too, and its dashed dividers in buildRamp.
		local shoulder = if kind == "highway" or (kind == "ramp" and lanes > 1) then DEMO.Shoulder elseif kind == "ramp" then CITY.RampShoulder else 0
		local asphaltHalf = lanesWidth / 2 + shoulder
		local firstLeg = if spec.points then Vector3.new(spec.points[2].x - spec.points[1].x, 0, spec.points[2].z - spec.points[1].z) else -Vector3.zAxis
		table.insert(builts, {
			spec = spec,
			name = spec.name,
			kind = kind,
			samples = samples,
			length = samples[#samples].s,
			loop = closed, -- true only when the last sample IS the first (RoadLayout.sample closed it)
			lanes = lanes,
			lanesWidth = lanesWidth,
			asphaltHalf = asphaltHalf,
			outerHalf = asphaltHalf + (if kind == "street" then CITY.SidewalkWidth else 2),
			direction = compass(firstLeg), -- streets: which way the forward twin drives
			signals = {}, -- streets: { forward = {...}, reverse = {...} }; ramps: list
		})
	end
	local cells = buildIndex(builts)

	local root = existingRoot or Instance.new("Folder")
	root.Name = Config.Map.RootFolderName
	local roadsFolder = Instance.new("Folder")
	roadsFolder.Name = Config.Map.RoadsFolderName
	local scenery = Instance.new("Folder")
	scenery.Name = "DemoScenery"
	local signalsFolder = Instance.new("Folder")
	signalsFolder.Name = "CitySignals"
	local gatesFolder = Instance.new("Folder")
	gatesFolder.Name = "ExitGates"

	-- 2) Geometry.
	local mainBuilt = nil
	local gateAt = {}
	local touchSideOf = {} -- ramp built -> which of its edges ran along the highway (-1 left, 1 right)
	for _, built in builts do
		if built.kind == "highway" then
			buildHighway(scenery, cells, built, groundY)
			if built.spec.main and not mainBuilt then
				mainBuilt = built
			end
		elseif built.kind == "ramp" then
			local gateS, touchSide = buildRamp(scenery, cells, built)
			gateAt[built] = gateS
			touchSideOf[built] = touchSide
			noseWalls(scenery, cells, builts, built)
			goreWalls(scenery, cells, builts, built)
		else
			buildStreet(scenery, cells, built)
		end
	end
	mainBuilt = mainBuilt or builts[1]

	-- 3) Traffic lights. Every street approach to a street crossing gets a stop line and a light,
	-- and so does every ramp that ends in an intersection.
	local streets, ramps = {}, {}
	for _, built in builts do
		if built.kind == "street" then
			built.signals = { forward = {}, reverse = {} }
			table.insert(streets, built)
		elseif built.kind == "ramp" then
			table.insert(ramps, built)
		end
	end
	local function addApproach(built, list, roadS: number, reverse: boolean, cross, group: string)
		local stopS = roadS - (cross.asphaltHalf + 3)
		if stopS < 5 then
			return -- the road starts in this intersection: nothing to stop for
		end
		for _, existing in list do
			if math.abs(existing.s - stopS) < 1 then
				return -- the same corner, found again through the crossing street's other segment
			end
		end
		local stopCentreS = if reverse then built.length - stopS else stopS
		local frame = frameAt(built.samples, stopCentreS)
		local travel = if reverse then -frame.LookVector else frame.LookVector
		local right = if reverse then -frame.RightVector else frame.RightVector
		local laneOffset = if built.kind == "street" then LANE_WIDTH / 2 else 0
		table.insert(list, { s = stopS, group = group })
		if built.kind == "ramp" and built.lanes > 1 then
			-- A four-lane road (Uptown's links): a stop line across every lane.
			for i = 1, built.lanes do
				stopLine(scenery, frame.Position + right * (-built.lanesWidth / 2 + (i - 0.5) * LANE_WIDTH), travel)
			end
		else
			stopLine(scenery, frame.Position + right * laneOffset, travel)
		end
		signalHead(signalsFolder, frame.Position, travel, right, built.asphaltHalf + (if built.kind == "street" then 3 else 2.5), group)
	end
	for _, a in streets do
		for _, b in streets do
			if a ~= b then
				for _, crossing in crossings(a, b) do
					local s = crossing[1]
					local group = a.spec.signalGroup or "NS"
					addApproach(a, a.signals.forward, s, false, b, group)
					addApproach(a, a.signals.reverse, a.length - s, true, b, group)
				end
			end
		end
	end
	for _, ramp in ramps do
		for _, street in streets do
			for _, crossing in crossings(ramp, street) do
				if crossing[1] > ramp.length * 0.5 then
					local endFrame = frameAt(ramp.samples, ramp.length)
					local heading = compass(rotation:VectorToObjectSpace(endFrame.LookVector)) -- layout directions, like signalGroup
					local group = if heading == "E" or heading == "W" then "EW" else "NS"
					addApproach(ramp, ramp.signals, crossing[1], false, street, group)
				end
			end
		end
	end

	-- Exit detection (step 4). A ramp leads into the streets when its Next is a street twin
	-- ("<street>_<dir>") or another ramp that does; depth guards a Next cycle.
	local specsByName = {}
	for _, built in builts do
		specsByName[built.name] = built.spec
	end
	local function leadsToStreet(nextName: string?, depth: number): boolean
		if not nextName or depth > 4 then
			return false
		end
		for _, street in streets do
			if string.sub(nextName, 1, #street.name + 1) == street.name .. "_" then
				return true
			end
		end
		local nextSpec = specsByName[nextName]
		return nextSpec ~= nil and nextSpec.kind == "ramp" and leadsToStreet(nextSpec.next, depth + 1)
	end
	-- Does this ramp start on that highway's shoulder (sharing its asphalt, at the same level)?
	local function startsBeside(built, highway): boolean
		local first = built.samples[1].position
		for _, sample in highway.samples do
			local offset = sample.position - first
			if math.abs(offset.Y) < SAME_LEVEL and Vector3.new(offset.X, 0, offset.Z).Magnitude < highway.asphaltHalf + built.asphaltHalf + 4 then
				return true
			end
		end
		return false
	end
	local function startsBesideMain(built): boolean
		return startsBeside(built, mainBuilt)
	end
	-- The highway a ramp starts beside: the main road first (so every map without a second highway
	-- reads exactly as before), then any other (a city's own ring, Maps.CityFreeway).
	local function leavesFrom(built)
		if startsBesideMain(built) then
			return mainBuilt
		end
		for _, other in builts do
			if other.kind == "highway" and other ~= mainBuilt and startsBeside(built, other) then
				return other
			end
		end
		return nil
	end
	-- The highway a ramp ends on, straight away or through more ramps (nil: it ends in the streets).
	local function leadsToHighway(nextName: string?, depth: number): string?
		local nextSpec = if nextName and depth <= 4 then specsByName[nextName] else nil
		if not nextSpec then
			return nil
		elseif nextSpec.kind == "highway" then
			return nextSpec.name
		elseif nextSpec.kind == "ramp" then
			return leadsToHighway(nextSpec.next, depth + 1)
		end
		return nil
	end

	-- 4) Road models with lanes and attributes.
	local streetNext = map.streetNext or {}
	for _, built in builts do
		local spec = built.spec
		local keep = keepMask(built.samples)
		if built.kind == "street" then
			local forwardName = built.name .. "_" .. built.direction
			local reverseName = built.name .. "_" .. OPPOSITE[built.direction]
			for _, twin in { { name = forwardName, reverse = false, signals = built.signals.forward }, { name = reverseName, reverse = true, signals = built.signals.reverse } } do
				local road = newRoad(roadsFolder, twin.name, "Street", spec.speedLimit)
				road:SetAttribute("Features", string.format("city:0-%d", math.ceil(built.length)))
				road:SetAttribute("Signals", signalString(twin.signals))
				road:SetAttribute("District", spec.district or DEFAULT_DISTRICT)
				if streetNext[twin.name] then
					road:SetAttribute("Next", streetNext[twin.name])
				end
				-- Drive on the right: the forward twin uses the right half, the reverse twin the left.
				writeLane(road, "Lane1", built.samples, keep, if twin.reverse then -LANE_WIDTH / 2 else LANE_WIDTH / 2, twin.reverse)
			end
		else
			local road = newRoad(roadsFolder, built.name, if built.kind == "ramp" then "Ramp" else "Highway", spec.speedLimit)
			if built.kind == "ramp" then
				road:SetAttribute("Features", string.format("city:0-%d", math.ceil(built.length)))
				road:SetAttribute("Signals", signalString(built.signals))
				road:SetAttribute("District", spec.district or DEFAULT_DISTRICT)
				-- An exit is a ramp that leaves the main road (it starts on its shoulder) and leads into
				-- the streets, straight away or through more ramps (Uptown's exits widen into four-lane
				-- roads before the grid). Only that first ramp is gated and signed: the roads after it are
				-- behind the gate already.
				local isExit = startsBesideMain(built) and leadsToStreet(spec.next, 0)
				-- Any ramp leaving one highway for the streets or for another highway (Maps.CityFreeway:
				-- off the loop onto a city's ring, or off the ring back onto the loop) is an exit too:
				-- it gets SpawnFrom and an EXIT sign on the highway it leaves. Only isExit is ever gated.
				local from = leavesFrom(built)
				local toHighway = leadsToHighway(spec.next, 0)
				local anyExit = from ~= nil and (leadsToStreet(spec.next, 0) or (toHighway ~= nil and toHighway ~= from.name))
				if isExit and CITY.ExitsGated then
					local gateS = gateAt[built]
					road:SetAttribute("Gate", gateS)
					buildGate(gatesFolder, built, gateS, -(touchSideOf[built] or -1))
				elseif anyExit and gateAt[built] then
					-- An open exit: no gate, but NPCs still only appear past where it leaves the jam's
					-- shoulder (TrafficService), so none queue on the asphalt the jam's wall cars use.
					road:SetAttribute("SpawnFrom", gateAt[built])
				end
				if anyExit and from then
					-- Where the exit leaves its highway: an EXIT sign 140 studs before it.
					local first = built.samples[1].position
					local bestS, bestD, best = 0, math.huge, nil
					for _, sample in from.samples do
						local d = (sample.position - first).Magnitude
						if d < bestD then
							bestS, bestD, best = sample.s, d, sample
						end
					end
					-- The sign stands on the side the ramp leaves from (right for downtown's exits).
					local side = if best and (first - best.position):Dot(best.right) < 0 then -1 else 1
					local district = districtConfig(spec.district)
					local signText = if district then district.Sign else string.upper(spec.district or DEFAULT_DISTRICT)
					if toHighway and toHighway == mainBuilt.name then
						signText = "LOOP" -- back onto the main road, out of a city's ring
					end
					exitSign(scenery, cells, from, bestS - 140, side, string.upper(built.name) .. " • " .. signText, groundY, from ~= mainBuilt)
				end
			else
				road:SetAttribute("Features", featureString(built.samples))
				if spec.main then
					road:SetAttribute("Main", true)
				end
				if spec.district then
					-- A city's own ring (Maps.CityFreeway): which city it is in, for its box and scenery.
					-- Its traffic is still the jam's (TrafficService budgets every highway as the jam).
					road:SetAttribute("District", spec.district)
				end
			end
			if built.loop then
				-- RoadNetwork closes a lane only when its last waypoint sits on its first, so check
				-- before promising a Loop.
				local first, last = built.samples[1], built.samples[#built.samples]
				for laneIndex = 1, built.lanes do
					local lateral = -built.lanesWidth / 2 + (laneIndex - 0.5) * LANE_WIDTH
					if (offsetPoint(last, lateral, 0) - offsetPoint(first, lateral, 0)).Magnitude >= 0.01 then
						warn(string.format("[RoadRage] DemoMapBuilder: %s's lanes don't close; built as an open road", built.name))
						built.loop = false
						break
					end
				end
			end
			if built.loop then
				road:SetAttribute("Loop", true)
			end
			if built.loop and (spec.next or spec.nextLane) then
				-- A ring has no end for cars to leave from.
				warn(string.format("[RoadRage] RoadLayout: %s is a loop, so its next / nextLane is ignored", built.name))
			else
				if spec.next then
					road:SetAttribute("Next", spec.next)
				end
				if spec.nextLane then
					road:SetAttribute("NextLane", spec.nextLane)
				end
			end
			for laneIndex = 1, built.lanes do
				writeLane(road, "Lane" .. laneIndex, built.samples, keep, -built.lanesWidth / 2 + (laneIndex - 0.5) * LANE_WIDTH, false)
			end
		end
	end

	-- 5) Downtown and ground.
	if map.blocks then
		buildDowntown(scenery, cells, map.blocks, place, rotation, groundY)
	end
	if map.sceneryGrids then
		sceneryStreets(scenery, cells, map.sceneryGrids, place, groundY)
	end
	if DEMO.BuildGround then
		buildGround(scenery, builts, groundY)
	end

	checkClearance(cells, builts)

	roadsFolder.Parent = root
	scenery.Parent = root
	signalsFolder.Parent = root
	gatesFolder.Parent = root
	root.Parent = workspace
	print(string.format(
		"[RoadRage] Built the %s demo map (%d roads, main road %d studs%s) at %s. Set Config.Demo.BuildIfMissing = false once your own roads are set up.",
		mapName,
		#roadsFolder:GetChildren(),
		math.floor(mainBuilt.length),
		if mainBuilt.loop then ", a loop" else "",
		tostring(origin)
	))
	return true
end

return DemoMapBuilder
