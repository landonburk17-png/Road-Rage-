--[[
	OilController: the 🛢️ Oil Slick on this device (server half: OilService; numbers in
	Config.Powers.Oil).

	The 🛢️ OIL button, one of the powers in the ⚡ power slot (PowerSlot, UI.Hud.power): it shows
	while the Oil Slick is the power you equipped in the ⚡ POWERS shop, and the O key works only then:
	  * Not owned: opens the ⚡ POWERS shop on the Oil Slick's card.
	  * Owned: drops a puddle behind your car straight away (no aiming: it always lands behind you).
	    The button counts the cooldown down. 👀 LOOK (LookController) swings the camera round to see
	    who slides into it.
	Everyone sees every puddle ("dropped"), the 🛢️ Oil Cannon's too (kind "cannon", OilCannonController
	draws the shot flying there): a glossy black pool with a rainbow sheen that spreads out,
	sits on the road for its lifetime and fades. A car wiping out on it ("slip") throws up a splash,
	screeches and trails tyre smoke for as long as it is out of control; one that hit the oil spot
	on (blow) catches fire halfway through, so everyone sees the bang coming.
	Nothing here decides a wipeout: the server places the puddle and throws the cars about.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels")) -- ⬆️ the cooldown grows below the top level
local Remotes = require(Shared:WaitForChild("Remotes"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot")) -- the one power slot on the HUD

local OC = Config.Powers.Oil
local player = Players.LocalPlayer
local C = UI.Colors
local L = UI.Hud

local Oil = {}

local controllers = {}
local remote: RemoteEvent
local action -- UI.actionButton
local readyAt = 0
local folder: Folder
local live = {} -- [id] = { model, untilTime, at }

local IDLE = UI.darken(C.Blue, 0.35)
local LOCKED = UI.darken(C.Steel, 0.2)
local FLAT = CFrame.Angles(0, 0, math.rad(90)) -- a cylinder lying flat on the road

local function owned(): boolean
	return player:GetAttribute("RoadRageOil") == true
end

local function refreshButton()
	if not action then
		return
	end
	local left = readyAt - os.clock()
	if not owned() then
		action.set("🛢️", "OIL", LOCKED)
	elseif left > 0 then
		action.set("🛢️", string.format("%ds", math.ceil(left)), UI.darken(IDLE, 0.3))
	else
		action.set("🛢️", "OIL", IDLE)
	end
end

local function press()
	if not owned() then
		local shop = controllers.ShopController
		if shop and shop.openPower then
			shop.openPower("Oil")
		end
		return
	end
	if readyAt > os.clock() then
		return
	end
	remote:FireServer("drop")
end

local function disc(model: Model, name: string, radius: number, color: Color3, lift: number, transparency: number, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = Enum.PartType.Cylinder
	part.Size = Vector3.new(0.1, radius * 2, radius * 2)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = material
	part.Color = color
	part.Reflectance = 0.25
	part.Transparency = transparency
	part:SetAttribute("Lift", lift)
	part.Parent = model
	return part
end

local function onDropped(data)
	if type(data.id) ~= "number" or typeof(data.at) ~= "Vector3" or type(data.untilTime) ~= "number" then
		return
	end
	local radius = if type(data.radius) == "number" then math.clamp(data.radius, 2, 30) else OC.Radius
	local model = Instance.new("Model")
	model.Name = "OilSlick"
	-- A dark pool, a few lobes so it isn't a perfect circle, and a faint rainbow sheen on top.
	local rng = Random.new(data.id)
	local parts = { disc(model, "Pool", radius, Color3.fromRGB(12, 12, 16), 0.06, 0.05, Enum.Material.Glass) }
	-- The slick edge (OC.SlickRadius): a thin, see-through film round the pool with a few
	-- splatters in it, so drivers can tell the slide-only part from the deadly black middle.
	local slick = if type(data.slick) == "number" then math.clamp(data.slick, radius, 40) else radius
	if slick > radius + 1 then
		table.insert(parts, disc(model, "Film", slick, Color3.fromRGB(30, 30, 38), 0.04, 0.55, Enum.Material.Glass))
		for i = 1, 6 do
			local angle = (i / 6) * math.pi * 2 + rng:NextNumber(-0.5, 0.5)
			local at = rng:NextNumber(radius + 1, slick - 2)
			local splat = disc(model, "Splat", rng:NextNumber(1.2, 2.6), Color3.fromRGB(14, 14, 18), 0.05, 0.15, Enum.Material.Glass)
			splat:SetAttribute("Offset", Vector3.new(math.cos(angle), 0, math.sin(angle)) * at)
			table.insert(parts, splat)
		end
	end
	for i = 1, 3 do
		local lobe = disc(model, "Lobe", radius * rng:NextNumber(0.35, 0.55), Color3.fromRGB(14, 14, 18), 0.065, 0.05, Enum.Material.Glass)
		local angle = (i / 3) * math.pi * 2 + rng:NextNumber(-0.4, 0.4)
		lobe:SetAttribute("Offset", Vector3.new(math.cos(angle), 0, math.sin(angle)) * radius * 0.75)
		table.insert(parts, lobe)
	end
	local sheen = disc(model, "Sheen", radius * 0.45, Color3.fromRGB(120, 90, 255), 0.08, 0.72, Enum.Material.Neon)
	sheen:SetAttribute("Offset", Vector3.new(radius * 0.2, 0, -radius * 0.15))
	table.insert(parts, sheen)
	local sheen2 = disc(model, "Sheen", radius * 0.3, Color3.fromRGB(80, 230, 200), 0.085, 0.75, Enum.Material.Neon)
	sheen2:SetAttribute("Offset", Vector3.new(-radius * 0.25, 0, radius * 0.2))
	table.insert(parts, sheen2)
	for _, part in parts do
		local offset = part:GetAttribute("Offset") or Vector3.zero
		part.CFrame = CFrame.new(data.at + offset + Vector3.new(0, part:GetAttribute("Lift"), 0)) * FLAT
		-- Spreads out from a splash.
		local full = part.Size
		part.Size = Vector3.new(full.X, full.Y * 0.2, full.Z * 0.2)
		TweenService:Create(part, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Size = full }):Play()
	end
	model.Parent = folder
	live[data.id] = { model = model, untilTime = data.untilTime, at = data.at }
	Sfx.play("OilDrop", parts[1], { pitch = 0.7 })
	-- (An 🛢️ Oil Cannon shot lands as a puddle too, kind "cannon": OilCannonController counts that one.)
	if data.owner == player.UserId and data.kind ~= "cannon" then
		readyAt = os.clock() + ItemLevels.cooldown(player, "Oil", OC.Cooldown)
		refreshButton()
	end
end

local function splash(at: Vector3)
	for _ = 1, 5 do
		local drop = Instance.new("Part")
		drop.Name = "OilDrop"
		drop.Shape = Enum.PartType.Ball
		drop.Size = Vector3.new(0.8, 0.8, 0.8)
		drop.Anchored = true
		drop.CanCollide = false
		drop.CanQuery = false
		drop.CanTouch = false
		drop.CastShadow = false
		drop.Material = Enum.Material.Glass
		drop.Color = Color3.fromRGB(14, 14, 18)
		drop.CFrame = CFrame.new(at + Vector3.new(0, 1, 0))
		drop.Parent = folder
		local out = Vector3.new(math.random() - 0.5, 0, math.random() - 0.5)
		out = if out.Magnitude > 0.01 then out.Unit else Vector3.xAxis
		TweenService:Create(drop, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ CFrame = CFrame.new(at + out * math.random(4, 8) + Vector3.new(0, 0.3, 0)), Transparency = 1 }):Play()
		Debris:AddItem(drop, 0.55)
	end
end

-- 🌀 A car out of control: tyre smoke for `time` seconds, a screech, and flames for the second half
-- if it is going to blow up. Looks only, on this device. `car` is nil when it isn't streamed in here.
local function wipeoutFx(car: Instance?, time: number, blow: boolean)
	if typeof(car) ~= "Instance" or not car:IsA("Model") then
		return
	end
	local root = car.PrimaryPart or car:FindFirstChildWhichIsA("BasePart", true)
	if not root then
		return
	end
	time = math.clamp(time, 0.3, 8)
	local smoke = Instance.new("Smoke")
	smoke.Name = "OilSmoke"
	smoke.Color = Color3.fromRGB(215, 215, 220)
	smoke.Opacity = 0.35
	smoke.Size = 4
	smoke.RiseVelocity = 3
	smoke.Parent = root
	task.delay(time, function()
		smoke.Enabled = false -- what is in the air drifts off
	end)
	Debris:AddItem(smoke, time + 3)
	if blow then
		task.delay(time * 0.5, function()
			if not root.Parent then
				return
			end
			local fire = Instance.new("Fire")
			fire.Name = "OilFire"
			fire.Heat = 12
			fire.Size = 7
			fire.Parent = root
			smoke.Color = Color3.fromRGB(40, 40, 44)
			smoke.Opacity = 0.6
			Debris:AddItem(fire, time * 0.5 + 0.2)
		end)
	end
	-- Your own wipeout already screeches (SoundController plays the "Spinout" effect).
	if car:GetAttribute("DriverId") ~= player.UserId then
		Sfx.play("Spinout", root, { range = 140, pitch = 0.9 + math.random() * 0.25 })
	end
end

local function fade(id: number)
	local puddle = live[id]
	if not puddle then
		return
	end
	live[id] = nil
	for _, part in puddle.model:GetChildren() do
		if part:IsA("BasePart") then
			TweenService:Create(part, TweenInfo.new(0.8), { Transparency = 1 }):Play()
		end
	end
	Debris:AddItem(puddle.model, 0.9)
end

function Oil.start(ctx)
	controllers = ctx or {}
	if not OC.Enabled then
		return
	end
	remote = Remotes.event("Oil")
	folder = Instance.new("Folder")
	folder.Name = "RoadRageOil"
	folder.Parent = workspace
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageOil",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		icon = "🛢️",
		caption = "OIL",
		key = OC.Key.Name,
		color = LOCKED,
		size = L.power.size,
		anchor = L.power.anchor,
		position = L.power.position,
		parent = root,
	})
	action.button.Activated:Connect(press)
	refreshButton()
	PowerSlot.start(ctx)
	PowerSlot.register("Oil", 3, action.button, owned)
	player:GetAttributeChangedSignal("RoadRageOil"):Connect(function()
		PowerSlot.refresh()
		refreshButton()
	end)

	remote.OnClientEvent:Connect(function(kind, data)
		if type(data) ~= "table" then
			return
		end
		if kind == "dropped" then
			onDropped(data)
		elseif kind == "slip" and typeof(data.at) == "Vector3" then
			splash(data.at)
			wipeoutFx(data.car, if typeof(data.time) == "number" then data.time else 1.5, data.blow == true)
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		-- The lobby hides this layer: no oil there.
		if input.KeyCode == OC.Key and not processed and gui.Enabled and PowerSlot.active("Oil") then
			press()
		end
	end)

	local lastTick = 0
	RunService.Heartbeat:Connect(function()
		if os.clock() - lastTick < 0.2 then
			return
		end
		lastTick = os.clock()
		local now = workspace:GetServerTimeNow()
		for id, puddle in live do
			if now >= puddle.untilTime then
				fade(id)
			end
		end
		refreshButton()
	end)
end

return Oil
