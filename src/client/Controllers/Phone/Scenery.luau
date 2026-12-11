--[[
	Phone/Scenery: the 3D backdrop of a HonkGram still (docs/PHONE_AND_FIRST_PERSON.md, "Looks").
	Phone/Stage builds the cars and the camera; this module builds what stands around them:
	  - the road (asphalt, shoulders, lane dashes and grass), long enough for telephoto shots
	  - the scenery set the post's look names (post.look.c, PhoneCatalog.Sets): open road with
	    trees, sound walls, an overpass with a gantry sign, a bridge over water, downtown towers
	  - props (PhoneCatalog.Stages[...].props): skid marks, Rage Mode's shockwave, a water-balloon
	    splash and the roadside events (cow, UFO, police chase, breakdown, parade, balloons)
	  - the 2-part LOD car the drone shot, telephoto traffic and props use

	Every set is one Model template per (set, night), built once and cloned, the same way the old
	road was: a still is built while the feed scrolls, so it has to be cheap. Props are cached the
	same way. All parts are SmoothPlastic, anchored, non-colliding and cast no shadow (a
	ViewportFrame draws no shadows anyway). Sets sit at fixed stage coordinates: cars face -Z, +X
	is right, lanes are 12 studs apart and every subject is within z 0..-11.

	Parts that could stand between the camera and a car (sound walls, pillars, towers, trees) are
	named "Blocker", so Stage can take out the ones a shot would look through.

	Nothing here is random: the same post builds the same picture on every phone.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local CarBody = require(Shared:WaitForChild("CarBody"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))

local Scenery = {}

local rgb = Color3.fromRGB
local GROUND = CarBody.GROUND
local ROAD_Y = GROUND - 0.5 -- centre of the 1-stud-thick road parts (their top is GROUND)
local ROAD_LENGTH = 760 -- covers z +140..-620, enough for the telephoto shots
local ROAD_Z = -240
local NEON = Enum.Material.Neon
local FLAT = CFrame.Angles(0, 0, math.rad(90)) -- turns a Cylinder (axis X) into a flat disc

-- One part of a still. Stage.part is this function.
function Scenery.part(parent: Instance, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, transparency: number?): Part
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
local part = Scenery.part

local function shaped(parent: Instance, shape: Enum.PartType, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, transparency: number?): Part
	local p = part(parent, size, cframe, color, material, transparency)
	p.Shape = shape
	return p
end

local function blocker(p: Part): Part
	p.Name = "Blocker"
	return p
end

--------------------------------------------------------------------------------------------------
-- The road (part of every set)
--------------------------------------------------------------------------------------------------

-- Asphalt with three lanes (centres at x = -12, 0, 12), shoulders, edge lines, dashes and grass
-- (about 63 parts). The grass parts are named "Grass" so the bridge set can turn them to water.
local function makeRoad(parent: Instance, night: boolean)
	local asphalt = if night then rgb(36, 38, 46) else rgb(52, 54, 60)
	local shoulder = if night then rgb(46, 48, 56) else rgb(74, 76, 82)
	local grass = if night then rgb(22, 46, 30) else rgb(84, 142, 72)
	local paint = if night then rgb(200, 200, 190) else rgb(245, 245, 235)
	part(parent, Vector3.new(36, 1, ROAD_LENGTH), CFrame.new(0, ROAD_Y, ROAD_Z), asphalt).Name = "Asphalt"
	for _, side in { -1, 1 } do
		part(parent, Vector3.new(8, 1, ROAD_LENGTH), CFrame.new(side * 22, ROAD_Y - 0.02, ROAD_Z), shoulder)
		part(parent, Vector3.new(120, 1, ROAD_LENGTH), CFrame.new(side * 86, ROAD_Y - 0.15, ROAD_Z), grass).Name = "Grass"
		part(parent, Vector3.new(0.4, 1.02, ROAD_LENGTH), CFrame.new(side * 18, ROAD_Y, ROAD_Z), paint)
	end
	for _, x in { -6, 6 } do
		for z = 96, -150, -9 do -- 28 dashes per lane
			part(parent, Vector3.new(0.35, 1.02, 4.5), CFrame.new(x, ROAD_Y, z), paint)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Sets
--------------------------------------------------------------------------------------------------

local SETS = {}

-- Open road: six trees on the grass.
local TREES = { { -36, -20 }, { 48, -20 }, { 36, -55 }, { -48, -55 }, { -60, -90 }, { 60, -90 } }
function SETS.open(model: Model, night: boolean)
	local canopy = if night then rgb(20, 44, 28) else rgb(60, 120, 55)
	for _, spot in TREES do
		local x, z = spot[1], spot[2]
		blocker(part(model, Vector3.new(1, 4, 1), CFrame.new(x, GROUND + 2, z), rgb(90, 64, 40)))
		blocker(shaped(model, Enum.PartType.Ball, Vector3.new(7, 7, 7), CFrame.new(x, GROUND + 6.5, z), canopy))
	end
end

-- Sound walls on both sides, with darker post strips every 20 studs.
function SETS.walls(model: Model, _night: boolean)
	for _, side in { -1, 1 } do
		blocker(part(model, Vector3.new(1, 7, ROAD_LENGTH), CFrame.new(side * 27, GROUND + 3.5, ROAD_Z), rgb(170, 165, 155)))
		for index = 0, 5 do
			blocker(part(model, Vector3.new(1.4, 7.4, 1.2), CFrame.new(side * 27, GROUND + 3.7, -20 * index), rgb(130, 126, 118)))
		end
	end
end

-- An overpass across the road, with a green gantry sign hanging off its near edge.
local SIGN_SIZE = Vector3.new(22, 6, 0.6)
local SIGN_CFRAME = CFrame.new(0, GROUND + 11.5, -27.7)
function SETS.overpass(model: Model, night: boolean)
	local deckY = GROUND + 16
	part(model, Vector3.new(180, 2.5, 12), CFrame.new(0, deckY, -34), rgb(150, 150, 145)).Name = "Deck"
	for _, x in { -44, -24, 24, 44 } do
		blocker(part(model, Vector3.new(3, 16, 3), CFrame.new(x, GROUND + 8, -34), rgb(132, 132, 128)))
	end
	for _, side in { -1, 1 } do
		part(model, Vector3.new(180, 1.2, 0.4), CFrame.new(0, deckY + 1.85, -34 + side * 5.8), rgb(120, 120, 116))
	end
	part(model, SIGN_SIZE, SIGN_CFRAME, rgb(20, 110, 60)).Name = "Sign"
	if night then
		for _, x in { -10, 10 } do
			part(model, Vector3.new(6, 0.3, 0.6), CFrame.new(x, deckY - 1.4, -34), rgb(255, 200, 120), NEON)
		end
	end
end

-- A bridge: the grass becomes water, with rails, posts, a pylon and its cables.
function SETS.bridge(model: Model, night: boolean)
	local water = if night then rgb(14, 26, 52) else rgb(40, 90, 140)
	for _, child in model:GetChildren() do
		if child.Name == "Grass" and child:IsA("BasePart") then
			child.Color = water
		end
	end
	local steel = rgb(190, 192, 196)
	for _, side in { -1, 1 } do
		part(model, Vector3.new(0.6, 1.2, ROAD_LENGTH), CFrame.new(side * 26.5, GROUND + 0.6, ROAD_Z), steel)
		for index = 0, 7 do
			local z = 20 - index * 12
			part(model, Vector3.new(0.6, 3, 0.6), CFrame.new(side * 26.5, GROUND + 1.5, z), steel)
			if night and index % 4 == 1 then -- 2 lamps per side
				part(model, Vector3.new(0.9, 0.5, 0.9), CFrame.new(side * 26.5, GROUND + 3.2, z), rgb(255, 210, 140), NEON)
			end
		end
	end
	local top = Vector3.new(32, GROUND + 39, -60)
	blocker(part(model, Vector3.new(3, 40, 3), CFrame.new(32, GROUND + 20, -60), rgb(210, 212, 216)))
	part(model, Vector3.new(10, 2, 2), CFrame.new(top), rgb(210, 212, 216))
	for _, z in { -20, -40, -80, -100 } do
		local foot = Vector3.new(26.5, GROUND + 1.2, z)
		local length = (top - foot).Magnitude
		part(model, Vector3.new(0.25, 0.25, length), CFrame.lookAt((top + foot) / 2, foot), steel)
	end
end

-- Downtown: the towers PhoneCatalog.Sets.downtown lists, with lit windows at night.
function SETS.downtown(model: Model, night: boolean)
	local towers = PhoneCatalog.Sets.downtown.towers or {}
	for _, tower in towers do
		local x, z, w, d, h, color = tower.x, tower.z, tower.w, tower.d, tower.h, tower.color
		blocker(part(model, Vector3.new(w, h, d), CFrame.new(x, GROUND + h / 2, z), color))
		if night then
			for _, f in { 0.4, 0.7 } do
				part(model, Vector3.new(w * 0.8, 1, 0.3), CFrame.new(x, GROUND + h * f, z + d / 2 + 0.15), rgb(255, 220, 140), NEON)
			end
		end
	end
end

local setTemplates = {} -- ["set:night"] = Model

-- Builds the road and the set `setId` (an unknown id builds "open") into `scene`. Returns where
-- the set's anchors are, for what Stage draws over them in 2D: { sign = { cframe, size }? } (the
-- overpass's gantry sign, whose text is a TextLabel because SurfaceGuis don't draw in a viewport).
function Scenery.buildSet(scene: Instance, setId: string, night: boolean, _seed: number)
	local id = if SETS[setId] then setId else "open"
	local key = id .. (if night then ":night" else ":day")
	local template = setTemplates[key]
	if not template then
		template = Instance.new("Model")
		template.Name = "Set"
		makeRoad(template, night)
		SETS[id](template, night)
		setTemplates[key] = template
	end
	template:Clone().Parent = scene
	local anchors = {}
	if id == "overpass" then
		anchors.sign = { cframe = SIGN_CFRAME, size = SIGN_SIZE }
	end
	return anchors
end

--------------------------------------------------------------------------------------------------
-- The LOD car
--------------------------------------------------------------------------------------------------

Scenery.LOD_SIZE = Vector3.new(5.2, 2.2, 9.4)

-- A 2-part car (body in its paint, dark roof) standing at `cframe` (the car's stage spot, on the
-- road, nose to -Z). Drone shots, telephoto traffic and props use it.
function Scenery.lod(parent: Instance, cframe: CFrame, color: Color3): Model
	local model = Instance.new("Model")
	model.Name = "Lod"
	part(model, Scenery.LOD_SIZE, cframe * CFrame.new(0, GROUND + 1.1, 0), color).Name = "Body"
	part(model, Vector3.new(4.4, 0.3, 4.4), cframe * CFrame.new(0, GROUND + 2.35, 0.5), rgb(32, 40, 52)).Name = "Roof"
	model.Parent = parent
	return model
end

--------------------------------------------------------------------------------------------------
-- Props
--------------------------------------------------------------------------------------------------

-- Each builder builds its prop around the origin (on the road surface) into `model`. A builder may
-- return 2D marks ({ kind, at } with `at` relative to the prop's spot) that Stage draws over the
-- picture, such as the breakdown's smoke puffs.
local PROPS = {}

function PROPS.skid(model: Model)
	for _, side in { -1, 1 } do
		part(model, Vector3.new(0.5, 0.05, 6), CFrame.new(side * 1.8, GROUND + 0.035, 7.5), rgb(10, 10, 12), nil, 0.35)
	end
end

function PROPS.shockwave(model: Model)
	shaped(model, Enum.PartType.Cylinder, Vector3.new(0.1, 22, 22), CFrame.new(0, GROUND + 0.07, 0) * FLAT, rgb(255, 120, 30), NEON, 0.55)
	shaped(model, Enum.PartType.Cylinder, Vector3.new(0.1, 34, 34), CFrame.new(0, GROUND + 0.05, 0) * FLAT, rgb(255, 120, 30), NEON, 0.85)
end

function PROPS.splash(model: Model)
	local blue = rgb(120, 190, 255)
	shaped(model, Enum.PartType.Cylinder, Vector3.new(0.3, 10, 10), CFrame.new(0, GROUND + 3.6, 0) * FLAT, blue, nil, 0.4)
	for index, offset in { Vector3.new(-3, 0, -2), Vector3.new(3, 0.6, -1), Vector3.new(-2, 1, 3), Vector3.new(2.6, 0.3, 3.4) } do
		shaped(model, Enum.PartType.Ball, Vector3.one * 0.8, CFrame.new(offset + Vector3.new(0, GROUND + 4 + index * 0.25, 0)), blue)
	end
end

function PROPS.Cow(model: Model)
	local white, black = rgb(245, 245, 240), rgb(40, 40, 40)
	local yaw = CFrame.Angles(0, math.rad(90), 0)
	local function at(x: number, y: number, z: number): CFrame
		return yaw * CFrame.new(x, GROUND + y, z)
	end
	part(model, Vector3.new(3, 2.4, 5), at(0, 2.8, 0), white)
	part(model, Vector3.new(1.6, 1.6, 1.6), at(0, 3.6, -3.2), white)
	for _, leg in { { -1, -1.8 }, { 1, -1.8 }, { -1, 1.8 }, { 1, 1.8 } } do
		part(model, Vector3.new(0.6, 1.6, 0.6), at(leg[1], 0.8, leg[2]), black)
	end
	part(model, Vector3.new(3.05, 1, 1.4), at(0, 3.2, -0.6), black)
	part(model, Vector3.new(3.05, 0.9, 1.2), at(0, 2.4, 1.4), black)
end

-- Low enough (about 17 studs tall in all) that the zoom and side shots frame all of it with
-- PROP_AIM below.
function PROPS.UFO(model: Model)
	local y = GROUND + 14
	shaped(model, Enum.PartType.Cylinder, Vector3.new(1.2, 14, 14), CFrame.new(0, y, 0) * FLAT, rgb(170, 175, 185))
	shaped(model, Enum.PartType.Ball, Vector3.new(5, 5, 5), CFrame.new(0, y + 0.8, 0), rgb(140, 220, 255), nil, 0.2)
	shaped(model, Enum.PartType.Cylinder, Vector3.new(0.4, 15, 15), CFrame.new(0, y - 0.3, 0) * FLAT, rgb(120, 255, 160), NEON)
	shaped(model, Enum.PartType.Cylinder, Vector3.new(13, 8, 8), CFrame.new(0, GROUND + 7.5, 0) * FLAT, rgb(170, 255, 190), NEON, 0.8)
	Scenery.lod(model, CFrame.new(0, 6.5, 0) * CFrame.Angles(math.rad(35), 0, math.rad(10)), rgb(196, 40, 28))
end

function PROPS.PoliceChase(model: Model)
	Scenery.lod(model, CFrame.identity, rgb(20, 24, 40))
	part(model, Vector3.new(5.3, 0.5, 9.5), CFrame.new(0, GROUND + 1.2, 0), rgb(240, 240, 240))
	part(model, Vector3.new(1.4, 0.4, 0.8), CFrame.new(-0.8, GROUND + 2.7, 0.5), rgb(255, 40, 40), NEON)
	part(model, Vector3.new(1.4, 0.4, 0.8), CFrame.new(0.8, GROUND + 2.7, 0.5), rgb(40, 90, 255), NEON)
end

-- The Slow Chase: a white boxy SUV with a police car on its tail.
function PROPS.SlowChase(model: Model)
	part(model, Vector3.new(5.2, 2.4, 10), CFrame.new(0, GROUND + 2, -6), rgb(240, 240, 238))
	part(model, Vector3.new(5, 2, 6.4), CFrame.new(0, GROUND + 4.1, -5), rgb(40, 50, 65))
	for _, z in { -9.5, -2.5 } do
		for _, x in { -2.5, 2.5 } do
			part(model, Vector3.new(0.6, 1.8, 1.8), CFrame.new(x, GROUND + 0.9, z), rgb(25, 25, 25))
		end
	end
	Scenery.lod(model, CFrame.new(0, 0, 7), rgb(20, 24, 40))
	part(model, Vector3.new(5.3, 0.5, 9.5), CFrame.new(0, GROUND + 1.2, 7), rgb(240, 240, 240))
	part(model, Vector3.new(1.4, 0.4, 0.8), CFrame.new(-0.8, GROUND + 2.7, 7.5), rgb(255, 40, 40), NEON)
	part(model, Vector3.new(1.4, 0.4, 0.8), CFrame.new(0.8, GROUND + 2.7, 7.5), rgb(40, 90, 255), NEON)
end

function PROPS.Breakdown(model: Model)
	local car = Scenery.lod(model, CFrame.identity, rgb(99, 95, 98))
	local body = car:FindFirstChild("Body")
	if body then
		body.Name = "Paint" -- recoloured from the post's seed after cloning
	end
	part(model, Vector3.new(4.6, 0.2, 3), CFrame.new(0, GROUND + 3.2, -4.3) * CFrame.Angles(math.rad(50), 0, 0), rgb(90, 88, 92))
	local orange = rgb(255, 120, 20)
	for _, side in { -1, 1 } do
		local wedge = part(model, Vector3.new(0.2, 1.2, 0.7), CFrame.new(0, GROUND + 0.6, 9) * CFrame.Angles(0, math.rad(90 + side * 90), 0) * CFrame.new(0, 0, -0.35), orange)
		wedge.Shape = Enum.PartType.Wedge
	end
	return {
		{ kind = "puff", at = Vector3.new(0, 5, -4) },
		{ kind = "puff", at = Vector3.new(-1, 7.5, -3) },
		{ kind = "puff", at = Vector3.new(0.6, 10, -2) },
	}
end

function PROPS.Parade(model: Model)
	part(model, Vector3.new(10, 2.5, 6), CFrame.new(0, GROUND + 1.25, 0), rgb(255, 120, 180))
	for index = 1, 5 do
		local x = -4 + (index - 1) * 2
		shaped(model, Enum.PartType.Ball, Vector3.one * 2, CFrame.new(x, GROUND + 5 + (index % 2), 0), PhoneCatalog.Paint[index % #PhoneCatalog.Paint + 1])
	end
end

-- Hot-air balloons drifting low over the roadside, just past the prop's spot (x 21..31 on the
-- roadside stage), low enough for the zoom and side shots to frame them with PROP_AIM below.
function PROPS.Balloons(model: Model, at: Vector3)
	local colors = { rgb(220, 40, 40), rgb(250, 210, 40), rgb(40, 110, 230) }
	for index, color in colors do
		local spot = Vector3.new(math.max(21, at.X - 3) - at.X + (index - 1) * 5, 8 + (index - 1) * 3, (index - 2) * 8)
		shaped(model, Enum.PartType.Ball, Vector3.new(6, 6, 6), CFrame.new(spot), color)
		part(model, Vector3.new(1.5, 1.5, 1.5), CFrame.new(spot - Vector3.new(0, 4.4, 0)), rgb(140, 100, 60))
	end
end

Scenery.PROPS = PROPS

-- Where each roadside event's prop mostly is, from its spot: Stage shrinks the event's emoji
-- sticker to a badge only when this point is in the picture.
Scenery.PROP_FOCUS = {
	Cow = Vector3.new(0, 2.5, 0),
	UFO = Vector3.new(0, 9, 0),
	PoliceChase = Vector3.new(0, 1.2, 0),
	SlowChase = Vector3.new(0, 2, -2),
	Breakdown = Vector3.new(0, 1.5, 0),
	Parade = Vector3.new(0, 2.5, 0),
	Balloons = Vector3.new(2, 10, 0),
}
-- Studs a shot framed on a roadside event (zoom, side, telephoto) raises its camera and target,
-- for events taller than a car.
Scenery.PROP_AIM = {
	UFO = 7.5,
	Balloons = 8,
}

local propTemplates = {} -- [name] = { model, marks }

local function propTemplate(name: string, at: Vector3)
	local cached = propTemplates[name]
	if cached and name ~= "Balloons" then
		return cached
	end
	local model = Instance.new("Model")
	model.Name = "Prop"
	local marks = PROPS[name](model, at) or {}
	model.WorldPivot = CFrame.identity
	cached = { model = model, marks = marks }
	if name ~= "Balloons" then -- Balloons depend on the spot, so they aren't cached
		propTemplates[name] = cached
	end
	return cached
end

-- Builds a stage's props (PhoneCatalog Prop entries, with "event" already swapped for the event's
-- name by Stage) into `scene`. `placed` maps each role to its car's stage spot (x, y, z), for props
-- that stand over a car. Unknown names are skipped. Returns
-- { marks = { { kind, at: Vector3 } }, built = { [name] = true }, focus = { [name] = Vector3 } }:
-- marks are 2D things Stage projects (the breakdown's smoke puffs), built says which props were
-- drawn, and focus where a drawn roadside event's prop mostly is (PROP_FOCUS), so Stage shrinks the
-- event's emoji sticker to a badge only when the prop is in the picture.
function Scenery.buildProps(scene: Instance, props: { any }?, placed: { [string]: Vector3 }, seed: number, _night: boolean)
	local result = { marks = {}, built = {}, focus = {} }
	for _, entry in props or {} do
		local name = if type(entry) == "table" then (entry.name or entry[1]) else nil
		if type(name) == "string" and PROPS[name] then
			local at = (entry.over and placed[entry.over]) or entry.at
			if typeof(at) == "Vector3" then
				local template = propTemplate(name, at)
				local model = template.model:Clone()
				if name == "Breakdown" then
					local paint = model:FindFirstChild("Paint", true)
					if paint and paint:IsA("BasePart") then
						paint.Color = PhoneCatalog.Paint[PhoneCatalog.roll(seed, 10, #PhoneCatalog.Paint)]
					end
				end
				model:PivotTo(CFrame.new(at))
				model.Parent = scene
				result.built[name] = true
				local focus = Scenery.PROP_FOCUS[name]
				if focus then
					result.focus[name] = at + focus
				end
				for _, mark in template.marks do
					table.insert(result.marks, { kind = mark.kind, at = at + mark.at })
				end
			end
		end
	end
	return result
end

return Scenery
