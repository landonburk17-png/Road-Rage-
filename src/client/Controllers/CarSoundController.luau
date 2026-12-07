--[[
	CarSoundController: engines and crashes for the players' cars near you, on this device.

	Engines: each nearby player car (yours first, then the closest few in workspace.RageCars) gets a
	looping engine Sound on its chassis. Pitch climbs with speed (as a share of that car's top speed)
	and jumps when the engine is under load, and the volume swells with load, so you hear your car
	rev when you floor it, even stuck against the bumper in front. Your own load is your throttle
	(W / Up / the right trigger / the phone GAS pedal); other cars' load comes from how fast they
	speed up. Which engine a car has depends on the car (Config.Audio.Engines): body styles that
	are trucks, buses and vans get the diesel, otherwise the rarity picks it, so better cars sound
	better. A car that isn't in the collection (the host's original cars) gets Config.Audio.EngineDefault.

	Crashes: when a tracked car loses speed faster than braking ever can (Config.Audio.Crash), it
	hit something: a crunch on that car, louder and lower the harder the hit, or a bump for a small
	one. Every device works it out from the replicated velocity, so everyone near hears the same
	crash without any network message.

	Everything plays in the "effects" SoundGroup (shared/Sfx), so the SOUND panel's sliders and mute
	cover it. Nothing here changes how a car drives.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))

local CarSoundController = {}

local A = Config.Audio
local E = A.Engine
local K = A.Crash
local player = Players.LocalPlayer

local tracked = {} -- [Model] = state
local gasButton: GuiObject? = nil

-- Which engine (a key of Config.Audio.Engines) a car has, from its CarId attribute.
local function engineFor(model: Model): string
	local spec = CarCatalog.byId[model:GetAttribute("CarId") or ""]
	if not spec then
		return A.EngineDefault
	end
	return A.EngineByBody[spec.body] or A.EngineByRarity[spec.rarity] or A.EngineDefault
end

local function topSpeedFor(model: Model): number
	local spec = CarCatalog.byId[model:GetAttribute("CarId") or ""]
	return if spec and type(spec.speed) == "number" then spec.speed else E.DefaultTopSpeed
end

-- How hard the local driver is pressing the gas, 0..1, whatever they drive with.
local function myThrottle(): number
	if UserInputService:GetFocusedTextBox() then
		return 0
	end
	if UserInputService:IsKeyDown(Enum.KeyCode.W) or UserInputService:IsKeyDown(Enum.KeyCode.Up) then
		return 1
	end
	for _, pad in { Enum.UserInputType.Gamepad1 } do
		for _, state in UserInputService:GetGamepadState(pad) do
			if state.KeyCode == Enum.KeyCode.ButtonR2 and state.Position.Z > 0.1 then
				return state.Position.Z
			end
		end
	end
	-- The host HUD's phone GAS pedal goes fully opaque while it's held.
	if not gasButton or not gasButton.Parent then
		local hud = player:FindFirstChild("PlayerGui") and player.PlayerGui:FindFirstChild("RoadRageHUD")
		local found = hud and hud:FindFirstChild("GAS", true)
		gasButton = if found and found:IsA("GuiObject") then found else nil
	end
	if gasButton and gasButton.Visible and gasButton.BackgroundTransparency < 0.05 then
		return 1
	end
	return 0
end

local function untrack(model: Model)
	local state = tracked[model]
	if state then
		if state.engine then
			state.engine:Destroy()
		end
		tracked[model] = nil
	end
end

local function track(model: Model, root: BasePart)
	local kind = engineFor(model)
	local spec = A.Engines[kind] or A.Engines[A.EngineDefault]
	local engine = spec and Sfx.make(spec.id, { volume = 0, range = E.Range, looped = true })
	if engine then
		engine.Name = "RoadRageEngine"
		engine.Parent = root
		engine:Play()
	end
	tracked[model] = {
		root = root,
		engine = engine,
		spec = spec,
		mine = model:GetAttribute("DriverId") == player.UserId,
		top = topSpeedFor(model),
		carId = model:GetAttribute("CarId"),
		speed = root.AssemblyLinearVelocity.Magnitude,
		load = 0,
		history = {}, -- { t, speed } for the last K.Window seconds
		lastCrash = 0,
	}
end

-- The closest few player cars, yours always included.
local function refresh()
	local camera = workspace.CurrentCamera
	local rageCars = workspace:FindFirstChild("RageCars")
	if not camera or not rageCars then
		return
	end
	local origin = camera.CFrame.Position
	local scored = {}
	for _, model in rageCars:GetChildren() do
		local root = model:IsA("Model") and model.PrimaryPart
		if root then
			local distance = (root.Position - origin).Magnitude
			if model:GetAttribute("DriverId") == player.UserId then
				distance = -1
			end
			if distance < E.Range then
				table.insert(scored, { model, root, distance })
			end
		end
	end
	table.sort(scored, function(a, b)
		return a[3] < b[3]
	end)
	local keep = {}
	for i = 1, math.min(#scored, E.MaxCars) do
		local model, root = scored[i][1], scored[i][2]
		keep[model] = true
		local state = tracked[model]
		-- A respawned or swapped car is a new chassis or a new CarId: build it again.
		if state and (state.root ~= root or state.carId ~= model:GetAttribute("CarId")) then
			untrack(model)
			state = nil
		end
		if not state then
			track(model, root)
		end
	end
	for model in tracked do
		if not keep[model] or not model.Parent then
			untrack(model)
		end
	end
end

local function crash(state, drop: number)
	local now = os.clock()
	if now - state.lastCrash < K.Cooldown then
		return
	end
	state.lastCrash = now
	local big = drop >= K.BigDrop
	local strength = math.clamp((drop - K.MinDrop) / (K.BigDrop * 2 - K.MinDrop), 0, 1)
	Sfx.play(if big then "Crash" else "Bump", state.root, {
		volume = Sfx.volume(if big then "Crash" else "Bump") * (0.55 + 0.45 * strength),
		pitch = (1.08 - 0.2 * strength) * (0.95 + math.random() * 0.1),
		range = 200,
		lifetime = 6,
	})
end

local function step(dt: number)
	local now = os.clock()
	for model, state in tracked do
		local root = state.root
		if not root.Parent then
			untrack(model)
			continue
		end
		local speed = root.AssemblyLinearVelocity.Magnitude
		local accel = (speed - state.speed) / math.max(dt, 1 / 240)
		state.speed = speed

		-- Crash: the speed this car had a moment ago, gone faster than any brake can take it.
		local history = state.history
		table.insert(history, { now, speed })
		while #history > 1 and now - history[1][1] > K.Window do
			table.remove(history, 1)
		end
		local peak = 0
		for _, sample in history do
			peak = math.max(peak, sample[2])
		end
		local drop = peak - speed
		if drop >= K.MinDrop and accel < -K.MinDecel then
			crash(state, drop)
			table.clear(history)
		end

		-- Engine
		local engine = state.engine
		if engine and state.spec then
			local spec = state.spec
			local target = if state.mine then myThrottle() else math.clamp(accel / E.LoadAccel, 0, 1)
			local rate = if target > state.load then E.LoadUp else E.LoadDown
			state.load += (target - state.load) * math.min(1, dt * rate)
			local frac = math.clamp(speed / state.top, 0, 1.2)
			local pitch = spec.idlePitch + (spec.topPitch - spec.idlePitch) * frac + spec.rev * state.load * (1 - frac * 0.5)
			engine.PlaybackSpeed = pitch
			local loud = spec.volume * (E.IdleShare + (1 - E.IdleShare) * math.max(state.load, frac * 0.7))
			engine.Volume = if state.mine then loud else loud * E.OthersShare
		end
	end
end

function CarSoundController.start()
	if not A.Enabled or not E or not E.Enabled then
		return
	end
	task.spawn(function()
		while true do
			refresh()
			task.wait(E.RefreshSeconds)
		end
	end)
	RunService.Heartbeat:Connect(step)
end

return CarSoundController
