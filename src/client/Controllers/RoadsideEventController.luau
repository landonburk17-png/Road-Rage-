--[[
	RoadsideEventController: builds and plays the roadside events RoadsideEventService announces
	(content: WorldCatalog.Events). The server writes one JSON string per slot (Event1, Event2...)
	on ReplicatedStorage.RoadRageWorld: the event's name, start time, seed, which side of the road,
	and the road's centreline around it. Everything here is worked out from that and the server
	clock, so every device near the event sees the same thing at the same moment, and a player who
	joins halfway sees it halfway. Nothing goes back to the server.

	The people and animals in them (the stranded driver, the cow and its farmer, the marching band,
	the UFO's cow while it still grazes) are hittable: a player car that drives into one knocks it
	over in a cartoon ragdoll, like the NPC cyclists, then it vanishes in a puff of smoke
	(StreetKnockdown, Config.World.Knockdown; Landon 2026-12-10). Every device tests the same
	replicated cars, so everyone near sees the same hit. Nothing else in an event collides, and a
	ragdoll never touches NPC cars, so events still never change traffic. Hitting one gives nothing.

	  - Breakdown: a car on the shoulder, hood up, steaming, hazards on, its driver waving. A tow
	    truck rolls up the shoulder, hooks it and drives off past the whole jam.
	  - PoliceChase: a sports car and two police cars, lights flashing, tear down the shoulder.
	  - SlowChase: a white boxy SUV crawls down the shoulder at jam speed, a long line of police cars
	    behind it, a news chopper over it and fans with signs cheering by the road (a parody of the
	    famous slow TV chase; Config.World.SlowChase).
	  - Cow: a cow wanders the shoulder saying MOO!, its farmer running after it.
	  - Parade: a marching band and two floats (a giant duck, a giant cone) on the shoulder, moving
	    faster than your lane.
	  - UFO: at night a saucer drops over the road, beams up a cow and zooms off.
	  - Balloons: on calm mornings, hot-air balloons lift off from the fields beside the road.

	Players near an event get a short note at the top saying what it is and where to look. Each
	event fades in as it starts and out as it ends, and its timeline enters and leaves off the ends of
	the stretch of road it was given, so nothing pops in or vanishes in plain view.
	To add one: a WorldCatalog.Events entry plus a builder in EVENTS below. A builder gets a ctx
	(path helpers, side, seeded rng, the event's model) and returns { update(t), anchor() }:
	update places everything for t seconds after the start (it must work from any t, for late
	joiners; add always = true to run it even far away), anchor is where the action is, or nil
	while nothing is showing (for the note and for skipping far-away events). Hide things with
	ctx.show(thing, false), never by unparenting them, and fade moving things with ctx.edge.
]]

local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))
local UI = require(script.Parent:WaitForChild("UI"))
local StreetKnockdown = require(script.Parent:WaitForChild("StreetKnockdown"))

local RoadsideEventController = {}

local W = Config.World
local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local ANIMATE_RANGE = 1300 -- studs: farther than this, an event isn't moved (nobody can see it)
local FADE_IN = 1.2 -- seconds: an event fades in as it starts...
local FADE_OUT = 2.5 -- ...and anything still in view fades out as it ends
local EDGE_FADE = 60 -- studs: things moving along the stretch fade in / out over this near its ends
local SMOKE = "rbxasset://textures/particles/smoke_main.dds"

local WHITE = Color3.fromRGB(240, 240, 238)
local BLACK = Color3.fromRGB(30, 30, 34)
local DARK = Color3.fromRGB(45, 48, 55)
local GLASS = Color3.fromRGB(40, 50, 65)
local TIRE = Color3.fromRGB(25, 25, 25)
local AMBER = Color3.fromRGB(255, 170, 40)
local AMBER_DIM = Color3.fromRGB(120, 80, 30)
local RED = Color3.fromRGB(255, 40, 40)
local BLUE = Color3.fromRGB(40, 90, 255)
local LIGHT_OFF = Color3.fromRGB(60, 60, 70)
local UFO_GREEN = Color3.fromRGB(110, 255, 140)
local SKIN = {
	Color3.fromRGB(255, 220, 180),
	Color3.fromRGB(230, 180, 140),
	Color3.fromRGB(180, 130, 90),
	Color3.fromRGB(120, 80, 55),
}
local PAINT = {
	Color3.fromRGB(196, 40, 28),
	Color3.fromRGB(40, 90, 170),
	Color3.fromRGB(230, 230, 230),
	Color3.fromRGB(50, 50, 55),
	Color3.fromRGB(90, 140, 90),
	Color3.fromRGB(200, 170, 60),
}

--------------------------------------------------------------------------------------------------
-- Building blocks
--------------------------------------------------------------------------------------------------

local function newPart(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	if shape then
		p.Shape = shape
	end
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Parent = parent
	return p
end

-- A model whose pivot is the origin it was built around (feet / wheels on the ground at y = 0,
-- facing -Z), so PivotTo puts it on the road.
local function finish(m: Model): Model
	m.WorldPivot = CFrame.identity
	return m
end

local function newModel(name: string, parent: Instance?): Model
	local m = Instance.new("Model")
	m.Name = name
	m.Parent = parent
	return m
end

local function night(): boolean
	return Lighting:GetAttribute("RoadRageNight") == true
end

local function setLit(part: BasePart, on: boolean, onColor: Color3, offColor: Color3)
	part.Material = if on then Enum.Material.Neon else Enum.Material.SmoothPlastic
	part.Color = if on then onColor else offColor
end

local function signText(part: BasePart, face: Enum.NormalId, text: string, color: Color3?, background: Color3?)
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	gui.LightInfluence = 0.3
	gui.MaxDistance = 600
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = if background then 0 else 1
	label.BackgroundColor3 = background or WHITE
	label.TextColor3 = color or BLACK
	label.Font = Enum.Font.LuckiestGuy
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = part
end

local function smoke(parent: BasePart, offset: Vector3, color: Color3, rate: number): ParticleEmitter
	local attachment = Instance.new("Attachment")
	attachment.Position = offset
	attachment.Parent = parent
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = SMOKE
	emitter.Color = ColorSequence.new(color)
	emitter.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1.5), NumberSequenceKeypoint.new(1, 6) })
	emitter.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.45), NumberSequenceKeypoint.new(1, 1) })
	emitter.Lifetime = NumberRange.new(1.8, 3)
	emitter.Speed = NumberRange.new(3, 5)
	emitter.SpreadAngle = Vector2.new(20, 20)
	emitter.Acceleration = Vector3.new(0, 2, 0)
	emitter.Rate = rate
	emitter.LightInfluence = 0.6
	emitter.Parent = attachment
	return emitter
end

-- A blocky car (15 long, like the NPC sedans). Returns the model and its light parts.
local function car(parent: Instance?, color: Color3, sporty: boolean?): (Model, { [string]: BasePart })
	local m = newModel("Car", parent)
	local L, Wd = 15, 6.6
	local bodyH = if sporty then 2.2 else 2.6
	local lights = {}
	local body = newPart(m, "Body", Vector3.new(Wd, bodyH, L), CFrame.new(0, 1.2 + bodyH / 2, 0), color)
	body.CastShadow = true
	lights.body = body
	newPart(m, "Cabin", Vector3.new(Wd * 0.9, if sporty then 1.8 else 2.3, L * (if sporty then 0.42 else 0.5)), CFrame.new(0, 1.2 + bodyH + (if sporty then 0.9 else 1.15), 0.6), GLASS, Enum.Material.Glass)
	for _, z in { -1, 1 } do
		for _, x in { -1, 1 } do
			newPart(m, "Wheel", Vector3.new(1.2, 2.6, 2.6), CFrame.new(x * (Wd / 2 - 0.45), 1.3, z * (L / 2 - 2.4)), TIRE, nil, Enum.PartType.Cylinder)
		end
	end
	for _, x in { -1, 1 } do
		local key = if x < 0 then "L" else "R"
		lights["Head" .. key] = newPart(m, "Headlight", Vector3.new(1.3, 0.6, 0.2), CFrame.new(x * (Wd / 2 - 1.1), 1.2 + bodyH * 0.6, -L / 2 - 0.08), Color3.fromRGB(255, 248, 220), Enum.Material.Neon)
		lights["Tail" .. key] = newPart(m, "Taillight", Vector3.new(1.3, 0.6, 0.2), CFrame.new(x * (Wd / 2 - 1.1), 1.2 + bodyH * 0.6, L / 2 + 0.08), Color3.fromRGB(150, 20, 20))
		lights["HazardF" .. key] = newPart(m, "Hazard", Vector3.new(0.5, 0.6, 0.2), CFrame.new(x * (Wd / 2 - 0.25), 1.2 + bodyH * 0.6, -L / 2 - 0.08), AMBER_DIM)
		lights["HazardB" .. key] = newPart(m, "Hazard", Vector3.new(0.5, 0.6, 0.2), CFrame.new(x * (Wd / 2 - 0.25), 1.2 + bodyH * 0.6, L / 2 + 0.08), AMBER_DIM)
	end
	return finish(m), lights
end

-- A police car: white with a black middle, a red/blue light bar and POLICE on the doors.
local function policeCar(parent: Instance?): (Model, BasePart, BasePart, PointLight)
	local m, lights = car(parent, WHITE)
	local band = newPart(m, "Doors", Vector3.new(6.7, 2.62, 5), CFrame.new(0, 2.5, 0.4), BLACK)
	signText(band, Enum.NormalId.Left, "POLICE", WHITE)
	signText(band, Enum.NormalId.Right, "POLICE", WHITE)
	local roof = 1.2 + 2.6 + 2.3 + 0.25
	local red = newPart(m, "BarRed", Vector3.new(2.4, 0.5, 1), CFrame.new(-1.3, roof, 0.6), RED, Enum.Material.Neon)
	local blue = newPart(m, "BarBlue", Vector3.new(2.4, 0.5, 1), CFrame.new(1.3, roof, 0.6), BLUE, Enum.Material.Neon)
	local glow = Instance.new("PointLight")
	glow.Range = 18
	glow.Brightness = 2
	glow.Parent = lights.body
	finish(m)
	return m, red, blue, glow
end

-- A person (about 5 studs tall) with parts posed every frame by pose().
type Rig = { model: Model, torso: BasePart, head: BasePart, armL: BasePart, armR: BasePart, legL: BasePart, legR: BasePart, hat: BasePart? }

local function person(parent: Instance?, shirt: Color3, pants: Color3, skin: Color3, hat: string?): Rig
	local m = newModel("Person", parent)
	local rig: Rig = {
		model = m,
		torso = newPart(m, "Torso", Vector3.new(1.9, 2, 1), CFrame.new(0, 3, 0), shirt),
		head = newPart(m, "Head", Vector3.new(1.3, 1.3, 1.3), CFrame.new(0, 4.6, 0), skin, nil, Enum.PartType.Ball),
		armL = newPart(m, "Arm", Vector3.new(0.7, 1.9, 0.8), CFrame.new(-1.35, 3, 0), shirt),
		armR = newPart(m, "Arm", Vector3.new(0.7, 1.9, 0.8), CFrame.new(1.35, 3, 0), shirt),
		legL = newPart(m, "Leg", Vector3.new(0.8, 2, 0.9), CFrame.new(-0.45, 1, 0), pants),
		legR = newPart(m, "Leg", Vector3.new(0.8, 2, 0.9), CFrame.new(0.45, 1, 0), pants),
	}
	if hat == "straw" then
		rig.hat = newPart(m, "Hat", Vector3.new(0.4, 2.6, 2.6), CFrame.new(0, 5.25, 0) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(225, 195, 110), nil, Enum.PartType.Cylinder)
	elseif hat == "band" then
		rig.hat = newPart(m, "Hat", Vector3.new(1.6, 1.2, 1.2), CFrame.new(0, 5.6, 0) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(150, 20, 30), nil, Enum.PartType.Cylinder)
	end
	finish(m)
	return rig
end

-- Poses a rig standing at `base` (feet), legs swinging by `swing` radians, arms raised by `lift`.
local function pose(rig: Rig, base: CFrame, swing: number, lift: number?, hop: number?)
	local up = hop or 0
	local raise = lift or 0
	rig.legL.CFrame = base * CFrame.new(-0.45, 2 + up, 0) * CFrame.Angles(swing, 0, 0) * CFrame.new(0, -1, 0)
	rig.legR.CFrame = base * CFrame.new(0.45, 2 + up, 0) * CFrame.Angles(-swing, 0, 0) * CFrame.new(0, -1, 0)
	rig.torso.CFrame = base * CFrame.new(0, 3 + up, 0)
	rig.armL.CFrame = base * CFrame.new(-1.35, 3.9 + up, 0) * CFrame.Angles(-swing + raise, 0, 0) * CFrame.new(0, -0.9, 0)
	rig.armR.CFrame = base * CFrame.new(1.35, 3.9 + up, 0) * CFrame.Angles(swing + raise, 0, 0) * CFrame.new(0, -0.9, 0)
	rig.head.CFrame = base * CFrame.new(0, 4.65 + up, 0)
	if rig.hat then
		local y = if rig.hat.Size.X > 1 then 5.6 else 5.25
		rig.hat.CFrame = base * CFrame.new(0, y + up, 0) * CFrame.Angles(0, 0, math.rad(90))
	end
end

type Cow = { model: Model, legs: { BasePart }, moo: BillboardGui }

local function cow(parent: Instance?): Cow
	local m = newModel("Cow", parent)
	local body = newPart(m, "Body", Vector3.new(3.2, 3, 6.4), CFrame.new(0, 3.7, 0), WHITE)
	body.CastShadow = true
	for _, spot in { { -1, 0.4, -1.2, 1.6 }, { 1, -0.3, 1.1, 2 }, { -1, -0.5, 1.8, 1.2 }, { 1, 0.6, -1.6, 1.3 } } do
		newPart(m, "Spot", Vector3.new(0.1, spot[4] * 0.8, spot[4]), CFrame.new(spot[1] * 1.62, 3.7 + spot[2], spot[3]), BLACK)
	end
	newPart(m, "Head", Vector3.new(2.2, 2.2, 2.4), CFrame.new(0, 4.7, -4.1), WHITE)
	newPart(m, "Snout", Vector3.new(1.9, 1.1, 0.7), CFrame.new(0, 4.15, -5.55), Color3.fromRGB(240, 170, 170))
	newPart(m, "Patch", Vector3.new(1.2, 1, 0.1), CFrame.new(0.4, 5.1, -5.32), BLACK)
	for _, x in { -1, 1 } do
		newPart(m, "Horn", Vector3.new(0.35, 1, 0.35), CFrame.new(x * 0.8, 6.1, -3.9), Color3.fromRGB(240, 230, 200))
		newPart(m, "Ear", Vector3.new(0.9, 0.35, 0.6), CFrame.new(x * 1.45, 5.3, -3.8), WHITE)
		newPart(m, "Eye", Vector3.new(0.3, 0.3, 0.1), CFrame.new(x * 0.6, 5.2, -5.33), BLACK)
	end
	newPart(m, "Udder", Vector3.new(1.4, 0.7, 1.6), CFrame.new(0, 1.95, 1.3), Color3.fromRGB(240, 170, 170))
	newPart(m, "Tail", Vector3.new(0.3, 2.4, 0.3), CFrame.new(0, 3.4, 3.35) * CFrame.Angles(math.rad(-12), 0, 0), WHITE)
	local legs = {}
	for _, z in { -1, 1 } do
		for _, x in { -1, 1 } do
			table.insert(legs, newPart(m, "Leg", Vector3.new(0.8, 2.3, 0.8), CFrame.new(x * 1.1, 1.15, z * 2.4), WHITE))
		end
	end
	local moo = Instance.new("BillboardGui")
	moo.Size = UDim2.fromOffset(110, 46)
	moo.StudsOffsetWorldSpace = Vector3.new(0, 4.5, -3)
	moo.MaxDistance = 400
	moo.AlwaysOnTop = true
	moo.Enabled = false
	local bubble = UI.label({
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 0,
		BackgroundColor3 = WHITE,
		TextColor3 = BLACK,
		Font = UI.DisplayFont,
		TextScaled = true,
		Text = "MOO!",
	})
	UI.corner(14).Parent = bubble
	bubble.Parent = moo
	moo.Parent = body
	finish(m)
	return { model = m, legs = legs, moo = moo }
end

local function poseCow(c: Cow, base: CFrame, walk: number)
	c.model:PivotTo(base * CFrame.new(0, math.abs(math.sin(walk)) * 0.15, 0))
	local swing = math.sin(walk) * 0.45
	for i, leg in c.legs do
		local x = if i % 2 == 1 then -1.1 else 1.1
		local z = if i <= 2 then -2.4 else 2.4
		local s = if i == 1 or i == 4 then swing else -swing
		leg.CFrame = base * CFrame.new(x, 2.3, z) * CFrame.Angles(s, 0, 0) * CFrame.new(0, -1.15, 0)
	end
end

--------------------------------------------------------------------------------------------------
-- Knocking them over (StreetKnockdown does the physics, the bubble and the poof)
--------------------------------------------------------------------------------------------------

-- A thing in an event that a car can knock over. The builder keeps posing it while `down` is
-- false; once it's down the ragdoll owns its parts, and once `gone` it stays hidden.
type Actor = { kind: string, model: Model, rig: Rig?, cow: Cow?, canHit: (() -> boolean)?, down: boolean, gone: boolean }

local function partsOf(model: Model): { BasePart }
	local list = {}
	for _, item in model:GetDescendants() do
		if item:IsA("BasePart") then
			table.insert(list, item)
		end
	end
	return list
end

-- The top of a limb (where it hangs from the body), from where the builder last posed it.
local function topOf(part: BasePart): Vector3
	return (part.CFrame * CFrame.new(0, part.Size.Y / 2 - 0.1, 0)).Position
end

-- A person: hips, shoulders and neck are ball sockets on the torso; the hat stays on the head and
-- anything else (a band member's horn) stays in their hands... well, on their chest.
local function personRagdoll(rig: Rig)
	local sockets = {
		{ rig.legL, topOf(rig.legL) },
		{ rig.legR, topOf(rig.legR) },
		{ rig.armL, topOf(rig.armL) },
		{ rig.armR, topOf(rig.armR) },
		{ rig.head, (rig.torso.CFrame * CFrame.new(0, 1.05, 0)).Position },
	}
	local jointed = { [rig.torso] = true, [rig.legL] = true, [rig.legR] = true, [rig.armL] = true, [rig.armR] = true, [rig.head] = true }
	local welds = {}
	for _, part in partsOf(rig.model) do
		if not jointed[part] then
			table.insert(welds, { part, if part == rig.hat then rig.head else rig.torso })
		end
	end
	return rig.torso, sockets, welds
end

local COW_HEAD = { Head = true, Snout = true, Patch = true, Horn = true, Ear = true, Eye = true }

-- A cow: legs and head on ball sockets, its face stays on its head, spots, udder and tail on its body.
local function cowRagdoll(c: Cow)
	local body = c.model:FindFirstChild("Body") :: BasePart
	local head = c.model:FindFirstChild("Head") :: BasePart?
	local sockets = {}
	local jointed = { [body] = true }
	for _, leg in c.legs do
		table.insert(sockets, { leg, topOf(leg) })
		jointed[leg] = true
	end
	if head then
		table.insert(sockets, { head, (body.CFrame * CFrame.new(0, 0.8, -3.1)).Position })
		jointed[head] = true
	end
	local welds = {}
	for _, part in partsOf(c.model) do
		if not jointed[part] then
			table.insert(welds, { part, if head and COW_HEAD[part.Name] then head else body })
		end
	end
	return body, sockets, welds
end

-- The middle of an actor, for the hit test.
local function actorPoint(actor: Actor): Vector3?
	if actor.rig then
		return actor.rig.torso.Position
	end
	local body = actor.model:FindFirstChild("Body")
	return if body and body:IsA("BasePart") then body.Position else nil
end

local function knockOver(actor: Actor, car, onGone: () -> ())
	local core, sockets, welds
	if actor.rig then
		core, sockets, welds = personRagdoll(actor.rig)
	else
		local c = actor.cow :: Cow
		c.moo.Enabled = false
		core, sockets, welds = cowRagdoll(c)
	end
	local K = W.Knockdown
	StreetKnockdown.knock({
		parts = partsOf(actor.model),
		core = core,
		sockets = sockets,
		welds = welds,
		car = car,
		lines = if actor.cow then K.CowLines else K.DownLines,
		sound = if actor.cow then "Moo" else nil,
		onGone = onGone,
	})
	actor.down = true -- only now: if the knock failed, the builder keeps posing it
end

local function playSound(id: string, parent: Instance, volume: number, looped: boolean?): Sound?
	if id == "" then
		return nil
	end
	local sound = Instance.new("Sound")
	sound.SoundId = id
	sound.Volume = volume
	sound.Looped = looped == true
	sound.RollOffMaxDistance = 400
	sound.SoundGroup = Sfx.group("ambience") -- the player's SOUND settings
	sound.Parent = parent
	sound:Play()
	return sound
end

local function ease(x: number): number
	x = math.clamp(x, 0, 1)
	return x * x * (3 - 2 * x)
end

--------------------------------------------------------------------------------------------------
-- The road path an event runs along
--------------------------------------------------------------------------------------------------

type Path = { points: { Vector3 }, cum: { number }, tangents: { Vector3 }, length: number }

local function readPath(flat: { number }): Path?
	local points = {}
	for i = 1, #flat - 2, 3 do
		local x, y, z = flat[i], flat[i + 1], flat[i + 2]
		if typeof(x) ~= "number" or typeof(y) ~= "number" or typeof(z) ~= "number" then
			return nil
		end
		table.insert(points, Vector3.new(x, y, z))
	end
	if #points < 2 then
		return nil
	end
	local cum = { 0 }
	for i = 2, #points do
		cum[i] = cum[i - 1] + (points[i] - points[i - 1]).Magnitude
	end
	-- A flat heading at every point (from its neighbours), blended along each segment by pathFrame,
	-- so things offset to the side glide round curves instead of jumping at each point.
	local tangents = {}
	for i = 1, #points do
		local a, b = points[math.max(1, i - 1)], points[math.min(#points, i + 1)]
		local flatDirection = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
		tangents[i] = if flatDirection.Magnitude > 1e-3 then flatDirection.Unit else -Vector3.zAxis
	end
	return { points = points, cum = cum, tangents = tangents, length = cum[#points] }
end

-- The frame `d` studs along the path, `lateral` studs to the right of the centreline (negative is
-- left) and `height` up, facing along the road (+d) and following its slope.
local function pathFrame(path: Path, d: number, lateral: number, height: number): CFrame
	d = math.clamp(d, 0, path.length)
	local points, cum = path.points, path.cum
	local lo, hi = 1, #points - 1
	while lo < hi do
		local mid = math.floor((lo + hi + 1) / 2)
		if cum[mid] <= d then
			lo = mid
		else
			hi = mid - 1
		end
	end
	local a, b = points[lo], points[lo + 1]
	local span = cum[lo + 1] - cum[lo]
	local f = if span > 1e-6 then (d - cum[lo]) / span else 0
	local position = a:Lerp(b, f)
	local flat = path.tangents[lo]:Lerp(path.tangents[lo + 1], f)
	flat = if flat.Magnitude > 1e-3 then flat.Unit else -Vector3.zAxis
	local right = flat:Cross(Vector3.yAxis)
	local slope = (b.Y - a.Y) / math.max(span, 1e-3)
	local forward = (flat + Vector3.new(0, slope, 0)).Unit
	local origin = position + right * lateral + Vector3.new(0, height, 0)
	return CFrame.lookAt(origin, origin + forward)
end

type Ctx = {
	path: Path,
	model: Model, -- everything of this event that's showing goes in here
	hidden: Folder, -- and everything hidden in here (never parented), so stop() destroys both
	side: number, -- +1 right of the traffic, -1 left
	half: number,
	shoulder: number,
	lane: number, -- lateral of the shoulder's middle on this event's side
	centre: number, -- studs along the path where the event is centred
	seconds: number,
	rng: Random, -- seeded the same on every device
	at: (d: number, lateral: number, height: number?) -> CFrame,
	show: (thing: Instance, visible: boolean) -> (),
	edge: (thing: Instance, d: number) -> (), -- fades a moving thing at `d` near the stretch's ends
	spots: { Vector3 }, -- Balloons: each balloon's ground, picked by the server
	-- Makes a person (Rig) or a cow knockable by cars. Pose it only while `not actor.down`.
	-- canHit, if given, says when it can be hit (the UFO's cow only while it's on the ground).
	hittable: (kind: string, thing: any, canHit: (() -> boolean)?) -> Actor,
}

--------------------------------------------------------------------------------------------------
-- The events
--------------------------------------------------------------------------------------------------

local EVENTS = {}

-- Returns the first of these models that's showing (in the event's model), or nil.
local function firstShowing(ctx: Ctx, models: { Model }): Vector3?
	for _, m in models do
		if m.Parent == ctx.model then
			return m:GetPivot().Position
		end
	end
	return nil
end

-- A car broken down on the shoulder, its driver waving at the traffic behind it. A tow truck
-- reverses down the shoulder from up ahead (8 s to 30 s), hooks the car (36 s to 42 s) and leaves
-- with it at 44 s, accelerating past the whole jam and off the end of the stretch by about 58 s.
EVENTS.Breakdown = function(ctx: Ctx)
	local brokenColor = PAINT[ctx.rng:NextInteger(1, #PAINT)]
	local broken, lights = car(ctx.model, brokenColor)
	local hood = newPart(broken, "Hood", Vector3.new(6.2, 0.25, 4.4), CFrame.new(0, 3.95, -7.5 + 4.6) * CFrame.Angles(math.rad(55), 0, 0) * CFrame.new(0, 0, -2.2), brokenColor)
	hood.CastShadow = true
	finish(broken)
	local steam = smoke(lights.body, Vector3.new(0, 1.5, -5), Color3.fromRGB(225, 225, 225), 10)

	local driver = person(ctx.model, Color3.fromRGB(70, 110, 180), Color3.fromRGB(50, 50, 60), SKIN[ctx.rng:NextInteger(1, #SKIN)])
	local driverActor = ctx.hittable("person", driver)

	local truck = newModel("TowTruck", ctx.model)
	local truckColor = Color3.fromRGB(245, 175, 40)
	newPart(truck, "Chassis", Vector3.new(7, 2.2, 22), CFrame.new(0, 2.5, 0), DARK).CastShadow = true
	local cab = newPart(truck, "Cab", Vector3.new(7, 5.2, 7), CFrame.new(0, 6.2, -7.5), truckColor)
	cab.CastShadow = true
	newPart(truck, "Windshield", Vector3.new(6.4, 2.2, 0.2), CFrame.new(0, 7.2, -11.05), GLASS, Enum.Material.Glass)
	signText(cab, Enum.NormalId.Left, "HONK & TOW", BLACK)
	signText(cab, Enum.NormalId.Right, "HONK & TOW", BLACK)
	-- The boom rises towards the back; the chain hangs from its tip.
	newPart(truck, "Boom", Vector3.new(0.9, 0.9, 8), CFrame.new(0, 5.5, 8) * CFrame.Angles(math.rad(-25), 0, 0), Color3.fromRGB(60, 60, 65), Enum.Material.Metal)
	newPart(truck, "Chain", Vector3.new(0.3, 3, 0.3), CFrame.new(0, 5.7, 11.6), Color3.fromRGB(90, 90, 95), Enum.Material.Metal)
	local beacon = newPart(truck, "Beacon", Vector3.new(2.4, 0.6, 1), CFrame.new(0, 9.1, -7.5), AMBER_DIM)
	for _, z in { -1, 1 } do
		for _, x in { -1, 1 } do
			newPart(truck, "Wheel", Vector3.new(1.4, 3, 3), CFrame.new(x * 3.4, 1.5, z * 7.5), TIRE, nil, Enum.PartType.Cylinder)
		end
	end
	for _, x in { -1, 1 } do
		newPart(truck, "Headlight", Vector3.new(1.3, 0.6, 0.2), CFrame.new(x * 2.4, 4.5, -11.08), Color3.fromRGB(255, 248, 220), Enum.Material.Neon)
	end
	finish(truck)

	local c, lane = ctx.centre, ctx.lane
	local HITCH = 20 -- studs from the truck's middle back to the towed car's middle (a little gap)
	local parked = ctx.at(c, lane, 0)
	local roadEnd = ctx.path.length
	local function truckD(t: number): number
		if t < 30 then
			-- Reversing in from the far end of the stretch, slowing as it gets there.
			local x = math.clamp((t - 8) / 22, 0, 1)
			local from = math.max(roadEnd, c + HITCH)
			return from - (from - (c + HITCH)) * (1 - (1 - x) ^ 1.5)
		elseif t < 44 then
			return c + HITCH
		end
		return c + HITCH + 2.2 * (t - 44) ^ 2
	end
	-- The car on the hook: behind the truck, front wheels lifted (pitched up round its rear axle).
	local function towed(dTruck: number): CFrame
		return ctx.at(dTruck - HITCH, lane, 0) * CFrame.new(0, 0, 5.1) * CFrame.Angles(math.rad(9), 0, 0) * CFrame.new(0, 0, -5.1)
	end
	-- Where the driver stands waving: behind the car, facing the traffic coming up.
	local standing = ctx.at(c - 10.5, lane, 0).Position
	local lookBack = ctx.at(c - 30, lane - ctx.side * 12, 0).Position
	local standFrame = CFrame.lookAt(standing, Vector3.new(lookBack.X, standing.Y, lookBack.Z))
	-- The walk to the cab runs on the traffic side of the car and the truck (the far side is a
	-- concrete barrier), between them and the stopped cars in the outer lane.
	local walkLateral = lane - ctx.side * 5.2
	local cabD = c + HITCH + 7.5

	return {
		update = function(t: number)
			local blink = (t * 1.6) % 1 < 0.5
			for key, part in lights do
				if string.sub(key, 1, 6) == "Hazard" then
					setLit(part, blink and t < 44, AMBER, AMBER_DIM)
				end
			end
			steam.Rate = if t >= FADE_IN and t < 32 then 10 else 0

			local dT = truckD(t)
			ctx.show(truck, t >= 8 and dT < roadEnd - 2)
			ctx.edge(truck, dT)
			truck:PivotTo(ctx.at(dT, lane, 0))
			setLit(beacon, (t * 2.4) % 1 < 0.5, AMBER, AMBER_DIM)

			if t < 36 then
				broken:PivotTo(parked)
			elseif t < 44 then
				broken:PivotTo(parked:Lerp(towed(dT), ease((t - 36) / 6)))
			else
				broken:PivotTo(towed(dT))
			end
			ctx.show(broken, t < 44 or dT - HITCH < roadEnd - 2)
			ctx.edge(broken, if t >= 44 then dT - HITCH else c)

			ctx.show(driver.model, t < 42.5)
			if driverActor.down then
				-- Knocked over: the ragdoll has him now (the tow truck leaves without him).
			elseif t < 34 then
				-- Waves until 16 s and again from 22 s to 30 s, arms easing up and down.
				local wave = (1 - ease((t - 16) / 0.4)) + ease((t - 22) / 0.4) * (1 - ease((t - 30) / 0.4))
				local lift = wave * (math.pi * 0.85 + math.sin(t * 9) * 0.35)
				pose(driver, standFrame, 0, lift, wave * math.abs(math.sin(t * 4.5)) * 0.4)
			else
				local walk = math.clamp((t - 34) / 8, 0, 1)
				local turn = ease((t - 34) / 1.2) -- turn and step out over the first second
				local d = (c - 10.5) + (cabD - (c - 10.5)) * walk
				local walking = ctx.at(d, lane + (walkLateral - lane) * turn, 0)
				pose(driver, standFrame:Lerp(walking, turn), math.sin(t * 8) * 0.6 * turn)
			end
		end,
		anchor = function(): Vector3?
			return firstShowing(ctx, { broken, truck })
		end,
	}
end

-- A sports car with two police cars on its tail, flying down the shoulder past the jam from one
-- end of the stretch to the other (gone by about 18 s).
EVENTS.PoliceChase = function(ctx: Ctx)
	local suspect = car(ctx.model, Color3.fromRGB(255, 200, 30), true)
	local cops = {}
	for i = 1, 2 do
		local m, red, blue, glow = policeCar(ctx.model)
		cops[i] = { model = m, red = red, blue = blue, glow = glow, gap = 26 + (i - 1) * 24 }
	end
	local siren = nil
	local SPEED = 52
	local roadEnd = ctx.path.length
	return {
		update = function(t: number)
			local d = SPEED * math.max(0, t - 1)
			local weave = math.sin(t * 2.6) * 0.9
			ctx.show(suspect, t >= 1 and d > 0 and d < roadEnd - 2)
			ctx.edge(suspect, d)
			suspect:PivotTo(ctx.at(d, ctx.lane + weave, 0))
			local flash = (t * 6) % 1 < 0.5
			for i, cop in cops do
				local cd = d - cop.gap
				ctx.show(cop.model, cd > 0 and cd < roadEnd - 2)
				ctx.edge(cop.model, cd)
				cop.model:PivotTo(ctx.at(cd, ctx.lane + math.sin(t * 2.6 - 0.5 * i) * 0.9, 0))
				local on = if i == 1 then flash else not flash
				setLit(cop.red, on, RED, LIGHT_OFF)
				setLit(cop.blue, not on, BLUE, LIGHT_OFF)
				cop.glow.Color = if on then RED else BLUE
				cop.glow.Enabled = night() and math.min(cd, roadEnd - cd) > 32 -- not while it's faded out
			end
			if not siren and t >= 1 and Config.Sounds.Siren ~= "" then
				local body = cops[1].model:FindFirstChild("Body")
				if body then
					siren = playSound(Config.Sounds.Siren, body, 0.5, true)
				end
			end
		end,
		anchor = function(): Vector3?
			return firstShowing(ctx, { suspect, cops[1].model, cops[2].model })
		end,
	}
end

-- The Slow Chase (Config.World.SlowChase, Landon 2026-12-11): a parody of the famous slow-speed TV
-- chase. A plain white boxy SUV crawls down the shoulder at jam speed with a long line of police
-- cars behind it, every light bar flashing, a news chopper hanging over it (spotlight on it at
-- night) and fans beside the road holding up signs and cheering as it passes. The joke is that the
-- "chase" is no faster than the jam: players crawl along beside it the whole way. No real names,
-- people or car brands anywhere. Nothing in it collides; only the fans can be knocked over.
EVENTS.SlowChase = function(ctx: Ctx)
	local S = W.SlowChase or {}
	local copCount = math.clamp(math.floor(S.Cops or 8), 1, 14)
	local copGap = S.CopGap or 21
	local firstGap = S.SuspectGap or 30
	local roadEnd = ctx.path.length
	-- Whole convoy in at the start of the stretch, out off the far end just before the event ends.
	local TAIL = firstGap + (copCount - 1) * copGap + 20
	local SPEED = (roadEnd + TAIL) / math.max(10, ctx.seconds - 6)
	local laneLat = ctx.lane - ctx.side * 0.5

	-- The SUV: tall, square and white, dark windows all round, a spare wheel on the back door.
	local suv = newModel("WhiteSUV", ctx.model)
	local L, Wd = 16, 7
	local body = newPart(suv, "Body", Vector3.new(Wd, 3.2, L), CFrame.new(0, 1.5 + 1.6, 0), WHITE)
	body.CastShadow = true
	newPart(suv, "Cabin", Vector3.new(Wd - 0.2, 3, L * 0.66), CFrame.new(0, 4.7 + 1.5, 1.6), WHITE).CastShadow = true
	newPart(suv, "SideGlass", Vector3.new(Wd, 2.1, L * 0.6), CFrame.new(0, 6.3, 1.6), GLASS, Enum.Material.Glass)
	newPart(suv, "Windshield", Vector3.new(Wd - 0.8, 2.1, 0.2), CFrame.new(0, 6.3, 1.6 - L * 0.33 - 0.05), GLASS, Enum.Material.Glass)
	newPart(suv, "Grille", Vector3.new(Wd - 1.6, 1.2, 0.2), CFrame.new(0, 3.2, -L / 2 - 0.08), DARK)
	newPart(suv, "Bumper", Vector3.new(Wd + 0.2, 0.7, 0.8), CFrame.new(0, 1.8, -L / 2 - 0.2), DARK)
	newPart(suv, "RearBumper", Vector3.new(Wd + 0.2, 0.7, 0.8), CFrame.new(0, 1.8, L / 2 + 0.2), DARK)
	newPart(suv, "Spare", Vector3.new(1, 3, 3), CFrame.new(0, 4.4, L / 2 + 0.6) * CFrame.Angles(0, math.rad(90), 0), TIRE, nil, Enum.PartType.Cylinder)
	newPart(suv, "RoofRack", Vector3.new(Wd - 1.4, 0.3, L * 0.5), CFrame.new(0, 7.95, 1.6), DARK)
	for _, z in { -1, 1 } do
		for _, x in { -1, 1 } do
			newPart(suv, "Wheel", Vector3.new(1.4, 3, 3), CFrame.new(x * (Wd / 2 - 0.4), 1.5, z * (L / 2 - 2.8)), TIRE, nil, Enum.PartType.Cylinder)
		end
	end
	for _, x in { -1, 1 } do
		newPart(suv, "Headlight", Vector3.new(1.2, 0.7, 0.2), CFrame.new(x * (Wd / 2 - 0.9), 3.2, -L / 2 - 0.1), Color3.fromRGB(255, 248, 220), Enum.Material.Neon)
		newPart(suv, "Taillight", Vector3.new(0.6, 1.4, 0.2), CFrame.new(x * (Wd / 2 - 0.4), 3.4, L / 2 + 0.1), RED, Enum.Material.Neon)
	end
	finish(suv)

	local cops = {}
	for i = 1, copCount do
		local m, red, blue, glow = policeCar(ctx.model)
		-- Only the first three light up the road at night: plenty for the look, and cheap.
		cops[i] = { model = m, red = red, blue = blue, glow = glow, gap = firstGap + (i - 1) * copGap, lit = i <= 3 }
	end

	-- The news chopper, hovering just ahead of the SUV and out over its side of the road.
	local chopper = newModel("NewsChopper", ctx.model)
	local blue = Color3.fromRGB(30, 90, 170)
	newPart(chopper, "Cabin", Vector3.new(6, 5.5, 11), CFrame.new(), blue) -- no shadow: from 70 up it's a big dark blob on the road
	newPart(chopper, "Glass", Vector3.new(5.6, 3.6, 3), CFrame.new(0, 0.6, -5), GLASS, Enum.Material.Glass)
	newPart(chopper, "Boom", Vector3.new(1.4, 1.4, 14), CFrame.new(0, 1, 12), blue)
	newPart(chopper, "TailFin", Vector3.new(0.5, 4, 2.5), CFrame.new(0.6, 2.6, 18.5), WHITE)
	for _, x in { -2.6, 2.6 } do
		newPart(chopper, "Skid", Vector3.new(0.5, 0.5, 11), CFrame.new(x, -3.6, 0), DARK)
	end
	local label = newPart(chopper, "Label", Vector3.new(6.2, 2, 6), CFrame.new(0, 0, 1), blue)
	signText(label, Enum.NormalId.Left, "LIVE", WHITE, RED)
	signText(label, Enum.NormalId.Right, "LIVE", WHITE, RED)
	local rotor = newPart(chopper, "Rotor", Vector3.new(30, 0.25, 1.4), CFrame.new(0, 3.6, 0), DARK)
	local rotor2 = newPart(chopper, "Rotor2", Vector3.new(1.4, 0.25, 30), CFrame.new(0, 3.6, 0), DARK)
	local tailRotor = newPart(chopper, "TailRotor", Vector3.new(0.25, 5, 0.8), CFrame.new(1, 2.6, 19), DARK)
	finish(chopper)
	-- Its spotlight rides on an invisible part 40 studs over the SUV (lights reach 120 at most).
	local carrier = newPart(ctx.model, "SpotCarrier", Vector3.new(0.2, 0.2, 0.2), CFrame.new(), DARK)
	carrier.Transparency = 1
	local spot = Instance.new("SpotLight")
	spot.Face = Enum.NormalId.Bottom
	spot.Angle = 40
	spot.Range = 60
	spot.Brightness = 5
	spot.Color = Color3.fromRGB(240, 245, 255)
	spot.Shadows = false
	spot.Parent = carrier
	local chopperHeight = S.ChopperHeight or 70
	local chopperLead = S.ChopperLead or 14
	local chopperOut = ctx.side * (S.ChopperOut or 22)

	-- The fans: beside the road on the SUV's side, standing on whatever ground is there (none on a
	-- bridge: then that fan stays home). Each holds up a sign and goes wild as the SUV goes by.
	local fans = {}
	local signs = WorldCatalog.SlowChaseSigns or { "GO!" }
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { ctx.model, ctx.hidden }
	params.IgnoreWater = false
	local fanCount = math.clamp(math.floor(S.Fans or 6), 0, 12)
	-- Ground a fan can stand on beside the road at `d`: tried at FanOut past the edge, then a little
	-- further out, so nobody ends up standing on top of the barrier (it's 2.5 studs up) or a wall.
	local function groundAt(d: number): (CFrame?, Vector3?)
		for _, extra in { 0, 3, 6 } do
			local road = ctx.at(d, ctx.side * (ctx.half + (S.FanOut or 4.5) + extra), 0)
			local hit = workspace:Raycast(road.Position + Vector3.new(0, 12, 0), Vector3.new(0, -24, 0), params)
			if hit and hit.Material ~= Enum.Material.Water then
				local dy = hit.Position.Y - road.Position.Y
				if dy > -4 and dy < 1.5 then
					return road, hit.Position
				end
			end
		end
		return nil, nil
	end
	for i = 1, fanCount do
		local d = math.clamp(ctx.centre + (i - (fanCount + 1) / 2) * (S.FanSpacing or 14) + ctx.rng:NextNumber(-3, 3), 40, roadEnd - 40)
		local road, feet = groundAt(d)
		local text = if #signs > 0 then signs[ctx.rng:NextInteger(1, #signs)] else "GO!"
		local skin = SKIN[ctx.rng:NextInteger(1, #SKIN)]
		local shirt = PAINT[ctx.rng:NextInteger(1, #PAINT)]
		-- Every draw from the shared rng happens before the ground test, so a device that finds no
		-- ground for one fan still gives the next fans the same spots and looks as everyone else.
		local phase = ctx.rng:NextNumber(0, 6)
		if road and feet then
			local rig = person(ctx.model, shirt, Color3.fromRGB(50, 60, 90), skin)
			local board = newModel("Sign", ctx.model)
			local card = newPart(board, "Card", Vector3.new(5, 2.6, 0.2), CFrame.new(), WHITE)
			newPart(board, "Stick", Vector3.new(0.25, 2.4, 0.25), CFrame.new(0, -2.4, 0.15), Color3.fromRGB(150, 110, 70))
			signText(card, Enum.NormalId.Front, text, Color3.fromRGB(200, 30, 40), WHITE)
			signText(card, Enum.NormalId.Back, text, Color3.fromRGB(200, 30, 40), WHITE)
			finish(board)
			-- Facing the road (turned a quarter round from along it, towards the traffic).
			local stand = CFrame.new(feet) * road.Rotation * CFrame.Angles(0, ctx.side * math.pi / 2, 0)
			table.insert(fans, {
				rig = rig,
				board = board,
				d = d,
				stand = stand,
				phase = phase,
				actor = ctx.hittable("person", rig),
			})
		end
	end

	-- Where the chopper has open sky (every 40 studs along the stretch, worked out once): the server
	-- only checks the event's centre, and the chopper travels the whole stretch, so it hides wherever
	-- something (a hill over a tunnel) reaches its height. Tested from just under it, so streetlights
	-- and overpasses below it don't count.
	local skyStep = 40
	local skyClear = {}
	for k = 0, math.ceil(roadEnd / skyStep) do
		local over = ctx.at(math.min(k * skyStep, roadEnd), laneLat + chopperOut, chopperHeight - 10).Position
		skyClear[k] = workspace:Raycast(over, Vector3.new(0, 400, 0), params) == nil
	end
	local function openSkyAt(d: number): boolean
		return skyClear[math.clamp(math.floor(d / skyStep + 0.5), 0, #skyClear)] ~= false
	end

	local siren = nil
	local cheer = S.CheerRange or 70
	return {
		update = function(t: number)
			local head = SPEED * math.max(0, t - 1)
			local bob = math.sin(t * 3) * 0.04
			ctx.show(suv, head > 0 and head < roadEnd - 2)
			ctx.edge(suv, head)
			suv:PivotTo(ctx.at(head, laneLat, bob))

			local flash = (t * 5) % 1 < 0.5
			for i, cop in cops do
				local cd = head - cop.gap
				ctx.show(cop.model, cd > 0 and cd < roadEnd - 2)
				ctx.edge(cop.model, cd)
				cop.model:PivotTo(ctx.at(cd, laneLat + (if i % 2 == 0 then 0.5 else -0.5) * ctx.side, 0))
				local on = if i % 2 == 1 then flash else not flash
				setLit(cop.red, on, RED, LIGHT_OFF)
				setLit(cop.blue, not on, BLUE, LIGHT_OFF)
				cop.glow.Color = if on then RED else BLUE
				cop.glow.Enabled = cop.lit and night() and math.min(cd, roadEnd - cd) > 32
			end
			if not siren and t >= 1 and Config.Sounds.Siren ~= "" then
				local copBody = cops[1].model:FindFirstChild("Body")
				if copBody then
					siren = playSound(Config.Sounds.Siren, copBody, 0.4, true)
				end
			end

			-- The chopper: a slow drift and sway over the SUV, nose down a touch, rotor spinning.
			local cd = math.clamp(head + chopperLead, 0, roadEnd)
			local hover = ctx.at(cd, laneLat + chopperOut + math.sin(t * 0.4) * 6, chopperHeight + math.sin(t * 0.7) * 3)
			local pose0 = hover * CFrame.Angles(math.rad(-6), math.rad(math.sin(t * 0.3) * 12), math.rad(math.sin(t * 0.5) * 4))
			ctx.show(chopper, head > 0 and head < roadEnd - 2 and openSkyAt(cd))
			ctx.edge(chopper, head)
			chopper:PivotTo(pose0)
			local spin = CFrame.Angles(0, t * 14, 0)
			rotor.CFrame = pose0 * CFrame.new(0, 3.6, 0) * spin
			rotor2.CFrame = pose0 * CFrame.new(0, 3.6, 0) * spin
			tailRotor.CFrame = pose0 * CFrame.new(1, 2.6, 19) * CFrame.Angles(t * 20, 0, 0)
			carrier.CFrame = ctx.at(head, laneLat, 40)
			spot.Enabled = night() and head > 0 and math.min(head, roadEnd - head) > 32

			for _, fan in fans do
				ctx.show(fan.board, not fan.actor.down)
				if fan.actor.down then
					continue
				end
				-- Cheering while the SUV or its cops are close (from just before it until the last cop).
				local near = fan.d - head < cheer and head - fan.d < TAIL
				local beat = t * (if near then 9 else 3) + fan.phase
				local hop = if near then math.abs(math.sin(beat)) * 0.9 else 0
				local lift = if near then math.pi * 0.95 else math.pi * 0.75 + math.sin(beat) * 0.15
				pose(fan.rig, fan.stand, 0, lift, hop)
				fan.board:PivotTo(fan.stand * CFrame.new(math.sin(beat) * (if near then 0.6 else 0.2), 7.4 + hop, -0.3))
			end
		end,
		anchor = function(): Vector3?
			local first = firstShowing(ctx, { suv, cops[1].model, cops[#cops].model })
			if first then
				return first
			end
			-- Before the convoy rolls in, the fans waiting by the road are the thing to look at.
			for _, fan in fans do
				if fan.rig.model.Parent == ctx.model then
					return fan.stand.Position
				end
			end
			return nil
		end,
	}
end

-- A cow wandering the shoulder in lazy figure-eights (so it turns smoothly and never stops dead),
-- saying MOO!, its farmer running after it. At 30 s it trots off down the shoulder and is off the
-- far end of the stretch by 52 s (the farmer, 5 s behind, by 57 s), before the event fades out.
EVENTS.Cow = function(ctx: Ctx)
	local bessie = cow(ctx.model)
	local farmer = person(ctx.model, Color3.fromRGB(200, 60, 50), Color3.fromRGB(60, 90, 160), SKIN[ctx.rng:NextInteger(1, #SKIN)], "straw")
	local cowActor = ctx.hittable("cow", bessie)
	local farmerActor = ctx.hittable("person", farmer)
	local phase = ctx.rng:NextNumber(0, 6)
	local WANDER = 0.25 -- radians per second round the figure-eight
	local lastMoo = -1
	local roadEnd = ctx.path.length
	local function along(t: number): number
		local d = ctx.centre + 10 * math.sin(WANDER * t + phase)
		if t > 30 then
			-- Eases into a gallop (x^1.5 starts at zero speed) and ends 20 past the stretch's end.
			local x = math.clamp((t - 30) / 22, 0, 1)
			d += x ^ 1.5 * (roadEnd - ctx.centre + 20)
		end
		return d
	end
	local function spot(t: number): Vector3
		local lateral = ctx.lane + ctx.side * (0.5 + 2.2 * math.sin(2 * (WANDER * t + phase)))
		return ctx.at(along(t), lateral, 0).Position
	end
	local function frameAt(t: number): CFrame
		local here = spot(t)
		local ahead = spot(t + 0.3)
		local flat = Vector3.new(ahead.X - here.X, 0, ahead.Z - here.Z)
		if flat.Magnitude < 0.01 then
			return CFrame.new(here)
		end
		return CFrame.lookAt(here, here + flat)
	end
	return {
		update = function(t: number)
			local base = frameAt(t)
			if not cowActor.down then
				poseCow(bessie, base, t * 5)
			end
			ctx.show(bessie.model, along(t) < roadEnd - 4)
			ctx.edge(bessie.model, along(t))
			-- MOO! every 6.5 seconds, the first once the cow has faded in (and a sound, if one is set).
			local m = t - FADE_IN - 0.3
			local mooing = m >= 0 and m % 6.5 < 1.3 and not cowActor.down
			bessie.moo.Enabled = mooing
			local beat = math.floor(m / 6.5)
			if mooing and beat ~= lastMoo then
				lastMoo = beat
				local body = bessie.model:FindFirstChild("Body")
				if body then
					local sound = playSound(Config.Sounds.Moo, body, 0.7)
					if sound then
						sound.Ended:Once(function()
							sound:Destroy()
						end)
					end
				end
			end
			-- The farmer runs along the cow's own trail, 5 seconds behind it (so he stays on the
			-- shoulder and clear of its body round the whole figure-eight), always facing it. spot()
			-- works for negative t too, so at the start he's already on the loop behind it.
			local cowAt = base.Position
			local feet = spot(t - 5)
			local toCow = Vector3.new(cowAt.X - feet.X, 0, cowAt.Z - feet.Z)
			local facing = if toCow.Magnitude > 0.05 then CFrame.lookAt(feet, feet + toCow) else CFrame.new(feet) * base.Rotation
			if not farmerActor.down then
				pose(farmer, facing, math.sin(t * 11) * 0.8, math.pi * 0.6, math.abs(math.sin(t * 5.5)) * 0.3)
			end
			ctx.show(farmer.model, along(t - 5) < roadEnd - 4)
			ctx.edge(farmer.model, along(t - 5))
		end,
		anchor = function(): Vector3?
			return firstShowing(ctx, { bessie.model })
		end,
	}
end

-- A parade on the shoulder: a drum major, a marching band and two floats, moving faster than the
-- jam. That's the joke. It enters at the start of the stretch and leaves off the far end, its
-- speed set so it's all gone just before the event ends.
EVENTS.Parade = function(ctx: Ctx)
	local TAIL = 120 -- studs from the drum major back to the last band member, plus a gap
	local SPEED = (ctx.path.length + TAIL) / math.max(10, ctx.seconds - 3)
	local roadEnd = ctx.path.length
	local units = {} -- { kind, model or rig, offset (studs behind the head), horn }

	local function bandMember(offset: number, colour: Color3)
		local rig = person(ctx.model, colour, WHITE, SKIN[ctx.rng:NextInteger(1, #SKIN)], "band")
		local horn = newPart(rig.model, "Horn", Vector3.new(0.6, 0.6, 1.6), CFrame.new(), Color3.fromRGB(230, 190, 60), Enum.Material.Metal)
		table.insert(units, { kind = "band", rig = rig, offset = offset, horn = horn, actor = ctx.hittable("person", rig) })
	end

	local function float(offset: number, prop: string, banner: string?): Model
		local m = newModel("Float", ctx.model)
		newPart(m, "Truck", Vector3.new(7, 2.2, 20), CFrame.new(0, 2.4, 0), Color3.fromRGB(70, 70, 80)).CastShadow = true
		local skirtColour = PAINT[ctx.rng:NextInteger(1, #PAINT)]
		-- The skirt reaches just into the road, so the float never hovers over it.
		newPart(m, "Skirt", Vector3.new(7.6, 2.6, 20.4), CFrame.new(0, 1.1, 0), skirtColour)
		if prop == "Duck" then
			local yellow = Color3.fromRGB(255, 215, 40)
			newPart(m, "DuckBody", Vector3.new(11, 11, 11), CFrame.new(0, 9, 2), yellow, nil, Enum.PartType.Ball).CastShadow = true
			newPart(m, "DuckHead", Vector3.new(7, 7, 7), CFrame.new(0, 16, -3.5), yellow, nil, Enum.PartType.Ball).CastShadow = true
			newPart(m, "Beak", Vector3.new(3, 1.4, 3), CFrame.new(0, 15.4, -7.4), Color3.fromRGB(250, 130, 30))
			for _, x in { -1, 1 } do
				newPart(m, "Eye", Vector3.new(1, 1, 1), CFrame.new(x * 1.7, 17, -6.6), BLACK, nil, Enum.PartType.Ball)
			end
		else
			-- A giant traffic cone: rings stacked edge to edge, narrowing upwards, one white band.
			local orange = Color3.fromRGB(255, 120, 30)
			newPart(m, "Base", Vector3.new(11, 1, 11), CFrame.new(0, 4, 0), BLACK)
			local top = 4.5
			for i, ring in { { 9, 2 }, { 7.4, 3 }, { 5.8, 3 }, { 4.2, 3 }, { 2.6, 2.5 } } do
				local height = ring[2]
				newPart(m, "Cone", Vector3.new(height, ring[1], ring[1]), CFrame.new(0, top + height / 2, 0) * CFrame.Angles(0, 0, math.rad(90)), if i == 3 then WHITE else orange, nil, Enum.PartType.Cylinder).CastShadow = true
				top += height
			end
		end
		if banner then
			-- Along the float's side that faces the jam (text on both faces, to be safe).
			local sign = newPart(m, "Banner", Vector3.new(0.3, 2.2, 18), CFrame.new(-ctx.side * 3.9, 2.6, 0), WHITE)
			signText(sign, Enum.NormalId.Left, banner, Color3.fromRGB(200, 40, 60), WHITE)
			signText(sign, Enum.NormalId.Right, banner, Color3.fromRGB(200, 40, 60), WHITE)
		end
		local confetti = Instance.new("ParticleEmitter")
		confetti.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 80, 80)),
			ColorSequenceKeypoint.new(0.33, Color3.fromRGB(255, 220, 60)),
			ColorSequenceKeypoint.new(0.66, Color3.fromRGB(80, 200, 255)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(190, 90, 255)),
		})
		confetti.Size = NumberSequence.new(0.35)
		confetti.Lifetime = NumberRange.new(2, 3.5)
		confetti.Speed = NumberRange.new(10, 16)
		confetti.SpreadAngle = Vector2.new(35, 35)
		confetti.Acceleration = Vector3.new(0, -9, 0)
		confetti.Rate = 22
		confetti.Rotation = NumberRange.new(0, 360)
		confetti.RotSpeed = NumberRange.new(-200, 200)
		local deck = m:FindFirstChild("Truck") :: BasePart
		local attachment = Instance.new("Attachment")
		attachment.Position = Vector3.new(0, 2, 0)
		attachment.Parent = deck
		confetti.Parent = attachment
		finish(m)
		table.insert(units, { kind = "float", model = m, offset = offset })
		return m
	end

	local drumMajor = person(ctx.model, Color3.fromRGB(150, 20, 30), WHITE, SKIN[ctx.rng:NextInteger(1, #SKIN)], "band")
	table.insert(units, { kind = "major", rig = drumMajor, offset = 0, actor = ctx.hittable("person", drumMajor) })
	local bannerText = WorldCatalog.ParadeBanners[ctx.rng:NextInteger(1, #WorldCatalog.ParadeBanners)]
	local duck = float(16, "Duck", bannerText)
	local bandColours = { Color3.fromRGB(150, 20, 30), Color3.fromRGB(30, 50, 140) }
	for i = 1, 6 do
		bandMember(30 + i * 5, bandColours[(i % 2) + 1])
	end
	float(76, "Cone", nil)
	for i = 1, 4 do
		bandMember(90 + i * 5, bandColours[(i % 2) + 1])
	end

	local showing = {}
	return {
		update = function(t: number)
			local head = SPEED * t
			table.clear(showing)
			for _, unit in units do
				local d = head - unit.offset
				local visible = d > 0 and d < roadEnd - 2
				local base = ctx.at(d, ctx.lane, 0)
				ctx.edge(unit.model or unit.rig.model, d)
				if unit.kind == "float" then
					ctx.show(unit.model, visible)
					unit.model:PivotTo(base * CFrame.new(0, math.sin(t * 2 + unit.offset) * 0.05, 0))
				elseif unit.actor.down then
					ctx.show(unit.rig.model, visible) -- (stays where it lies until its poof)
				else
					ctx.show(unit.rig.model, visible)
					local step = t * 6 + unit.offset
					local hop = math.abs(math.sin(step)) * 0.35
					local lift = if unit.kind == "major" then math.pi * 0.9 + math.sin(t * 4) * 0.4 else math.pi * 0.45
					pose(unit.rig, base, math.sin(step) * 0.6, lift, hop)
					if unit.horn then
						unit.horn.CFrame = base * CFrame.new(0, 4.2 + hop, -1.2)
					end
				end
				if visible then
					table.insert(showing, base.Position)
				end
			end
		end,
		anchor = function(): Vector3?
			if duck.Parent == ctx.model then
				return duck:GetPivot().Position
			end
			return showing[1]
		end,
	}
end

-- A UFO at night: drops over the road, beams up a cow from the shoulder, zooms off.
EVENTS.UFO = function(ctx: Ctx)
	local saucer = newModel("UFO", ctx.model)
	local metal = Color3.fromRGB(170, 175, 185)
	local vertical = CFrame.Angles(0, 0, math.rad(90))
	newPart(saucer, "Disc", Vector3.new(3, 36, 36), vertical, metal, Enum.Material.Metal, Enum.PartType.Cylinder).CastShadow = true
	newPart(saucer, "Underside", Vector3.new(2, 26, 26), CFrame.new(0, -1.6, 0) * vertical, Color3.fromRGB(120, 125, 135), Enum.Material.Metal, Enum.PartType.Cylinder)
	-- The dome's lower half is hidden inside the disc and the underside.
	local dome = newPart(saucer, "Dome", Vector3.new(12, 12, 12), CFrame.new(0, 4, 0), Color3.fromRGB(150, 230, 255), Enum.Material.Glass, Enum.PartType.Ball)
	dome.Transparency = 0.35
	local core = newPart(saucer, "Core", Vector3.new(0.6, 14, 14), CFrame.new(0, -2.7, 0) * vertical, UFO_GREEN, Enum.Material.Neon, Enum.PartType.Cylinder)
	local glow = Instance.new("PointLight")
	glow.Color = UFO_GREEN
	glow.Range = 60 -- the most a PointLight allows
	glow.Brightness = 4
	glow.Parent = core
	local rim = {}
	for i = 1, 10 do
		local angle = (i / 10) * math.pi * 2
		table.insert(rim, newPart(saucer, "RimLight", Vector3.new(1.8, 1.8, 1.8), CFrame.new(math.cos(angle) * 17.5, 0, math.sin(angle) * 17.5), LIGHT_OFF, Enum.Material.Neon, Enum.PartType.Ball))
	end
	finish(saucer)

	local beam = newPart(ctx.model, "Beam", Vector3.new(1, 13, 13), CFrame.new(), UFO_GREEN, Enum.Material.Neon, Enum.PartType.Cylinder)
	beam.Transparency = 0.72
	local victim = cow(ctx.model)
	local grazing = true -- still on the road, so a car can knock it over (and the beam gets nothing)
	local victimActor = ctx.hittable("cow", victim, function(): boolean
		return grazing
	end)
	local victimParts = {}
	for _, item in victim.model:GetDescendants() do
		if item:IsA("BasePart") then
			table.insert(victimParts, item)
		end
	end

	local spot = ctx.at(ctx.centre, ctx.lane, 0)
	-- The saucer's own light can't reach 55 studs down, so the beam lights the road where it lands.
	local foot = newPart(ctx.model, "BeamFoot", Vector3.new(1, 1, 1), spot * CFrame.new(0, 4, 0), UFO_GREEN)
	foot.Transparency = 1
	local footLight = Instance.new("PointLight")
	footLight.Color = UFO_GREEN
	footLight.Range = 24
	footLight.Brightness = 3
	footLight.Parent = foot

	local HOVER = 58
	local function saucerFrame(t: number): CFrame
		local height
		if t < 6 then
			height = HOVER + (260 - HOVER) * (1 - ease(t / 6))
		else
			height = HOVER + (math.cos((t - 6) * 1.7) - 1) * 1.5 -- starts level with the descent
		end
		local base = spot * CFrame.new(0, height, 0)
		if t > 30 then
			local away = ease((t - 30) / 5)
			base = base * CFrame.new(ctx.side * 120 * away, 700 * away * away, -500 * away) * CFrame.Angles(0, 0, math.rad(-20) * away * ctx.side)
		end
		return base * CFrame.Angles(0, t * 0.9, 0)
	end

	return {
		update = function(t: number)
			local frame = saucerFrame(t)
			saucer:PivotTo(frame)
			local beaming = t >= 9 and t < 25
			ctx.show(beam, beaming)
			ctx.show(foot, beaming)
			if beaming then
				local top = frame.Position - Vector3.new(0, 3, 0)
				local bottom = spot.Position
				local length = math.max(1, top.Y - bottom.Y)
				beam.Size = Vector3.new(length, 13, 13)
				beam.CFrame = CFrame.new((top + bottom) / 2) * CFrame.Angles(0, 0, math.rad(90))
				beam.Transparency = 0.68 + math.sin(t * 12) * 0.06
			end
			-- The cow grazes, gets lifted (turning a little), and is gone into the saucer at 23 s.
			local lift = ease((t - 12) / 11)
			grazing = lift <= 0
			ctx.show(victim.model, t < 23)
			if not victimActor.down then
				local cowBase = spot * CFrame.new(0, (HOVER - 6) * lift, 0) * CFrame.Angles(math.sin(t * 2) * 0.3 * lift, t * 1.2 * lift, 0)
				poseCow(victim, cowBase, if lift > 0 then t * 14 else 0)
				-- It fades away as it reaches the saucer (most of it would hang below the hull).
				local gone = math.clamp((t - 21.5) / 1.5, 0, 1)
				for _, part in victimParts do
					part.Transparency = gone
				end
				victim.moo.Enabled = t > 12 and t < 21.5 and t % 3 < 1.2
			end
			for i, light in rim do
				local lit = (math.floor(t * 8) + i) % 3 == 0
				setLit(light, lit, if i % 2 == 0 then UFO_GREEN else Color3.fromRGB(255, 120, 230), LIGHT_OFF)
			end
		end,
		anchor = function(): Vector3?
			return saucer:GetPivot().Position
		end,
	}
end

-- Hot-air balloons lifting off from the fields beside the road, burners flickering, drifting with
-- the wind, and climbing away into the haze before the event ends. The server picks where they
-- stand (open ground with room above it), so every device has them in the same place.
EVENTS.Balloons = function(ctx: Ctx)
	local colours = {
		{ Color3.fromRGB(230, 60, 60), Color3.fromRGB(255, 210, 60) },
		{ Color3.fromRGB(60, 120, 230), WHITE },
		{ Color3.fromRGB(120, 200, 90), Color3.fromRGB(255, 140, 40) },
		{ Color3.fromRGB(190, 90, 220), Color3.fromRGB(80, 220, 230) },
	}
	-- One fixed wind for the whole event, so balloons drift in world space, not along the road.
	local windAt = ctx.at(ctx.centre, 0, 0)
	local wind = Vector3.new(windAt.LookVector.X, 0, windAt.LookVector.Z).Unit * 0.7 + windAt.RightVector * 0.25

	local balloons = {}
	for i, ground in ctx.spots do
		if i > 4 then
			break
		end
		local pair = colours[((i - 1) % #colours) + 1]
		local m = newModel("Balloon", ctx.model)
		newPart(m, "Envelope", Vector3.new(26, 26, 26), CFrame.new(0, 30, 0), pair[1], nil, Enum.PartType.Ball).CastShadow = true
		-- Two upright discs a little wider than the envelope show as stripes round it.
		for _, turn in { 0, 90 } do
			newPart(m, "Stripe", Vector3.new(2.6, 27, 27), CFrame.new(0, 30, 0) * CFrame.Angles(0, math.rad(turn), 0), pair[2], nil, Enum.PartType.Cylinder)
		end
		newPart(m, "Skirt", Vector3.new(7, 10, 10), CFrame.new(0, 15.5, 0) * CFrame.Angles(0, 0, math.rad(90)), pair[2], nil, Enum.PartType.Cylinder)
		for _, corner in { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } } do
			newPart(m, "Rope", Vector3.new(0.2, 9, 0.2), CFrame.new(corner[1] * 1.9, 7.5, corner[2] * 1.9), Color3.fromRGB(90, 70, 50))
		end
		newPart(m, "Basket", Vector3.new(4.4, 3.4, 4.4), CFrame.new(0, 1.7, 0), Color3.fromRGB(140, 95, 55), Enum.Material.WoodPlanks).CastShadow = true
		local burner = newPart(m, "Burner", Vector3.new(1.4, 1.4, 1.4), CFrame.new(0, 11.5, 0), Color3.fromRGB(255, 160, 50), Enum.Material.Neon, Enum.PartType.Ball)
		local flame = Instance.new("PointLight")
		flame.Color = Color3.fromRGB(255, 160, 60)
		flame.Range = 30
		flame.Parent = burner
		finish(m)
		table.insert(balloons, {
			model = m,
			ground = ground,
			delay = 4 + (i - 1) * 7 + ctx.rng:NextNumber(0, 4),
			climb = ctx.rng:NextNumber(1.3, 1.9),
			top = ctx.rng:NextNumber(150, 230),
			burner = burner,
			flame = flame,
			phase = ctx.rng:NextNumber(0, 6),
		})
	end

	local seconds = ctx.seconds
	return {
		-- Seen from all over the map, so they always move (only four PivotTo calls a frame), or a far
		-- device would see them frozen on the ground and then jump.
		always = true,
		update = function(t: number)
			for _, b in balloons do
				local flying = math.max(0, t - b.delay)
				local up = math.min(flying * b.climb, b.top)
				if t > seconds - 25 then
					up += (t - (seconds - 25)) ^ 2 * 0.6 -- off into the haze
				end
				local position = b.ground + Vector3.new(0, up, 0) + wind * flying
				local sway = math.sin(t * 0.6 + b.phase) * math.rad(2) * math.min(1, up / 20)
				b.model:PivotTo(CFrame.new(position) * CFrame.Angles(sway, b.phase + t * 0.03, sway * 0.7))
				local burning = (t + b.phase) % 5 < 1.6
				b.burner.Transparency = if burning then 0 else 0.7
				b.flame.Brightness = if burning then 2 + math.sin(t * 30) * 0.5 else 0
			end
		end,
		anchor = function(): Vector3?
			local best, bestDistance = nil, math.huge
			local from = camera.CFrame.Position
			for _, b in balloons do
				local p = b.model:GetPivot().Position
				local distance = (p - from).Magnitude
				if distance < bestDistance then
					best, bestDistance = p, distance
				end
			end
			return best
		end,
	}
end

--------------------------------------------------------------------------------------------------
-- The note at the top ("🐄 COW ON THE LOOSE! / LOOK RIGHT 👉")
--------------------------------------------------------------------------------------------------

local noteGui: ScreenGui? = nil
local noteTitle: TextLabel? = nil
local noteWhere: TextLabel? = nil
local noteToken = 0
local noteBusyUntil = 0 -- while a note shows, the next one waits its turn

local function whereIs(point: Vector3): string
	local frame = camera.CFrame
	local relative = frame:PointToObjectSpace(point)
	local flat = Vector2.new(relative.X, relative.Z)
	if point.Y - frame.Position.Y > 35 and flat.Magnitude < 280 then
		return "☝ LOOK UP"
	elseif relative.Z < 0 and math.abs(relative.X) < -relative.Z * 0.6 then
		return "👀 RIGHT AHEAD"
	elseif relative.Z > 0 and math.abs(relative.X) < relative.Z * 0.6 then
		return "👀 BEHIND YOU"
	end
	return if relative.X < 0 then "👈 LOOK LEFT" else "LOOK RIGHT 👉"
end

local function showNote(title: string, where: string)
	if not noteGui then
		local gui = Instance.new("ScreenGui")
		gui.Name = "RoadRageEvents"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		gui.DisplayOrder = 2
		local titleLabel = UI.label({
			Name = "Title",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.29),
			Size = UDim2.fromScale(0.62, 0.06),
			Font = UI.DisplayFont,
			TextScaled = true,
			TextColor3 = Color3.fromRGB(255, 235, 150),
			TextTransparency = 1,
		})
		UI.textStroke(titleLabel, 3, 1)
		titleLabel.Parent = gui
		local whereLabel = UI.label({
			Name = "Where",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.345),
			Size = UDim2.fromScale(0.4, 0.04),
			Font = UI.Font,
			TextScaled = true,
			TextColor3 = Color3.fromRGB(255, 255, 255),
			TextTransparency = 1,
		})
		UI.textStroke(whereLabel, 2, 1)
		whereLabel.Parent = gui
		gui.Parent = player:WaitForChild("PlayerGui")
		noteGui, noteTitle, noteWhere = gui, titleLabel, whereLabel
	end
	noteToken += 1
	noteBusyUntil = os.clock() + 5.3 -- its 4.5 s hold plus the 0.8 s fade
	local token = noteToken
	for _, label in { noteTitle :: TextLabel, noteWhere :: TextLabel } do
		label.Text = if label == noteTitle then title else where
		local stroke = label:FindFirstChildOfClass("UIStroke")
		TweenService:Create(label, TweenInfo.new(0.4), { TextTransparency = 0 }):Play()
		if stroke then
			TweenService:Create(stroke, TweenInfo.new(0.4), { Transparency = 0.3 }):Play()
		end
	end
	task.delay(4.5, function()
		if token ~= noteToken then
			return
		end
		for _, label in { noteTitle :: TextLabel, noteWhere :: TextLabel } do
			local stroke = label:FindFirstChildOfClass("UIStroke")
			TweenService:Create(label, TweenInfo.new(0.8), { TextTransparency = 1 }):Play()
			if stroke then
				TweenService:Create(stroke, TweenInfo.new(0.8), { Transparency = 1 }):Play()
			end
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Running events
--------------------------------------------------------------------------------------------------

local folder: Folder? = nil
local running = {} -- [slot] = { id, start, seconds, title, model, hidden, handle, home, parts, emitters, guis, edges, unitOf, written, noted, actors }
local titles = {}
for _, event in WorldCatalog.Events do
	titles[event.name] = event.title
end

local function stop(slot: number)
	local run = running[slot]
	if run then
		running[slot] = nil
		run.model:Destroy()
		run.hidden:Destroy()
	end
end

-- Fades the whole event in over its first FADE_IN seconds and out over its last FADE_OUT, and
-- each moving thing near the ends of its stretch (ctx.edge), so nothing pops in or vanishes in
-- plain view. Parts fade; smoke, confetti and sign text can't, so they switch off while their
-- thing is mostly faded out at a stretch end, and everywhere as the event fades out.
local function applyFade(run, t: number)
	local fadeIn = 1 - math.clamp(t / FADE_IN, 0, 1)
	local fadeOut = math.clamp((t - (run.seconds - FADE_OUT)) / FADE_OUT, 0, 1)
	local fade = math.max(fadeIn, fadeOut)
	if fadeOut > 0 then
		for _, emitter in run.emitters do
			emitter.Enabled = false
		end
		if fadeOut > 0.4 then
			for _, gui in run.guis do
				gui.Enabled = false
			end
		end
	end
	local edges, unitOf, written = run.edges, run.unitOf, run.written
	if fadeOut == 0 then
		-- Only things ctx.edge tracks; builder-driven GUIs (the MOO! bubble) are left alone.
		for _, emitter in run.emitters do
			local e = edges[unitOf[emitter]]
			if e then
				emitter.Enabled = e < 0.5
			end
		end
		for _, gui in run.guis do
			local e = edges[unitOf[gui]]
			if e and gui:IsA("SurfaceGui") then
				gui.Enabled = e < 0.5
			end
		end
	end
	for _, part in run.parts do
		local value = math.max(fade, edges[unitOf[part]] or 0)
		if written[part] ~= value then
			written[part] = value
			part.LocalTransparencyModifier = value
		end
	end
end

local function begin(slot: number, text: any)
	if typeof(text) ~= "string" or text == "" then
		stop(slot)
		return
	end
	local ok, ev = pcall(HttpService.JSONDecode, HttpService, text)
	if not ok or typeof(ev) ~= "table" then
		stop(slot)
		return
	end
	if running[slot] and running[slot].id == ev.id then
		return
	end
	stop(slot)
	local build = EVENTS[ev.name]
	if
		not build
		or typeof(ev.start) ~= "number"
		or typeof(ev.seconds) ~= "number"
		or typeof(ev.points) ~= "table"
		or typeof(ev.half) ~= "number"
		or typeof(ev.shoulder) ~= "number"
		or typeof(ev.centre) ~= "number"
	then
		return
	end
	local t0 = workspace:GetServerTimeNow() - ev.start
	if t0 >= ev.seconds then
		return
	end
	local path = readPath(ev.points)
	if not path then
		return
	end
	local model = newModel("RoadsideEvent_" .. tostring(ev.name))
	local hidden = Instance.new("Folder")
	hidden.Name = "Hidden"
	local side = if ev.side == -1 then -1 else 1
	local spots = {}
	if typeof(ev.spots) == "table" then
		for i = 1, #ev.spots - 2, 3 do
			local x, y, z = ev.spots[i], ev.spots[i + 1], ev.spots[i + 2]
			if typeof(x) == "number" and typeof(y) == "number" and typeof(z) == "number" then
				table.insert(spots, Vector3.new(x, y, z))
			end
		end
	end
	local edges = {} -- [top-level thing] = how faded it is near the stretch's ends (0..1)
	local actors: { Actor } = {}
	local actorOf: { [Instance]: Actor } = {}
	local ctx: Ctx = {
		path = path,
		model = model,
		hidden = hidden,
		side = side,
		half = ev.half,
		shoulder = ev.shoulder,
		lane = side * (ev.half - math.max(ev.shoulder, 4) / 2),
		centre = math.clamp(ev.centre, 0, path.length),
		seconds = ev.seconds,
		rng = Random.new(tonumber(ev.seed) or 1),
		at = function(d: number, lateral: number, height: number?): CFrame
			return pathFrame(path, d, lateral, height or 0)
		end,
		show = function(thing: Instance, visible: boolean)
			local actor = actorOf[thing]
			if actor then
				-- Knocked over: stays where it lies until its poof, then hidden for good.
				if actor.gone then
					visible = false
				elseif actor.down then
					visible = true
				end
			end
			local parent = if visible then model else hidden
			if thing.Parent ~= parent then
				thing.Parent = parent
			end
		end,
		edge = function(thing: Instance, d: number)
			local actor = actorOf[thing]
			if actor and actor.down then
				return -- a ragdoll has left its timeline: it keeps the fade it was hit at
			end
			edges[thing] = 1 - math.clamp((math.min(d, path.length - d) - 2) / EDGE_FADE, 0, 1)
		end,
		spots = spots,
		hittable = function(kind: string, thing: any, canHit: (() -> boolean)?): Actor
			local actor: Actor = {
				kind = kind,
				model = thing.model,
				rig = if kind == "person" then thing else nil,
				cow = if kind == "cow" then thing else nil,
				canHit = canHit,
				down = false,
				gone = false,
			}
			table.insert(actors, actor)
			actorOf[thing.model] = actor
			return actor
		end,
	}
	local built, handle = pcall(build, ctx)
	if not built then
		warn("[RoadRage] Roadside event " .. tostring(ev.name) .. " couldn't be built: " .. tostring(handle))
		model:Destroy()
		hidden:Destroy()
		return
	end
	-- Place everything before it appears, so nothing flashes at the world origin.
	local placed, err = pcall(handle.update, t0)
	if not placed then
		warn("[RoadRage] Roadside event " .. tostring(ev.name) .. " failed: " .. tostring(err))
		model:Destroy()
		hidden:Destroy()
		return
	end
	local run = {
		id = ev.id,
		start = ev.start,
		seconds = ev.seconds,
		title = titles[ev.name] or tostring(ev.name),
		model = model,
		hidden = hidden,
		handle = handle,
		home = ctx.at(ctx.centre, ctx.lane, 0).Position,
		parts = {},
		emitters = {},
		guis = {},
		edges = edges,
		unitOf = {}, -- [part] = the top-level thing it belongs to (what ctx.edge fades)
		written = {}, -- [part] = the LocalTransparencyModifier last written
		noted = false,
		actors = actors, -- the people and animals cars can knock over
	}
	for _, root in { model, hidden } do
		for _, item in root:GetDescendants() do
			local top = item
			while top.Parent ~= model and top.Parent ~= hidden and top.Parent ~= nil do
				top = top.Parent :: Instance
			end
			run.unitOf[item] = top
			if item:IsA("BasePart") then
				table.insert(run.parts, item)
			elseif item:IsA("ParticleEmitter") then
				table.insert(run.emitters, item)
			elseif item:IsA("LayerCollector") then
				table.insert(run.guis, item)
			end
		end
	end
	applyFade(run, t0)
	model.Parent = folder
	running[slot] = run
end

function RoadsideEventController.start()
	if not W.Enabled or not W.Events then
		return
	end
	task.spawn(function()
		local data = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
		if not data or data:GetAttribute("Enabled") == false then
			return
		end
		local f = Instance.new("Folder")
		f.Name = "RoadRageEvents"
		f.Parent = workspace
		folder = f

		local slots = 0
		local function watch(slot: number)
			data:GetAttributeChangedSignal("Event" .. slot):Connect(function()
				begin(slot, data:GetAttribute("Event" .. slot))
			end)
			begin(slot, data:GetAttribute("Event" .. slot))
		end
		local function watchSlots()
			local wanted = data:GetAttribute("EventSlots")
			wanted = if typeof(wanted) == "number" then math.clamp(math.floor(wanted), 0, 8) else 0
			while slots < wanted do
				slots += 1
				watch(slots)
			end
		end
		data:GetAttributeChangedSignal("EventSlots"):Connect(watchSlots)
		watchSlots()

		local noteClock = 0
		RunService.Heartbeat:Connect(function(dt)
			local now = workspace:GetServerTimeNow()
			local from = camera.CFrame.Position
			local cars = nil -- the moving player cars, looked up once a frame if an event needs them
			noteClock += dt
			local checkNotes = noteClock >= 0.5
			if checkNotes then
				noteClock = 0
			end
			for slot, run in running do
				local t = now - run.start
				if t > run.seconds + 0.3 then
					stop(slot)
					continue
				end
				-- Where the action is, or nil while nothing of it is showing (then the event's
				-- centre decides whether it's close enough to keep moving).
				local okAnchor, anchor = pcall(run.handle.anchor)
				if not okAnchor or typeof(anchor) ~= "Vector3" then
					anchor = nil
				end
				local focus = anchor or run.home
				if run.handle.always or (focus - from).Magnitude < ANIMATE_RANGE then
					local ok, err = pcall(run.handle.update, t)
					if not ok then
						warn("[RoadRage] Roadside event failed: " .. tostring(err))
						stop(slot)
						continue
					end
					-- Did a car just drive into one of its people or animals? Not while the event
					-- is fading in, nor so near its end that the fall and the poof wouldn't finish
					-- before it fades out, nor an actor mostly faded at a stretch end.
					local K = W.Knockdown
					if #run.actors > 0 and t >= FADE_IN and t < run.seconds - FADE_OUT - K.DownSeconds - K.PoofSeconds and StreetKnockdown.enabled() then
						cars = cars or StreetKnockdown.cars()
						if #cars > 0 then
							for _, actor in run.actors do
								if actor.down or actor.model.Parent ~= run.model or (run.edges[actor.model] or 0) > 0.3 or (actor.canHit and not actor.canHit()) then
									continue
								end
								local point = actorPoint(actor)
								local car = point and StreetKnockdown.hitBy(point, cars)
								if car then
									local okKnock, knockErr = pcall(knockOver, actor, car, function()
										actor.gone = true
										if actor.model.Parent then -- (nil once the event has ended)
											actor.model.Parent = run.hidden
										end
									end)
									if not okKnock then
										-- Half-thrown parts can't be posed again: take it out of the event.
										warn("[RoadRage] Roadside knockdown failed: " .. tostring(knockErr))
										actor.down, actor.gone = true, true
										if actor.model.Parent then
											actor.model.Parent = run.hidden
										end
									end
								end
							end
						end
					end
				end
				applyFade(run, t)
				if checkNotes and anchor and not run.noted and os.clock() >= noteBusyUntil and player:GetAttribute("RoadRageTutorialOn") ~= true and t < run.seconds - 4 and (anchor - from).Magnitude < W.EventHintRadius then
					run.noted = true
					showNote(run.title, whereIs(anchor))
				end
			end
		end)
	end)
end

return RoadsideEventController
