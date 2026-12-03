--[[
	Phone/Stage: draws a Feed post as a staged still in a ViewportFrame. A post is a moment rebuilt
	from game data (who, which cars, what happened), never a screenshot: every phone builds the same
	scene from the same post, so nothing a player captured is ever shown to anyone else
	(docs/PHONE_AND_FIRST_PERSON.md, "Platform rules: Photos").

	The layout of each kind of post (where each actor's car sits, which emoji stickers float over
	whom, where the camera looks from) is content in PhoneCatalog.Stages. This module only builds it:
	  - the road: asphalt, lane dashes, shoulders and grass
	  - the cars: players' own cars (CarCatalog / the host's originals through CarBody), NPCs as the
	    CarBlueprints body PhoneCatalog.NpcBodies names, untagged players as a plain grey hatchback,
	    plus a few cheap boxy cars of background traffic
	  - the sky and light for the time of day the post was made (WorldClock), so night posts are dark
	  - emoji stickers, projected from the 3D spot they float over to the viewport's 2D space

	Only phones build these, only for the cards on screen (Phone/Feed builds and clears them as you
	scroll), because each car is ~90 parts.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local CarBlueprints = require(Shared:WaitForChild("CarBlueprints"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))

local Stage = {}

local rgb = Color3.fromRGB
local GROUND = CarBody.GROUND
local FOV = 40
local DESIGN_WIDTH = 220 -- sticker sizes in PhoneCatalog are for a still this wide
local ANON_SPEC = { body = "Hatch", color = rgb(150, 158, 172), accent = rgb(40, 44, 56), finish = "Matte" }
local DEFAULT_SPEC = { body = "Hatch", color = rgb(70, 130, 220), accent = rgb(30, 34, 46), finish = "Gloss" }

-- Sky and light per WorldClock phase (1 morning rush, 2 midday, 3 evening rush, 4 night jam).
local SKIES = {
	{ top = rgb(255, 176, 120), bottom = rgb(255, 224, 170), ambient = rgb(190, 170, 160), light = rgb(255, 214, 170) },
	{ top = rgb(86, 160, 255), bottom = rgb(190, 226, 255), ambient = rgb(185, 195, 215), light = rgb(255, 250, 235) },
	{ top = rgb(220, 96, 70), bottom = rgb(255, 170, 96), ambient = rgb(170, 140, 140), light = rgb(255, 180, 120) },
	{ top = rgb(10, 14, 34), bottom = rgb(34, 40, 80), ambient = rgb(80, 90, 130), light = rgb(150, 170, 230) },
}

-- The host game's original cars (not in CarCatalog), from its RoadRageConfig, if this place has it.
-- Only a found table is kept: if the module isn't there yet, the next still asks again.
local hostCars = nil
local function hostCarSpec(id: string)
	if hostCars == nil then
		local module = ReplicatedStorage:FindFirstChild("RoadRageConfig")
		if module and module:IsA("ModuleScript") then
			local ok, config = pcall(require, module)
			if ok and type(config) == "table" and type(config.Cars) == "table" then
				hostCars = config.Cars
			end
		end
	end
	local spec = hostCars and hostCars[id]
	if type(spec) == "table" and typeof(spec.color) == "Color3" and type(spec.width) == "number" then
		return spec
	end
	return nil
end

local function part(parent: Instance, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, transparency: number?): Part
	local p = Instance.new("Part")
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Transparency = transparency or 0
	p.Parent = parent
	return p
end

-- Asphalt with three lanes (centres at x = -12, 0, 12), shoulders and grass.
-- The road is the same in every still (day or night), so it's built once and cloned after that.
local roadTemplates = {} -- [night] = Model

local function makeRoad(parent: Instance, night: boolean)
	local y = GROUND - 0.5
	local asphalt = if night then rgb(30, 32, 38) else rgb(58, 60, 66)
	local shoulder = if night then rgb(40, 42, 48) else rgb(78, 80, 86)
	local grass = if night then rgb(22, 46, 30) else rgb(84, 142, 72)
	part(parent, Vector3.new(36, 1, 190), CFrame.new(0, y, -30), asphalt)
	for _, side in { -1, 1 } do
		part(parent, Vector3.new(8, 1, 190), CFrame.new(side * 22, y - 0.02, -30), shoulder)
		part(parent, Vector3.new(60, 1, 190), CFrame.new(side * 56, y - 0.15, -30), grass)
		part(parent, Vector3.new(0.4, 1.02, 190), CFrame.new(side * 18, y, -30), rgb(236, 236, 228))
	end
	for _, x in { -6, 6 } do
		for z = 30, -110, -9 do
			part(parent, Vector3.new(0.35, 1.02, 4.5), CFrame.new(x, y, z), rgb(236, 236, 228))
		end
	end
end

local function buildRoad(parent: Instance, night: boolean)
	local template = roadTemplates[night]
	if not template then
		template = Instance.new("Model")
		template.Name = "Road"
		makeRoad(template, night)
		roadTemplates[night] = template
	end
	template:Clone().Parent = parent
end

-- A cheap boxy car of background traffic, facing -Z.
local function buildFiller(parent: Instance, at: Vector3, color: Color3)
	local model = Instance.new("Model")
	model.Name = "Traffic"
	local base = CFrame.new(at)
	part(model, Vector3.new(5.2, 1.5, 9.4), base * CFrame.new(0, GROUND + 1.05, 0), color)
	part(model, Vector3.new(4.6, 1.3, 4.6), base * CFrame.new(0, GROUND + 2.45, 0.5), rgb(32, 40, 52), Enum.Material.Glass)
	part(model, Vector3.new(4.7, 0.2, 4.4), base * CFrame.new(0, GROUND + 3.15, 0.5), color)
	for _, side in { -1, 1 } do
		part(model, Vector3.new(1.1, 0.4, 0.15), base * CFrame.new(side * 1.8, GROUND + 1.3, 4.72), rgb(150, 30, 30), Enum.Material.Neon)
	end
	model.Parent = parent
end

-- What a post's actor looks like as a car: (spec, legacy id or nil, length, width).
local function specFor(actor, seed: number, slot: number)
	if type(actor) ~= "table" then
		return ANON_SPEC, nil
	end
	if actor.k == "p" then
		local carId = actor.c
		if type(carId) == "string" then
			local spec = CarCatalog.byId[carId]
			if spec then
				return spec, nil
			end
			local legacy = hostCarSpec(carId)
			if legacy then
				return legacy, carId
			end
		end
		return DEFAULT_SPEC, nil
	elseif actor.k == "n" then
		local personality = DriverPersonalities.ById[actor.p]
		if personality then
			local paint = personality.color or PhoneCatalog.Paint[(seed + slot) % #PhoneCatalog.Paint + 1]
			return {
				body = PhoneCatalog.NpcBodies[personality.body] or "Wagon",
				color = paint,
				accent = rgb(32, 34, 44),
				finish = "Gloss",
			}, nil
		end
	end
	return ANON_SPEC, nil
end

local function buildCar(parent: Instance, actor, seed: number, slot: number, car): Model
	local spec, legacyId = specFor(actor, seed, slot)
	local model = Instance.new("Model")
	model.Name = "Car"
	local ok, err = pcall(function()
		if legacyId then
			CarBody.buildLegacy(model, legacyId, spec)
		else
			CarBody.build(model, spec)
		end
	end)
	if not ok then
		warn("[RoadRage] Phone couldn't draw a car: " .. tostring(err))
	end
	local blueprint = CarBlueprints[spec.body]
	local length = if legacyId then CarBody.legacyLength(legacyId) else (blueprint and blueprint.length or 8.5)
	local width = (blueprint and blueprint.width) or spec.width or 5
	if car.brake then
		-- Brake lights blazing (the blueprint's tail lights are small at this size).
		for _, side in { -1, 1 } do
			part(model, Vector3.new(width * 0.26, 0.5, 0.25), CFrame.new(side * width * 0.32, 0.55, length / 2 + 0.15), rgb(255, 40, 40), Enum.Material.Neon)
		end
		part(model, Vector3.new(width * 1.1, 1.6, 0.1), CFrame.new(0, 0.55, length / 2 + 0.6), rgb(255, 40, 40), Enum.Material.Neon, 0.75)
	end
	if car.glow then
		part(model, Vector3.new(width * 1.05, 0.12, length * 0.95), CFrame.new(0, GROUND + 0.12, 0), car.glow, Enum.Material.Neon, 0.1)
		part(model, Vector3.new(width * 2.2, 0.1, length * 1.6), CFrame.new(0, GROUND + 0.08, 0), car.glow, Enum.Material.Neon, 0.7)
	end
	model.WorldPivot = CFrame.identity -- built around the origin, nose to -Z
	model:PivotTo(CFrame.new(car.x, car.y, car.z)
		* CFrame.Angles(math.rad(car.pitch or 0), math.rad(car.yaw or 0), math.rad(car.roll or 0)))
	model.Parent = parent
	return model
end

-- Where a 3D point lands in the viewport, in scale coordinates (0..1), or nil if it's behind.
local function project(cameraCFrame: CFrame, aspect: number, point: Vector3): Vector2?
	local p = cameraCFrame:PointToObjectSpace(point)
	if p.Z > -0.1 then
		return nil
	end
	local tanHalf = math.tan(math.rad(FOV) / 2)
	return Vector2.new(0.5 + (p.X / -p.Z) / (2 * tanHalf * aspect), 0.5 - (p.Y / -p.Z) / (2 * tanHalf))
end

-- Clears what build() put in `holder` (the frame that carries the viewport and stickers).
function Stage.clear(holder: Instance)
	for _, child in holder:GetChildren() do
		if child.Name == "StageView" or child.Name == "Sticker" then
			child:Destroy()
		end
	end
end

-- Builds the still for `post` into `holder`, a Frame of `width` x `height` design pixels (its size
-- on the phone's canvas). The sky is the holder's own background with a gradient; the 3D sits on top.
function Stage.build(holder: Frame, post, width: number, height: number)
	local aspect = width / math.max(height, 1)
	Stage.clear(holder)
	local stage = PhoneCatalog.Stages[(PhoneCatalog.Moments[post.kind] or {}).stage or ""] or PhoneCatalog.Stages.npcSolo
	local seed = if type(post.seed) == "number" then post.seed else 1

	-- Time of day when it was posted.
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	local phase = 2
	if typeof(epoch) == "number" and type(post.at) == "number" then
		local _, index = WorldClock.at(post.at, epoch)
		phase = math.clamp(index, 1, #SKIES)
	end
	local sky = SKIES[phase]
	holder.BackgroundColor3 = Color3.new(1, 1, 1)
	holder.BackgroundTransparency = 0
	local gradient = holder:FindFirstChild("Sky") or Instance.new("UIGradient")
	gradient.Name = "Sky"
	gradient.Rotation = 90
	gradient.Color = ColorSequence.new(sky.top, sky.bottom)
	gradient.Parent = holder

	local viewport = Instance.new("ViewportFrame")
	viewport.Name = "StageView"
	viewport.Size = UDim2.fromScale(1, 1)
	viewport.BackgroundTransparency = 1
	viewport.Ambient = sky.ambient
	viewport.LightColor = sky.light
	viewport.LightDirection = Vector3.new(-0.6, -1, -0.4)
	viewport.ZIndex = holder.ZIndex
	local camera = Instance.new("Camera")
	camera.FieldOfView = FOV
	camera.CFrame = CFrame.lookAt(stage.from or PhoneCatalog.DEFAULT_FROM, stage.to or PhoneCatalog.DEFAULT_TO)
	camera.Parent = viewport
	viewport.CurrentCamera = camera

	local scene = Instance.new("Model")
	scene.Name = "Scene"
	buildRoad(scene, phase == 4)
	for index, at in stage.filler do
		buildFiller(scene, at, PhoneCatalog.Paint[(seed + index * 3) % #PhoneCatalog.Paint + 1])
	end
	local actors = if type(post.actors) == "table" then post.actors else {}
	local roles = if type(post.roles) == "table" then post.roles else {}
	local placed = {} -- [role] = Vector3 roof position, for the stickers
	for slot, car in stage.cars do
		local actor = actors[roles[car.role] or 0]
		local model = buildCar(scene, actor, seed, slot, car)
		local _, size = model:GetBoundingBox()
		placed[car.role] = Vector3.new(car.x, car.y + math.min(size.Y, 6) * 0.5, car.z)
	end
	scene.Parent = viewport
	viewport.Parent = holder

	-- Stickers: emoji floating over a car (or a fixed spot), drawn over the 3D.
	local fields = PhoneCatalog.fields(post)
	local scale = width / DESIGN_WIDTH
	for _, sticker in stage.stickers do
		local base = if sticker.over then placed[sticker.over] else sticker.at
		if base then
			local spot = project(camera.CFrame, aspect, base + Vector3.new(0, sticker.up or 0, 0))
			if spot then
				local size = (sticker.size or 28) * scale
				local label = Instance.new("TextLabel")
				label.Name = "Sticker"
				label.BackgroundTransparency = 1
				label.AnchorPoint = Vector2.new(0.5, 0.5)
				label.Position = UDim2.fromScale(math.clamp(spot.X, 0.06, 0.94), math.clamp(spot.Y, 0.1, 0.9))
				label.Size = UDim2.fromOffset(size * 1.3, size * 1.3)
				label.Text = PhoneCatalog.fill(sticker.text, fields)
				label.TextScaled = true
				label.Font = Enum.Font.BuilderSansExtraBold
				label.Rotation = sticker.rot or 0
				label.ZIndex = holder.ZIndex + 2
				label.Parent = holder
			end
		end
	end
end

return Stage
