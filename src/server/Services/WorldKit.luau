--[[
	WorldKit: the part primitives the planned town is built from. A helper for WorldParcels,
	WorldBuildings and WorldVenues (and ParkadeService, for the garage collision group).

	It exists so those modules don't each grow their own copy of WorldBuilder's private helpers,
	and so one rule is kept in one place: what is solid, what is only looked at, what glows at
	night, how far away a sign is still drawn. The maths (gable, cylinder) is WorldBuilder's, so a
	planned house and a scattered barn look like the same world.

	Three kinds of part:
	  Kit.part    anchored and solid: walls, bodies, anything a launched car should bounce off
	  Kit.pad     flat ground cover (asphalt, sidewalks, gravel): nothing collides with it, so a car
	              that leaves the road rolls over it on the real ground, but rays and box queries
	              still see it, which is how WorldBuilder keeps hills and scatter off a street
	  Kit.detail  small things: no collision, no queries, no shadow (cheap on phones)

	Night: Kit.glow tags a part RoadRageGlow with a NightColor, and WorldController turns it Neon
	on each device. Nothing here is tagged RoadRageLamp: the few real lights a device can afford
	stay with the highway streetlights. Nothing here moves, and nothing goes over the network.

	Randomness: every function that rolls dice takes the caller's Random. Nothing here owns a
	generator, so the plan can never reshuffle the scatter (WorldBuilder's seed) or the other way
	round.

	Must not require WorldBuilder, TrafficService or CityService: TrafficService requires
	WorldBuilder, which requires WorldParcels, which requires this.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))

local Kit = {}

local PLAN = Config.World.Plan
local COLORS = WorldPlan.Colors
local PALETTES = WorldPlan.Palettes

local SMOOTH = Enum.Material.SmoothPlastic
local GARAGE_GROUP = "RoadRageGarage"
local NPC_GROUP = "RoadRageNPC" -- TrafficService's group for NPC cars (the same string there)
local LINE_WIDTH = 0.6 -- studs: a painted line, when a rect gives no width of its own
local PAINT_PART_THICKNESS = 0.05

-- The same tag names WorldBuilder uses (WorldController and AmbientController look for them), plus
-- the three the plan adds.
Kit.Tags = {
	Glow = "RoadRageGlow",
	Billboard = "RoadRageBillboard",
	Wet = "RoadRageWet", -- asphalt that darkens and shines in the rain (WorldController.setWet)
	Garage = "RoadRageGarage", -- a parking garage model (ParkadeController lifts its arm)
	GarageDoor = "RoadRageGarageDoor", -- the marker part at a garage's OUT door (ParkadeService)
	Lot = "RoadRageLot", -- a car park's pad, with its stalls as attributes (Kit.markLot; LotLifeController)
}

--------------------------------------------------------------------------------------------------
-- Parts
--------------------------------------------------------------------------------------------------

-- An anchored, solid part. CanTouch is off: nothing in the world listens for touches, and touch
-- pairs cost physics time.
function Kit.part(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, shape: Enum.PartType?): Part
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

-- Makes a part something you only look at, and hands it back (so it wraps a Kit.part call).
function Kit.detail(p)
	p.CanCollide = false
	p.CanQuery = false
	p.CastShadow = false
	return p
end

-- Flat ground cover. Not solid (cars stay on the real ground under it, so a 0.3-stud lip never
-- trips one), but CanQuery stays on so `boxBlocked` and ground rays see that the land is taken.
-- Keep it under 150 studs on its shorter horizontal side, or WorldBuilder takes it for ground.
function Kit.pad(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?): Part
	local p = Kit.part(parent, name, size, cframe, color, material)
	p.CanCollide = false
	p.CastShadow = false
	return p
end

-- An upright cylinder standing on `base` (Roblox cylinders lie along X, so it is turned up).
function Kit.cylinder(parent: Instance, name: string, height: number, diameter: number, base: CFrame, color: Color3, material: Enum.Material?): Part
	return Kit.part(parent, name, Vector3.new(height, diameter, diameter), base * CFrame.new(0, height / 2, 0) * CFrame.Angles(0, 0, math.rad(90)), color, material, Enum.PartType.Cylinder)
end

function Kit.ball(parent: Instance, name: string, diameter: number, cframe: CFrame, color: Color3, material: Enum.Material?): Part
	return Kit.part(parent, name, Vector3.new(diameter, diameter, diameter), cframe, color, material, Enum.PartType.Ball)
end

-- A gable roof from one block turned 45 degrees: the top half pokes out of the body as a ridge
-- along the body's X axis, the bottom half hides inside it. `top` is the centre of the body's top
-- face, `width` the roof's length along X, `depth` the body depth it spans. Two rules for callers:
-- keep `width` a hair inside the body (the hidden half would poke out of the end walls), and keep
-- the body at least depth / 2 tall (the hidden half reaches that far down).
function Kit.gable(parent: Instance, top: CFrame, width: number, depth: number, color: Color3): Part
	local side = depth / math.sqrt(2)
	return Kit.part(parent, "Roof", Vector3.new(width, side, side), top * CFrame.Angles(math.rad(45), 0, 0), color, Enum.Material.Slate)
end

function Kit.model(name: string): Model
	local m = Instance.new("Model")
	m.Name = name
	return m
end

function Kit.pick<T>(list: { T }, rng: Random): T
	return list[rng:NextInteger(1, #list)]
end

--------------------------------------------------------------------------------------------------
-- Night
--------------------------------------------------------------------------------------------------

-- The part turns Neon in `nightColor` when the lights come on (WorldController, on each device).
-- Don't glow a board that carries text: Neon washes the letters out. Glow a strip beside it.
function Kit.glow(p: BasePart, nightColor: Color3?)
	p:SetAttribute("NightColor", nightColor or COLORS.WindowNight)
	CollectionService:AddTag(p, Kit.Tags.Glow)
end

-- A window: dark glass by day, lit at night with `odds` (so a street isn't uniformly lit).
function Kit.window(parent: Instance, cframe: CFrame, size: Vector3, rng: Random, odds: number?): Part
	local p = Kit.detail(Kit.part(parent, "Window", size, cframe, COLORS.WindowDay, Enum.Material.Glass))
	if rng:NextNumber() < (odds or PLAN.WindowGlow) then
		Kit.glow(p)
	end
	return p
end

--------------------------------------------------------------------------------------------------
-- Text and paint
--------------------------------------------------------------------------------------------------

-- Text on one face of a part. LightInfluence 0 keeps it readable at night, like a lit sign.
-- `maxDistance` defaults to Plan.SignDistance, so phones don't draw shop names from across the
-- map; pass 0 for something that must always show. TextScaled stops at font size 100, so a big
-- board needs fewer `pixelsPerStud` for its letters to fill it (100 px at 16 per stud is only 6
-- studs tall).
function Kit.sign(target: BasePart, face: Enum.NormalId, text: string, color: Color3?, font: Enum.Font?, maxDistance: number?, pixelsPerStud: number?): TextLabel
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = pixelsPerStud or 16
	gui.LightInfluence = 0
	gui.MaxDistance = maxDistance or PLAN.SignDistance
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = color or COLORS.White
	label.Font = font or Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = target
	return label
end

-- Paint on top of a pad: stall lines, arrows, a zebra. One SurfaceGui with a Frame per rectangle,
-- so a whole car park's markings cost no parts at all.
-- `rects` is a list of { x, z, w, d, color? }: the rectangle's centre in studs from the pad's
-- centre along the pad's own X and Z, and its size along them. A w or d of 0 means a line
-- (LINE_WIDTH wide). `color` is the default for rects without their own.
-- The pad must lie flat with its Y axis up. On the Top face the GUI's x runs along the part's +X
-- and its y along the part's +Z (looking down with -Z at the top of the picture).
-- LightInfluence 1: paint is not lit, so it goes dark at night with the asphalt under it.
-- With Plan.PaintAsParts it makes thin detail parts instead (for a device that draws the GUI
-- badly; it costs one part per rectangle). Returns the SurfaceGui, or the folder of parts.
function Kit.paint(padPart: BasePart, rects: { { any } }, color: Color3?): Instance?
	if #rects == 0 then
		return nil
	end
	local base = color or COLORS.Paint
	local size = padPart.Size
	if PLAN.PaintAsParts then
		local folder = Instance.new("Folder")
		folder.Name = "Paint"
		for _, rect in rects do
			local w = if rect[3] > 0 then rect[3] else LINE_WIDTH
			local d = if rect[4] > 0 then rect[4] else LINE_WIDTH
			local cframe = padPart.CFrame * CFrame.new(rect[1], size.Y / 2 + PAINT_PART_THICKNESS / 2, rect[2])
			Kit.detail(Kit.part(folder, "Line", Vector3.new(w, PAINT_PART_THICKNESS, d), cframe, rect[5] or base))
		end
		folder.Parent = padPart
		return folder
	end
	local pps = PLAN.PaintPixelsPerStud
	local gui = Instance.new("SurfaceGui")
	gui.Name = "Paint"
	gui.Face = Enum.NormalId.Top
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = pps
	gui.LightInfluence = 1
	gui.MaxDistance = PLAN.PaintDistance
	for _, rect in rects do
		local w = if rect[3] > 0 then rect[3] else LINE_WIDTH
		local d = if rect[4] > 0 then rect[4] else LINE_WIDTH
		local frame = Instance.new("Frame")
		frame.BorderSizePixel = 0
		frame.BackgroundColor3 = rect[5] or base
		-- At least a pixel, so a thin line can't round away to nothing.
		frame.Size = UDim2.fromOffset(math.max(1, math.round(w * pps)), math.max(1, math.round(d * pps)))
		frame.Position = UDim2.fromOffset(math.round((rect[1] - w / 2 + size.X / 2) * pps), math.round((rect[2] - d / 2 + size.Z / 2) * pps))
		frame.Parent = gui
	end
	gui.Parent = padPart
	return gui
end

--------------------------------------------------------------------------------------------------
-- Street furniture
--------------------------------------------------------------------------------------------------

-- A parked car: two detail parts (a body and a dark glass cabin), so 200 of them cost 400 parts
-- and no physics. `cframe` is on the surface it stands on, at the car's centre, with LookVector
-- along its nose. Returns the body and the cabin.
function Kit.car(parent: Instance, cframe: CFrame, rng: Random): (Part, Part)
	local color = Kit.pick(PALETTES.ParkedCar, rng)
	local body = Kit.detail(Kit.part(parent, "ParkedCar", Vector3.new(6.5, 2, 13), cframe * CFrame.new(0, 1.6, 0), color))
	-- The cabin sits a little behind the middle, like a saloon's.
	local cabin = Kit.detail(Kit.part(parent, "ParkedCarCabin", Vector3.new(6, 1.7, 7), cframe * CFrame.new(0, 3.45, 0.8), COLORS.DarkGlass, Enum.Material.Glass))
	return body, cabin
end

--[[
	Marks a car park for LotLifeController, which has a parked car back out and drive off now and
	then (and another pull in) on each device near it. Only attributes: nothing moves here and
	nothing is sent later. Everything is in the pad's own frame (x across, z along the pad's Z,
	-Z toward the street), on the pad's top face:
	  stalls  { { x, z, nose, aisle, gate } }: a stall's centre, its nose (1 toward +Z, -1 toward
	          -Z, as WorldBuildings' parkCar), the z of the aisle behind it that it backs into, and
	          which gate it leaves by. List only stalls with a clear way to their gate.
	  gates   { { x, z } }: where a car leaving fades out (the entrance, just off the pad's front)
	Each parked car's parts get LotStall = its stall's index in `stalls` (Kit.lotCar), so a device
	can find the car standing in a stall. A car park with no stall or no gate isn't marked.
]]
function Kit.markLot(pad: BasePart, stalls: { { number } }, gates: { { number } })
	if #stalls == 0 or #gates == 0 then
		return
	end
	local function n(v: number): string
		return string.format("%.1f", v)
	end
	local stallText = table.create(#stalls)
	for i, stall in stalls do
		stallText[i] = table.concat({ n(stall[1]), n(stall[2]), tostring(stall[3]), n(stall[4]), tostring(stall[5]) }, ",")
	end
	local gateText = table.create(#gates)
	for i, gate in gates do
		gateText[i] = n(gate[1]) .. "," .. n(gate[2])
	end
	pad:SetAttribute("LotStalls", table.concat(stallText, ";"))
	pad:SetAttribute("LotGates", table.concat(gateText, ";"))
	CollectionService:AddTag(pad, Kit.Tags.Lot)
end

-- Says which marked stall a parked car (Kit.car's body and cabin) stands in.
function Kit.lotCar(stall: number, body: BasePart, cabin: BasePart)
	body:SetAttribute("LotStall", stall)
	cabin:SetAttribute("LotStall", stall)
end

-- A light pole: two detail parts. The head glows at night but is never a RoadRageLamp, so a car
-- park can't take the real lights away from the highway. `base` is on the ground; the head hangs
-- out along its LookVector. Returns the head.
function Kit.lightPole(parent: Instance, base: CFrame, height: number, nightColor: Color3?): Part
	Kit.detail(Kit.cylinder(parent, "LightPole", height, 0.8, base, COLORS.Steel, Enum.Material.Metal))
	local head = Kit.detail(Kit.part(parent, "LightHead", Vector3.new(1.6, 0.5, 4), base * CFrame.new(0, height, -1.4), COLORS.LampHead))
	Kit.glow(head, nightColor or COLORS.LampNight)
	return head
end

--------------------------------------------------------------------------------------------------
-- Collision group
--------------------------------------------------------------------------------------------------

local garageGroupReady = false

-- The collision group for the parts of a parking garage that NPC cars drive through but players
-- must not: the door blockers, the front wall pieces, the floor and apron, and the stretch of
-- kerb in front of the door. It collides with Default (players bounce off) and not with
-- RoadRageNPC (a car leaving the garage isn't snagged by a kerb it is steered over).
-- Registers the group the first time it is asked for and returns its name. Server only.
function Kit.garageGroup(): string
	if garageGroupReady then
		return GARAGE_GROUP
	end
	-- CollisionGroupSetCollidable errors unless both groups are registered. TrafficService
	-- registers RoadRageNPC in its init, but the Edit preview builds the world without it, so
	-- register it here too (registering twice is what errors, hence the checks).
	for _, name in { GARAGE_GROUP, NPC_GROUP } do
		if not PhysicsService:IsCollisionGroupRegistered(name) then
			PhysicsService:RegisterCollisionGroup(name)
		end
	end
	PhysicsService:CollisionGroupSetCollidable(GARAGE_GROUP, NPC_GROUP, false)
	garageGroupReady = true
	return GARAGE_GROUP
end

return Kit
