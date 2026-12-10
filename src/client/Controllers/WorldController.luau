--[[
	WorldController: the sky and the lights, on this device (Config.World).

	  - Time of day from the server's ClockEpoch (shared/WorldClock): Lighting.ClockTime moves
	    smoothly every frame, night gets a readable blue ambient, and a banner names each new phase
	    ("🌇 EVENING RUSH").
	  - Weather from the server's Weather attribute, faded in over Config.World.WeatherFadeSeconds:
	    clouds, haze, brightness, rain round the camera (stops under a roof), lightning in storms.
	  - Night lights: everything tagged RoadRageGlow turns Neon (windows, streetlights, signs, the
	    Ferris wheel), the closest streetlights and NPC headlights get real lights, and
	    Lighting's RoadRageNight attribute tells TrafficVisualsController to light the taillights.
	  - Billboards (RoadRageBillboard) flip through WorldCatalog.BillboardJokes; the stadium screen
	    mixes in live lines (drivers stuck, the phase).
	  - RoadRageSpin models (wind turbines, the Ferris wheel, the donut) turn, and RoadRageBlink
	    lights blink, only while close (Config.World.AnimateRadius).

	Nothing here is sent anywhere: every change is local to this device.
]]

local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))

local UI = require(script.Parent:WaitForChild("UI"))

local WorldController = {}

local W = Config.World
local player = Players.LocalPlayer
local camera = workspace.CurrentCamera

local TAGS = {
	Glow = "RoadRageGlow",
	Lamp = "RoadRageLamp",
	Billboard = "RoadRageBillboard",
	Spin = "RoadRageSpin",
	Blink = "RoadRageBlink",
	NPC = "RoadRageNPC",
	Wet = "RoadRageWet", -- planned streets and car parks (WorldKit): asphalt outside DemoScenery
}

local data: Instance? = nil
local isNight = false
local lowEnd = false
-- part -> { color, material }. Strong on purpose: Roblox can collect the Lua wrapper of an Instance
-- that nothing else in Lua holds, so a weak Instance key could vanish while the part still exists.
-- Entries are dropped when the part loses its tag or leaves (see start()).
local dayLook = {}
local spinning = {} -- model -> { pivot, axis, speed, gondolas }
local blinkers = {}
local billboards = {}
local lamps = {}
local lampLights = {} -- part -> light we added
local carLights = {} -- part -> light we added

local function quality(): number
	-- 0.5 on phones and low graphics, 1 otherwise.
	return if lowEnd then 0.5 else 1
end

--------------------------------------------------------------------------------------------------
-- Night lights
--------------------------------------------------------------------------------------------------

local function applyGlow(p: Instance)
	if not p:IsA("BasePart") then
		return
	end
	if isNight then
		if not dayLook[p] then
			dayLook[p] = { p.Color, p.Material }
		end
		local night = p:GetAttribute("NightColor")
		p.Color = if typeof(night) == "Color3" then night else Color3.fromRGB(255, 214, 140)
		p.Material = Enum.Material.Neon
	elseif dayLook[p] then
		p.Color = dayLook[p][1]
		p.Material = dayLook[p][2]
		dayLook[p] = nil
	end
end

local function setNight(night: boolean)
	if night == isNight then
		return
	end
	isNight = night
	Lighting:SetAttribute("RoadRageNight", night)
	for _, p in CollectionService:GetTagged(TAGS.Glow) do
		applyGlow(p)
	end
	if not night then
		for p, light in lampLights do
			light:Destroy()
			lampLights[p] = nil
		end
		for p, light in carLights do
			light:Destroy()
			carLights[p] = nil
		end
	end
end

-- Gives the closest `count` parts in `list` a light (made by `make`), and takes it off the rest.
local function lightClosest(list: { BasePart }, owned: { [BasePart]: Instance }, count: number, make: (BasePart) -> Instance)
	local origin = camera.CFrame.Position
	local scored = {}
	for _, p in list do
		if p.Parent then
			table.insert(scored, { p, (p.Position - origin).Magnitude })
		end
	end
	table.sort(scored, function(a, b)
		return a[2] < b[2]
	end)
	local keep = {}
	for i = 1, math.min(count, #scored) do
		if scored[i][2] < 300 then
			keep[scored[i][1]] = true
		end
	end
	for p, light in owned do
		if not keep[p] or not p.Parent then
			light:Destroy()
			owned[p] = nil
		end
	end
	for p in keep do
		if not owned[p] then
			owned[p] = make(p)
		end
	end
end

local function makeLampLight(p: BasePart): Instance
	local light = Instance.new("SpotLight")
	light.Face = Enum.NormalId.Bottom
	light.Angle = 110
	-- The lamp heads are 22 studs up: at range 42 and brightness 2.2 the road under them stayed dark
	-- (checked in Studio, 2026-12-03), so the cone reaches the ground with light to spare.
	light.Range = 60
	light.Brightness = 5
	light.Color = Color3.fromRGB(255, 214, 160)
	light.Shadows = false
	light.Parent = p
	return light
end

local function makeHeadlight(p: BasePart): Instance
	local light = Instance.new("SpotLight")
	light.Face = Enum.NormalId.Front
	light.Angle = 60
	light.Range = 48
	light.Brightness = 3.5
	light.Color = Color3.fromRGB(255, 244, 214)
	light.Shadows = false
	light.Parent = p
	return light
end

local function headlightParts(): { BasePart }
	local list = {}
	local origin = camera.CFrame.Position
	for _, model in CollectionService:GetTagged(TAGS.NPC) do
		if model:IsA("Model") then
			local pivot = model:GetPivot().Position
			if (pivot - origin).Magnitude < 200 then
				local head = model:FindFirstChild("Headlight")
				if head and head:IsA("BasePart") then
					table.insert(list, head)
				end
			end
		end
	end
	return list
end

--------------------------------------------------------------------------------------------------
-- Sky and weather
--------------------------------------------------------------------------------------------------

local atmosphere: Atmosphere? = nil
local clouds: Clouds? = nil
local baseBrightness = Lighting.Brightness
local look = nil -- current blended weather look
local rainPart: Part? = nil
local rainEmitter: ParticleEmitter? = nil
local rainSound: Sound? = nil
local underRoof = false
local flash: ColorCorrectionEffect? = nil

local function copyLook(src)
	return {
		cover = src.cover,
		density = src.density,
		haze = src.haze,
		atmosphere = src.atmosphere,
		brightness = src.brightness,
		rain = src.rain,
		cloud = src.cloud,
	}
end

local function blendLook(a, b, t: number)
	return {
		cover = a.cover + (b.cover - a.cover) * t,
		density = a.density + (b.density - a.density) * t,
		haze = a.haze + (b.haze - a.haze) * t,
		atmosphere = a.atmosphere + (b.atmosphere - a.atmosphere) * t,
		brightness = a.brightness + (b.brightness - a.brightness) * t,
		rain = a.rain + (b.rain - a.rain) * t,
		cloud = a.cloud:Lerp(b.cloud, t),
	}
end

local function weatherName(): string
	local override = data and data:GetAttribute("WeatherOverride")
	if typeof(override) == "string" and W.WeatherLooks[override] then
		return override
	end
	local name = data and data:GetAttribute("Weather")
	return if typeof(name) == "string" and W.WeatherLooks[name] then name else "Clear"
end

local function ensureRain()
	if rainPart then
		return
	end
	local p = Instance.new("Part")
	p.Name = "RoadRageRain"
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Transparency = 1
	-- Tuned by eye in Studio (2026-12-03): the old wide, fast, faint rain was nearly invisible. A
	-- smaller box just ahead of the camera, slower drops that live longer, and NEGATIVE Squash: with
	-- VelocityParallel a positive Squash drew the streaks sideways.
	p.Size = Vector3.new(60, 1, 60)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = W.RainTexture
	emitter.EmissionDirection = Enum.NormalId.Bottom
	emitter.Speed = NumberRange.new(70, 80)
	emitter.Lifetime = NumberRange.new(1, 1.2)
	emitter.Size = NumberSequence.new(0.26)
	emitter.Squash = NumberSequence.new(-4)
	emitter.Orientation = Enum.ParticleOrientation.VelocityParallel
	emitter.Transparency = NumberSequence.new(0.2)
	emitter.Color = ColorSequence.new(Color3.fromRGB(225, 232, 245))
	emitter.LightEmission = 0.5
	emitter.LightInfluence = 0.6
	emitter.Acceleration = Vector3.new(4, 0, 0)
	emitter.Rate = 0
	emitter.Parent = p
	p.Parent = camera
	rainPart, rainEmitter = p, emitter
	if Config.Sounds.Rain ~= "" then
		local sound = Instance.new("Sound")
		sound.SoundId = Config.Sounds.Rain
		sound.Looped = true
		sound.Volume = 0
		sound.SoundGroup = Sfx.group("ambience") -- the player's SOUND settings
		sound.Parent = SoundService
		sound:Play()
		rainSound = sound
	end
end

local function lightning()
	if not flash then
		local effect = Instance.new("ColorCorrectionEffect")
		effect.Name = "RoadRageLightning"
		effect.Parent = Lighting
		flash = effect
	end
	local effect = flash :: ColorCorrectionEffect
	for _, strength in { 0.55, 0.3 } do
		effect.Brightness = strength
		TweenService:Create(effect, TweenInfo.new(0.25), { Brightness = 0 }):Play()
		task.wait(0.12 + math.random() * 0.15)
	end
	if Config.Sounds.Thunder ~= "" then
		task.wait(0.6 + math.random() * 1.5)
		Sfx.play("Thunder") -- the ambience group; cleaned up even if it never loads
	end
end

-- How dark it is (0 day .. 1 night), smoothed through dawn and dusk.
local function darkness(hours: number): number
	if hours < 5 or hours >= 20.5 then
		return 1
	elseif hours < 7 then
		return 1 - (hours - 5) / 2
	elseif hours < 18 then
		return 0
	end
	return (hours - 18) / 2.5
end

--------------------------------------------------------------------------------------------------
-- Phase banner
--------------------------------------------------------------------------------------------------

local bannerGui: ScreenGui? = nil
local bannerLabel: TextLabel? = nil

local function showBanner(phase)
	if not W.PhaseBanner then
		return
	end
	if not bannerGui then
		local gui = Instance.new("ScreenGui")
		gui.Name = "RoadRageWorld"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		gui.DisplayOrder = 2
		local label = UI.label({
			Name = "Phase",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.2),
			Size = UDim2.fromScale(0.6, 0.07),
			Font = UI.DisplayFont,
			TextScaled = true,
			TextColor3 = Color3.fromRGB(255, 240, 210),
			TextTransparency = 1,
		})
		UI.textStroke(label, 3, 1)
		label.Parent = gui
		gui.Parent = player:WaitForChild("PlayerGui")
		bannerGui, bannerLabel = gui, label
	end
	local label = bannerLabel :: TextLabel
	label.Text = phase.emoji .. " " .. phase.name
	local stroke = label:FindFirstChildOfClass("UIStroke")
	TweenService:Create(label, TweenInfo.new(0.5), { TextTransparency = 0 }):Play()
	if stroke then
		TweenService:Create(stroke, TweenInfo.new(0.5), { Transparency = 0.3 }):Play()
	end
	task.delay(3.5, function()
		TweenService:Create(label, TweenInfo.new(0.8), { TextTransparency = 1 }):Play()
		if stroke then
			TweenService:Create(stroke, TweenInfo.new(0.8), { Transparency = 1 }):Play()
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Billboards, spinners, blinkers
--------------------------------------------------------------------------------------------------

local billboardTick = 0

local function screenLines(): { string }
	local phase = W.DayCycle[WorldClock.phaseOfHour(Lighting.ClockTime)]
	local lines = {
		"TRAFFIC CAM 📷 LIVE",
		#Players:GetPlayers() .. " DRIVERS STUCK",
		WorldCatalog.Text.StadiumScreen,
	}
	if phase then
		table.insert(lines, phase.emoji .. " " .. phase.name)
	end
	return lines
end

local function flipBillboards()
	billboardTick += 1
	local origin = camera.CFrame.Position
	local jokes = WorldCatalog.BillboardJokes
	for label, offset in billboards do
		if not label.Parent or not label.Parent.Parent then
			billboards[label] = nil
		else
			local holder = label.Parent.Parent
			if holder:IsA("BasePart") and (holder.Position - origin).Magnitude < 700 then
				local isScreen = label.Parent:GetAttribute("Screen") == true
				local nextText
				if isScreen then
					local lines = screenLines()
					nextText = lines[(billboardTick + offset) % #lines + 1]
				else
					nextText = jokes[(billboardTick + offset) % #jokes + 1]
				end
				task.spawn(function()
					TweenService:Create(label, TweenInfo.new(0.25), { TextTransparency = 1 }):Play()
					task.wait(0.3)
					label.Text = nextText
					TweenService:Create(label, TweenInfo.new(0.25), { TextTransparency = 0 }):Play()
				end)
			end
		end
	end
end

local function watchSpin(model: Instance)
	if not model:IsA("Model") then
		return
	end
	local gondolas = {}
	local pivot = model:GetPivot()
	for _, child in model:GetChildren() do
		if child.Name == "Gondola" and child:IsA("BasePart") then
			-- Remember the rim point it hangs from; it's dropped below that point in world space, so it
			-- always hangs down instead of turning with the wheel.
			local hang = child:GetAttribute("Hang")
			hang = if typeof(hang) == "number" then hang else 0
			table.insert(gondolas, {
				part = child,
				rim = pivot:PointToObjectSpace(child.Position + Vector3.new(0, hang, 0)),
				hang = hang,
				rotation = child.CFrame.Rotation,
			})
		end
	end
	local speed = model:GetAttribute("Speed")
	spinning[model] = {
		pivot = pivot,
		axis = model:GetAttribute("Axis") or "Z",
		speed = if typeof(speed) == "number" then speed else 0.5,
		gondolas = gondolas,
	}
end

local function stepSpinners()
	local origin = camera.CFrame.Position
	local now = workspace:GetServerTimeNow()
	local radius = W.AnimateRadius
	for model, spin in spinning do
		if not model.Parent then
			spinning[model] = nil
		elseif (spin.pivot.Position - origin).Magnitude < radius then
			local angle = (now * spin.speed) % (math.pi * 2)
			local turn = if spin.axis == "Y" then CFrame.Angles(0, angle, 0) else CFrame.Angles(0, 0, angle)
			local cf = spin.pivot * turn
			model:PivotTo(cf)
			for _, gondola in spin.gondolas do
				gondola.part.CFrame = CFrame.new(cf:PointToWorldSpace(gondola.rim) - Vector3.new(0, gondola.hang, 0)) * gondola.rotation
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Graphics: post effects graded by the time of day, wet roads, exhaust
--------------------------------------------------------------------------------------------------

local grade: ColorCorrectionEffect? = nil
local bloom: BloomEffect? = nil
local rays: SunRaysEffect? = nil
local wet = false
local wetLook = {} -- asphalt part -> { color, reflectance, material } (strong, see dayLook)
local exhausts = {} -- tail light part -> exhaust emitter we added

-- Adds a post effect of this class to Lighting unless the place already has one (then theirs wins).
local function ownEffect(className: string, name: string): Instance?
	if Lighting:FindFirstChildOfClass(className) then
		return nil
	end
	local effect = Instance.new(className)
	effect.Name = name
	effect.Parent = Lighting
	return effect
end

local function setupGraphics()
	if W.Shadows ~= nil then
		Lighting.GlobalShadows = W.Shadows and not lowEnd
	end
	if W.EnvironmentLighting then
		Lighting.EnvironmentDiffuseScale = 0.45
		Lighting.EnvironmentSpecularScale = 1
	end
	if not W.PostEffects then
		return
	end
	grade = ownEffect("ColorCorrectionEffect", "RoadRageGrade") :: ColorCorrectionEffect?
	bloom = ownEffect("BloomEffect", "RoadRageBloom") :: BloomEffect?
	if bloom then
		bloom.Size = 28
		bloom.Threshold = 1.4
	end
	rays = ownEffect("SunRaysEffect", "RoadRageSunRays") :: SunRaysEffect?
	if rays then
		rays.Spread = 0.55
	end
	if W.DepthOfField and not lowEnd then
		local dof = ownEffect("DepthOfFieldEffect", "RoadRageDepth") :: DepthOfFieldEffect?
		if dof then
			-- Roblox caps FocusDistance at 200 and InFocusRadius at 50: sharp out to about 250 studs.
			dof.FarIntensity = 0.12
			dof.FocusDistance = 200
			dof.InFocusRadius = 50
			dof.NearIntensity = 0
		end
	end
end

local function gradeAt(hours: number)
	local keys = W.Grades
	for i = 1, #keys - 1 do
		local a, b = keys[i], keys[i + 1]
		if hours >= a.hour and hours <= b.hour then
			local t = if b.hour > a.hour then (hours - a.hour) / (b.hour - a.hour) else 0
			return a.tint:Lerp(b.tint, t), a.saturation + (b.saturation - a.saturation) * t, a.contrast + (b.contrast - a.contrast) * t, a.bloom + (b.bloom - a.bloom) * t, a.rays + (b.rays - a.rays) * t
		end
	end
	local last = keys[#keys]
	return last.tint, last.saturation, last.contrast, last.bloom, last.rays
end

local function applyGrade(hours: number)
	local tint, saturation, contrast, bloomIntensity, rayIntensity = gradeAt(hours)
	-- Grey weather washes the colours out a little.
	local gloom = 1 - look.brightness
	if grade then
		grade.TintColor = tint
		grade.Saturation = saturation - gloom * 0.35
		grade.Contrast = contrast - gloom * 0.05
	end
	if bloom then
		bloom.Intensity = bloomIntensity
	end
	if rays then
		rays.Intensity = rayIntensity * (1 - look.cover * 0.8)
	end
end

-- `tagged`: the part carries RoadRageWet, so it is wet-weather asphalt whatever it is called. The
-- demo roads are found by name instead (DemoMapBuilder's parts carry no tag).
local function applyWet(p: Instance, tagged: boolean?)
	if not (p:IsA("BasePart") and (tagged or p.Name == "Asphalt")) then
		return
	end
	if wet then
		if not wetLook[p] then
			wetLook[p] = { p.Color, p.Reflectance, p.Material }
			p.Color = p.Color:Lerp(Color3.new(0, 0, 0), 0.35)
			p.Reflectance = W.WetReflectance or 0.12
			if W.WetSmooth then
				p.Material = Enum.Material.SmoothPlastic
			end
		end
	elseif wetLook[p] then
		p.Color = wetLook[p][1]
		p.Reflectance = wetLook[p][2]
		p.Material = wetLook[p][3]
		wetLook[p] = nil
	end
end

local function setWet(state: boolean)
	if state == wet or not W.WetRoads then
		return
	end
	wet = state
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local scenery = root and root:FindFirstChild("DemoScenery")
	if scenery then
		for _, p in scenery:GetChildren() do
			applyWet(p)
		end
	end
	-- The planned town's streets and car parks (World.Streets / World.Parcels) darken with the roads.
	for _, p in CollectionService:GetTagged(TAGS.Wet) do
		applyWet(p, true)
	end
end

local function watchWetRoads()
	task.spawn(function()
		local root = workspace:WaitForChild(Config.Map.RootFolderName, 60)
		local scenery = root and root:WaitForChild("DemoScenery", 60)
		if scenery then
			-- Parts that stream in while it's wet get wet too.
			scenery.ChildAdded:Connect(function(p)
				if wet then
					applyWet(p)
				end
			end)
			scenery.ChildRemoved:Connect(function(p)
				wetLook[p] = nil
			end)
		end
	end)
end

local function makeExhaust(p: BasePart): Instance
	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = "RoadRageExhaust"
	emitter.Texture = "rbxasset://textures/particles/smoke_main.dds"
	emitter.EmissionDirection = Enum.NormalId.Back
	emitter.Rate = 3
	emitter.Lifetime = NumberRange.new(0.9, 1.4)
	emitter.Speed = NumberRange.new(2, 4)
	emitter.SpreadAngle = Vector2.new(15, 15)
	emitter.Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.5), NumberSequenceKeypoint.new(1, 2.4) })
	emitter.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.55), NumberSequenceKeypoint.new(1, 1) })
	emitter.Color = ColorSequence.new(Color3.fromRGB(200, 200, 205))
	emitter.LightInfluence = 1
	emitter.Parent = p
	return emitter
end

local function tailParts(): { BasePart }
	local list = {}
	local origin = camera.CFrame.Position
	for _, model in CollectionService:GetTagged(TAGS.NPC) do
		if model:IsA("Model") then
			if (model:GetPivot().Position - origin).Magnitude < 160 then
				-- Cars in a real body have a hidden "Tailpipe" that faces straight back; the box cars don't.
				local tail = model:FindFirstChild("Tailpipe") or model:FindFirstChild("BrakeLight")
				if tail and tail:IsA("BasePart") then
					table.insert(list, tail)
				end
			end
		end
	end
	return list
end

--------------------------------------------------------------------------------------------------

local function watchTag(tag: string, added: (Instance) -> (), removed: ((Instance) -> ())?)
	for _, inst in CollectionService:GetTagged(tag) do
		added(inst)
	end
	CollectionService:GetInstanceAddedSignal(tag):Connect(added)
	if removed then
		CollectionService:GetInstanceRemovedSignal(tag):Connect(removed)
	end
end

function WorldController.start()
	task.spawn(function()
		data = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
		if not data or data:GetAttribute("Enabled") == false then
			return
		end
		lowEnd = UI.isTouch
		pcall(function()
			lowEnd = lowEnd or UserSettings().GameSettings.SavedQualityLevel.Value <= 3 and UserSettings().GameSettings.SavedQualityLevel ~= Enum.SavedQualitySetting.Automatic
		end)

		atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
		clouds = workspace.Terrain:FindFirstChildOfClass("Clouds")
		look = copyLook(W.WeatherLooks[weatherName()])
		local fromLook = copyLook(look)
		setupGraphics()
		watchWetRoads()
		local targetName = weatherName()
		local fadeStart = os.clock() - W.WeatherFadeSeconds

		-- Wet asphalt that streams in while it rains gets wet too; one that leaves is forgotten.
		watchTag(TAGS.Wet, function(p)
			if wet then
				applyWet(p, true)
			end
		end, function(p)
			wetLook[p] = nil
		end)
		watchTag(TAGS.Glow, function(p)
			if isNight then
				applyGlow(p)
			end
		end, function(p)
			dayLook[p] = nil
		end)
		watchTag(TAGS.Lamp, function(p)
			if p:IsA("BasePart") then
				lamps[p] = true
			end
		end, function(p)
			lamps[p] = nil
		end)
		watchTag(TAGS.Billboard, function(label)
			if label:IsA("TextLabel") then
				billboards[label] = math.random(0, 50)
			end
		end)
		watchTag(TAGS.Spin, watchSpin, function(model)
			spinning[model] = nil
		end)
		watchTag(TAGS.Blink, function(p)
			if p:IsA("BasePart") then
				blinkers[p] = true
			end
		end, function(p)
			blinkers[p] = nil
		end)

		-- Lights and billboards: a slower loop.
		task.spawn(function()
			local lastFlip = os.clock()
			local blinkOn = false
			while true do
				task.wait(0.5)
				blinkOn = not blinkOn
				local origin = camera.CFrame.Position
				for p in blinkers do
					if p.Parent and (p.Position - origin).Magnitude < W.AnimateRadius then
						p.Material = if blinkOn then Enum.Material.Neon else Enum.Material.SmoothPlastic
						p.Color = if blinkOn then Color3.fromRGB(255, 40, 40) else Color3.fromRGB(110, 20, 20)
					end
				end
				if isNight then
					local list = {}
					for p in lamps do
						-- A lamp hidden for a passing Freight Train (WorldBuilder.hideInBox) gives no light.
						if p.Transparency < 1 then
							table.insert(list, p)
						end
					end
					lightClosest(list, lampLights, math.floor(W.NightLights * quality()), makeLampLight)
					lightClosest(headlightParts(), carLights, math.floor(W.NightCarLights * quality()), makeHeadlight)
				end
				if W.Exhaust then
					lightClosest(tailParts(), exhausts, math.floor(W.ExhaustCars * quality()), makeExhaust)
				end
				setWet(look.rain > 0.4)
				if os.clock() - lastFlip >= W.BillboardSeconds then
					lastFlip = os.clock()
					flipBillboards()
				end
				-- Rain stops under a roof (tunnels, bridges) and in the party lobby (the plain bays,
				-- Config.Lobby.Showroom = false, have no roof, and nobody wants a storm in the garage).
				local hit = workspace:Raycast(origin, Vector3.new(0, 60, 0))
				local lobby = Config.Lobby
				local inLobby = lobby.Enabled
					and origin.X > lobby.Origin.X - 300
					and origin.X < lobby.Origin.X + lobby.BayColumns * lobby.BaySpacing + 300
					and origin.Z > lobby.Origin.Z - 300
				underRoof = hit ~= nil or inLobby
			end
		end)

		-- Storm lightning.
		task.spawn(function()
			while true do
				task.wait(math.random(W.LightningEvery[1], W.LightningEvery[2]))
				if weatherName() == "Storm" and not underRoof then
					lightning()
				end
			end
		end)

		local lastPhase = nil
		local frame = 0
		RunService.RenderStepped:Connect(function()
			frame += 1
			-- Clock
			local hours, phaseIndex
			local override = data:GetAttribute("ClockOverride")
			if typeof(override) == "number" then
				hours = override % 24
				phaseIndex = WorldClock.phaseOfHour(hours)
			elseif W.DayNight then
				local epoch = data:GetAttribute("ClockEpoch")
				hours, phaseIndex = WorldClock.at(workspace:GetServerTimeNow(), if typeof(epoch) == "number" then epoch else 0)
			end
			if hours then
				-- Every write moves the sun and redoes shadows; the clock only moves about 0.02 h a
				-- second, so write when it has moved enough to see.
				local current = Lighting.ClockTime
				local moved = math.abs(hours - current)
				if math.min(moved, 24 - moved) >= 0.004 then
					Lighting.ClockTime = hours
				end
				if lastPhase and phaseIndex ~= lastPhase then
					showBanner(W.DayCycle[phaseIndex])
				end
				lastPhase = phaseIndex
				setNight(WorldClock.isNight(hours))
			end

			-- Weather fade
			local name = weatherName()
			if name ~= targetName then
				fromLook = copyLook(look)
				targetName = name
				fadeStart = os.clock()
			end
			local t = math.clamp((os.clock() - fadeStart) / W.WeatherFadeSeconds, 0, 1)
			look = blendLook(fromLook, W.WeatherLooks[targetName], t)

			if frame % 4 == 0 then
				-- They can replicate after this controller starts (and a place can add them later).
				if not (atmosphere and atmosphere.Parent) then
					atmosphere = Lighting:FindFirstChildOfClass("Atmosphere")
				end
				if not (clouds and clouds.Parent) then
					clouds = workspace.Terrain:FindFirstChildOfClass("Clouds")
				end
				local dark = if hours then darkness(hours) else 0
				Lighting.OutdoorAmbient = W.DayAmbient:Lerp(W.NightAmbient, dark)
				applyGrade(hours or Lighting.ClockTime)
				Lighting.Brightness = baseBrightness * look.brightness
				if atmosphere and atmosphere.Parent then
					atmosphere.Haze = look.haze
					atmosphere.Density = look.atmosphere
				end
				if clouds and clouds.Parent then
					clouds.Cover = look.cover
					clouds.Density = look.density
					clouds.Color = look.cloud:Lerp(Color3.fromRGB(60, 64, 80), dark * 0.7)
				end
				-- The loading screen (ReplicatedFirst) waits for the first full look before it goes.
				if not Lighting:GetAttribute("RoadRageGraded") then
					Lighting:SetAttribute("RoadRageGraded", true)
				end
			end

			-- Rain round the camera
			if look.rain > 0.01 then
				ensureRain()
			end
			if rainPart and rainEmitter then
				local cf = camera.CFrame
				local ahead = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z) * 25
				rainPart.CFrame = CFrame.new(cf.Position + ahead + Vector3.new(0, 45, 0))
				rainEmitter.Rate = if underRoof then 0 else W.RainRate * look.rain * quality()
				if rainSound then
					rainSound.Volume = if underRoof then 0.1 * look.rain else 0.45 * look.rain
				end
			end

			if frame % 2 == 0 then
				stepSpinners()
			end
		end)
	end)
end

return WorldController
