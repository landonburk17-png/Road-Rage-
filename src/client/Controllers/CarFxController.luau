--[[
	CarFxController: the small things that make cars look alive, on this device (Config.Graphics).

	For the cars closest to the camera (your own first; players' cars in workspace.RageCars and the
	NPC traffic tagged RoadRageNPC):
	  - Headlights. Players' cars get a real light on the road at night and in storms or fog (the NPCs
	    already get theirs from WorldController). Config.Graphics.Beams (off) adds two soft visible
	    beams ahead of a player's lamps (Beam objects, no extra lights).
	  - Brake glow. A braking car's tail lights brighten and throw a red glow behind it in the dark.
	    NPCs tell us with their Braking attribute; a player's car is read from how fast it slows.
	  - Tyres. Smoke on a hard launch or a slide, and spray behind the wheels on a wet road.
	Round the camera:
	  - Rain splashes on the road while it rains.
	  - Speed lines when you are really moving (Drive Away, Nitro, an open road).
	  - Camera feel: the chase camera leans a little into turns and rumbles a little at speed.
	  - The party lobby's garage bay gets a depth of field: the car sharp, the wall behind it soft.

	Nothing here is sent anywhere or read by the server, nothing changes how a car drives, and every
	piece has its own switch. Phones and low graphics settings get fewer cars and no extras that cost
	fill rate (beams, splashes, depth of field).
]]

local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local UI = require(script.Parent:WaitForChild("UI"))

local CarFxController = {}

local G = Config.Graphics
local player = Players.LocalPlayer

local NPC_TAG = "RoadRageNPC"
local SMOKE = "rbxasset://textures/particles/smoke_main.dds" -- ships with Roblox
local LAMP_COLOR = Color3.fromRGB(255, 244, 214)
local BRAKE_COLOR = Color3.fromRGB(255, 40, 34)
local DARK_WEATHER = { Storm = true, Fog = true }
local WET_WEATHER = { Rain = true, Storm = true }

local lowEnd = false
local world: Instance? = nil -- ReplicatedStorage.RoadRageWorld (the weather)
local kits = {} -- car model -> kit (strong keys on purpose: see WorldController's dayLook)

local function weather(): string
	local override = world and world:GetAttribute("WeatherOverride")
	if typeof(override) == "string" then
		return override
	end
	local name = world and world:GetAttribute("Weather")
	return if typeof(name) == "string" then name else "Clear"
end

--------------------------------------------------------------------------------------------------
-- One car's kit: attachments, beams, lights and emitters, all parented under the car's root
--------------------------------------------------------------------------------------------------

local function attachment(root: BasePart, name: string, position: Vector3): Attachment
	local a = Instance.new("Attachment")
	a.Name = name
	a.Position = position
	a.Parent = root
	return a
end

local function smokeEmitter(parent: Instance, name: string): ParticleEmitter
	local e = Instance.new("ParticleEmitter")
	e.Name = name
	e.Texture = SMOKE
	e.Rate = 0
	e.EmissionDirection = Enum.NormalId.Back
	e.LightInfluence = 1
	e.Parent = parent
	return e
end

-- Where the lamps are, in the root's space. Part-built bodies have a part per lamp; a mesh body has
-- one lamp mesh across the whole nose or tail; a car with neither gets the corners of its box.
local function findLamps(model: Model, root: BasePart)
	local inverse = root.CFrame:Inverse()
	local boxCFrame, size = model:GetBoundingBox()
	local centre = inverse * boxCFrame.Position
	local frontZ, backZ = centre.Z - size.Z / 2, centre.Z + size.Z / 2
	local heads, tails = {}, {}
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") and part.Transparency < 1 then
			local at = inverse * part.Position
			local name = string.lower(part.Name)
			local role = part:GetAttribute("Role")
			local neon = part.Material == Enum.Material.Neon
			if part.Name == "BrakeLight" or role == "tail" or name == "tail light" or (neon and at.Z > centre.Z + size.Z * 0.25 and (string.find(name, "red") or string.find(name, "tail"))) then
				table.insert(tails, part)
			elseif at.Z < centre.Z - size.Z * 0.25 and (name == "headlamp" or name == "led headlight" or (neon and (string.find(name, "white") or string.find(name, "head")))) then
				if math.abs(at.X) < 0.5 and part.Size.X > 2 then
					-- One lamp mesh across the nose: a lamp at each end of it.
					table.insert(heads, Vector3.new(part.Size.X * 0.38, at.Y, at.Z))
					table.insert(heads, Vector3.new(-part.Size.X * 0.38, at.Y, at.Z))
				else
					table.insert(heads, at)
				end
			end
		end
	end
	local left, right
	for _, at in heads do
		if at.X < 0 and (not left or at.X < left.X) then
			left = at
		elseif at.X > 0 and (not right or at.X > right.X) then
			right = at
		end
	end
	local y = centre.Y - size.Y * 0.15
	left = left or Vector3.new(-size.X * 0.35, y, frontZ)
	right = right or Vector3.new(size.X * 0.35, y, frontZ)
	return {
		left = Vector3.new(left.X, left.Y, math.min(left.Z, frontZ + 0.6)),
		right = Vector3.new(right.X, right.Y, math.min(right.Z, frontZ + 0.6)),
		tails = tails,
		frontZ = frontZ,
		backZ = backZ,
		floorY = centre.Y - size.Y / 2,
		halfWidth = size.X / 2,
		length = size.Z,
		midY = centre.Y,
	}
end

local function makeKit(model: Model, root: BasePart, isNpc: boolean)
	local lamps = findLamps(model, root)
	local kit = {
		model = model,
		root = root,
		npc = isNpc,
		mine = model:GetAttribute("DriverId") == player.UserId,
		made = {}, -- every Instance we added, for cleanup
		tails = lamps.tails,
		tailLook = {}, -- part -> { color, material } while we have it lit
		lastForward = 0,
		brakeUntil = 0,
		braking = false,
	}
	local function keep(instance)
		table.insert(kit.made, instance)
		return instance
	end

	if G.Beams and not lowEnd and not isNpc then
		kit.beams = {}
		for _, at in { lamps.left, lamps.right } do
			local from = keep(attachment(root, "RoadRageLampFrom", at + Vector3.new(0, 0, -0.15)))
			-- A little down and out, like dipped headlights.
			local to = keep(attachment(root, "RoadRageLampTo", at + Vector3.new(at.X * 0.25, -G.BeamDrop, -G.BeamLength)))
			local beam = Instance.new("Beam")
			beam.Name = "RoadRageBeam"
			beam.Attachment0, beam.Attachment1 = from, to
			beam.FaceCamera = true
			beam.Segments = 1
			beam.Width0, beam.Width1 = 0.5, G.BeamWidth
			beam.Color = ColorSequence.new(LAMP_COLOR)
			beam.LightEmission = 1
			beam.LightInfluence = 0
			beam.Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, G.BeamTransparency),
				NumberSequenceKeypoint.new(0.6, 1 - (1 - G.BeamTransparency) * 0.35),
				NumberSequenceKeypoint.new(1, 1),
			})
			beam.Enabled = false
			beam.Parent = root
			table.insert(kit.beams, keep(beam))
		end
	end

	if G.Headlights and not isNpc then
		-- NPC cars get theirs from WorldController (Config.World.NightCarLights).
		local nose = keep(attachment(root, "RoadRageNose", Vector3.new(0, (lamps.left.Y + lamps.right.Y) / 2, lamps.frontZ - 0.3)))
		local light = Instance.new("SpotLight")
		light.Name = "RoadRageHeadlight"
		light.Face = Enum.NormalId.Front
		light.Angle = G.HeadlightAngle
		light.Range = G.HeadlightRange
		light.Brightness = G.HeadlightBrightness
		light.Color = LAMP_COLOR
		-- Only your own car's lamps cast shadows: the cars ahead throw long shadows down the road.
		light.Shadows = kit.mine and G.HeadlightShadows and not lowEnd
		light.Enabled = false
		light.Parent = nose
		kit.headlight = keep(light)
	end

	if G.BrakeGlow then
		local tail = keep(attachment(root, "RoadRageTail", Vector3.new(0, lamps.midY, lamps.backZ + 0.6)))
		local glow = Instance.new("PointLight")
		glow.Name = "RoadRageBrakeGlow"
		glow.Color = BRAKE_COLOR
		glow.Range = G.BrakeGlowRange
		glow.Brightness = G.BrakeGlowBrightness
		glow.Shadows = false
		glow.Enabled = false
		glow.Parent = tail
		kit.brakeGlow = keep(glow)
	end

	if G.TireSmoke or G.RainSpray then
		kit.wheels = {}
		for _, side in { -1, 1 } do
			local wheel = keep(attachment(root, "RoadRageWheel", Vector3.new(side * lamps.halfWidth * 0.78, lamps.floorY + 0.25, lamps.backZ - lamps.length * 0.22)))
			local entry = {}
			if G.TireSmoke and not isNpc then
				local smoke = smokeEmitter(wheel, "RoadRageTireSmoke")
				smoke.Lifetime = NumberRange.new(0.7, 1.2)
				smoke.Speed = NumberRange.new(2, 5)
				smoke.SpreadAngle = Vector2.new(35, 35)
				smoke.Acceleration = Vector3.new(0, 3, 0)
				smoke.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.6), NumberSequenceKeypoint.new(1, 3.2) })
				smoke.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.6), NumberSequenceKeypoint.new(1, 1) })
				smoke.Color = ColorSequence.new(Color3.fromRGB(225, 225, 225))
				smoke.Rotation = NumberRange.new(0, 360)
				entry.smoke = smoke
			end
			if G.RainSpray then
				local spray = smokeEmitter(wheel, "RoadRageSpray")
				spray.Lifetime = NumberRange.new(0.35, 0.6)
				spray.Speed = NumberRange.new(6, 11)
				spray.SpreadAngle = Vector2.new(20, 28)
				spray.Acceleration = Vector3.new(0, -6, 0)
				spray.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.5), NumberSequenceKeypoint.new(1, 2.6) })
				spray.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.72), NumberSequenceKeypoint.new(1, 1) })
				spray.Color = ColorSequence.new(Color3.fromRGB(205, 215, 228))
				spray.LightEmission = 0.15
				entry.spray = spray
			end
			table.insert(kit.wheels, entry)
		end
	end
	return kit
end

local function setTails(kit, on: boolean)
	-- NPC tail lights are TrafficVisualsController's; here only players' cars.
	if kit.npc then
		return
	end
	for _, part in kit.tails do
		if part.Parent then
			if on then
				if not kit.tailLook[part] then
					kit.tailLook[part] = { part.Color, part.Material }
				end
				part.Color = BRAKE_COLOR
				part.Material = Enum.Material.Neon
			elseif kit.tailLook[part] then
				part.Color = kit.tailLook[part][1]
				part.Material = kit.tailLook[part][2]
				kit.tailLook[part] = nil
			end
		end
	end
end

local function dropKit(model: Model)
	local kit = kits[model]
	if not kit then
		return
	end
	kits[model] = nil
	setTails(kit, false)
	for _, instance in kit.made do
		instance:Destroy()
	end
end

--------------------------------------------------------------------------------------------------
-- Which cars, and what each is doing
--------------------------------------------------------------------------------------------------

-- Keeps kits on the closest cars only (your own always counts as closest).
local function choose()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local origin = camera.CFrame.Position
	local scored = {}
	local function consider(model: Instance, isNpc: boolean)
		if model:IsA("Model") and model.PrimaryPart then
			local distance = (model.PrimaryPart.Position - origin).Magnitude
			if distance < G.Radius then
				if model:GetAttribute("DriverId") == player.UserId then
					distance = 0
				end
				table.insert(scored, { model, distance, isNpc })
			end
		end
	end
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		for _, model in rageCars:GetChildren() do
			consider(model, false)
		end
	end
	for _, model in CollectionService:GetTagged(NPC_TAG) do
		consider(model, true)
	end
	table.sort(scored, function(a, b)
		return a[2] < b[2]
	end)
	local budget = if lowEnd then math.ceil(G.Cars / 2) else G.Cars
	local wanted = {}
	for i = 1, math.min(budget, #scored) do
		wanted[scored[i][1]] = scored[i][3]
	end
	for model, kit in kits do
		-- A car that was rebuilt (a new body after a garage swap) has a new root: start over.
		if wanted[model] == nil or not model.Parent or model.PrimaryPart ~= kit.root then
			dropKit(model)
		end
	end
	for model, isNpc in wanted do
		if not kits[model] then
			local ok, kit = pcall(makeKit, model, model.PrimaryPart, isNpc)
			if ok then
				kits[model] = kit
			end
		end
	end
end

local function update(dt: number)
	local now = os.clock()
	local name = weather()
	local dark = Lighting:GetAttribute("RoadRageNight") == true or DARK_WEATHER[name] == true
	local wet = WET_WEATHER[name] == true
	for model, kit in kits do
		local root = kit.root
		if not (model.Parent and root.Parent) then
			dropKit(model)
			continue
		end
		local velocity = root.AssemblyLinearVelocity
		local forward = velocity:Dot(root.CFrame.LookVector)
		local sideways = math.abs(velocity:Dot(root.CFrame.RightVector))
		local accel = (forward - kit.lastForward) / math.max(dt, 0.01)
		kit.lastForward = forward

		local braking
		if kit.npc then
			braking = model:GetAttribute("Braking") == true
		else
			if accel < -G.BrakeDecel and forward > 2 then
				kit.brakeUntil = now + 0.35 -- held a moment, so the lights don't flicker
			end
			braking = now < kit.brakeUntil
		end
		if braking ~= kit.braking then
			kit.braking = braking
			setTails(kit, braking)
		end
		if kit.brakeGlow then
			kit.brakeGlow.Enabled = braking and dark
		end
		if kit.headlight then
			kit.headlight.Enabled = dark
		end
		if kit.beams then
			for _, beam in kit.beams do
				beam.Enabled = dark
			end
		end
		if kit.wheels then
			local speed = velocity.Magnitude
			local sliding = sideways > G.SkidSpeed or (accel > G.LaunchAccel and forward < G.LaunchBelow and forward > 1)
			for _, wheel in kit.wheels do
				if wheel.smoke and sliding and not wet then
					wheel.smoke:Emit(2)
				end
				if wheel.spray then
					wheel.spray.Rate = if wet then math.clamp((speed - G.SprayFrom) * G.SprayPerSpeed, 0, G.SprayMax) else 0
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Round the camera: rain splashes, speed lines, camera feel, the lobby's depth of field
--------------------------------------------------------------------------------------------------

local splashPart: Part? = nil
local splashEmitter: ParticleEmitter? = nil
local linesPart: Part? = nil
local linesEmitter: ParticleEmitter? = nil

local function hiddenPart(name: string, size: Vector3): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Transparency = 1
	p.Size = size
	p.Parent = workspace.CurrentCamera
	return p
end

-- The road under the camera's view (a ray down from a little ahead of it), every half second.
local function placeSplashes()
	local camera = workspace.CurrentCamera
	local raining = WET_WEATHER[weather()] == true
	if not (camera and raining and G.RainSplashes and not lowEnd) then
		if splashEmitter then
			splashEmitter.Rate = 0
		end
		return
	end
	if not splashPart then
		local p = hiddenPart("RoadRageSplashes", Vector3.new(70, 0.2, 70))
		local e = Instance.new("ParticleEmitter")
		e.Texture = SMOKE
		e.EmissionDirection = Enum.NormalId.Top
		e.Lifetime = NumberRange.new(0.18, 0.32)
		e.Speed = NumberRange.new(1.5, 4)
		e.SpreadAngle = Vector2.new(25, 25)
		e.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.12), NumberSequenceKeypoint.new(1, 0.7) })
		e.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.45), NumberSequenceKeypoint.new(1, 1) })
		e.Color = ColorSequence.new(Color3.fromRGB(225, 232, 245))
		e.LightEmission = 0.3
		e.Rate = 0
		e.Parent = p
		splashPart, splashEmitter = p, e
	end
	local look = camera.CFrame.LookVector
	local ahead = camera.CFrame.Position + Vector3.new(look.X, 0, look.Z) * 28
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore = { camera }
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		table.insert(ignore, rageCars)
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local traffic = root and root:FindFirstChild("TrafficCars")
	if traffic then
		table.insert(ignore, traffic)
	end
	params.FilterDescendantsInstances = ignore
	local hit = workspace:Raycast(ahead + Vector3.new(0, 30, 0), Vector3.new(0, -90, 0), params)
	local roof = workspace:Raycast(camera.CFrame.Position, Vector3.new(0, 60, 0), params)
	if hit and not roof then
		(splashPart :: Part).CFrame = CFrame.new(hit.Position + Vector3.new(0, 0.15, 0));
		(splashEmitter :: ParticleEmitter).Rate = G.SplashRate
	else
		(splashEmitter :: ParticleEmitter).Rate = 0
	end
end

local leanNow = 0
local faded = {} -- NPC part -> true while we have it see-through (LocalTransparencyModifier)
local blockerOverlap: OverlapParams? = nil
-- NPC model -> its whole bounding box in its root's space, measured once: the body is welded to the
-- root, so the box only moves with it. Weak keys, so cleared cars drop out.
local boxCache: { [Model]: { root: BasePart, offset: CFrame, half: Vector3 } } = setmetatable({}, { __mode = "k" }) :: any

local function boxOf(model: Model): (CFrame?, Vector3?)
	local root = model.PrimaryPart or model:FindFirstChild("Body")
	if not root or not root:IsA("BasePart") then
		return nil, nil
	end
	local entry = boxCache[model]
	if not entry or entry.root ~= root then
		local cframe, size = model:GetBoundingBox()
		entry = { root = root, offset = root.CFrame:ToObjectSpace(cframe), half = size / 2 }
		boxCache[model] = entry
	end
	return root.CFrame * entry.offset, entry.half
end

-- Does the segment a -> b pass through the box (cframe, half), grown by pad on every side?
local function segmentHitsBox(a: Vector3, b: Vector3, cframe: CFrame, half: Vector3, pad: number): boolean
	local p0 = cframe:PointToObjectSpace(a)
	local d = cframe:PointToObjectSpace(b) - p0
	local tMin, tMax = 0, 1
	for _, axis in { "X", "Y", "Z" } do
		local start, dir, h = (p0 :: any)[axis], (d :: any)[axis], (half :: any)[axis] + pad
		if math.abs(dir) < 1e-6 then
			if math.abs(start) > h then
				return false
			end
		else
			local t1, t2 = (-h - start) / dir, (h - start) / dir
			if t1 > t2 then
				t1, t2 = t2, t1
			end
			tMin, tMax = math.max(tMin, t1), math.min(tMax, t2)
			if tMin > tMax then
				return false
			end
		end
	end
	return true
end

-- NPC cars between your car and the chase camera go see-through. Raycasts only see an NPC's Body /
-- Cabin boxes (NpcCarBody), and on vans, trucks and buses those sit well inside the body, so the
-- camera could end up inside a tall car behind you with nothing faded (playtest 2026-12-10). So we
-- test each nearby car's whole bounding box against the line from your car to the camera instead,
-- and fade a car the camera sits inside almost all the way.
local function fadeBlockers(camera: Camera, root: BasePart?)
	local wanted = {}
	local F = G.CameraFeel
	local mapRoot = workspace:FindFirstChild(Config.Map.RootFolderName)
	local traffic = mapRoot and mapRoot:FindFirstChild("TrafficCars")
	if root and traffic and F.FadeBlockers then
		if not blockerOverlap then
			blockerOverlap = OverlapParams.new()
			blockerOverlap.FilterType = Enum.RaycastFilterType.Include
		end
		local overlap = blockerOverlap :: OverlapParams
		overlap.FilterDescendantsInstances = { traffic }
		local origin = root.Position + Vector3.new(0, 2, 0)
		local eye = camera.CFrame.Position
		local reach = (eye - origin).Magnitude / 2 + (F.BlockerSearch or 24)
		local seen = {}
		for _, part in workspace:GetPartBoundsInRadius((origin + eye) / 2, reach, overlap) do
			local model = part:FindFirstAncestorWhichIsA("Model")
			while model and model.Parent ~= traffic and model:IsDescendantOf(traffic) do
				model = model:FindFirstAncestorWhichIsA("Model")
			end
			if model and not seen[model] then
				seen[model] = true
				local cframe, half = boxOf(model)
				if cframe and half and segmentHitsBox(origin, eye, cframe, half, F.BlockerPad or 0.6) then
					local inside = segmentHitsBox(eye, eye, cframe, half, F.BlockerPad or 0.6)
					local fade = if inside then (F.InsideFade or F.BlockerFade) else F.BlockerFade
					for _, piece in model:GetDescendants() do
						if piece:IsA("BasePart") then
							wanted[piece] = true
							piece.LocalTransparencyModifier = fade
						end
					end
				end
			end
		end
	end
	for part in faded do
		if not wanted[part] then
			part.LocalTransparencyModifier = 0
		end
	end
	faded = wanted
end

-- After the host's chase camera (Camera + 1) and the first-person blend (Camera + 2) have written
-- this frame's camera: the host keeps its own copy of where the camera is, so what we add here never
-- builds up from one frame to the next.
local function cameraStep(dt: number)
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local kit
	for _, candidate in kits do
		if candidate.mine then
			kit = candidate
			break
		end
	end
	local root = kit and kit.root
	local speed = 0
	local chase = false
	if root and root.Parent and camera.CameraType == Enum.CameraType.Scriptable then
		speed = root.AssemblyLinearVelocity.Magnitude
		-- Only the chase view: not first person (camera inside the car), not the lobby or a photo.
		local distance = (camera.CFrame.Position - root.Position).Magnitude
		chase = distance > G.CameraFeel.MinDistance and distance < G.CameraFeel.MaxDistance
	end

	if G.SpeedLines then
		local rate = if chase then math.clamp((speed - G.SpeedLinesFrom) * G.SpeedLinesPerSpeed, 0, G.SpeedLinesMax) else 0
		if rate > 0 and not linesPart then
			local p = hiddenPart("RoadRageSpeedLines", Vector3.new(46, 26, 1))
			local e = Instance.new("ParticleEmitter")
			e.Texture = SMOKE
			e.EmissionDirection = Enum.NormalId.Back -- toward the camera
			e.Speed = NumberRange.new(190, 240)
			e.Lifetime = NumberRange.new(0.2, 0.26)
			e.Size = NumberSequence.new(0.16)
			e.Squash = NumberSequence.new(-5) -- negative: long along the velocity (see WorldController's rain)
			e.Orientation = Enum.ParticleOrientation.VelocityParallel
			e.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.3, 0.7), NumberSequenceKeypoint.new(1, 1) })
			e.Color = ColorSequence.new(Color3.new(1, 1, 1))
			e.LightEmission = 0.6
			e.LightInfluence = 0
			e.Rate = 0
			e.Parent = p
			linesPart, linesEmitter = p, e
		end
		if linesPart and linesEmitter then
			linesPart.CFrame = camera.CFrame * CFrame.new(0, 0, -46)
			linesEmitter.Rate = if lowEnd then rate / 2 else rate
		end
	end

	fadeBlockers(camera, if chase then root else nil)

	local F = G.CameraFeel
	if F.Enabled and chase and root then
		-- Lean into the turn (the car's own turn rate), eased so it never snaps.
		local turn = root.AssemblyAngularVelocity.Y
		local wanted = math.clamp(turn * F.LeanPerTurn, -F.MaxLean, F.MaxLean) * math.clamp(speed / F.LeanFullSpeed, 0, 1)
		leanNow += (wanted - leanNow) * math.min(dt * F.LeanEase, 1)
		local t = os.clock()
		local rumble = math.clamp((speed - F.RumbleFrom) / F.RumbleSpan, 0, 1) * F.Rumble
		local offset = Vector3.new(math.noise(t * 11, 0.5) * rumble, math.noise(0.5, t * 13) * rumble, 0)
		camera.CFrame = camera.CFrame * CFrame.new(offset) * CFrame.Angles(0, 0, math.rad(leanNow))
	else
		leanNow = 0
	end
end

local lobbyDepth: DepthOfFieldEffect? = nil

-- LobbyController sets Lighting's RoadRageLobbyView while its garage bay is on screen.
local function lobbyDepthOfField()
	local on = Lighting:GetAttribute("RoadRageLobbyView") == true and G.LobbyDepthOfField and not lowEnd
	if on and not lobbyDepth then
		local dof = Instance.new("DepthOfFieldEffect")
		dof.Name = "RoadRageLobbyDepth"
		dof.FocusDistance = Config.Lobby.CameraOffset.Magnitude
		dof.InFocusRadius = G.LobbyFocusRadius
		dof.FarIntensity = G.LobbyFarBlur
		dof.NearIntensity = 0
		dof.Enabled = false
		dof.Parent = Lighting
		lobbyDepth = dof
	end
	if lobbyDepth then
		lobbyDepth.Enabled = on
	end
	-- One depth of field at a time: WorldController's far-away blur waits while the lobby's is on.
	local far = Lighting:FindFirstChild("RoadRageDepth")
	if far and far:IsA("DepthOfFieldEffect") then
		far.Enabled = not on
	end
end

function CarFxController.start()
	if not G.Enabled then
		return
	end
	lowEnd = UI.isTouch
	pcall(function()
		local saved = UserSettings().GameSettings.SavedQualityLevel
		lowEnd = lowEnd or (saved ~= Enum.SavedQualitySetting.Automatic and saved.Value <= G.LowQualityLevel)
	end)
	task.spawn(function()
		world = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
	end)

	CollectionService:GetInstanceRemovedSignal(NPC_TAG):Connect(dropKit)
	Lighting:GetAttributeChangedSignal("RoadRageLobbyView"):Connect(lobbyDepthOfField)
	lobbyDepthOfField()

	task.spawn(function()
		local sinceChoose = math.huge
		while true do
			local dt = task.wait(G.UpdateEvery)
			sinceChoose += dt
			if sinceChoose >= G.ChooseEvery then
				sinceChoose = 0
				choose()
				placeSplashes()
			end
			update(dt)
		end
	end)

	RunService:BindToRenderStep("RoadRageCarFx", Enum.RenderPriority.Camera.Value + 3, cameraStep)
end

return CarFxController
