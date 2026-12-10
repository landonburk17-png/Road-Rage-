--[[
	WorldBuilder: fills the land around the roads with a world worth looking at from the jam. A
	helper for WorldService, run once when the server starts (in small batches, so it never freezes
	the server). Everything goes in Workspace.RoadRage.World.

	What it builds, in this order (big things first, so they get the room they need):
	  0. The plan's land is reserved (WorldParcels.reserve, from shared/WorldPlan): the planned
	     town's streets, rows of lots and one-off places. Nothing is built yet; from here on `fits`
	     keeps everything below off that land.
	  1. A landmark per zone (WorldCatalog.Zones, or LoopZones when the main road is a loop): water
	     tower, factory, stadium, donut shop, Ferris wheel, wind farm, the ROAD RAGE CITY sign on the
	     hill. A zone with no landmark gets none.
	  2. Streetlights and billboards along the main road.
	  3. A commuter rail line beside the longest free stretch of the jam (AmbientController runs the
	     trains on it).
	  4. The demo river, carried across the whole map.
	  5. The planned town (WorldParcels.fill): scenery streets (and their gated stubs to the jam)
	     into World.Streets; shops with their
	     car parks, houses on lots, the parking garages, the drive-in, the marina and the lots that
	     belong to a landmark into World.Parcels. Houses, shops, gas stations and parking lots are
	     never scattered any more: they only exist where the plan puts them.
	  6. Props scattered in a band along the road, themed by zone (trees, bushes, rocks, warehouses,
	     fields...), then sparser props on the open land between roads (World.Scenery).
	  7. Terrain ground, hills and far mountains round the edge.

	It works on any map, not only the demo one: a spot is used only when a ray down from the sky
	lands on the ground (Terrain, or a big flat part like the demo Ground or a baseplate) and nothing
	else (roads, walls, buildings, other props, RageCity, the lobby) is inside the prop's footprint.
	Terrain and landmarks also keep Config.World.KeepClear studs from any part that isn't ours. The
	plan is only for the City loop (WorldPlan.Maps); any other map gets steps 1 to 4, 6 and 7.

	Moving and glowing things are tagged for the clients (WorldController / AmbientController /
	ParkadeController), which animate them locally so nothing moving is sent over the network:
	  RoadRageGlow       turns Neon at night (windows, lamp heads, signs); attribute NightColor
	  RoadRageLamp       a streetlight head: the closest ones also get a real light at night
	  RoadRageBillboard  a SurfaceGui TextLabel that cycles WorldCatalog.BillboardJokes
	  RoadRageSpin       a Model that turns round its pivot (attributes Axis "Y"/"Z", Speed rad/s);
	                     parts named Gondola stay upright
	  RoadRageBlink      a red aviation light that blinks
	  RoadRageWet        planned asphalt (streets, car parks) that darkens in the rain (WorldKit)
	  RoadRageGarage / RoadRageGarageDoor   a parking garage and its OUT door (WorldVenues;
	                     ParkadeService feeds NPC cars out of the door)
	Data the clients need without every part streamed in goes on ReplicatedStorage.RoadRageWorld as
	attributes: TrainPath ("x,y,z;x,y,z;..."), RiverA / RiverB / RiverWidth / RiverY, DowntownMin /
	DowntownMax (the box round district "Downtown"'s streets), UptownMin / UptownMax (district "Uptown",
	when the map has it), MapMin / MapMax (the box round every road), Sidewalks ("x,y,z,x,y,z;..."
	segments, every city's) and SideStreets (the plan's scenery streets and gated joins as built,
	written by WorldParcels.fill; StreetTrafficController drives local cars on them).

	Part budget (Config.World): the plan is capped by Plan.MaxParts (about 2,600 parts as planned),
	the scatter by MaxProps props (2 to 4 parts each), landmarks and roadside furniture are about
	500, and the scatter also stops when the whole World folder reaches PartBudget. The build prints
	the count and warns when it is over. Small details have CanCollide, CanQuery and CastShadow off;
	landmarks that must always show on the skyline are Persistent models, everything else streams
	normally.

	WorldParcels (and what it requires: WorldBuildings, WorldVenues, WorldKit) must never require
	this module, TrafficService or CityService: TrafficService requires this one.
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local WorldParcels = require(script.Parent:WaitForChild("WorldParcels"))

local WorldBuilder = {}

local W = Config.World
local LANE_WIDTH = Config.Map.LaneWidth
local PALETTES = WorldCatalog.Palettes

local TAGS = {
	Glow = "RoadRageGlow",
	Lamp = "RoadRageLamp",
	Billboard = "RoadRageBillboard",
	Spin = "RoadRageSpin",
	Blink = "RoadRageBlink",
}
WorldBuilder.Tags = TAGS

local SMOOTH = Enum.Material.SmoothPlastic
local WOOD = Color3.fromRGB(105, 75, 50)
local STEEL = Color3.fromRGB(95, 98, 105)
local CONCRETE = Color3.fromRGB(175, 172, 165)
local WHITE = Color3.fromRGB(240, 240, 238)
local WINDOW_DAY = Color3.fromRGB(60, 80, 105)
local WINDOW_NIGHT = Color3.fromRGB(255, 214, 140)
local SMOKE_TEXTURE = "rbxasset://textures/particles/smoke_main.dds"
local PLACE_CELL = 48 -- studs, grid for our own footprints
local FRAME_BUDGET = 0.008 -- seconds of building per server frame before it yields

local rng: Random = Random.new(1)
local worldFolder: Folder? = nil
local dataFolder: Instance? = nil
local placed: { [string]: { { number } } } = {} -- own footprints: cell -> { { x, z, r } }
local rayParams = RaycastParams.new()
local overlapParams = OverlapParams.new()
local propCount = 0
local sinceYield = 0
local scatterFull = false -- the World folder reached Config.World.PartBudget: no more scattered props
local PART_CHECK_EVERY = 50 -- props between two counts of the folder's parts (a count walks every instance)

--------------------------------------------------------------------------------------------------
-- Part helpers
--------------------------------------------------------------------------------------------------

local function newPart(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanTouch = false
	if shape then
		p.Shape = shape
	end
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or SMOOTH
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

-- Small details: no collisions, no queries, no shadow (cheaper on phones).
local function detail(p: BasePart): BasePart
	p.CanCollide = false
	p.CanQuery = false
	p.CastShadow = false
	return p
end

-- An upright cylinder standing on `base` (Roblox cylinders lie along X, so turn it up).
local function cylinder(parent: Instance, name: string, height: number, diameter: number, base: CFrame, color: Color3, material: Enum.Material?): Part
	return newPart(parent, name, Vector3.new(height, diameter, diameter), base * CFrame.new(0, height / 2, 0) * CFrame.Angles(0, 0, math.rad(90)), color, material, Enum.PartType.Cylinder)
end

local function ball(parent: Instance, name: string, diameter: number, cframe: CFrame, color: Color3, material: Enum.Material?): Part
	return newPart(parent, name, Vector3.new(diameter, diameter, diameter), cframe, color, material, Enum.PartType.Ball)
end

-- A gable roof from one block turned 45 degrees: the top half pokes out of the body as a ridge
-- running along the body's X axis, the bottom half hides inside it. `top` is the centre of the
-- body's top face, `width` the roof's length along X, `depth` the body depth it spans. Keep
-- `width` a hair inside the body: the hidden lower half would poke out of the end walls otherwise.
local function gable(parent: Instance, top: CFrame, width: number, depth: number, color: Color3): Part
	local side = depth / math.sqrt(2)
	return newPart(parent, "Roof", Vector3.new(width, side, side), top * CFrame.Angles(math.rad(45), 0, 0), color, Enum.Material.Slate)
end

local function glow(p: BasePart, nightColor: Color3?)
	p:SetAttribute("NightColor", nightColor or WINDOW_NIGHT)
	CollectionService:AddTag(p, TAGS.Glow)
end

-- Text on one face of a part. LightInfluence 0 keeps it readable at night, like a lit sign.
local function signText(target: BasePart, face: Enum.NormalId, text: string, color: Color3?, font: Enum.Font?, maxDistance: number?, pixelsPerStud: number?): TextLabel
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	-- TextScaled stops at font size 100, so a big board needs fewer pixels per stud for its
	-- letters to fill it (100 px at 16 per stud is only 6 studs tall).
	gui.PixelsPerStud = pixelsPerStud or 16
	gui.LightInfluence = 0
	gui.MaxDistance = maxDistance or 700 -- 0 = always drawn (landmarks on the skyline)
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = color or WHITE
	label.Font = font or Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = target
	return label
end

local function newModel(name: string): Model
	local m = Instance.new("Model")
	m.Name = name
	return m
end

local function pick<T>(list: { T }): T
	return list[rng:NextInteger(1, #list)]
end

local function smokeAt(parent: BasePart, offset: Vector3, size: number)
	local attachment = Instance.new("Attachment")
	attachment.Position = offset
	attachment.Parent = parent
	local smoke = Instance.new("ParticleEmitter")
	smoke.Texture = SMOKE_TEXTURE
	smoke.EmissionDirection = Enum.NormalId.Right -- the stacks are cylinders, whose +X axis points up
	smoke.Rate = 3
	smoke.Lifetime = NumberRange.new(6, 9)
	smoke.Speed = NumberRange.new(4, 6)
	smoke.SpreadAngle = Vector2.new(8, 8)
	smoke.Acceleration = Vector3.new(1.5, 0.6, 0)
	smoke.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, size), NumberSequenceKeypoint.new(1, size * 4) })
	smoke.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 1) })
	smoke.Color = ColorSequence.new(Color3.fromRGB(205, 205, 205))
	smoke.LightInfluence = 1
	smoke.Rotation = NumberRange.new(0, 360)
	smoke.RotSpeed = NumberRange.new(-15, 15)
	smoke.Parent = attachment
end

--------------------------------------------------------------------------------------------------
-- Finding room
--------------------------------------------------------------------------------------------------

-- Ground = Terrain (not water), or a big flat part (the demo Ground tiles, a baseplate).
local function isGround(inst: Instance, material: Enum.Material?): boolean
	if inst:IsA("Terrain") then
		return material ~= Enum.Material.Water
	end
	if inst:IsA("BasePart") then
		-- Water is never ground: the demo river is one big flat part too.
		if inst.Name == "River" or inst.Material == Enum.Material.Glass or inst.Material == Enum.Material.Water then
			return false
		end
		local size = inst.Size
		return size.X >= 150 and size.Z >= 150 and size.Y <= 40 and math.abs(inst.CFrame.UpVector.Y) > 0.99
	end
	return false
end

-- Where a ray from high above lands, if that's open ground. nil if a road, roof, river... is in the way.
local function groundAt(x: number, z: number, nearY: number): Vector3?
	local origin = Vector3.new(x, nearY + 400, z)
	local hit = workspace:Raycast(origin, Vector3.new(0, -800, 0), rayParams)
	if hit and isGround(hit.Instance, hit.Material) and math.abs(hit.Position.Y - nearY) < 60 then
		return hit.Position
	end
	return nil
end

-- Yields once this frame's share of build time is used up, counting failed attempts too, so a long
-- run of spots that don't fit can't hold the server up.
local function yieldSometimes()
	if os.clock() - sinceYield > FRAME_BUDGET then
		task.wait()
		sinceYield = os.clock()
	end
end

local function cellKey(x: number, z: number): string
	return math.floor(x / PLACE_CELL) .. "," .. math.floor(z / PLACE_CELL)
end

local function ownClash(x: number, z: number, r: number): boolean
	local cx, cz = math.floor(x / PLACE_CELL), math.floor(z / PLACE_CELL)
	local reach = math.ceil((r + 60) / PLACE_CELL)
	for i = cx - reach, cx + reach do
		for j = cz - reach, cz + reach do
			local list = placed[i .. "," .. j]
			if list then
				for _, other in list do
					local dx, dz = other[1] - x, other[2] - z
					local min = other[3] + r
					if dx * dx + dz * dz < min * min then
						return true
					end
				end
			end
		end
	end
	return false
end

local function remember(x: number, z: number, r: number)
	local key = cellKey(x, z)
	local list = placed[key]
	if not list then
		list = {}
		placed[key] = list
	end
	table.insert(list, { x, z, r })
end

-- Is anything that isn't ground inside this box?
local function boxBlocked(cframe: CFrame, size: Vector3): boolean
	for _, p in workspace:GetPartBoundsInBox(cframe, size, overlapParams) do
		if not isGround(p) then
			return true
		end
	end
	return false
end

-- Other people's builds: one box per top-level Workspace child that isn't ours (RageCity, the party
-- lobby, a baseplate...). Terrain and landmarks keep Config.World.KeepClear studs away from them.
local foreign: { { min: Vector3, max: Vector3, name: string } } = {}

local function measureForeign(root: Instance)
	foreign = {}
	local skip = { [root] = true, [workspace.Terrain] = true }
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		skip[rageCars] = true
	end
	for _, player in Players:GetPlayers() do
		if player.Character then
			skip[player.Character] = true
		end
	end
	for _, child in workspace:GetChildren() do
		if not skip[child] and not child:IsA("Camera") then
			local minV, maxV = nil, nil
			local list = child:GetDescendants()
			table.insert(list, child)
			for i, p in list do
				if p:IsA("BasePart") then
					-- Axis-aligned extents of the (possibly turned) part.
					local cf, size = p.CFrame, p.Size / 2
					local half = Vector3.new(
						math.abs(cf.XVector.X) * size.X + math.abs(cf.YVector.X) * size.Y + math.abs(cf.ZVector.X) * size.Z,
						math.abs(cf.XVector.Y) * size.X + math.abs(cf.YVector.Y) * size.Y + math.abs(cf.ZVector.Y) * size.Z,
						math.abs(cf.XVector.Z) * size.X + math.abs(cf.YVector.Z) * size.Y + math.abs(cf.ZVector.Z) * size.Z
					)
					local lo, hi = cf.Position - half, cf.Position + half
					minV = if minV then minV:Min(lo) else lo
					maxV = if maxV then maxV:Max(hi) else hi
				end
				if i % 2000 == 0 then
					task.wait()
				end
			end
			if minV and maxV then
				table.insert(foreign, { min = minV, max = maxV, name = child.Name })
			end
		end
	end
end

-- Would a circle of this radius round `point` come within KeepClear of someone else's build?
local function nearForeign(point: Vector3, radius: number): boolean
	local reach = radius + W.KeepClear
	for _, box in foreign do
		local dx = math.max(box.min.X - point.X, 0, point.X - box.max.X)
		local dz = math.max(box.min.Z - point.Z, 0, point.Z - box.max.Z)
		if dx * dx + dz * dz < reach * reach then
			return true
		end
	end
	return false
end

-- Can a footprint of radius r and this height stand at (x, z)? Returns the ground point if so.
local function fits(x: number, z: number, r: number, height: number, nearY: number, pad: number?): Vector3?
	yieldSometimes()
	if ownClash(x, z, r) then
		return nil
	end
	-- Land the plan has reserved for a street or a parcel (false until WorldParcels.reserve has run).
	-- Landmarks, billboards, the rail line and the scatter all come through here, so all stay off it.
	if WorldParcels.contains(x, z, r) then
		return nil
	end
	local ground = groundAt(x, z, nearY)
	if not ground then
		return nil
	end
	-- The corners must be on ground too (no hanging over a river bank or a road edge).
	for _, offset in { Vector3.new(r, 0, 0), Vector3.new(-r, 0, 0), Vector3.new(0, 0, r), Vector3.new(0, 0, -r) } do
		local corner = groundAt(x + offset.X, z + offset.Z, nearY)
		if not corner or math.abs(corner.Y - ground.Y) > 3 then
			return nil
		end
	end
	local side = (r + (pad or 4)) * 2
	if boxBlocked(CFrame.new(ground + Vector3.new(0, height / 2 + 0.6, 0)), Vector3.new(side, height + 1, side)) then
		return nil
	end
	return ground
end


--------------------------------------------------------------------------------------------------
-- Props. Each builder gets a model and a base CFrame on the ground whose LookVector faces the road.
--------------------------------------------------------------------------------------------------

local function window(m: Model, cframe: CFrame, size: Vector3)
	local p = detail(newPart(m, "Window", size, cframe, WINDOW_DAY, Enum.Material.Glass))
	if rng:NextNumber() < 0.7 then
		glow(p)
	end
end

local PROPS = {}

PROPS.Tree = {
	radius = 6,
	height = 24,
	build = function(m: Model, base: CFrame)
		local h = rng:NextNumber(6, 10)
		detail(cylinder(m, "Trunk", h, 1.4, base, WOOD, Enum.Material.Wood))
		local size = rng:NextNumber(8, 12)
		local color = if rng:NextNumber() < 0.12 then PALETTES.Leaves[5] else PALETTES.Leaves[rng:NextInteger(1, 4)]
		ball(m, "Leaves", size, base * CFrame.new(0, h + size * 0.3, 0), color, Enum.Material.Grass)
		if rng:NextNumber() < 0.5 then
			local small = size * 0.65
			detail(ball(m, "Leaves", small, base * CFrame.new(rng:NextNumber(-2, 2), h + size * 0.55, rng:NextNumber(-2, 2)), color, Enum.Material.Grass))
		end
	end,
}

PROPS.Bush = {
	radius = 3,
	height = 5,
	build = function(m: Model, base: CFrame)
		local size = rng:NextNumber(3.5, 6)
		detail(ball(m, "Bush", size, base * CFrame.new(0, size * 0.25, 0), PALETTES.Leaves[rng:NextInteger(1, 4)], Enum.Material.Grass))
	end,
}

PROPS.Pine = {
	radius = 5,
	height = 24,
	build = function(m: Model, base: CFrame)
		local scale = rng:NextNumber(0.8, 1.4)
		detail(cylinder(m, "Trunk", 4 * scale, 1.2 * scale, base, WOOD, Enum.Material.Wood))
		local green = Color3.fromRGB(40, rng:NextInteger(85, 105), 60)
		for tier = 0, 2 do
			local d = (9 - tier * 2.6) * scale
			local p = cylinder(m, "Needles", 4 * scale, d, base * CFrame.new(0, (3 + tier * 3.6) * scale, 0), green, Enum.Material.Grass)
			if tier > 0 then
				detail(p)
			end
		end
	end,
}

PROPS.Rock = {
	radius = 5,
	height = 8,
	build = function(m: Model, base: CFrame)
		local gray = Color3.fromRGB(120, 118, 112)
		for _ = 1, rng:NextInteger(1, 2) do
			local size = Vector3.new(rng:NextNumber(4, 9), rng:NextNumber(3, 7), rng:NextNumber(4, 9))
			local cf = base * CFrame.new(rng:NextNumber(-2, 2), size.Y * 0.3, rng:NextNumber(-2, 2)) * CFrame.Angles(rng:NextNumber(-0.4, 0.4), rng:NextNumber(0, 6.28), rng:NextNumber(-0.4, 0.4))
			newPart(m, "Rock", size, cf, gray, Enum.Material.Slate)
		end
	end,
}

PROPS.Warehouse = {
	radius = 22,
	height = 22,
	build = function(m: Model, base: CFrame)
		local w, d, h = rng:NextNumber(30, 40), rng:NextNumber(22, 28), rng:NextNumber(14, 18)
		local colors = { Color3.fromRGB(150, 155, 160), Color3.fromRGB(110, 130, 150), Color3.fromRGB(170, 150, 120) }
		newPart(m, "Warehouse", Vector3.new(w, h, d), base * CFrame.new(0, h / 2, 0), pick(colors), Enum.Material.Metal)
		detail(newPart(m, "RoofEdge", Vector3.new(w + 1, 1, d + 1), base * CFrame.new(0, h + 0.5, 0), Color3.fromRGB(80, 80, 85), Enum.Material.Metal))
		detail(newPart(m, "RollDoor", Vector3.new(8, 9, 0.3), base * CFrame.new(w * 0.2, 4.5, -d / 2 - 0.1), Color3.fromRGB(200, 170, 60), Enum.Material.DiamondPlate))
		window(m, base * CFrame.new(-w * 0.2, h - 3, -d / 2 - 0.1), Vector3.new(w * 0.4, 2, 0.3))
	end,
}

PROPS.Containers = {
	radius = 13,
	height = 27,
	build = function(m: Model, base: CFrame)
		for column = 0, 1 do
			for level = 0, rng:NextInteger(0, 2) do
				local cf = base * CFrame.new((column - 0.5) * 8.4, 4.25 + level * 8.5, 0) * CFrame.Angles(0, rng:NextNumber(-0.04, 0.04), 0)
				-- Plain Metal: CorrodedMetal's rust pattern read as camouflage in Studio.
				newPart(m, "Container", Vector3.new(8, 8.5, 20), cf, pick(PALETTES.Container), Enum.Material.Metal)
			end
		end
	end,
}

PROPS.Smokestack = {
	radius = 6,
	height = 62,
	build = function(m: Model, base: CFrame)
		local h = rng:NextNumber(42, 58)
		local stack = cylinder(m, "Smokestack", h, 7, base, Color3.fromRGB(160, 75, 60), Enum.Material.Brick)
		detail(cylinder(m, "Band", 3, 7.4, base * CFrame.new(0, h - 6, 0), WHITE))
		if rng:NextNumber() < 0.6 then
			smokeAt(stack, Vector3.new(h / 2, 0, 0), 4) -- the cylinder's X axis points up
		end
	end,
}

PROPS.Field = {
	radius = 21,
	height = 3,
	build = function(m: Model, base: CFrame)
		local w, d = rng:NextNumber(30, 38), rng:NextNumber(24, 30)
		detail(newPart(m, "Soil", Vector3.new(w, 0.4, d), base * CFrame.new(0, 0.2, 0), Color3.fromRGB(120, 90, 60), Enum.Material.Ground))
		local crop = pick(PALETTES.Crop)
		for row = 0, 3 do
			local z = -d / 2 + d * (row + 0.5) / 4
			detail(newPart(m, "Crop", Vector3.new(w - 2, rng:NextNumber(1, 2.2), d / 6), base * CFrame.new(0, 0.9, z), crop, Enum.Material.Grass))
		end
	end,
}

PROPS.Barn = {
	radius = 14,
	height = 20,
	build = function(m: Model, base: CFrame)
		local w, d, h = 16, 22, 12
		newPart(m, "Barn", Vector3.new(w, h, d), base * CFrame.new(0, h / 2, 0) * CFrame.Angles(0, math.rad(90), 0), Color3.fromRGB(170, 45, 40), Enum.Material.WoodPlanks)
		-- The body is turned 90 degrees, so it spans d along the base's X and w along its Z.
		gable(m, base * CFrame.new(0, h, 0), d - 0.1, w + 1.2, Color3.fromRGB(70, 60, 55))
		detail(newPart(m, "BarnDoor", Vector3.new(7, 8, 0.3), base * CFrame.new(0, 4, -w / 2 - 0.1), WHITE, Enum.Material.WoodPlanks))
	end,
}

PROPS.Silo = {
	radius = 5,
	height = 32,
	build = function(m: Model, base: CFrame)
		local h = rng:NextNumber(20, 28)
		cylinder(m, "Silo", h, 8, base, Color3.fromRGB(200, 200, 195), Enum.Material.Metal)
		detail(ball(m, "Dome", 8, base * CFrame.new(0, h, 0), Color3.fromRGB(150, 155, 160), Enum.Material.Metal))
	end,
}

-- A wind turbine. The rotor is its own Model tagged RoadRageSpin round its LookVector (axis "Z").
local function turbine(m: Model, base: CFrame, scale: number)
	local towerH = 52 * scale
	cylinder(m, "Tower", towerH, 3 * scale, base, WHITE)
	local nacelleCF = base * CFrame.new(0, towerH + 1.5 * scale, 0)
	detail(newPart(m, "Nacelle", Vector3.new(3 * scale, 3 * scale, 7 * scale), nacelleCF * CFrame.new(0, 0, 1.5 * scale), WHITE))
	local rotor = newModel("Rotor")
	local hubCF = nacelleCF * CFrame.new(0, 0, -2.5 * scale)
	local hub = detail(newPart(rotor, "Hub", Vector3.new(2.6, 2.6, 2.6) * scale, hubCF, WHITE)) :: BasePart
	for k = 0, 2 do
		local angle = k * math.pi * 2 / 3
		detail(newPart(rotor, "Blade", Vector3.new(1.6 * scale, 22 * scale, 0.5 * scale), hubCF * CFrame.Angles(0, 0, angle) * CFrame.new(0, 11 * scale, 0), WHITE))
	end
	rotor.PrimaryPart = hub
	rotor:SetAttribute("Axis", "Z")
	rotor:SetAttribute("Speed", rng:NextNumber(0.7, 1.1) / scale)
	rotor.Parent = m
	CollectionService:AddTag(rotor, TAGS.Spin)
	local blink = detail(newPart(m, "AirLight", Vector3.new(0.8, 0.8, 0.8) * scale, nacelleCF * CFrame.new(0, 1.8 * scale, 3 * scale), Color3.fromRGB(120, 20, 20))) :: BasePart
	CollectionService:AddTag(blink, TAGS.Blink)
end

PROPS.WindTurbine = {
	radius = 12,
	height = 76,
	build = function(m: Model, base: CFrame)
		turbine(m, base, 1)
	end,
	animated = true,
}

--------------------------------------------------------------------------------------------------
-- Landmarks: one per zone, big enough to read from across the map.
--------------------------------------------------------------------------------------------------

local LANDMARKS = {}

LANDMARKS.WaterTower = {
	radius = 16,
	height = 80,
	build = function(m: Model, base: CFrame)
		for _, x in { -7, 7 } do
			for _, z in { -7, 7 } do
				newPart(m, "Leg", Vector3.new(1.6, 46, 1.6), base * CFrame.new(x, 23, z), STEEL, Enum.Material.Metal)
			end
		end
		detail(newPart(m, "Brace", Vector3.new(15.6, 1, 15.6), base * CFrame.new(0, 22, 0), STEEL, Enum.Material.Metal))
		local tankBase = base * CFrame.new(0, 45, 0)
		cylinder(m, "Tank", 16, 24, tankBase, Color3.fromRGB(120, 175, 215), Enum.Material.Metal)
		cylinder(m, "TankTop", 4, 18, tankBase * CFrame.new(0, 16, 0), Color3.fromRGB(100, 150, 190), Enum.Material.Metal)
		-- Clear of the round tank (radius 12), so its curve doesn't cover the middle letters.
		local band = detail(newPart(m, "Name", Vector3.new(16, 6, 0.4), tankBase * CFrame.new(0, 8, -12.4), Color3.fromRGB(120, 175, 215), Enum.Material.Metal)) :: BasePart
		signText(band, Enum.NormalId.Front, WorldCatalog.Text.WaterTower, WHITE, nil, 0)
		local light = detail(ball(m, "AirLight", 1.4, tankBase * CFrame.new(0, 21, 0), Color3.fromRGB(120, 20, 20))) :: BasePart
		CollectionService:AddTag(light, TAGS.Blink)
	end,
}

LANDMARKS.Factory = {
	radius = 38,
	height = 90,
	build = function(m: Model, base: CFrame)
		local w, d, h = 64, 40, 24
		newPart(m, "Hall", Vector3.new(w, h, d), base * CFrame.new(0, h / 2, 0), Color3.fromRGB(150, 85, 70), Enum.Material.Brick)
		for k = -1, 1 do
			-- Sawtooth roof: three ridges across the hall.
			gable(m, base * CFrame.new(k * w / 3, h, 0) * CFrame.Angles(0, math.rad(90), 0), d - 0.1, w / 3, Color3.fromRGB(85, 90, 95))
		end
		for k = 0, 2 do
			window(m, base * CFrame.new(-w / 2 + w * (k + 0.5) / 3, h * 0.6, -d / 2 - 0.1), Vector3.new(w / 4, 5, 0.3))
		end
		for _, x in { -20, 20 } do
			local stackBase = base * CFrame.new(x, 0, d / 2 + 8)
			local stack = cylinder(m, "Smokestack", 82, 9, stackBase, Color3.fromRGB(165, 70, 55), Enum.Material.Brick)
			detail(cylinder(m, "Band", 4, 9.6, stackBase * CFrame.new(0, 72, 0), WHITE))
			smokeAt(stack, Vector3.new(41, 0, 0), 6)
			local light = detail(ball(m, "AirLight", 1.4, stackBase * CFrame.new(0, 83, 0), Color3.fromRGB(120, 20, 20))) :: BasePart
			CollectionService:AddTag(light, TAGS.Blink)
		end
		-- Just in front of the gable ends, so the sawtooth roof doesn't hide it.
		local board = detail(newPart(m, "Sign", Vector3.new(36, 7, 0.6), base * CFrame.new(0, h + 4.5, -d / 2 - 0.3), Color3.fromRGB(40, 40, 45))) :: BasePart
		signText(board, Enum.NormalId.Front, WorldCatalog.Text.Factory, Color3.fromRGB(255, 200, 60), nil, 0)
	end,
}

LANDMARKS.Stadium = {
	radius = 72,
	height = 46,
	build = function(m: Model, base: CFrame)
		local R, segments = 58, 18
		local field = newPart(m, "Field", Vector3.new(0.6, R * 2 - 6, R * 2 - 6), base * CFrame.new(0, 0.3, 0) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(70, 150, 60), Enum.Material.Grass, Enum.PartType.Cylinder)
		field.CastShadow = false
		detail(newPart(m, "Line", Vector3.new(1, 0.1, R * 1.6), base * CFrame.new(0, 0.65, 0), WHITE))
		-- Each ring is sized from its own outer edge, so the 18-sided ring has no gaps at the corners.
		local tanStep = math.tan(math.pi / segments)
		local standLength = 2 * (R + 18) * tanStep + 0.4
		local wallLength = 2 * (R + 20) * tanStep + 0.4
		for k = 0, segments - 1 do
			local angle = k * math.pi * 2 / segments
			local dir = Vector3.new(math.sin(angle), 0, math.cos(angle))
			-- Each stand faces the field: its LookVector points at the centre.
			local standCF = CFrame.lookAt(base.Position + dir * (R + 9), base.Position) * CFrame.new(0, 0, 0)
			local color = if k % 2 == 0 then Color3.fromRGB(240, 120, 40) else WHITE
			local stand = Instance.new("WedgePart")
			stand.Name = "Stand"
			stand.Anchored = true
			stand.CanTouch = false
			stand.Size = Vector3.new(standLength, 22, 18)
			-- A WedgePart's slope rises from its front (-Z) to its back (+Z): low by the field, high outside.
			stand.CFrame = standCF * CFrame.new(0, 11, 0)
			stand.Color = color
			stand.Material = Enum.Material.Concrete
			stand.Parent = m
			detail(newPart(m, "Wall", Vector3.new(wallLength, 30, 2), standCF * CFrame.new(0, 15, 10), Color3.fromRGB(200, 200, 205), Enum.Material.Concrete))
		end
		for k = 0, 3 do
			local angle = math.pi / 4 + k * math.pi / 2
			local dir = Vector3.new(math.sin(angle), 0, math.cos(angle))
			local foot = CFrame.lookAt(base.Position + dir * (R + 26), base.Position) -- outside the stands (R..R+19)
			newPart(m, "LightTower", Vector3.new(2, 60, 2), foot * CFrame.new(0, 30, 0), STEEL, Enum.Material.Metal)
			local head = detail(newPart(m, "Floodlight", Vector3.new(10, 5, 1.5), foot * CFrame.new(0, 61, -1) * CFrame.Angles(math.rad(-20), 0, 0), Color3.fromRGB(210, 210, 200))) :: BasePart
			glow(head, Color3.fromRGB(255, 252, 235)) -- glows only: too high up for a lamp light to reach the field
		end
		-- The big screen faces the road (the base's LookVector points at it).
		local screenCF = base * CFrame.new(0, 0, -(R + 22))
		for _, x in { -14, 14 } do
			newPart(m, "ScreenLeg", Vector3.new(2, 34, 2), screenCF * CFrame.new(x, 17, 0), STEEL, Enum.Material.Metal)
		end
		local screen = newPart(m, "Screen", Vector3.new(34, 14, 1.2), screenCF * CFrame.new(0, 38, 0), Color3.fromRGB(20, 22, 30))
		local label = signText(screen, Enum.NormalId.Front, WorldCatalog.Text.StadiumScreen, Color3.fromRGB(255, 220, 80), nil, 0)
		label.Parent:SetAttribute("Screen", true)
		CollectionService:AddTag(label, TAGS.Billboard)
	end,
}

LANDMARKS.DonutShop = {
	radius = 22,
	height = 46,
	build = function(m: Model, base: CFrame)
		local w, d, h = 26, 18, 11
		newPart(m, "Shop", Vector3.new(w, h, d), base * CFrame.new(0, h / 2, 0), Color3.fromRGB(250, 230, 235), Enum.Material.Plastic)
		detail(newPart(m, "Stripe", Vector3.new(w + 0.4, 2, d + 0.4), base * CFrame.new(0, h - 1.5, 0), Color3.fromRGB(240, 110, 160)))
		window(m, base * CFrame.new(0, 4, -d / 2 - 0.1), Vector3.new(w - 8, 4, 0.3))
		local board = detail(newPart(m, "Sign", Vector3.new(20, 4, 0.6), base * CFrame.new(0, h + 2.4, -d / 2 + 1), Color3.fromRGB(240, 110, 160))) :: BasePart
		signText(board, Enum.NormalId.Front, WorldCatalog.Text.DonutShop, nil, nil, 0)
		-- The giant donut stands on the roof facing the road and slowly turns.
		local donut = newModel("Donut")
		local centre = base * CFrame.new(0, h + 18, 0)
		local hub = detail(newPart(donut, "Hub", Vector3.new(1, 1, 1), centre, Color3.fromRGB(210, 160, 100))) :: BasePart
		hub.Transparency = 1
		local count = 14
		for k = 0, count - 1 do
			local a = k * math.pi * 2 / count
			local offset = Vector3.new(math.cos(a) * 9, math.sin(a) * 9, 0)
			ball(donut, "Dough", 8, centre * CFrame.new(offset), Color3.fromRGB(205, 150, 90), Enum.Material.SmoothPlastic)
			detail(ball(donut, "Frosting", 7, centre * CFrame.new(offset + Vector3.new(0, 0, -1.6)), Color3.fromRGB(245, 120, 175), Enum.Material.SmoothPlastic))
		end
		donut.PrimaryPart = hub
		donut:SetAttribute("Axis", "Y")
		donut:SetAttribute("Speed", 0.35)
		donut.Parent = m
		CollectionService:AddTag(donut, TAGS.Spin)
		detail(newPart(m, "DonutPost", Vector3.new(2, 9, 2), base * CFrame.new(0, h + 4.5, 0), STEEL, Enum.Material.Metal))
	end,
}

LANDMARKS.FerrisWheel = {
	radius = 36,
	height = 96,
	build = function(m: Model, base: CFrame)
		local R = 36
		local hubHeight = R + 10
		-- The wheel turns round an axle that runs across the road's view (the wheel faces the road).
		local hubCF = base * CFrame.new(0, hubHeight, 0)
		for _, z in { -6, 6 } do
			for _, side in { -1, 1 } do
				local foot = (base * CFrame.new(side * 20, 0, z)).Position
				local top = (hubCF * CFrame.new(0, 0, z)).Position
				local length = (top - foot).Magnitude
				newPart(m, "Leg", Vector3.new(2, 2, length), CFrame.lookAt((foot + top) / 2, top), STEEL, Enum.Material.Metal)
			end
		end
		detail(newPart(m, "Axle", Vector3.new(2, 2, 14), hubCF, STEEL, Enum.Material.Metal))
		local wheel = newModel("Wheel")
		local hub = detail(newPart(wheel, "Hub", Vector3.new(4, 4, 4), hubCF, WHITE)) :: BasePart
		local segments = 16
		local segLength = 2 * math.pi * R / segments + 0.8
		local rimColors = { Color3.fromRGB(255, 90, 90), Color3.fromRGB(255, 210, 70), Color3.fromRGB(90, 200, 255) }
		for k = 0, segments - 1 do
			local a = (k + 0.5) * math.pi * 2 / segments
			local rim = detail(newPart(wheel, "Rim", Vector3.new(segLength, 1.2, 1.2), hubCF * CFrame.Angles(0, 0, a) * CFrame.new(0, R, 0), WHITE)) :: BasePart
			glow(rim, rimColors[k % 3 + 1])
		end
		for k = 0, 3 do
			detail(newPart(wheel, "Spoke", Vector3.new(0.8, R * 2, 0.8), hubCF * CFrame.Angles(0, 0, k * math.pi / 4), WHITE))
		end
		local cars = 8
		for k = 0, cars - 1 do
			local a = k * math.pi * 2 / cars
			-- 2.8 studs towards the road, out of the plane of the rim and spokes.
			local spot = hubCF * CFrame.Angles(0, 0, a) * CFrame.new(0, R, -2.8)
			local gondola = newPart(wheel, "Gondola", Vector3.new(4, 4, 4), CFrame.new(spot.Position - Vector3.new(0, 2.6, 0)) * base.Rotation, rimColors[k % 3 + 1])
			gondola:SetAttribute("Hang", 2.6) -- studs below its rim point; the client keeps it hanging there
			detail(gondola)
		end
		wheel.PrimaryPart = hub
		wheel:SetAttribute("Axis", "Z")
		wheel:SetAttribute("Speed", 0.07)
		wheel.Parent = m
		CollectionService:AddTag(wheel, TAGS.Spin)
		detail(newPart(m, "Platform", Vector3.new(30, 1, 18), base * CFrame.new(0, 0.5, 0), CONCRETE, Enum.Material.Concrete))
	end,
}

LANDMARKS.WindFarm = {
	radius = 60,
	height = 140,
	build = function(m: Model, base: CFrame)
		-- The outer two share a rotor plane, so they're 88 apart: each blade reaches 39.6 at scale 1.8.
		for k = -1, 1 do
			local spot = base * CFrame.new(k * 44, 0, k * k * 14)
			local ground = groundAt(spot.Position.X, spot.Position.Z, base.Position.Y)
			if ground then
				turbine(m, CFrame.new(ground) * base.Rotation, 1.8)
			end
		end
	end,
}

LANDMARKS.HillSign = {
	radius = 64,
	height = 130,
	build = function(m: Model, base: CFrame)
		-- Big floating letters on posts, like a famous hillside sign (but ours).
		for k = -2, 2 do
			newPart(m, "Post", Vector3.new(1.4, 20, 1.4), base * CFrame.new(k * 26, 10, 0.8), STEEL, Enum.Material.Metal)
		end
		local board = newPart(m, "Letters", Vector3.new(120, 22, 0.6), base * CFrame.new(0, 18, 0), WHITE)
		board.Transparency = 1
		board.CanCollide = false
		signText(board, Enum.NormalId.Front, WorldCatalog.Text.HillSign, WHITE, Enum.Font.LuckiestGuy, 0, 4)
		-- A radio mast behind it, with a blinking light on top.
		local mastBase = base * CFrame.new(42, 0, 34)
		newPart(m, "Mast", Vector3.new(2, 120, 2), mastBase * CFrame.new(0, 60, 0), Color3.fromRGB(200, 60, 50), Enum.Material.Metal)
		for k = 1, 3 do
			detail(newPart(m, "MastBand", Vector3.new(2.4, 6, 2.4), mastBase * CFrame.new(0, k * 34, 0), WHITE, Enum.Material.Metal))
		end
		local light = detail(ball(m, "AirLight", 2, mastBase * CFrame.new(0, 121, 0), Color3.fromRGB(120, 20, 20))) :: BasePart
		CollectionService:AddTag(light, TAGS.Blink)
	end,
}

--------------------------------------------------------------------------------------------------
-- The road, as samples we can walk along
--------------------------------------------------------------------------------------------------

type Sample = { s: number, position: Vector3, forward: Vector3, right: Vector3, feature: string? }

local function roadHalf(road): number
	local shoulder = if road.kind == "highway" then Config.Demo.Shoulder elseif road.kind == "ramp" then Config.City.RampShoulder else 0
	return #road.lanes * LANE_WIDTH / 2 + shoulder
end

-- Centreline samples of a road every `step` studs (the middle of its outer lanes).
local function sampleRoad(road, step: number): { Sample }
	local list = {}
	local first, last = road.lanes[1], road.lanes[#road.lanes]
	local s = 0
	-- A ring's last sample would sit on its first (s = length is s = 0 again): stop short of it.
	while (if road.loop then s < road.length - step / 2 else s <= road.length) do
		local a = RoadNetwork.cframeAt(first, s)
		local b = RoadNetwork.cframeAt(last, s)
		local forward = a.LookVector
		local flat = Vector3.new(forward.X, 0, forward.Z)
		if flat.Magnitude > 1e-3 then
			flat = flat.Unit
			table.insert(list, {
				s = s,
				position = (a.Position + b.Position) / 2,
				forward = flat,
				right = flat:Cross(Vector3.yAxis).Unit,
				feature = RoadNetwork.featureAt(road, s),
			})
		end
		s += step
	end
	return list
end

-- The base CFrame for something at `point` that faces the road along `towards`.
local function facing(point: Vector3, towards: Vector3): CFrame
	return CFrame.lookAt(point, point + Vector3.new(towards.X, 0, towards.Z))
end

local function insideBox(point: Vector3, minV: Vector3?, maxV: Vector3?): boolean
	return minV ~= nil and maxV ~= nil and point.X > minV.X and point.X < maxV.X and point.Z > minV.Z and point.Z < maxV.Z
end

--------------------------------------------------------------------------------------------------
-- Build steps
--------------------------------------------------------------------------------------------------

-- Kinds whose builder errored once: warned about, then skipped, so one broken builder costs only
-- its own props and never the rest of the world.
local brokenKinds = {}

local function runBuilder(name: string, build, m: Model, base: CFrame): boolean
	if brokenKinds[name] then
		return false
	end
	local ok, err = pcall(build, m, base)
	if not ok then
		brokenKinds[name] = true
		warn("[RoadRage] World: the " .. name .. " builder failed, so it's skipped: " .. tostring(err))
		m:Destroy()
	end
	return ok
end

local function countParts(root: Instance): number
	local count = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			count += 1
		end
	end
	return count
end

local function placeProp(kindName: string, x: number, z: number, nearY: number, towards: Vector3, parent: Instance): boolean
	local kind = PROPS[kindName]
	if not kind or propCount >= W.MaxProps or scatterFull then
		return false
	end
	local ground = fits(x, z, kind.radius, kind.height, nearY)
	if not ground then
		return false
	end
	local m = newModel(kindName)
	-- A little random turn so rows don't look stamped, but buildings still face the road.
	local base = facing(ground, towards) * CFrame.Angles(0, rng:NextNumber(-0.25, 0.25), 0)
	if not runBuilder(kindName, kind.build, m, base) then
		return false
	end
	if kind.animated then
		m.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	end
	m.Parent = parent
	remember(ground.X, ground.Z, kind.radius)
	propCount += 1
	-- The whole world shares one part budget (phones): once the folder is full the scatter stops,
	-- whatever MaxProps still allows. The planned town is built before the scatter and has its own cap.
	if propCount % PART_CHECK_EVERY == 0 and worldFolder and countParts(worldFolder) >= W.PartBudget then
		scatterFull = true
	end
	yieldSometimes()
	return true
end

local function weightedKind(zone): string
	local total = 0
	for _, entry in zone.props do
		total += entry.weight
	end
	local roll = rng:NextNumber() * total
	for _, entry in zone.props do
		roll -= entry.weight
		if roll <= 0 then
			return entry.kind
		end
	end
	return zone.props[1].kind
end

local function buildLandmarks(samples: { Sample }, length: number, half: number, downtownCentre: Vector3?, zones)
	if not W.Landmarks then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "Landmarks"
	folder.Parent = worldFolder
	for _, zone in zones do
		local def = zone.landmark and LANDMARKS[zone.landmark]
		if def then
			local done = false
			local mid = (zone.from + zone.to) / 2
			local spread = (zone.to - zone.from) * 0.4
			for _, shift in { 0, -0.5, 0.5, -1, 1 } do
				local index = math.clamp(math.floor((mid + shift * spread) * length / (samples[2].s - samples[1].s)) + 1, 1, #samples)
				local sample = samples[index]
				-- Prefer the side away from downtown (more open land, and downtown has its own skyline).
				local sides = { 1, -1 }
				if downtownCentre and (sample.position + sample.right * 100 - downtownCentre).Magnitude < (sample.position - sample.right * 100 - downtownCentre).Magnitude then
					sides = { -1, 1 }
				end
				for _, side in sides do
					local d = half + W.BandNear + def.radius
					while d < half + W.BandFar + 250 and not done do
						local point = sample.position + sample.right * side * d
						local ground = fits(point.X, point.Z, def.radius, def.height, sample.position.Y, 8)
						if ground and not nearForeign(ground, def.radius) then
							local m = newModel(zone.landmark)
							if not runBuilder(zone.landmark, def.build, m, facing(ground, -sample.right * side)) then
								done = true -- skip this landmark rather than retry it all along the road
								break
							end
							m.ModelStreamingMode = Enum.ModelStreamingMode.Persistent
							m:SetAttribute("Zone", zone.name)
							m.Parent = folder
							remember(ground.X, ground.Z, def.radius)
							done = true
						end
						d += 24
					end
					if done then
						break
					end
				end
				if done then
					break
				end
				task.wait()
			end
			if not done then
				warn("[RoadRage] World: no room for the " .. zone.landmark .. " landmark in " .. zone.name)
			end
			task.wait()
		end
	end
end

local function buildRoadside(road, samples: { Sample }, half: number)
	-- (One folder for every road's: a city's ring adds to the loop's.)
	local folder = worldFolder:FindFirstChild("Roadside")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "Roadside"
		folder.Parent = worldFolder
	end
	local step = samples[2].s - samples[1].s
	-- Streetlights: on the ground-level stretches, alternating sides, just outside the barrier.
	local lampSide = 1
	local lastLamp = -math.huge
	local firstLamp: number? = nil
	for _, sample in samples do
		-- On a ring the last lamps come back round to the first one: leave it its room.
		local meetsFirst = road.loop and firstLamp ~= nil and (firstLamp - sample.s) % road.length < W.StreetlightSpacing * 0.6
		if sample.s - lastLamp >= W.StreetlightSpacing and sample.feature == nil and not meetsFirst then
			local base = sample.position + sample.right * lampSide * (half + 3.5)
			local ground = groundAt(base.X, base.Z, sample.position.Y)
			local hit = RoadNetwork.project(base)
			-- Not on a gated join's stub (plan land, reserved before this runs): its tip reaches the
			-- barrier, so a lamp here would stand on its asphalt in front of the closed gate. The lamp
			-- just moves on to the next sample.
			if
				ground
				and math.abs(ground.Y - sample.position.Y) < 2.5
				and (not hit or hit.road == road)
				and not ownClash(base.X, base.Z, 2)
				and not WorldParcels.contains(base.X, base.Z, 2)
			then
				local m = newModel("Streetlight")
				local cf = facing(ground, -sample.right * lampSide)
				detail(newPart(m, "Pole", Vector3.new(0.9, 22, 0.9), cf * CFrame.new(0, 11, 0), STEEL, Enum.Material.Metal))
				detail(newPart(m, "Arm", Vector3.new(0.6, 0.6, 9), cf * CFrame.new(0, 21.7, -4.2), STEEL, Enum.Material.Metal))
				local head = detail(newPart(m, "Lamp", Vector3.new(1.6, 0.6, 3), cf * CFrame.new(0, 21.3, -8.4), Color3.fromRGB(200, 200, 195))) :: BasePart
				glow(head, Color3.fromRGB(255, 220, 160))
				CollectionService:AddTag(head, TAGS.Lamp)
				m.Parent = folder
				remember(ground.X, ground.Z, 2)
				lastLamp = sample.s
				firstLamp = firstLamp or sample.s
				lampSide = -lampSide
				yieldSometimes()
			end
		end
	end
	-- Billboards facing the oncoming jam, angled a little towards the road.
	local boardSide = -1
	local s = W.BillboardSpacing * 0.5
	while s < road.length - 60 do
		local sample = samples[math.clamp(math.floor(s / step) + 1, 1, #samples)]
		local done = false
		for _, side in { boardSide, -boardSide } do
			local point = sample.position + sample.right * side * (half + 20)
			local ground = sample.feature == nil and fits(point.X, point.Z, 10, 28, sample.position.Y, 2)
			if ground then
				local m = newModel("Billboard")
				-- Facing the oncoming jam, turned a little towards the road (a positive turn would face it away).
				local cf = facing(ground, -sample.forward) * CFrame.Angles(0, -math.rad(22) * side, 0)
				for _, x in { -9, 9 } do
					detail(newPart(m, "Post", Vector3.new(1.2, 16, 1.2), cf * CFrame.new(x, 8, 0.8), STEEL, Enum.Material.Metal))
				end
				local board = newPart(m, "Board", Vector3.new(30, 11, 0.8), cf * CFrame.new(0, 20.5, 0), Color3.fromRGB(245, 240, 225))
				board.CastShadow = false
				local label = signText(board, Enum.NormalId.Front, WorldCatalog.BillboardJokes[rng:NextInteger(1, #WorldCatalog.BillboardJokes)], Color3.fromRGB(30, 30, 35))
				CollectionService:AddTag(label, TAGS.Billboard)
				m.Parent = folder
				remember(ground.X, ground.Z, 10)
				done = true
				break
			end
		end
		boardSide = -boardSide
		s += if done then W.BillboardSpacing else 60
		yieldSometimes()
	end
end

local function buildTrain(samples: { Sample }, half: number)
	if not W.Train then
		return
	end
	local stride = math.max(1, math.floor(20 / (samples[2].s - samples[1].s) + 0.5))
	local spacing = stride * (samples[2].s - samples[1].s) -- studs along the road between track points
	local best = nil
	for _, side in { -1, 1 } do
		local run = {}
		local function finish()
			if #run >= 25 and (not best or #run > #best.points) then
				best = { side = side, points = run }
			end
			run = {}
		end
		for i = 1, #samples, stride do
			local sample = samples[i]
			local point = sample.position + sample.right * side * (half + W.TrainOffset)
			local ground = sample.feature == nil and fits(point.X, point.Z, 7, 16, sample.position.Y, 1)
			if ground then
				-- On the inside of a bend tighter than the track's offset, the offset line folds back
				-- on itself: end the run where it stops moving forward.
				local last = run[#run]
				if last and (ground - last):Dot(sample.forward) < 1 then
					finish()
				end
				table.insert(run, ground)
				if #run * spacing >= W.TrainLength then
					finish()
				end
			else
				finish()
			end
			yieldSometimes()
		end
		finish()
	end
	if not best then
		return
	end
	local folder = Instance.new("Model")
	folder.Name = "RailLine"
	local points = best.points
	local railTop = {}
	for i, point in points do
		railTop[i] = point + Vector3.new(0, 2.1, 0) -- the rails' top face (ballast 1.6 + rail 0.5)
		-- The track is all detail parts (fits() can't see it), so reserve it densely, gaps included.
		remember(point.X, point.Z, 8)
		local nextPoint = points[i + 1]
		if nextPoint then
			local gap = (nextPoint - point).Magnitude
			for k = 1, math.floor(gap / 8) do
				local between = point:Lerp(nextPoint, k * 8 / gap)
				remember(between.X, between.Z, 8)
			end
		end
	end
	-- Merge straight runs into long parts (fewer parts), like the road builder does.
	local i = 1
	while i < #points do
		local j = i + 1
		local dir = (points[j] - points[i]).Unit
		while j < #points and (points[j + 1] - points[j]).Unit:Dot(dir) > 0.9995 do
			j += 1
		end
		local a, b = points[i], points[j]
		local length = (b - a).Magnitude + 1
		local cf = CFrame.lookAt((a + b) / 2, b)
		detail(newPart(folder, "Ballast", Vector3.new(10, 1.6, length), cf * CFrame.new(0, 0.8, 0), Color3.fromRGB(120, 110, 100), Enum.Material.Pebble))
		for _, x in { -2.4, 2.4 } do
			detail(newPart(folder, "Rail", Vector3.new(0.4, 0.5, length), cf * CFrame.new(x, 1.85, 0), Color3.fromRGB(150, 150, 155), Enum.Material.Metal))
		end
		i = j
	end
	-- Catenary poles every few points, so the line reads from the jam.
	for k = 1, #points, 4 do
		local nextPoint = points[math.min(k + 1, #points)]
		local prev = points[math.max(k - 1, 1)]
		local dir = (nextPoint - prev)
		if dir.Magnitude > 0.1 then
			local cf = CFrame.lookAt(points[k], points[k] + dir)
			detail(newPart(folder, "Pole", Vector3.new(0.6, 14, 0.6), cf * CFrame.new(6, 7, 0), STEEL, Enum.Material.Metal))
			detail(newPart(folder, "PoleArm", Vector3.new(7, 0.4, 0.4), cf * CFrame.new(3, 13.5, 0), STEEL, Enum.Material.Metal))
		end
	end
	folder.Parent = worldFolder
	local parts = {}
	for _, p in railTop do
		table.insert(parts, string.format("%.1f,%.1f,%.1f", p.X, p.Y, p.Z))
	end
	if dataFolder then
		dataFolder:SetAttribute("TrainPath", table.concat(parts, ";"))
	end
end

-- cityBoxes: { { min, max } }, every city's streets (DowntownMin/Max, UptownMin/Max): no props inside.
local function buildScatter(road, samples: { Sample }, half: number, length: number, cityBoxes, zones)
	local function inCity(point: Vector3): boolean
		for _, box in cityBoxes do
			if insideBox(point, box[1], box[2]) then
				return true
			end
		end
		return false
	end
	local folder = Instance.new("Folder")
	folder.Name = "Scenery"
	folder.Parent = worldFolder
	-- 1) The roadside band: candidates along both sides, nearest rows densest.
	local band = {}
	local step = samples[2].s - samples[1].s
	local stride = math.max(1, math.floor(W.Step / step + 0.5))
	for i = 1, #samples, stride do
		local sample = samples[i]
		local zone = WorldCatalog.zoneAt(sample.s / length, zones)
		for _, side in { -1, 1 } do
			local d = W.BandNear + rng:NextNumber(0, 10)
			while d < W.BandFar do
				local falloff = 1 - 0.6 * (d / W.BandFar)
				if rng:NextNumber() < zone.density * falloff * 0.5 then
					local point = sample.position + sample.right * side * (half + d) + sample.forward * rng:NextNumber(-W.Step, W.Step) * 0.5
					table.insert(band, { point = point, zone = zone, towards = -sample.right * side, y = sample.position.Y })
				end
				d += rng:NextNumber(20, 38)
			end
		end
	end
	-- 2) The open land between roads, sparser: a jittered grid over the map, themed by the nearest
	-- stretch of the main road.
	local fill = {}
	local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
	for _, sample in samples do
		minX, maxX = math.min(minX, sample.position.X), math.max(maxX, sample.position.X)
		minZ, maxZ = math.min(minZ, sample.position.Z), math.max(maxZ, sample.position.Z)
	end
	local coarse = {}
	for i = 1, #samples, math.max(1, math.floor(40 / step)) do
		table.insert(coarse, samples[i])
	end
	local groundY = samples[1].position.Y
	-- Stops 140 studs past the roads: the hills round the edge start further out.
	for x = minX - 140, maxX + 140, W.FillSpacing do
		for z = minZ - 140, maxZ + 140, W.FillSpacing do
			if rng:NextNumber() < W.FillOdds then
				local point = Vector3.new(x + rng:NextNumber(-25, 25), groundY, z + rng:NextNumber(-25, 25))
				local nearest, bestD = coarse[1], math.huge
				for _, sample in coarse do
					local dx, dz = sample.position.X - point.X, sample.position.Z - point.Z
					local dd = dx * dx + dz * dz
					if dd < bestD then
						nearest, bestD = sample, dd
					end
				end
				if math.sqrt(bestD) > half + W.BandFar * 0.6 then
					local towards = nearest.position - point
					table.insert(fill, { point = point, zone = WorldCatalog.zoneAt(nearest.s / length, zones), towards = towards, y = nearest.position.Y })
				end
			end
		end
	end
	local function shuffle(list)
		for i = #list, 2, -1 do
			local j = rng:NextInteger(1, i)
			list[i], list[j] = list[j], list[i]
		end
	end
	shuffle(band)
	shuffle(fill)
	local bandCap = math.floor(W.MaxProps * 0.72)
	for _, candidate in band do
		if propCount >= bandCap or scatterFull then
			break
		end
		if not inCity(candidate.point) then
			placeProp(weightedKind(candidate.zone), candidate.point.X, candidate.point.Z, candidate.y, candidate.towards, folder)
		end
	end
	for _, candidate in fill do
		if propCount >= W.MaxProps or scatterFull then
			break
		end
		if not inCity(candidate.point) then
			placeProp(weightedKind(candidate.zone), candidate.point.X, candidate.point.Z, candidate.y, candidate.towards, folder)
		end
	end
end

-- Carries the demo river on across the land in both directions until it meets a road at ground
-- level or the edge of the ground.
local function extendRiver()
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local scenery = root and root:FindFirstChild("DemoScenery")
	local river = scenery and scenery:FindFirstChild("River")
	if not (river and river:IsA("BasePart")) then
		return
	end
	local cf, size = river.CFrame, river.Size
	local along = cf.RightVector
	local ends = { [-1] = cf.Position - along * size.X / 2, [1] = cf.Position + along * size.X / 2 }
	if W.ExtendRiver then
		for _, dir in { -1, 1 } do
			local tip = ends[dir]
			for _ = 1, 40 do
				local nextTip = tip + along * dir * 100
				local mid = (tip + nextTip) / 2
				-- The probe starts a couple of studs past the tip so it doesn't touch the water already there.
				local probeMid = mid + along * dir * 2
				local probe = CFrame.fromMatrix(Vector3.new(probeMid.X, cf.Position.Y + 3, probeMid.Z), along, Vector3.yAxis)
				local edgeA = groundAt(nextTip.X + cf.LookVector.X * size.Z / 2, nextTip.Z + cf.LookVector.Z * size.Z / 2, cf.Position.Y)
				local edgeB = groundAt(nextTip.X - cf.LookVector.X * size.Z / 2, nextTip.Z - cf.LookVector.Z * size.Z / 2, cf.Position.Y)
				if not (edgeA and edgeB) or boxBlocked(probe, Vector3.new(96, 5, size.Z + 10)) then
					break
				end
				local water = river:Clone()
				water.Name = "River"
				water.Size = Vector3.new(101, size.Y, size.Z)
				water.CFrame = CFrame.fromMatrix(Vector3.new(mid.X, cf.Position.Y, mid.Z), along, Vector3.yAxis)
				water.Parent = river.Parent
				tip = nextTip
			end
			ends[dir] = tip
		end
	end
	if dataFolder then
		dataFolder:SetAttribute("RiverA", ends[-1])
		dataFolder:SetAttribute("RiverB", ends[1])
		dataFolder:SetAttribute("RiverWidth", size.Z)
		dataFolder:SetAttribute("RiverY", cf.Position.Y + size.Y / 2)
	end
end

-- Smooth terrain draws a filled block's surface about half a voxel above the block's top. Measured in
-- Studio on 2026-12-03: FillBlock tops of -2, -1, 0, 0.3, 0.7 and 1 all showed grass 2.0 studs higher,
-- so a fill topped at the Ground's 0.7 drew grass at 2.7 and buried the 1-stud asphalt.
local TERRAIN_LIFT = 2
local VOXEL = 4 -- Terrain's voxel size in studs

local function buildTerrain(samples: { Sample })
	if not (W.TerrainHills or W.TerrainGround) then
		return
	end
	local terrain = workspace.Terrain
	local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
	for _, road in RoadNetwork.getRoads() do
		for _, lane in road.lanes do
			for _, point in lane.path.points do
				minX, maxX = math.min(minX, point.X), math.max(maxX, point.X)
				minZ, maxZ = math.min(minZ, point.Z), math.max(maxZ, point.Z)
			end
		end
	end
	local root = worldFolder and worldFolder.Parent
	local scenery = root and root:FindFirstChild("DemoScenery")
	local demoGround = {}
	if scenery then
		for _, p in scenery:GetChildren() do
			if p.Name == "Ground" and p:IsA("BasePart") then
				table.insert(demoGround, p)
			end
		end
	end
	-- The ground's top: the demo Ground parts if there are any, else a ray past the roads.
	local groundY = samples[1].position.Y
	if #demoGround > 0 then
		groundY = demoGround[1].Position.Y + demoGround[1].Size.Y / 2
	else
		local probe = groundAt((minX + maxX) / 2, maxZ + 200, groundY)
		if probe then
			groundY = probe.Y
		end
	end
	-- Ground edge: the demo ground reaches 250 studs past the roads.
	local edge = 250
	minX, maxX, minZ, maxZ = minX - edge, maxX + edge, minZ - edge, maxZ + edge
	local function perimeterPoint(t: number, out: number): (Vector3, Vector3)
		-- t in 0..1 walks round the box; returns the point pushed `out` studs outward and the outward direction.
		local w, d = maxX - minX, maxZ - minZ
		local p = t * 2 * (w + d)
		if p < w then
			return Vector3.new(minX + p, groundY, minZ - out), -Vector3.zAxis
		elseif p < w + d then
			return Vector3.new(maxX + out, groundY, minZ + (p - w)), Vector3.xAxis
		elseif p < 2 * w + d then
			return Vector3.new(maxX - (p - w - d), groundY, maxZ + out), Vector3.zAxis
		end
		return Vector3.new(minX - out, groundY, maxZ - (p - 2 * w - d)), -Vector3.xAxis
	end
	local function clear(point: Vector3, radius: number): boolean
		return not nearForeign(point, radius)
	end
	-- Terrain grass instead of the demo's flat Ground parts (which stay, invisible, for collisions),
	-- and a grass apron out to the mountains so the land doesn't end at a cliff. Tiles are skipped
	-- wherever someone else's build is. Only on the demo map: a hand-built map keeps its own ground.
	local terrainGround = W.TerrainGround and #demoGround > 0
	-- The grass shows just under the old Ground top (which is 0.3 under the asphalt's top), so props
	-- and buildings stand on it and the road never shows terrain through it. Smooth terrain draws a
	-- filled block's surface about TERRAIN_LIFT above the block's top, so every fill is lowered by it:
	-- `topY` is where the fills stop, `surfaceY` is where the grass shows.
	local surfaceY = groundY - 0.1
	local topY = surfaceY - TERRAIN_LIFT
	local function fillRect(x0: number, x1: number, z0: number, z1: number)
		if x1 - x0 >= 4 and z1 - z0 >= 4 then
			terrain:FillBlock(CFrame.new((x0 + x1) / 2, topY - 4, (z0 + z1) / 2), Vector3.new(x1 - x0, 8, z1 - z0), Enum.Material.Grass)
		end
	end
	local apron = 1200
	local tile = 400
	if terrainGround or W.TerrainHills then
		for x = minX - apron, maxX + apron - 1, tile do
			for z = minZ - apron, maxZ + apron - 1, tile do
				local x1, z1 = x + tile, z + tile
				local overlapsGround = x < maxX and x1 > minX and z < maxZ and z1 > minZ
				local centre = Vector3.new(x + tile / 2, groundY, z + tile / 2)
				if terrainGround and overlapsGround then
					-- Under our own (soon hidden) Ground: always fill, or it would leave a hole.
					fillRect(x, x1, z, z1)
				elseif W.TerrainHills and clear(centre, tile * 0.71) then
					-- The apron out to the mountains: only the part of the tile outside the ground box,
					-- so a map that keeps its own ground isn't covered.
					if overlapsGround then
						fillRect(x, math.min(x1, minX), z, z1)
						fillRect(math.max(x, maxX), x1, z, z1)
						fillRect(math.max(x, minX), math.min(x1, maxX), z, math.min(z1, minZ))
						fillRect(math.max(x, minX), math.min(x1, maxX), math.max(z, maxZ), z1)
					else
						fillRect(x, x1, z, z1)
					end
				end
				task.wait()
			end
		end
	end
	if terrainGround then
		for _, p in demoGround do
			p.Transparency = 1
		end
		-- The river becomes Terrain water in a channel 2 studs below the banks. Measured in Studio
		-- (2026-12-03): FillBlock never turns solid grass into water, so the channel is emptied first,
		-- in whole voxels; water is drawn at its fill's top (no lift, unlike grass); the bed is one
		-- voxel of mud under at least one voxel of water.
		terrain.WaterColor = Color3.fromRGB(40, 105, 135)
		local waterTop = surfaceY - 2
		local bedTop = math.floor((waterTop - VOXEL) / VOXEL) * VOXEL
		local bedBottom = bedTop - VOXEL
		local carveTo = math.ceil((topY + 0.01) / VOXEL) * VOXEL
		local firstRiver: BasePart? = nil
		for _, p in (scenery :: Instance):GetChildren() do
			if p.Name == "River" and p:IsA("BasePart") then
				local flat = CFrame.fromMatrix(Vector3.new(p.Position.X, 0, p.Position.Z), p.CFrame.RightVector, Vector3.yAxis)
				local length, width = p.Size.X + 4, p.Size.Z
				terrain:FillBlock(flat + Vector3.new(0, (bedBottom + carveTo) / 2, 0), Vector3.new(length, carveTo - bedBottom, width), Enum.Material.Air)
				terrain:FillBlock(flat + Vector3.new(0, bedBottom + VOXEL / 2, 0), Vector3.new(length, VOXEL, width), Enum.Material.Mud)
				terrain:FillBlock(flat + Vector3.new(0, (bedTop + waterTop) / 2, 0), Vector3.new(length, waterTop - bedTop, width), Enum.Material.Water)
				p.Transparency = 1
				firstRiver = firstRiver or p
				task.wait()
			end
		end
		-- Boats float on RiverY, so it's the water surface as drawn, measured with a ray.
		local riverY = waterTop
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = { terrain }
		params.IgnoreWater = false
		if firstRiver then
			local at = firstRiver.Position
			local hit = workspace:Raycast(Vector3.new(at.X, surfaceY + 20, at.Z), Vector3.new(0, -40, 0), params)
			if hit and hit.Material == Enum.Material.Water then
				riverY = hit.Position.Y
			else
				warn("[RoadRage] World: the river channel has no water at its middle (found " .. (if hit then hit.Material.Name else "nothing") .. ").")
			end
		end
		if dataFolder then
			dataFolder:SetAttribute("RiverY", riverY)
		end
		-- Guard against the lift changing: if the grass shows at or above the asphalt's top, say so.
		local probe = workspace:Raycast(Vector3.new(minX + 20, surfaceY + 20, minZ + 20), Vector3.new(0, -40, 0), params)
		if probe and probe.Material ~= Enum.Material.Water and probe.Position.Y > groundY + 0.25 then
			warn(string.format("[RoadRage] World: terrain grass shows at y=%.2f, at or above the roads (ground top %.2f). Raise TERRAIN_LIFT in WorldBuilder.", probe.Position.Y, groundY))
		end
	end
	if not W.TerrainHills then
		return
	end
	-- Hills and mountains stay off the river (boats sail all the way to its ends) and off our own
	-- props and landmarks: a hill is pushed further out until its ground circle misses them.
	local riverA = dataFolder and dataFolder:GetAttribute("RiverA")
	local riverB = dataFolder and dataFolder:GetAttribute("RiverB")
	local riverHalf = ((dataFolder and dataFolder:GetAttribute("RiverWidth")) or 0) / 2
	local function nearRiver(point: Vector3, radius: number): boolean
		if typeof(riverA) ~= "Vector3" or typeof(riverB) ~= "Vector3" then
			return false
		end
		local a, b = Vector3.new(riverA.X, 0, riverA.Z), Vector3.new(riverB.X, 0, riverB.Z)
		local p = Vector3.new(point.X, 0, point.Z)
		local ab = b - a
		local t = math.clamp((p - a):Dot(ab) / math.max(ab:Dot(ab), 1), 0, 1)
		return (p - (a + ab * t)).Magnitude < radius + riverHalf + 20
	end
	local function placeBall(t: number, r: number, sink: number, shares: { number }): (Vector3?, Vector3?)
		local footprint = r * math.sqrt(1 - sink * sink)
		for _, share in shares do
			local point, out = perimeterPoint(t, share)
			if clear(point, footprint) and not nearRiver(point, footprint) and not ownClash(point.X, point.Z, footprint) then
				return point, out
			end
		end
		return nil, nil
	end
	-- Rolling hills just past the edge of the ground. (Balls sit mostly above ground: a buried half
	-- would cost voxels nobody sees.)
	for k = 1, W.HillCount do
		local r = rng:NextNumber(80, 160)
		local point, out = placeBall((k + rng:NextNumber(-0.3, 0.3)) / W.HillCount, r, 0.45, { r * 0.35, r * 0.6, r * 0.9 })
		if point and out then
			terrain:FillBall(point - Vector3.new(0, r * 0.45, 0), r, Enum.Material.Grass)
			if r > 130 and rng:NextNumber() < 0.5 then
				terrain:FillBall(point + out * r * 0.2 + Vector3.new(0, r * 0.2, 0), r * 0.4, Enum.Material.Rock)
			end
		end
		task.wait()
	end
	-- Far mountains with snowy tops, for the skyline.
	for k = 1, W.MountainCount do
		local r = rng:NextNumber(180, 270)
		local point = placeBall((k + rng:NextNumber(-0.35, 0.35)) / W.MountainCount, r, 0.25, { apron - r * 0.9 })
		if point then
			local c = point - Vector3.new(0, r * 0.25, 0)
			terrain:FillBall(c, r, Enum.Material.Rock)
			terrain:FillBall(c + Vector3.new(0, r * 0.75, 0), r * 0.3, Enum.Material.Snow)
		end
		task.wait()
	end
end

-- Downtown's window bands (built by DemoMapBuilder) light up at night too, some floors at a time.
local function tagDowntownWindows(root: Instance)
	local scenery = root:FindFirstChild("DemoScenery")
	if not scenery then
		return
	end
	local warm = { Color3.fromRGB(255, 214, 140), Color3.fromRGB(255, 236, 190), Color3.fromRGB(180, 220, 255) }
	for _, p in scenery:GetChildren() do
		if p.Name == "Windows" and p:IsA("BasePart") and rng:NextNumber() < 0.55 then
			glow(p, warm[rng:NextInteger(1, #warm)])
		end
	end
end

--------------------------------------------------------------------------------------------------

-- Data the clients need from the roads (the map's box, each city's box, the sidewalks). Written even
-- when the scenery is off or was saved in the place, so ambient life still knows where it is.
-- Returns downtown's box, then uptown's (nil, nil when the map has no such streets). Downtown's box
-- is only district "Downtown"'s streets (a street naming no district is downtown), so a second city
-- never stretches it: landmark sides and plan lots that read it stay where they were.
function WorldBuilder.describe(data: Instance): (Vector3?, Vector3?, Vector3?, Vector3?)
	local downtownMin, downtownMax = nil, nil
	local uptownMin, uptownMax = nil, nil
	local mapMin, mapMax = nil, nil
	local sidewalks = {}
	local walkOffset = LANE_WIDTH / 2 + Config.City.SidewalkWidth / 2
	for _, other in RoadNetwork.getRoads() do
		for _, lane in other.lanes do
			for _, point in lane.path.points do
				mapMin = if mapMin then mapMin:Min(point) else point
				mapMax = if mapMax then mapMax:Max(point) else point
				if other.kind == "street" then
					local district = other.district or "Downtown"
					if district == "Downtown" then
						downtownMin = if downtownMin then downtownMin:Min(point) else point
						downtownMax = if downtownMax then downtownMax:Max(point) else point
					elseif district == "Uptown" then
						uptownMin = if uptownMin then uptownMin:Min(point) else point
						uptownMax = if uptownMax then uptownMax:Max(point) else point
					end
				end
			end
		end
		if other.kind == "highway" and other.district and not other.main then
			-- A city's own ring (Maps.CityFreeway's Uptown Loop): part of that city's box.
			for _, lane in other.lanes do
				for _, point in lane.path.points do
					if other.district == "Downtown" then
						downtownMin = if downtownMin then downtownMin:Min(point) else point
						downtownMax = if downtownMax then downtownMax:Max(point) else point
					elseif other.district == "Uptown" then
						uptownMin = if uptownMin then uptownMin:Min(point) else point
						uptownMax = if uptownMax then uptownMax:Max(point) else point
					end
				end
			end
		end
		if other.kind == "street" and #other.lanes == 1 and other.length > 50 then
			-- The sidewalk on the right of this one-lane street twin (DemoMapBuilder's sidewalk centre).
			local lane = other.lanes[1]
			local a = RoadNetwork.cframeAt(lane, 16, walkOffset, 0.4).Position
			local b = RoadNetwork.cframeAt(lane, other.length - 16, walkOffset, 0.4).Position
			table.insert(sidewalks, string.format("%.1f,%.1f,%.1f,%.1f,%.1f,%.1f", a.X, a.Y, a.Z, b.X, b.Y, b.Z))
		end
	end
	-- The cities' towers (DemoMapBuilder tags each with its District) are part of their city's box:
	-- on Maps.CityFreeway a city has no streets (downtown) or towers outside its ring (Uptown), and
	-- props must keep out from between them. On a map with street grids the towers stand inside the
	-- grid, so its boxes come out as before. The scenery streets between those towers have their
	-- walks in DemoScenery's CityWalks attribute, the same format as Sidewalks.
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local demo = root and root:FindFirstChild("DemoScenery")
	if demo then
		for _, p in demo:GetChildren() do
			if p.Name == "Building" and p:IsA("BasePart") then
				local district = p:GetAttribute("District")
				local reach = math.max(p.Size.X, p.Size.Z) / 2
				local low = p.Position - Vector3.new(reach, p.Size.Y / 2, reach)
				local high = p.Position + Vector3.new(reach, -p.Size.Y / 2, reach)
				if district == "Downtown" then
					downtownMin = if downtownMin then downtownMin:Min(low) else low
					downtownMax = if downtownMax then downtownMax:Max(high) else high
				elseif district == "Uptown" then
					uptownMin = if uptownMin then uptownMin:Min(low) else low
					uptownMax = if uptownMax then uptownMax:Max(high) else high
				end
			end
		end
		local walks = demo:GetAttribute("CityWalks")
		if typeof(walks) == "string" and walks ~= "" then
			table.insert(sidewalks, walks)
		end
	end
	if mapMin and mapMax then
		data:SetAttribute("MapMin", mapMin)
		data:SetAttribute("MapMax", mapMax)
	end
	data:SetAttribute("Sidewalks", table.concat(sidewalks, ";"))
	if downtownMin and downtownMax then
		downtownMin -= Vector3.new(30, 0, 30)
		downtownMax += Vector3.new(30, 0, 30)
		data:SetAttribute("DowntownMin", downtownMin)
		data:SetAttribute("DowntownMax", downtownMax)
	end
	if uptownMin and uptownMax then
		uptownMin -= Vector3.new(30, 0, 30)
		uptownMax += Vector3.new(30, 0, 30)
		data:SetAttribute("UptownMin", uptownMin)
		data:SetAttribute("UptownMax", uptownMax)
	else
		-- (A map without Uptown: no stale box from an earlier build in the same place.)
		data:SetAttribute("UptownMin", nil)
		data:SetAttribute("UptownMax", nil)
	end
	return downtownMin, downtownMax, uptownMin, uptownMax
end

-- Hides our scenery inside a box for a while (the paid Freight Train sweeps a corridor across the
-- land beside the road; it would otherwise drive through houses). Server-side, so everyone sees it.
local hideCount: { [Instance]: number } = {}
local hideOriginal: { [Instance]: any } = {}

function WorldBuilder.hideInBox(cframe: CFrame, size: Vector3, seconds: number)
	if not worldFolder or not worldFolder.Parent then
		return
	end
	-- A pivot and extents test over our own props, not a spatial query: most of their parts are
	-- details with CanQuery off, which queries never return. Landmarks and the rail line are too big
	-- to hide, so only props, roadside furniture and planned parcels (Scenery / Roadside / Parcels)
	-- are. Never "Streets": a street is one model hundreds of studs long, so its box would hide the
	-- whole street for a train crossing one end of it (and flat asphalt is nothing to drive through).
	local inverse = cframe:Inverse()
	local models = {}
	for _, name in { "Scenery", "Roadside", "Parcels" } do
		local f = worldFolder:FindFirstChild(name)
		if f then
			for _, m in f:GetChildren() do
				if m:IsA("Model") then
					local box, extents = m:GetBoundingBox()
					local reach = math.max(extents.X, extents.Z) / 2
					local rel = inverse * box.Position
					if math.abs(rel.X) < size.X / 2 + reach and math.abs(rel.Z) < size.Z / 2 + reach and math.abs(rel.Y) < size.Y / 2 + extents.Y then
						table.insert(models, m)
					end
				end
			end
		end
	end
	-- Overlapping calls (two Freight Trains through the same corridor) share a count per thing,
	-- so the first train's timer doesn't bring a house back in front of the second train.
	local hidden = {}
	for _, m in models do
		for _, d in m:GetDescendants() do
			local count = hideCount[d]
			if count then
				hideCount[d] = count + 1
				table.insert(hidden, d)
			elseif d:IsA("BasePart") and d.Transparency < 1 then
				hideOriginal[d] = d.Transparency
				hideCount[d] = 1
				d.Transparency = 1
				table.insert(hidden, d)
			elseif (d:IsA("SurfaceGui") or d:IsA("ParticleEmitter")) and d.Enabled then
				hideOriginal[d] = "enabled"
				hideCount[d] = 1
				d.Enabled = false
				table.insert(hidden, d)
			end
		end
	end
	task.delay(seconds, function()
		for _, inst in hidden do
			local count = (hideCount[inst] or 1) - 1
			if count > 0 then
				hideCount[inst] = count
			else
				local original = hideOriginal[inst]
				hideCount[inst] = nil
				hideOriginal[inst] = nil
				if inst.Parent then
					if original == "enabled" then
						(inst :: any).Enabled = true
					elseif typeof(original) == "number" then
						(inst :: BasePart).Transparency = original
					end
				end
			end
		end
	end)
end

-- The top of the ground the plan is laid on: the demo's Ground tiles if there are any (they sit
-- under the asphalt's top, so the road's own height is not it), else where a ray lands just past
-- the main road's shoulder. The same answer buildTerrain reaches for the demo map.
local function groundTop(root: Instance, samples: { Sample }, half: number): number
	local scenery = root:FindFirstChild("DemoScenery")
	if scenery then
		for _, p in scenery:GetChildren() do
			if p.Name == "Ground" and p:IsA("BasePart") then
				return p.Position.Y + p.Size.Y / 2
			end
		end
	end
	for _, sample in samples do
		if sample.feature == nil then
			for _, side in { 1, -1 } do
				local point = sample.position + sample.right * side * (half + 40)
				local hit = groundAt(point.X, point.Z, sample.position.Y)
				if hit then
					return hit.Y
				end
			end
		end
	end
	return samples[1].position.Y - 0.3
end

local PUBLISHED = { "TrainPath", "RiverA", "RiverB", "RiverWidth", "RiverY", "SideStreets" } -- SideStreets: WorldParcels, for StreetTrafficController

function WorldBuilder.build(data: Instance)
	local road = RoadNetwork.getMainRoad()
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	if not road or not root then
		warn("[RoadRage] World: no main road, so no scenery was built")
		return
	end
	dataFolder = data
	local downtownMin, downtownMax, uptownMin, uptownMax = WorldBuilder.describe(data)
	local existing = root:FindFirstChild("World")
	if existing then
		-- Already built (saved in the place): hand the clients what the build wrote on it.
		worldFolder = existing :: Folder
		for _, name in PUBLISHED do
			data:SetAttribute(name, existing:GetAttribute(name))
		end
		return
	end
	local started = os.clock()
	sinceYield = os.clock()
	rng = Random.new(W.Seed)
	propCount = 0
	scatterFull = false
	placed = {}
	local folder = Instance.new("Folder")
	folder.Name = "World"
	folder.Parent = root
	worldFolder = folder

	local exclude = {}
	for _, name in { "TrafficCars", "SurpriseRoadwork", "FreightTrain" } do
		local found = root:FindFirstChild(name)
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
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = exclude
	rayParams.IgnoreWater = false
	overlapParams.FilterType = Enum.RaycastFilterType.Exclude
	overlapParams.FilterDescendantsInstances = exclude
	measureForeign(root)

	local half = roadHalf(road)
	local samples = sampleRoad(road, 8)
	if #samples < 3 then
		return
	end
	local length = road.length
	-- A loop has its own zone list: the road is longer, and its last zone must meet the first at
	-- the lap line.
	local zones = if road.loop then WorldCatalog.LoopZones else WorldCatalog.Zones
	local downtownCentre = if downtownMin and downtownMax then (downtownMin + downtownMax) / 2 else nil
	-- Scattered props keep out of every city.
	local cityBoxes = {}
	if downtownMin and downtownMax then
		table.insert(cityBoxes, { downtownMin, downtownMax })
	end
	if uptownMin and uptownMax then
		table.insert(cityBoxes, { uptownMin, uptownMax })
	end

	-- Each step on its own: one that errors is reported and the others still build.
	local function step(name: string, fn, ...)
		local ok, err = pcall(fn, ...)
		if not ok then
			warn("[RoadRage] World: " .. name .. " failed: " .. tostring(err))
		end
	end
	-- What the planned town (WorldParcels) needs to see of this build. It gets functions, not this
	-- module: it must not require WorldBuilder (TrafficService requires us, and we require it).
	local ctx = {
		W = W,
		worldFolder = folder,
		dataFolder = data,
		groundY = groundTop(root, samples, half),
		groundAt = groundAt,
		boxBlocked = boxBlocked,
		ownClash = ownClash,
		remember = remember,
		nearForeign = nearForeign,
		yieldSometimes = yieldSometimes,
		rayParams = rayParams,
		mainRoad = road,
		samples = samples,
		half = half,
	}
	-- The plan takes its land before the landmarks look for theirs (they keep off it through `fits`),
	-- but is built after the river, which it must see to keep its streets out of the water.
	step("plan", WorldParcels.reserve, ctx)
	step("landmarks", buildLandmarks, samples, length, half, downtownCentre, zones)
	step("streetlights and billboards", buildRoadside, road, samples, half)
	-- A city's own ring (Maps.CityFreeway's Uptown Loop) is lit like the loop it is part of.
	for _, other in RoadNetwork.getRoads() do
		if other ~= road and other.kind == "highway" and other.district then
			local ringSamples = sampleRoad(other, 8)
			if #ringSamples >= 3 then
				step("streetlights on " .. other.name, buildRoadside, other, ringSamples, roadHalf(other))
			end
		end
	end
	step("rail line", buildTrain, samples, half)
	step("river", extendRiver)
	step("parcels", WorldParcels.fill, ctx)
	step("scattered props", buildScatter, road, samples, half, length, cityBoxes, zones)
	step("terrain", buildTerrain, samples)
	step("downtown windows", tagDowntownWindows, root)

	-- Keep what the clients need on the World folder too, in case someone saves the place with it.
	for _, name in PUBLISHED do
		folder:SetAttribute(name, data:GetAttribute(name))
	end
	local parts = countParts(folder)
	print(string.format("[RoadRage] World built: %d props, %d parts (%d instances) in %.1f s", propCount, parts, #folder:GetDescendants(), os.clock() - started))
	if parts > W.PartBudget then
		warn(string.format("[RoadRage] World: %d parts, over PartBudget (%d)", parts, W.PartBudget))
	end
end

return WorldBuilder
