# Add-on code: client

Every script in `src\client` (it becomes `StarterPlayer.StarterPlayerScripts.RoadRage` in Studio). The repo copy is the source of truth.

## src/client/Controllers/EffectsController.luau

````lua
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

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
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
	shake(6, 0.6)
	toast("🛢️ OIL SLICK from " .. (data.from or "someone") .. "!")
	local _, root = myCar()
	if root and not data.serverPhysics then
		root.AssemblyLinearVelocity *= 0.6
		root.AssemblyAngularVelocity += Vector3.new(0, if rng:NextNumber() < 0.5 then -7 else 7, 0)
	end
end

function Effects.FlatTire(data)
	local maxSpeed = data.maxSpeed or 30
	local endTime = os.clock() + (data.duration or 8)
	toast("🛞 FLAT TIRE from " .. (data.from or "someone") .. "!")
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
	-- Camera + 2 runs after games that bind their own camera at Camera + 1 (Road_Rage_V2's chase cam).
	RunService:BindToRenderStep("RoadRageCameraFx", Enum.RenderPriority.Camera.Value + 2, function()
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
````

## src/client/Controllers/HudController.luau

````lua
--[[
	HudController: the driving HUD. Clock, commute progress, rage meter, cash, kill feed,
	banners and the big mobile buttons. It reads the State packet the server pushes 4 times
	per second, so it can never drift out of sync for long.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors
local CC = Config.Commute
local FACES = { "😐", "😠", "😡", "🤬" }
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

local Hud = {}
Hud.state = nil -- latest State packet from the server
Hud.standings = {} -- latest standings list

local refs = {}
local controllers = nil
local feedCounter = 0

local function formatClock(totalMinutes: number): string
	local hours = math.floor(totalMinutes / 60) % 24
	local minutes = math.floor(totalMinutes % 60)
	local hour12 = hours % 12
	if hour12 == 0 then
		hour12 = 12
	end
	return string.format("%d:%02d %s", hour12, minutes, if hours >= 12 then "PM" else "AM")
end

local function formatElapsed(seconds: number): string
	return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
end

local function formatCash(amount: number): string
	local digits = tostring(math.floor(amount))
	local withCommas = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return "$" .. withCommas
end

local function escapeRichText(text: string): string
	return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local DEADLINE = formatClock(CC.ClockStartMinutes + CC.ParTime * CC.ClockSecondsPerRealSecond / 60)

--------------------------------------------------------------------------------------------------
-- Messages other controllers can use
--------------------------------------------------------------------------------------------------

function Hud.toast(text: string, color: Color3?)
	if not refs.toast then
		return
	end
	refs.toast.Text = text
	refs.toast.TextColor3 = color or C.Text
	refs.toast.Visible = true
	refs.toastId = (refs.toastId or 0) + 1
	local id = refs.toastId
	task.delay(3, function()
		if refs.toastId == id then
			refs.toast.Visible = false
		end
	end)
end

function Hud.banner(text: string, color: Color3?, duration: number?)
	local label = refs.banner
	if not label then
		return
	end
	label.Text = text
	label.TextColor3 = color or C.Text
	label.Visible = true
	label.Size = UDim2.fromScale(0.45, 0.07)
	TweenService:Create(label, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Size = UDim2.fromScale(0.7, 0.11) }):Play()
	refs.bannerId = (refs.bannerId or 0) + 1
	local id = refs.bannerId
	task.delay(duration or 2.5, function()
		if refs.bannerId == id then
			label.Visible = false
		end
	end)
end

function Hud.feed(text: string, color: Color3?)
	if not refs.feed then
		return
	end
	feedCounter += 1
	local entry = UI.label({
		Text = text,
		TextColor3 = color or C.Text,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = -feedCounter, -- newest on top
		TextXAlignment = Enum.TextXAlignment.Right,
		TextStrokeTransparency = 0.3,
		Font = UI.BodyFont,
		Parent = refs.feed,
	})
	local entries = {}
	for _, child in refs.feed:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(entries, child)
		end
	end
	table.sort(entries, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i = 6, #entries do
		entries[i]:Destroy()
	end
	task.delay(10, function()
		if entry.Parent then
			entry:Destroy()
		end
	end)
end

-- 0..1 loudness from VoiceRageController; the yellow bar beside the rage meter.
function Hud.setMic(fraction: number)
	if refs.mic then
		refs.mic.Visible = fraction > 0.02
		refs.mic.Size = UDim2.new(0, 8, math.clamp(fraction, 0, 1), 0)
	end
end

--------------------------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------------------------

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageHud",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})

	-- Commute panel (top centre): clock, deadline, race position, progress bar.
	local commute = UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 6),
		Size = UDim2.fromOffset(340, 80),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.2,
		Parent = gui,
	}, { UI.corner(14) })
	refs.clock = UI.label({ Text = formatClock(CC.ClockStartMinutes), Position = UDim2.fromOffset(12, 4), Size = UDim2.new(0.6, -12, 0, 36), TextXAlignment = Enum.TextXAlignment.Left, Parent = commute })
	refs.position = UI.label({ Text = "", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 6), Size = UDim2.new(0.4, -12, 0, 32), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = C.Warning, Parent = commute })
	refs.sub = UI.label({ Text = "", Position = UDim2.fromOffset(12, 42), Size = UDim2.new(1, -24, 0, 16), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Muted, Font = UI.BodyFont, Parent = commute })
	local bar = UI.new("Frame", { Position = UDim2.new(0, 12, 1, -15), Size = UDim2.new(1, -24, 0, 8), BackgroundColor3 = C.PanelLight, Parent = commute }, { UI.corner(4) })
	refs.progress = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Good, Parent = bar }, { UI.corner(4) })

	refs.start = UI.button({
		Name = "StartCommute",
		Text = "🚗 START COMMUTE",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 150),
		Size = UDim2.fromOffset(260, 48),
		BackgroundColor3 = Color3.fromRGB(30, 160, 80),
		Parent = gui,
	})
	refs.start.Activated:Connect(function()
		Remotes.event("StartCommute"):FireServer()
	end)

	-- Rage meter (left edge).
	local rageHeight = if isTouch then 220 else 300
	local rage = UI.new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 10, 0.5, 0), Size = UDim2.fromOffset(70, rageHeight), BackgroundColor3 = C.Panel, BackgroundTransparency = 0.25, Parent = gui }, { UI.corner(14) })
	refs.face = UI.label({ Text = FACES[1], Position = UDim2.fromOffset(7, 6), Size = UDim2.fromOffset(56, 40), Parent = rage })
	local tube = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 52), Size = UDim2.new(0, 26, 1, -100), BackgroundColor3 = C.PanelLight, ClipsDescendants = true, Parent = rage }, { UI.corner(10) })
	refs.rageFill = UI.new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.fromScale(1, 0), BackgroundColor3 = C.Rage, Parent = tube }, { UI.corner(10) })
	refs.rageText = UI.label({ Text = "RAGE", Position = UDim2.new(0, 4, 1, -44), Size = UDim2.new(1, -8, 0, 20), Parent = rage })
	UI.label({ Text = if isTouch then "" else "[" .. Config.Controls.Rage.Name .. "]", Position = UDim2.new(0, 4, 1, -22), Size = UDim2.new(1, -8, 0, 16), TextColor3 = C.Muted, Font = UI.BodyFont, Parent = rage })
	refs.mic = UI.new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(1, 4, 1, 0), Size = UDim2.new(0, 8, 0, 0), BackgroundColor3 = C.Warning, Visible = false, Parent = rage }, { UI.corner(4) })

	-- Wallet (top right, below the host game's own wallet).
	local wallet = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 88), Size = UDim2.fromOffset(230, 40), BackgroundColor3 = C.Panel, BackgroundTransparency = 0.2, Parent = gui }, { UI.corner(12) })
	refs.cash = UI.label({ Text = "$0", Position = UDim2.fromOffset(10, 5), Size = UDim2.new(0.5, -10, 1, -10), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Cash, Parent = wallet })
	refs.inventory = UI.label({ Text = "", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 5), Size = UDim2.new(0.5, -10, 1, -10), TextXAlignment = Enum.TextXAlignment.Right, Parent = wallet })

	-- Kill feed (right, under the wallet).
	refs.feed = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 136), Size = UDim2.fromOffset(380, 130), BackgroundTransparency = 1, Parent = gui }, {
		UI.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }),
	})

	-- Live standings (top left; hidden on phones where the commute panel shows your position).
	refs.standings = UI.label({
		Text = "",
		Position = UDim2.fromOffset(12, 90),
		Size = UDim2.fromOffset(220, 120),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 16,
		Font = UI.BodyFont,
		RichText = true,
		TextStrokeTransparency = 0.4,
		Visible = not isTouch,
		Parent = gui,
	})

	-- Banner, toast and the revenge button.
	refs.banner = UI.label({ AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.32), Size = UDim2.fromScale(0.7, 0.11), Text = "", Visible = false, TextStrokeTransparency = 0, ZIndex = 5, Parent = gui })
	refs.toast = UI.label({ AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -130), Size = UDim2.new(0.6, 0, 0, 28), Text = "", Visible = false, TextStrokeTransparency = 0.3, Font = UI.BodyFont, ZIndex = 5, Parent = gui })
	refs.revenge = UI.button({ Text = "", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -166), Size = UDim2.fromOffset(340, 44), BackgroundColor3 = Color3.fromRGB(150, 30, 160), Visible = false, Parent = gui })
	refs.revenge.Activated:Connect(function()
		controllers.ShopController.open("revenge")
	end)

	-- Action buttons, stacked on the right edge so they stay clear of the bottom-corner
	-- dashboards and mobile controls most driving games already have. Bigger on touch screens.
	local size = if isTouch then 92 else 68
	local keys = Config.Controls
	local function action(text: string, color: Color3, slot: number, callback: () -> ())
		local button = UI.button({
			Text = text,
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -12, 0.6, (slot - 2) * (size + 10)),
			Size = UDim2.fromOffset(size, size),
			BackgroundColor3 = color,
			Parent = gui,
		})
		local corner = button:FindFirstChildOfClass("UICorner")
		if corner then
			corner.CornerRadius = UDim.new(1, 0)
		end
		button.Activated:Connect(callback)
		return button
	end
	action(if isTouch then "📯\nHONK" else "📯 HONK\n[" .. keys.Honk.Name .. "]", Color3.fromRGB(230, 170, 20), 1, function()
		controllers.InputController.honk()
	end)
	refs.rageButton = action(if isTouch then "🤬\nRAGE" else "🤬 RAGE\n[" .. keys.Rage.Name .. "]", Color3.fromRGB(90, 40, 40), 2, function()
		controllers.InputController.rage()
	end)
	action(if isTouch then "💢\nSHOP" else "💢 SHOP\n[" .. keys.Shop.Name .. "]", Color3.fromRGB(120, 60, 200), 3, function()
		controllers.ShopController.toggle()
	end)
end

--------------------------------------------------------------------------------------------------
-- Updates
--------------------------------------------------------------------------------------------------

local function tokenCount(tokens): number
	local total = 0
	for _, count in tokens or {} do
		total += count
	end
	return total
end

local function refresh()
	local s = Hud.state
	if not s or not refs.cash then
		return
	end
	refs.cash.Text = "💢 " .. formatCash(s.cash)
	refs.inventory.Text = string.format("🛡️%d  🎟️%d", s.shields or 0, tokenCount(s.tokens))

	local fraction = math.clamp(s.rage / Config.Rage.Max, 0, 1)
	TweenService:Create(refs.rageFill, TweenInfo.new(0.2), { Size = UDim2.fromScale(1, fraction) }):Play()
	refs.face.Text = FACES[math.clamp(math.floor(fraction * #FACES) + 1, 1, #FACES)]
	refs.rageText.Text = if s.raging then "RAGING" elseif s.rageReady then "READY!" else "RAGE"
	refs.rageText.TextColor3 = if s.rageReady or s.raging then C.Rage else C.Text
	refs.rageButton.BackgroundColor3 = if s.rageReady then C.Rage else Color3.fromRGB(90, 40, 40)

	local commute = s.commute or { state = "none" }
	refs.start.Visible = commute.state == "none"
	refs.position.Text = if commute.position then string.format("P%d/%d", commute.position, commute.total) else ""
	refs.progress.Size = UDim2.fromScale(commute.progress or 0, 1)

	local revenge = s.revenge
	refs.revenge.Visible = revenge ~= nil
	if revenge then
		refs.revenge.Text = string.format("😈 FREE REVENGE on %s (%ds)", revenge.attackerName, revenge.seconds)
	end
end

local function updateClock()
	local commute = Hud.state and Hud.state.commute
	if commute and commute.state == "driving" and commute.startTime then
		local elapsed = math.max(0, workspace:GetServerTimeNow() - commute.startTime)
		local late = elapsed > CC.ParTime
		refs.clock.Text = formatClock(CC.ClockStartMinutes + elapsed * CC.ClockSecondsPerRealSecond / 60)
		refs.clock.TextColor3 = if late then C.Rage else C.Text
		refs.sub.Text = (if late then "LATE FOR WORK!  " else "Clock in by " .. DEADLINE .. "  ") .. formatElapsed(elapsed)
	else
		refs.clock.Text = formatClock(CC.ClockStartMinutes)
		refs.clock.TextColor3 = C.Text
		refs.sub.Text = if commute and commute.state == "staged"
			then "Cross the on-ramp sign to start the clock"
			else "Get in a car and hit START COMMUTE"
	end
end

local FEED_COLORS = {
	sabotage = C.Rage,
	reflected = Color3.fromRGB(200, 120, 255),
	blocked = C.Good,
	rage = C.Rage,
	finish = C.Cash,
	item = C.Warning,
}

function Hud.start(ctx)
	controllers = ctx
	build()

	Remotes.event("State").OnClientEvent:Connect(function(state)
		Hud.state = state
		refresh()
	end)

	Remotes.event("Standings").OnClientEvent:Connect(function(list)
		Hud.standings = list
		local lines = {}
		for i, entry in list do
			if i > 5 then
				break
			end
			local line = string.format("%d. %s  %d%%", i, escapeRichText(entry.name), math.floor(entry.progress * 100))
			if entry.userId == player.UserId then
				line = '<font color="#FFD23F">' .. line .. "</font>"
			end
			table.insert(lines, line)
		end
		refs.standings.Text = if #lines > 0 then "🏁 <b>RACE TO WORK</b>\n" .. table.concat(lines, "\n") else ""
	end)

	Remotes.event("Announce").OnClientEvent:Connect(function(message)
		Hud.feed(message.text, FEED_COLORS[message.kind])
		if message.kind == "reflected" and message.targetId == player.UserId then
			Hud.banner("🪞 REFLECTED! It bounced back at you!", FEED_COLORS.reflected)
		end
	end)

	Remotes.event("Effect").OnClientEvent:Connect(function(kind, data)
		data = data or {}
		if kind == "Toast" then
			Hud.toast(data.text)
		elseif kind == "CommuteStarted" then
			Hud.banner("⏱️ CLOCKED IN! GO GO GO", C.Good, 1.8)
		elseif kind == "CommuteFinished" then
			Hud.banner(
				string.format(
					"%s %s  +%s%s",
					if data.onTime then "🏢 ON TIME!" else "😬 LATE!",
					formatElapsed(data.elapsed),
					formatCash(data.reward),
					if data.personalBest then "  🏆 NEW PB" else ""
				),
				if data.onTime then C.Cash else C.Warning,
				4
			)
		elseif kind == "RageReady" then
			Hud.banner(if isTouch then "🤬 RAGE READY! Tap RAGE" else "🤬 RAGE READY! Press " .. Config.Controls.Rage.Name, C.Rage, 2)
		elseif kind == "BrakeChecked" then
			Hud.toast("😤 BRAKE CHECKED!", C.Rage)
		elseif kind == "Sabotaged" then
			Hud.banner(string.format("%s %s got you with %s!", data.emoji or "💢", data.from or "Someone", data.item or "a sabotage"), C.Rage, 2.5)
			task.delay(2.6, function()
				Hud.toast("😈 Free revenge unlocked - hit the purple button!", Color3.fromRGB(220, 140, 255))
			end)
		end
	end)

	RunService.RenderStepped:Connect(updateClock)
end

return Hud
````

## src/client/Controllers/InputController.luau

````lua
--[[
	InputController: honk, rage and shop on keyboard, gamepad and the on-screen buttons.
	Key bindings live in Config.Controls.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local Input = {}

local controllers = nil
local lastHonk = 0

function Input.honk()
	if os.clock() - lastHonk < 0.22 then
		return
	end
	lastHonk = os.clock()
	Remotes.event("Honk"):FireServer()
end

function Input.rage()
	local state = controllers.HudController.state
	if state and state.rageReady then
		Remotes.event("ActivateRage"):FireServer()
	else
		controllers.HudController.toast("Rage isn't full yet 😤 Honk, yell, or sit in traffic")
	end
end

function Input.start(ctx)
	controllers = ctx
	local keys = Config.Controls
	UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed then
			return -- typing in chat, clicking a button, etc.
		end
		local key = input.KeyCode
		if key == keys.Honk or key == keys.GamepadHonk then
			Input.honk()
		elseif key == keys.Rage or key == keys.GamepadRage then
			Input.rage()
		elseif key == keys.Shop or key == keys.GamepadShop then
			controllers.ShopController.toggle()
		end
	end)
end

return Input
````

## src/client/Controllers/ShopController.luau

````lua
--[[
	ShopController: the Sabotage Shop. Pick a target, pick a weapon, then pay with cash (earned
	in game), a token (free), revenge (free) or Robux. The server re-checks everything.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Catalog = require(Shared:WaitForChild("SabotageCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors

local KIND_TITLES = {
	Sabotage = "😈 SABOTAGE",
	Boost = "🚀 BOOSTS",
	Defense = "🛡️ DEFENSE",
	Chaos = "🌪️ SERVER CHAOS",
}
local TARGET_TEXT = {
	Leader = "🏆 whoever is leading",
	Ahead = "⬆️ the driver ahead of you",
	Behind = "⬇️ the driver behind you",
}

local Shop = {}

local controllers = nil
local panel, title, targetRow, targetLabel = nil, nil, nil, nil
local rows = {} -- [itemId] = { item, row, cooldown, revenge, token, cash?, robux? }
local headers = {} -- [kind] = TextLabel
local targetButtons = {}
local target: any = "Leader" -- "Leader" | "Ahead" | "Behind" | a UserId
local mode = "normal" -- "normal" | "revenge"
local busy = false
local pricesLoaded = false

local function hud()
	return controllers.HudController
end

local function setTarget(value: any)
	target = value
	for key, button in targetButtons do
		local selected = key == value or (key == "Player" and typeof(value) == "number")
		button.BackgroundColor3 = if selected then Color3.fromRGB(200, 60, 60) else C.PanelLight
	end
	local text
	if typeof(value) == "number" then
		local other = Players:GetPlayerByUserId(value)
		text = if other then other.DisplayName else "(left the game)"
	else
		text = TARGET_TEXT[value] or "?"
	end
	targetLabel.Text = "Target: " .. text
end

local function cyclePlayer()
	local others = {}
	for _, other in Players:GetPlayers() do
		if other ~= player then
			table.insert(others, other)
		end
	end
	if #others == 0 then
		hud().toast("Nobody else is here yet - invite a friend to sabotage 😈")
		return
	end
	local index = 0
	for i, other in others do
		if other.UserId == target then
			index = i
		end
	end
	setTarget(others[index % #others + 1].UserId)
end

local function buy(item, payWith: string)
	if busy then
		return
	end
	busy = true
	local sendTarget = if item.target == "Player" and mode ~= "revenge" then target else nil
	local ok, result = pcall(function()
		return Remotes.func("BuyItem"):InvokeServer(item.id, sendTarget, payWith)
	end)
	busy = false
	if not ok or type(result) ~= "table" then
		hud().toast("Shop hiccup - try again", C.Warning)
		return
	end
	if result.message ~= "prompt" then
		hud().toast((if result.ok then "✅ " else "❌ ") .. tostring(result.message), if result.ok then C.Cash else C.Warning)
	end
	if result.ok and mode == "revenge" then
		Shop.close()
	end
end

local function makeRow(item, parent: Instance, order: number)
	local row = UI.new("Frame", { Name = item.id, Size = UDim2.new(1, -10, 0, 66), BackgroundColor3 = C.PanelLight, LayoutOrder = order, Parent = parent }, { UI.corner(10) })
	UI.label({ Text = item.emoji, Position = UDim2.fromOffset(6, 10), Size = UDim2.fromOffset(46, 46), Parent = row })
	UI.label({ Text = item.name, Position = UDim2.fromOffset(58, 6), Size = UDim2.new(1, -296, 0, 24), TextXAlignment = Enum.TextXAlignment.Left, Parent = row })
	UI.label({
		Text = item.description .. (if item.blockable then " 🛡️ Insurance can block & reflect this." else ""),
		Position = UDim2.fromOffset(58, 30),
		Size = UDim2.new(1, -296, 0, 32),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 12,
		TextWrapped = true,
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Parent = row,
	})
	local buttons = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -6, 0.5, 0), Size = UDim2.fromOffset(230, 44), BackgroundTransparency = 1, Parent = row }, {
		UI.new("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})

	local r = { item = item, row = row }
	r.cooldown = UI.label({ Text = "", Size = UDim2.fromOffset(40, 40), LayoutOrder = 0, TextColor3 = C.Warning, Visible = false, Parent = buttons })
	r.revenge = UI.button({ Text = "😈 FREE", Size = UDim2.fromOffset(92, 40), BackgroundColor3 = Color3.fromRGB(150, 30, 160), LayoutOrder = 1, Visible = false, Parent = buttons })
	r.token = UI.button({ Text = "🎟️", Size = UDim2.fromOffset(50, 40), BackgroundColor3 = Color3.fromRGB(70, 90, 160), LayoutOrder = 2, Visible = false, Parent = buttons })
	r.revenge.Activated:Connect(function()
		buy(item, "revenge")
	end)
	r.token.Activated:Connect(function()
		buy(item, "token")
	end)
	if item.cashPrice then
		r.cash = UI.button({ Text = "$" .. item.cashPrice, Size = UDim2.fromOffset(64, 40), BackgroundColor3 = Color3.fromRGB(40, 120, 60), LayoutOrder = 3, Parent = buttons })
		r.cash.Activated:Connect(function()
			buy(item, "cash")
		end)
	end
	if item.productId ~= 0 then
		r.robux = UI.button({ Text = "R$" .. item.robuxPrice, Size = UDim2.fromOffset(64, 40), BackgroundColor3 = C.Robux, LayoutOrder = 4, Parent = buttons })
		r.robux.Activated:Connect(function()
			buy(item, "robux")
		end)
	end
	rows[item.id] = r
end

local function build()
	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 10, Parent = player:WaitForChild("PlayerGui") })
	panel = UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.95, 0, 0.85, 0),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.04,
		Visible = false,
		Parent = gui,
	}, {
		UI.corner(16),
		UI.stroke(Color3.fromRGB(150, 70, 230), 3),
		UI.new("UISizeConstraint", { MaxSize = Vector2.new(600, 640) }),
	})
	title = UI.label({ Text = "💢 SABOTAGE SHOP", Position = UDim2.fromOffset(16, 8), Size = UDim2.new(1, -80, 0, 34), TextXAlignment = Enum.TextXAlignment.Left, Parent = panel })
	local close = UI.button({ Text = "✕", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 8), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = Color3.fromRGB(170, 40, 40), Parent = panel })
	close.Activated:Connect(function()
		Shop.close()
	end)

	-- Target picker.
	targetRow = UI.new("Frame", { Position = UDim2.fromOffset(12, 48), Size = UDim2.new(1, -24, 0, 62), BackgroundTransparency = 1, Parent = panel })
	targetLabel = UI.label({ Text = "", Size = UDim2.new(1, 0, 0, 20), TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, TextColor3 = C.Muted, Parent = targetRow })
	local buttonRow = UI.new("Frame", { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, Parent = targetRow }, {
		UI.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
	})
	for i, option in { { "Leader", "🏆 Leader" }, { "Ahead", "⬆️ Ahead" }, { "Behind", "⬇️ Behind" }, { "Player", "👤 Pick ▸" } } do
		local key, text = option[1], option[2]
		local button = UI.button({ Text = text, Size = UDim2.new(0.25, -5, 1, 0), LayoutOrder = i, Parent = buttonRow })
		targetButtons[key] = button
		button.Activated:Connect(function()
			if key == "Player" then
				cyclePlayer()
			else
				setTarget(key)
			end
		end)
	end

	-- Item list grouped by kind.
	local list = UI.new("ScrollingFrame", {
		Position = UDim2.fromOffset(10, 118),
		Size = UDim2.new(1, -20, 1, -128),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		Parent = panel,
	}, {
		UI.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6) }),
	})
	local order = 0
	for _, kind in Catalog.Kinds do
		order += 1
		headers[kind] = UI.label({ Text = KIND_TITLES[kind] or kind, Size = UDim2.new(1, -10, 0, 26), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Warning, LayoutOrder = order, Parent = list })
		for _, item in Catalog.Items do
			if item.kind == kind then
				order += 1
				makeRow(item, list, order)
			end
		end
	end
	setTarget("Leader")
end

local function refresh()
	local state = hud().state
	if not panel or not panel.Visible or not state then
		return
	end
	local revenge = state.revenge
	if mode == "revenge" and not revenge then
		mode = "normal" -- it expired while the shop was open
	end
	local revengeMode = mode == "revenge"
	title.Text = if revengeMode then string.format("😈 REVENGE on %s (%ds)", revenge.attackerName, revenge.seconds) else "💢 SABOTAGE SHOP"
	targetRow.Visible = not revengeMode
	for kind, header in headers do
		header.Visible = not revengeMode or kind == "Sabotage"
	end
	for id, r in rows do
		local item = r.item
		r.row.Visible = not revengeMode or item.revengeAllowed
		local cooldown = state.cooldowns and state.cooldowns[id]
		r.cooldown.Visible = cooldown ~= nil
		r.cooldown.Text = if cooldown then cooldown .. "s" else ""
		local tokens = (state.tokens and state.tokens[id]) or 0
		r.token.Visible = not revengeMode and tokens > 0
		r.token.Text = "🎟️" .. tokens
		r.revenge.Visible = revengeMode
		if r.cash then
			r.cash.Visible = not revengeMode
			r.cash.BackgroundColor3 = if state.cash >= item.cashPrice then Color3.fromRGB(40, 120, 60) else Color3.fromRGB(70, 70, 70)
		end
		if r.robux then
			r.robux.Visible = not revengeMode
		end
	end
end

-- Show the real (possibly regional) Robux price once the shop is first opened.
local function loadPrices()
	if pricesLoaded then
		return
	end
	pricesLoaded = true
	task.spawn(function()
		for _, r in rows do
			if r.robux then
				local ok, info = pcall(function()
					return MarketplaceService:GetProductInfo(r.item.productId, Enum.InfoType.Product)
				end)
				if ok and type(info) == "table" and info.PriceInRobux then
					r.robux.Text = "R$" .. info.PriceInRobux
				end
			end
		end
	end)
end

function Shop.open(newMode: string?)
	mode = newMode or "normal"
	local state = hud().state
	if mode == "revenge" and not (state and state.revenge) then
		mode = "normal"
	end
	panel.Visible = true
	loadPrices()
	refresh()
end

function Shop.close()
	panel.Visible = false
	mode = "normal"
end

function Shop.toggle()
	if panel.Visible then
		Shop.close()
	else
		Shop.open()
	end
end

function Shop.start(ctx)
	controllers = ctx
	build()
	Remotes.event("State").OnClientEvent:Connect(refresh)
	Players.PlayerRemoving:Connect(function(left)
		if left.UserId == target then
			setTarget("Leader")
		end
	end)
end

return Shop
````

## src/client/Controllers/TrafficVisualsController.luau

````lua
--[[
	TrafficVisualsController: animates NPC brake lights, blinkers and hazards on this client.
	The server only flips attributes (Braking / Blinker / Hazard); blinking happens locally,
	so it costs no network traffic.
]]

local CollectionService = game:GetService("CollectionService")

local TAG = "RoadRageNPC"
local BRAKE_ON, BRAKE_OFF = Color3.fromRGB(255, 35, 35), Color3.fromRGB(110, 15, 15)
local AMBER_ON, AMBER_OFF = Color3.fromRGB(255, 170, 0), Color3.fromRGB(120, 70, 0)

local Visuals = {}

local function setBrakeLights(model: Instance)
	local on = model:GetAttribute("Braking") == true
	for _, part in model:GetChildren() do
		if part.Name == "BrakeLight" and part:IsA("BasePart") then
			part.Color = if on then BRAKE_ON else BRAKE_OFF
			part.Material = if on then Enum.Material.Neon else Enum.Material.SmoothPlastic
		end
	end
end

local function watch(model: Instance)
	setBrakeLights(model)
	model:GetAttributeChangedSignal("Braking"):Connect(function()
		setBrakeLights(model)
	end)
end

function Visuals.start()
	for _, model in CollectionService:GetTagged(TAG) do
		watch(model)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(watch)

	task.spawn(function()
		local blinkOn = false
		while true do
			task.wait(0.35)
			blinkOn = not blinkOn
			for _, model in CollectionService:GetTagged(TAG) do
				local blinker = model:GetAttribute("Blinker") or 0
				local hazard = model:GetAttribute("Hazard") == true
				for _, part in model:GetChildren() do
					if part:IsA("BasePart") and (part.Name == "BlinkerL" or part.Name == "BlinkerR") then
						local active = hazard
							or (blinker == -1 and part.Name == "BlinkerL")
							or (blinker == 1 and part.Name == "BlinkerR")
						local lit = active and blinkOn
						local color = if lit then AMBER_ON else AMBER_OFF
						if part.Color ~= color then
							part.Color = color
							part.Material = if lit then Enum.Material.Neon else Enum.Material.SmoothPlastic
						end
					end
				end
			end
		end
	end)
end

return Visuals
````

## src/client/Controllers/UI.luau

````lua
--[[
	UI: tiny helpers so controllers can build interfaces in code (no hand-made ScreenGuis needed).

	UI.new("TextLabel", { Text = "hi", Parent = frame }, { UI.corner(8) })
	Parent is always applied last, after every other property and child.
]]

local UI = {}

UI.Colors = {
	Panel = Color3.fromRGB(20, 22, 28),
	PanelLight = Color3.fromRGB(42, 46, 56),
	Text = Color3.fromRGB(255, 255, 255),
	Muted = Color3.fromRGB(175, 180, 195),
	Rage = Color3.fromRGB(255, 60, 40),
	Cash = Color3.fromRGB(120, 230, 120),
	Robux = Color3.fromRGB(0, 160, 100),
	Warning = Color3.fromRGB(255, 205, 50),
	Good = Color3.fromRGB(80, 200, 255),
}
UI.Font = Enum.Font.FredokaOne
UI.BodyFont = Enum.Font.GothamBold

function UI.new(className: string, props: { [string]: any }?, children: { Instance }?): any
	local inst = Instance.new(className)
	local parent = nil
	for key, value in props or {} do
		if key == "Parent" then
			parent = value
		else
			inst[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

function UI.corner(radius: number?): UICorner
	return UI.new("UICorner", { CornerRadius = UDim.new(0, radius or 10) })
end

function UI.stroke(color: Color3?, thickness: number?): UIStroke
	return UI.new("UIStroke", {
		Color = color or Color3.new(0, 0, 0),
		Thickness = thickness or 2,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

function UI.label(props: { [string]: any }): TextLabel
	local merged = {
		BackgroundTransparency = 1,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
	}
	for key, value in props do
		merged[key] = value
	end
	return UI.new("TextLabel", merged)
end

function UI.button(props: { [string]: any }): TextButton
	local merged = {
		BackgroundColor3 = UI.Colors.PanelLight,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
		AutoButtonColor = true,
	}
	for key, value in props do
		merged[key] = value
	end
	return UI.new("TextButton", merged, { UI.corner(10) })
end

return UI
````

## src/client/Controllers/VoiceRageController.luau

````lua
--[[
	VoiceRageController: "yell to rage".

	Measures how loud YOU are yelling into your own mic (AudioAnalyzer.RmsLevel wired to your
	AudioDeviceInput) and sends only that 0..1 number to the server. No audio is recorded,
	stored or sent anywhere by this script.

	Requirements: VoiceChatService.UseAudioApi = Enabled, voice turned on in Game Settings, and a
	voice-eligible player (Roblox requires an age check, 13+). Everyone else builds rage by honking.

	Roblox only processes audio on clients (analyzers read 0 on the server), so this must stay a
	LocalScript-side controller. Verify RmsLevel on a real voice account before relying on it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VoiceChatService = game:GetService("VoiceChatService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local player = Players.LocalPlayer

local Voice = {}

local controllers = nil

local function findDeviceInput(timeout: number): Instance?
	local deadline = os.clock() + timeout
	repeat
		local device = player:FindFirstChildWhichIsA("AudioDeviceInput")
		if device then
			return device
		end
		task.wait(1)
	until os.clock() > deadline
	return nil
end

local function run()
	local okCheck, enabled = pcall(function()
		return VoiceChatService:IsVoiceEnabledForUserIdAsync(player.UserId)
	end)
	if not okCheck or not enabled then
		return -- no voice for this player: honking still fills the meter
	end
	local device = findDeviceInput(30)
	if not device then
		return
	end

	local analyzer = Instance.new("AudioAnalyzer")
	analyzer.Name = "RoadRageMicAnalyzer"
	analyzer.Parent = device
	local wire = Instance.new("Wire")
	wire.SourceInstance = device
	wire.TargetInstance = analyzer
	wire.Parent = analyzer

	local VoiceRage = Remotes.event("VoiceRage")
	local threshold, loud = Config.Rage.VoiceThreshold, Config.Rage.VoiceLoud
	local loudestSeen = 0
	local startedAt = os.clock()
	local reported = false

	while device.Parent do
		task.wait(0.25)
		local level = if device.Muted then 0 else analyzer.RmsLevel
		loudestSeen = math.max(loudestSeen, level)
		controllers.HudController.setMic(level / loud)
		local intensity = math.clamp((level - threshold) / (loud - threshold), 0, 1)
		if intensity > 0 then
			VoiceRage:FireServer(intensity)
		end
		if not reported and loudestSeen < 0.001 and os.clock() - startedAt > 120 then
			reported = true
			if Config.Debug then
				warn("[RoadRage] Mic level stayed at 0 for 2 minutes - mic rage may be unavailable on this device")
			end
		end
	end
end

function Voice.start(ctx)
	controllers = ctx
	task.spawn(run)
end

return Voice
````

## src/client/Main.client.luau

````lua
--[[
	Road Rage client entry point. Starts each controller in order.
	Every controller receives a table of all controllers so they can call each other
	(e.g. InputController -> ShopController.toggle()). start() must not yield for long.
]]

local Controllers = script.Parent:WaitForChild("Controllers")

local ORDER = {
	"HudController",
	"ShopController",
	"EffectsController",
	"InputController",
	"VoiceRageController",
	"TrafficVisualsController",
}

local loaded = {}
for _, name in ORDER do
	local ok, result = pcall(require, Controllers:WaitForChild(name))
	if ok then
		loaded[name] = result
	else
		warn("[RoadRage] Couldn't load " .. name .. ": " .. tostring(result))
	end
end

for _, name in ORDER do
	local controller = loaded[name]
	if controller and controller.start then
		local ok, err = pcall(controller.start, loaded)
		if not ok then
			warn("[RoadRage] " .. name .. ".start failed: " .. tostring(err))
		end
	end
end
````
