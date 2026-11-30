--[[
	DemoMapBuilder: the first time the game runs without Workspace.RoadRage.Roads, this builds the
	demo road from a layout in shared/RoadLayout (Config.Demo.Layout), so traffic works in any place.

	The Winding layout twists left and right, climbs over a river on a cable bridge, loops around
	and crosses over its own approach (an overpass and an underpass), and curves through a lit
	tunnel under a hill. It writes the same thing a hand-built map has: Workspace.RoadRage.Roads.
	<Road>.Lane1..LaneN waypoint folders, plus StartLine / FinishLine markers. The road model's
	Features attribute ("bridge:1012-1332;...") lets RoadNetwork.featureAt() name each stretch.

	Every lane gets a waypoint at the same centreline samples, so RoadNetwork can give the lanes one
	shared distance axis. Straight runs are merged into single long parts to keep the part count low.

	Set Config.Demo.BuildIfMissing = false once your own roads are set up.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local RoadLayout = require(Shared:WaitForChild("RoadLayout"))

local DemoMapBuilder = {}

local DEMO = Config.Demo
local ASPHALT = Color3.fromRGB(48, 48, 52)
local CONCRETE = Color3.fromRGB(170, 170, 165)
local DARK_CONCRETE = Color3.fromRGB(110, 110, 108)
local GRASS = Color3.fromRGB(86, 140, 70)
local STEEL = Color3.fromRGB(90, 90, 95)
local BRIDGE_RED = Color3.fromRGB(196, 72, 40)
local RAISED = 0.5 -- studs above the origin before a stretch counts as raised (gets a deck)
local PILLAR_MIN = 8 -- below this, raised road sits on a solid embankment instead of pillars
local COLLINEAR = 0.99999 -- direction dot product above which neighbouring chunks merge into one part
local MAX_PART = 2000 -- Roblox parts are at most 2048 studs long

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

local function sign(target: BasePart, face: Enum.NormalId, text: string)
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = target
end

--------------------------------------------------------------------------------------------------
-- Sampling helpers
--------------------------------------------------------------------------------------------------

local function offsetPoint(sample, lateral: number, up: number): Vector3
	return sample.position + sample.right * lateral + Vector3.yAxis * up
end

-- Interpolated centre position, forward and right at distance s.
local function frameAt(samples, s: number): CFrame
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
-- Pieces of scenery
--------------------------------------------------------------------------------------------------

local function gantry(parent: Instance, name: string, cframe: CFrame, width: number, text: string, color: Color3)
	local model = Instance.new("Model")
	model.Name = name .. "Gantry"
	part(model, "PostL", Vector3.new(2, 22, 2), cframe * CFrame.new(-width / 2 - 2, 11, 0), STEEL)
	part(model, "PostR", Vector3.new(2, 22, 2), cframe * CFrame.new(width / 2 + 2, 11, 0), STEEL)
	local board = part(model, "Sign", Vector3.new(width + 6, 6, 1), cframe * CFrame.new(0, 21, 0), color)
	board.CanCollide = false
	sign(board, Enum.NormalId.Back, text) -- drivers come from behind, so they see the Back face
	model.Parent = parent
end

local function marker(parent: Instance, name: string, cframe: CFrame, width: number)
	local p = part(parent, name, Vector3.new(width, 1, 1), cframe * CFrame.new(0, 0.5, 0), Color3.new(1, 1, 1))
	p.Transparency = 1
	decor(p)
end

-- Is there another, lower stretch of road under this point? (Keeps pillars out of the underpass.)
local function overRoad(samples, point: Vector3, fromS: number, height: number, halfWidth: number): boolean
	for _, other in samples do
		if math.abs(other.s - fromS) > 60 and other.height < height - 10 then
			local d = Vector3.new(point.X - other.position.X, 0, point.Z - other.position.Z).Magnitude
			if d < halfWidth + 10 then -- clear of the barrier, the wall and the sample spacing
				return true
			end
		end
	end
	return false
end

local function buildSupports(parent: Instance, samples, roadWidth: number, groundY: number)
	local halfWidth = roadWidth / 2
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
	-- Pillar pairs under high stretches.
	local nextS = 0
	for _, sample in samples do
		if sample.height >= PILLAR_MIN and sample.s >= nextS and sample.feature ~= "bridge" then
			nextS = sample.s + DEMO.PillarSpacing
			for _, side in { -1, 1 } do
				local top = offsetPoint(sample, side * (halfWidth - 6), -4)
				if not overRoad(samples, top, sample.s, sample.height, halfWidth) then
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
			local riverCFrame = CFrame.fromMatrix(Vector3.new(mid.Position.X, groundY - 0.3, mid.Position.Z), across, Vector3.yAxis)
			local water = part(parent, "River", Vector3.new(1100, 1, math.min(160, toS - fromS - 80)), riverCFrame, Color3.fromRGB(45, 120, 185), Enum.Material.Glass)
			water.Transparency = 0.15
			water.Reflectance = 0.2
			water.CanCollide = false
		end
	end
end

local function buildGround(parent: Instance, samples, groundY: number)
	local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
	for _, sample in samples do
		minX, maxX = math.min(minX, sample.position.X), math.max(maxX, sample.position.X)
		minZ, maxZ = math.min(minZ, sample.position.Z), math.max(maxZ, sample.position.Z)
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

-- Warns about stretches that cross too close in height (a layout mistake, not a runtime problem).
local function checkClearance(samples, roadWidth: number)
	for i = 1, #samples, 2 do
		local a = samples[i]
		for j = i + 2, #samples, 2 do
			local b = samples[j]
			if b.s - a.s > roadWidth * 3 then
				local d = Vector3.new(a.position.X - b.position.X, 0, a.position.Z - b.position.Z).Magnitude
				if d < roadWidth and math.abs(a.height - b.height) < DEMO.MinRoadGap then
					warn(string.format(
						"[RoadRage] RoadLayout: the road at %d and %d studs crosses with only %.1f studs of height between them",
						math.floor(a.s), math.floor(b.s), math.abs(a.height - b.height)
					))
					return
				end
			end
		end
	end
end

-- "bridge:1012-1332;tunnel:4900-5574;raised:..." Raised road with no other feature is "raised",
-- so freight trains (which need open ground) stay off ramps and the loop.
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

	local layoutName = DEMO.Layout or "Winding"
	local pieces = RoadLayout.Layouts[layoutName]
	if not pieces then
		warn("[RoadRage] Config.Demo.Layout = \"" .. tostring(layoutName) .. "\" isn't in RoadLayout.Layouts; using Winding")
		layoutName = "Winding"
		pieces = RoadLayout.Layouts.Winding
	end
	local origin = DEMO.Origin
	local groundY = origin.Y
	local samples = RoadLayout.sample(pieces, origin, DEMO.Heading, DEMO.Step)
	local length = samples[#samples].s

	local laneWidth = Config.Map.LaneWidth
	local lanesWidth = DEMO.Lanes * laneWidth
	local roadWidth = lanesWidth + DEMO.Shoulder * 2

	local root = existingRoot or Instance.new("Folder")
	root.Name = Config.Map.RootFolderName
	local roads = Instance.new("Folder")
	roads.Name = Config.Map.RoadsFolderName
	local road = Instance.new("Model")
	road.Name = if layoutName == "Straight" then "DemoHighway" else "DemoRoad"
	road:SetAttribute("SpeedLimit", Config.Map.DefaultSpeedLimit)
	road:SetAttribute("Features", featureString(samples))
	local scenery = Instance.new("Folder")
	scenery.Name = "DemoScenery"

	-- Asphalt (top surface on the road line), barriers, invisible walls, edge lines.
	strip(scenery, samples, { name = "Asphalt", width = roadWidth, thickness = 1, color = ASPHALT, material = Enum.Material.Asphalt })
	for _, side in { -1, 1 } do
		strip(scenery, samples, {
			name = "Barrier",
			lateral = side * (roadWidth / 2 + 1),
			top = 3,
			width = 2,
			thickness = 3,
			color = CONCRETE,
			material = Enum.Material.Concrete,
		})
		strip(scenery, samples, {
			name = "InvisibleWall",
			lateral = side * (roadWidth / 2 + 1),
			top = DEMO.WallHeight,
			width = 2,
			thickness = DEMO.WallHeight - 3,
			color = Color3.new(1, 1, 1),
			transparency = 1,
			include = function(i)
				return segmentFeature(samples, i) ~= "tunnel"
			end,
		})
		strip(scenery, samples, {
			name = "EdgeLine",
			lateral = side * lanesWidth / 2,
			top = 0.05,
			width = 0.6,
			thickness = 0.1,
			color = if side < 0 then Color3.fromRGB(240, 200, 40) else Color3.new(1, 1, 1),
			decor = true,
		})
	end

	-- Dashed lane dividers.
	for i = 1, DEMO.Lanes - 1 do
		local x = -lanesWidth / 2 + i * laneWidth
		for s = 10, length - 10, 40 do
			local dash = part(scenery, "Dash", Vector3.new(0.5, 0.1, 12), frameAt(samples, s) * CFrame.new(x, 0.03, 0), Color3.new(1, 1, 1))
			decor(dash)
		end
	end

	buildSupports(scenery, samples, roadWidth, groundY)
	buildTunnel(scenery, samples, roadWidth)
	buildBridge(scenery, samples, roadWidth, groundY)
	if DEMO.BuildGround then
		buildGround(scenery, samples, groundY)
	end

	-- Lane waypoints: one per centreline sample where the road bends or changes slope (every lane
	-- at the same samples, so the lanes share one distance axis). Lane1 is on the left.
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
	for laneIndex = 1, DEMO.Lanes do
		local lane = Instance.new("Folder")
		lane.Name = "Lane" .. laneIndex
		local x = -lanesWidth / 2 + (laneIndex - 0.5) * laneWidth
		local index = 1
		for i, sample in samples do
			if keep[i] then
				local waypoint = part(lane, tostring(index), Vector3.new(1, 1, 1), CFrame.new(offsetPoint(sample, x, 0.5)), Color3.fromRGB(0, 255, 120))
				decor(waypoint)
				waypoint.Transparency = 0.5
				index += 1
			end
		end
		lane.Parent = road
	end

	gantry(scenery, "Start", frameAt(samples, Config.Commute.StartOffset), roadWidth, "ON-RAMP ➜ CLOCK IN ⏱️", Color3.fromRGB(20, 110, 60))
	gantry(scenery, "Finish", frameAt(samples, length - Config.Commute.FinishOffset), roadWidth, "EXIT 42 • WORK 🏢", Color3.fromRGB(30, 80, 170))
	marker(root, "StartLine", frameAt(samples, Config.Commute.StartOffset), roadWidth)
	marker(root, "FinishLine", frameAt(samples, length - Config.Commute.FinishOffset), roadWidth)

	checkClearance(samples, roadWidth)

	road.Parent = roads
	roads.Parent = root
	scenery.Parent = root
	root.Parent = workspace
	print(string.format(
		"[RoadRage] Built the %s demo road (%d studs) at %s. Set Config.Demo.BuildIfMissing = false once your own roads are set up.",
		layoutName,
		math.floor(length),
		tostring(origin)
	))
	return true
end

return DemoMapBuilder
