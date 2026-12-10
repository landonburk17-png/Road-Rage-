--[[
	EffectsController: plays sabotage and boost effects on THIS player's screen and car.

	Physics effects (spin-out, flat tire, nitro, rage boost) run here because the driver's client
	owns their car's physics - the server can't shove a player-owned car directly.
	Add a new effect by adding Effects.<Name>(data) and naming it in the catalog's params.clientEffect.
]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local rng = Random.new()

local EffectsController = {}
local Effects = {}

local overlay = nil
local controllers = nil
local shakeUntil, shakeDuration, shakeStrength = 0, 1, 0
local flipUntil = 0
local appliedCameraOffset = CFrame.identity
local baseFov: number? = nil

local function toast(text: string, color: Color3?)
	controllers.HudController.toast(text, color)
end

local function banner(text: string, color: Color3?, duration: number?)
	controllers.HudController.banner(text, color, duration)
end

-- (model, root, seat) of the car this player is driving, or nil.
local function myCar(): (Model?, BasePart?, BasePart?)
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local seat = humanoid and humanoid.SeatPart
	if not seat then
		return nil, nil, nil
	end
	if not (seat:IsA("VehicleSeat") or (Config.Vehicle.AcceptPlainSeats and seat:GetAttribute("RoadRageDriverSeat"))) then
		return nil, nil, nil
	end
	local model = seat:FindFirstAncestorWhichIsA("Model")
	while model and model.Parent and model.Parent ~= workspace and model.Parent:IsA("Model") do
		model = model.Parent
	end
	return model, (model and model.PrimaryPart) or seat, seat
end

-- strength = peak camera wobble in degrees, fading out over `duration`.
local function shake(strength: number, duration: number)
	shakeStrength = strength
	shakeDuration = math.max(duration, 0.01)
	shakeUntil = os.clock() + duration
end

local function fovKick(target: number, duration: number)
	local camera = workspace.CurrentCamera
	baseFov = baseFov or camera.FieldOfView
	TweenService:Create(camera, TweenInfo.new(0.2), { FieldOfView = target }):Play()
	task.delay(duration, function()
		TweenService:Create(workspace.CurrentCamera, TweenInfo.new(0.6), { FieldOfView = baseFov }):Play()
	end)
end

-- Pushes our own car forward over `duration` seconds (we own its physics, so this is allowed).
local function push(boost: number, duration: number)
	local endTime = os.clock() + duration
	local connection
	connection = RunService.Heartbeat:Connect(function(dt)
		if os.clock() >= endTime then
			connection:Disconnect()
			return
		end
		local _, root, seat = myCar()
		if root and seat then
			root.AssemblyLinearVelocity += seat.CFrame.LookVector * (boost * dt / duration)
		end
	end)
end

local function screenFrame(color: Color3, transparency: number): Frame
	return UI.new("Frame", {
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = color,
		BackgroundTransparency = transparency,
		BorderSizePixel = 0,
		Parent = overlay,
	})
end

local function flash(color: Color3, duration: number)
	local frame = screenFrame(color, 0.3)
	TweenService:Create(frame, TweenInfo.new(duration), { BackgroundTransparency = 1 }):Play()
	task.delay(duration, function()
		frame:Destroy()
	end)
end

--------------------------------------------------------------------------------------------------
-- Sabotage effects (data.from = attacker's display name)
--------------------------------------------------------------------------------------------------

function Effects.Mud(data)
	local duration = data.duration or 6
	local holder = UI.new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = overlay })
	for _ = 1, 10 do
		local size = rng:NextInteger(150, 340)
		UI.new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(rng:NextNumber(0.1, 0.9), rng:NextNumber(0.15, 0.9)),
			Size = UDim2.fromOffset(size, math.floor(size * rng:NextNumber(0.6, 1))),
			BackgroundColor3 = Color3.fromRGB(rng:NextInteger(80, 105), rng:NextInteger(55, 72), rng:NextInteger(28, 40)),
			BackgroundTransparency = 0.04,
			Parent = holder,
		}, { UI.new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
	end
	toast("🟤 MUD from " .. (data.from or "someone") .. "! Wipers on max...")
	shake(2, 0.3)
	task.delay(duration * 0.5, function()
		for _, blob in holder:GetChildren() do
			if blob:IsA("Frame") then
				TweenService:Create(blob, TweenInfo.new(duration * 0.5), { BackgroundTransparency = 1 }):Play()
			end
		end
	end)
	task.delay(duration, function()
		holder:Destroy()
	end)
end

-- 💦 Water balloon from the driver beside you (JamService). Quick blue splat, wipers clear it.
function Effects.Splash(data)
	local duration = data.duration or 2.5
	local holder = UI.new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = overlay })
	for _ = 1, 8 do
		local size = rng:NextInteger(140, 300)
		UI.new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(rng:NextNumber(0.15, 0.85), rng:NextNumber(0.2, 0.85)),
			Size = UDim2.fromOffset(size, math.floor(size * rng:NextNumber(0.6, 1))),
			BackgroundColor3 = Color3.fromRGB(rng:NextInteger(70, 110), rng:NextInteger(160, 200), 255),
			BackgroundTransparency = 0.25,
			Parent = holder,
		}, { UI.new("UICorner", { CornerRadius = UDim.new(1, 0) }) })
	end
	local touch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
	local windowHint = if touch then "tap WINDOW" else "press " .. Config.Controls.Window.Name
	local revenge = if (data.revengeSeconds or 0) > 0
		then string.format(" Your next 💦 at them is free for %ds.", data.revengeSeconds)
		else ""
	toast(string.format("💦 SPLASH from %s! Roll your window up (%s).%s", data.from or "someone", windowHint, revenge))
	shake(1.5, 0.25)
	task.delay(duration * 0.4, function()
		for _, blob in holder:GetChildren() do
			if blob:IsA("Frame") then
				TweenService:Create(blob, TweenInfo.new(duration * 0.6), { BackgroundTransparency = 1, Position = blob.Position + UDim2.fromScale(0, 0.15) }):Play()
			end
		end
	end)
	task.delay(duration, function()
		holder:Destroy()
	end)
end

function Effects.Brights(data)
	local duration = data.duration or 5
	local frame = screenFrame(Color3.fromRGB(255, 255, 235), 0.2)
	local bloom = Instance.new("BloomEffect")
	bloom.Intensity = 2
	bloom.Size = 40
	bloom.Threshold = 0.5
	bloom.Parent = Lighting
	toast("🔦 HIGH BEAMS from " .. (data.from or "someone") .. "!")
	local endTime = os.clock() + duration
	task.spawn(function()
		while os.clock() < endTime do
			frame.BackgroundTransparency = 0.1 + rng:NextNumber() * 0.5
			task.wait(0.08)
		end
		frame:Destroy()
		bloom:Destroy()
	end)
end

function Effects.FlipCam(data)
	flipUntil = os.clock() + (data.duration or 5)
	toast("🙃 " .. (data.from or "Someone") .. " flipped your world upside-down!")
end

function Effects.Spinout(data)
	-- 🛢️ A wipeout: the shake lasts as long as the slide (data.duration; the old one-off spin: 0.6 s).
	local duration = if typeof(data.duration) == "number" then math.clamp(data.duration, 0.6, 6) else 0.6
	shake(if duration > 1 then 4 else 6, duration)
	local from = data.from or "someone"
	toast(if data.rage then "🤬 " .. from .. "'s RAGE MODE spun you out!" elseif data.blow then "🛢️ DEAD CENTRE on " .. from .. "'s oil! She's gonna blow..." else "🛢️ OIL SLICK from " .. from .. "! No grip!")
	local _, root = myCar()
	if root and not data.serverPhysics then
		root.AssemblyLinearVelocity *= 0.6
		root.AssemblyAngularVelocity += Vector3.new(0, if rng:NextNumber() < 0.5 then -7 else 7, 0)
	end
end

function Effects.FlatTire(data)
	local maxSpeed = data.maxSpeed or 30
	local endTime = os.clock() + (data.duration or 8)
	toast("📌 FLAT TIRE from " .. (data.from or "someone") .. "!")
	if data.serverPhysics then
		return -- the server is capping our speed
	end
	local connection
	connection = RunService.Heartbeat:Connect(function()
		if os.clock() >= endTime then
			connection:Disconnect()
			return
		end
		local _, root = myCar()
		if not root then
			return
		end
		local velocity = root.AssemblyLinearVelocity
		local flat = Vector3.new(velocity.X, 0, velocity.Z)
		if flat.Magnitude > maxSpeed then
			local capped = flat.Unit * maxSpeed
			root.AssemblyLinearVelocity = Vector3.new(capped.X, velocity.Y, capped.Z)
		end
	end)
end

-- Ported CHAOS ability: the engine dies for a few seconds.
function Effects.EMP(data)
	local maxSpeed = data.maxSpeed or 3
	local endTime = os.clock() + (data.duration or 4)
	toast("⚡ EMP from " .. (data.from or "someone") .. "! Engine fried.")
	local fizz = screenFrame(Color3.fromRGB(80, 160, 255), 0.85)
	task.spawn(function()
		while os.clock() < endTime do
			fizz.BackgroundTransparency = 0.7 + rng:NextNumber() * 0.25
			task.wait(0.1)
		end
		fizz:Destroy()
	end)
	if data.serverPhysics then
		return -- the server is holding our car still
	end
	local connection
	connection = RunService.Heartbeat:Connect(function()
		if os.clock() >= endTime then
			connection:Disconnect()
			return
		end
		local _, root = myCar()
		if not root then
			return
		end
		local velocity = root.AssemblyLinearVelocity
		local flat = Vector3.new(velocity.X, 0, velocity.Z)
		if flat.Magnitude > maxSpeed then
			local capped = flat.Unit * maxSpeed
			root.AssemblyLinearVelocity = Vector3.new(capped.X, velocity.Y, capped.Z)
		end
	end)
end

-- Ported CHAOS ability: up we go.
function Effects.Launch(data)
	shake(5, 0.5)
	toast("🦘 " .. (data.from or "Someone") .. " LAUNCHED you!")
	local _, root = myCar()
	if root and not data.serverPhysics then
		root:ApplyImpulse(Vector3.new(0, root.AssemblyMass * (data.launchSpeed or 75), 0))
	end
end

-- Server Nuke countdown, shown to everyone.
function Effects.NukeWarning(data)
	local seconds = math.clamp(math.floor(tonumber(data.seconds) or 5), 1, 10)
	local from = data.from or "Someone"
	task.spawn(function()
		for left = seconds, 1, -1 do
			banner(string.format("☢️ %s LAUNCHED A NUKE: %d", from, left), Color3.fromRGB(255, 80, 40), 1)
			task.wait(1)
		end
		flash(Color3.fromRGB(255, 220, 160), 0.8)
		shake(6, 1)
	end)
end

function Effects.Swap(data)
	flash(Color3.new(1, 1, 1), 0.6)
	shake(4, 0.4)
	banner(if data.from then "🔀 " .. data.from .. " SWAPPED CARS WITH YOU!" else "🔀 CAR SWAP!", Color3.fromRGB(255, 210, 60), 2.5)
end

function Effects.Sabotaged()
	flash(Color3.fromRGB(255, 40, 40), 0.4)
	shake(2, 0.3)
end

function Effects.BrakeChecked()
	shake(3, 0.35)
end

--------------------------------------------------------------------------------------------------
-- Boosts
--------------------------------------------------------------------------------------------------

function Effects.Nitro(data)
	local duration = data.duration or 1.6
	if not data.serverPhysics then
		push(data.boost or 90, duration)
	end
	fovKick(88, duration)
	toast("🔥 NITRO!")
end

-- DRIVE AWAY from the jam: the lane ahead parts (server side) and we get a shove forward.
function Effects.DriveAway(data)
	local duration = data.duration or 1.2
	if not data.serverPhysics then
		push(data.boost or 45, duration)
	end
	fovKick(84, duration)
	shake(1.5, 0.3)
	local text = if data.skipped then "⏭ SKIP! On to the next one" elseif data.paidWithRage then "🚨 SIREN! Traffic's pulling over (paid with rage)" else "🚨 SIREN! Traffic's pulling over"
	toast(text, Color3.fromRGB(255, 190, 80))
end

function Effects.Siren(data)
	local duration = data.duration or 10
	local red, blue = Color3.fromRGB(255, 30, 30), Color3.fromRGB(30, 80, 255)
	local left = UI.new("Frame", { Size = UDim2.new(0.06, 0, 1, 0), BackgroundColor3 = red, BackgroundTransparency = 0.5, BorderSizePixel = 0, Parent = overlay })
	local right = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0.06, 0, 1, 0), BackgroundColor3 = blue, BackgroundTransparency = 0.5, BorderSizePixel = 0, Parent = overlay })
	toast("🚨 Siren on - traffic is pulling over!")
	if Config.Sounds.Siren ~= "" then
		local sound = Instance.new("Sound")
		sound.SoundId = Config.Sounds.Siren
		sound.Looped = true
		sound.Volume = Sfx.volume("Siren")
		sound.SoundGroup = Sfx.group("effects") -- the player's SOUND settings
		sound.Parent = overlay
		sound:Play()
		task.delay(duration, function()
			sound:Destroy()
		end)
	end
	local endTime = os.clock() + duration
	task.spawn(function()
		local swap = false
		while os.clock() < endTime do
			swap = not swap
			left.BackgroundColor3 = if swap then blue else red
			right.BackgroundColor3 = if swap then red else blue
			task.wait(0.25)
		end
		left:Destroy()
		right:Destroy()
	end)
end

function Effects.Helicopter()
	local frame = screenFrame(Color3.new(0, 0, 0), 1)
	TweenService:Create(frame, TweenInfo.new(0.4), { BackgroundTransparency = 0 }):Play()
	task.delay(0.7, function()
		TweenService:Create(frame, TweenInfo.new(0.6), { BackgroundTransparency = 1 }):Play()
		task.delay(0.6, function()
			frame:Destroy()
		end)
	end)
	banner("🚁 AIRLIFT!", Color3.fromRGB(120, 220, 255), 1.5)
end

function Effects.RageMode(data)
	local duration = data.duration or 5
	if not data.serverPhysics then
		push(data.boost or 60, duration)
	end
	fovKick(92, duration)
	shake(2.5, duration)
	local vignette = screenFrame(Color3.fromRGB(255, 0, 0), 0.75)
	TweenService:Create(vignette, TweenInfo.new(duration, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { BackgroundTransparency = 1 }):Play()
	task.delay(duration, function()
		vignette:Destroy()
	end)
	banner("🤬 RAGE MODE!", Color3.fromRGB(255, 60, 40), 1.5)
end

-- The server moved our car; kill its momentum on our side too (we own the physics).
function Effects.Teleported()
	local model = myCar()
	if not model then
		return
	end
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.AssemblyLinearVelocity = Vector3.zero
			part.AssemblyAngularVelocity = Vector3.zero
		end
	end
end

--------------------------------------------------------------------------------------------------

function EffectsController.start(ctx)
	controllers = ctx
	overlay = UI.new("ScreenGui", {
		Name = "RoadRageFx",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 5,
		Parent = player:WaitForChild("PlayerGui"),
	})

	-- Camera effects: undo last frame's offset before the camera scripts run, then re-apply after,
	-- so shakes and flips never accumulate into the player's real camera angle.
	RunService:BindToRenderStep("RoadRageCameraUndo", Enum.RenderPriority.Camera.Value - 1, function()
		local camera = workspace.CurrentCamera
		if camera and appliedCameraOffset ~= CFrame.identity then
			camera.CFrame *= appliedCameraOffset:Inverse()
			appliedCameraOffset = CFrame.identity
		end
	end)
	-- Camera + 3 runs after games that bind their own camera at Camera + 1 (Road_Rage_V2's chase cam)
	-- and after FirstPersonController and the lobby camera (Camera + 2), so shakes land on top of them.
	RunService:BindToRenderStep("RoadRageCameraFx", Enum.RenderPriority.Camera.Value + 3, function()
		local camera = workspace.CurrentCamera
		if not camera then
			return
		end
		local now = os.clock()
		local offset = CFrame.identity
		if now < shakeUntil then
			local k = shakeStrength * (shakeUntil - now) / shakeDuration
			offset *= CFrame.Angles(math.rad(rng:NextNumber(-k, k)), math.rad(rng:NextNumber(-k, k)), 0)
		end
		if now < flipUntil then
			offset *= CFrame.Angles(0, 0, math.pi)
		end
		if offset ~= CFrame.identity then
			camera.CFrame *= offset
			appliedCameraOffset = offset
		end
	end)

	Remotes.event("Effect").OnClientEvent:Connect(function(kind, data)
		local handler = Effects[kind]
		if handler then
			local ok, err = pcall(handler, data or {})
			if not ok then
				warn("[RoadRage] Effect " .. tostring(kind) .. " failed: " .. tostring(err))
			end
		end
	end)
end

return EffectsController
