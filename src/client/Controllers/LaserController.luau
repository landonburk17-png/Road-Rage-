--[[
	LaserController: the 🔫 Laser Blaster on this device (server half: LaserService; numbers in
	Config.Powers.Laser).

	The 🔫 LASER button is one of the powers in the ⚡ power slot (PowerSlot, UI.Hud.power: above AWAY
	on computers, left of HONK on phones): it shows while the Laser is the power you equipped in the
	⚡ POWERS shop (the server's choice, PowerLoadout), and the L key works only then. Leaving the
	slot or arming the 💣 Bomb disarms it (both use the click).
	  * Not owned: it opens a small card saying where to get it (the ⚡ POWERS shop, crates, trades)
	    with a button that opens the shop (ShopController's RoadRageOpenShop).
	  * 😈 Revenge: someone blasted you, so you get one free shot back at them (owner or not) until
	    RoadRageLaserRevengeUntil: the button says REVENGE and only their car can be hit.
	  * Owned: it arms and disarms the blaster (also the L key). While armed, the car under the cursor
	    gets a red outline (grey when it is out of range), and a click fires at it. On phones and
	    tablets a tap on a car fires at it. When the ray misses (a thin part, a car's see-through
	    bits), the car drawn nearest the cursor within a few pixels counts, so aiming feels fair.
	  * After a shot the button counts the cooldown down.
	Everyone sees every shot's beam ("shot" from the server); the blast itself is the server's
	(TrafficService.blowUp for NPCs, the host's explosion for players). Nothing here decides a hit:
	the server re-checks ownership, range, line of sight, cooldown and the anti-grief rules.
]]

local Debris = game:GetService("Debris")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels")) -- ⬆️ the cooldown grows below the top level
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot")) -- the one power slot on the HUD

local LC = Config.Powers.Laser
local player = Players.LocalPlayer
local C = UI.Colors
local isTouch = UI.isTouch
local L = UI.Hud

local Laser = {}

local controllers = {}
local remote: RemoteEvent
local gui: ScreenGui
local action -- UI.actionButton
local offer: Frame
local armed = false
local readyAt = 0
local hovered: Model? = nil
local highlight: Highlight? = nil
local trafficFolder: Instance? = nil

local IDLE = UI.darken(C.Rage, 0.35)
local ARMED = C.Rage
local LOCKED = UI.darken(C.Steel, 0.2)
local PICK_PIXELS = if isTouch then 70 else 45 -- the nearest-car fallback, in screen pixels

local function owned(): boolean
	return player:GetAttribute("RoadRageLaser") == true
end

-- The UserId you may shoot back at for free, while the window lasts.
local function revengeTarget(): number?
	local id = player:GetAttribute("RoadRageLaserRevenge")
	local untilTime = player:GetAttribute("RoadRageLaserRevengeUntil")
	if typeof(id) == "number" and typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow() then
		return id
	end
	return nil
end

-- Owns it AND has it equipped (PowerLoadout): may shoot any car. An owner with another power
-- equipped only gets the 😈 free shot back, like a player who doesn't own one.
local function ready(): boolean
	return owned() and PowerSlot.equipped() == "Laser"
end

local function canShoot(): boolean
	return ready() or revengeTarget() ~= nil
end

local function myCar(): Model?
	local rageCars = workspace:FindFirstChild("RageCars")
	if not rageCars then
		return nil
	end
	for _, car in rageCars:GetChildren() do
		if car:IsA("Model") and car:GetAttribute("DriverId") == player.UserId then
			return car
		end
	end
	return nil
end

local function traffic(): Instance?
	if not (trafficFolder and trafficFolder.Parent) then
		local root = workspace:FindFirstChild(Config.Map.RootFolderName)
		trafficFolder = root and root:FindFirstChild("TrafficCars")
	end
	return trafficFolder
end

-- The car model (an NPC in TrafficCars or a player's car in RageCars) that `part` belongs to.
local function carOf(part: Instance, rageCars: Instance?, npcs: Instance?): Model?
	local node: Instance? = part
	while node and node ~= workspace do
		local parent = node.Parent
		if parent ~= nil and (parent == rageCars or parent == npcs) and node:IsA("Model") then
			return node
		end
		node = parent
	end
	return nil
end

local function centre(model: Model): Vector3
	local root = model.PrimaryPart
	return if root then root.Position else model:GetPivot().Position
end

-- The car under a screen point (viewport pixels), never your own.
local function carAt(point: Vector2): Model?
	local camera = workspace.CurrentCamera
	if not camera then
		return nil
	end
	local rageCars = workspace:FindFirstChild("RageCars")
	local npcs = traffic()
	local own = myCar()
	local include = {}
	if rageCars then
		table.insert(include, rageCars)
	end
	if npcs then
		table.insert(include, npcs)
	end
	if #include == 0 then
		return nil
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = include
	local ray = camera:ViewportPointToRay(point.X, point.Y)
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
	if hit then
		local car = carOf(hit.Instance, rageCars, npcs)
		if car and car ~= own then
			return car
		end
	end
	-- Missed: the car drawn closest to the point, within PICK_PIXELS (only cars you could hit).
	local best, bestDistance = nil, PICK_PIXELS
	local from = if own then centre(own) else camera.CFrame.Position
	local reach = LC.Range * 1.2
	for _, folder in include do
		for _, car in folder:GetChildren() do
			if car:IsA("Model") and car ~= own and (centre(car) - from).Magnitude <= reach then
				local screen, visible = camera:WorldToViewportPoint(centre(car))
				if visible then
					local distance = (Vector2.new(screen.X, screen.Y) - point).Magnitude
					if distance < bestDistance then
						best, bestDistance = car, distance
					end
				end
			end
		end
	end
	return best
end

local function inRange(car: Model): boolean
	local own = myCar()
	return own ~= nil and (centre(car) - centre(own)).Magnitude <= LC.Range
end

-- The outline lives on the target itself, as a local instance (never replicated).
local function setHovered(car: Model?)
	if car and not car:IsDescendantOf(workspace) then
		car = nil -- blown up and gone
	end
	if car ~= hovered or (car and not (highlight and highlight.Parent == car)) then
		hovered = car
		if highlight then
			highlight:Destroy()
			highlight = nil
		end
		if car then
			local h = Instance.new("Highlight")
			h.Name = "RoadRageLaserAim"
			h.FillTransparency = 0.75
			h.OutlineTransparency = 0
			h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			h.Parent = car
			highlight = h
		end
	end
	if highlight and car then
		local color = if inRange(car) then LC.HighlightColor else C.Muted
		highlight.OutlineColor = color
		highlight.FillColor = color
	end
end

local function refreshButton()
	if not action then
		return
	end
	local left = readyAt - os.clock()
	local payback = revengeTarget()
	if payback and (not ready() or left > 0) then
		action.set(if armed then "🎯" else "😈", "REVENGE", if armed then ARMED else C.Revenge)
	elseif not ready() then
		action.set("🔫", "LASER", LOCKED)
	elseif left > 0 then
		action.set("🔫", string.format("%ds", math.ceil(left)), UI.darken(IDLE, 0.3))
	elseif armed then
		action.set("🎯", "AIMING", ARMED)
	else
		action.set("🔫", "LASER", IDLE)
	end
end

local function setArmed(on: boolean)
	armed = on and canShoot()
	if armed then
		local bomb = controllers.BombController
		if bomb and bomb.disarm then
			bomb.disarm() -- one click, one power
		end
	else
		setHovered(nil)
	end
	refreshButton()
end

function Laser.disarm()
	if armed then
		setArmed(false)
	end
end

local function fireAt(car: Model?)
	if not car or not armed then
		return
	end
	local payback = revengeTarget()
	local usingRevenge = payback ~= nil and (not ready() or readyAt > os.clock())
	if not usingRevenge and readyAt > os.clock() then
		return
	end
	if usingRevenge and car:GetAttribute("DriverId") ~= payback then
		return -- the free shot is only for whoever blasted you
	end
	if not inRange(car) then
		return -- grey outline already says so
	end
	remote:FireServer("fire", car)
end

local function toggle()
	if not canShoot() then
		offer.Visible = not offer.Visible
		if offer.Visible then
			UI.pop(offer)
		end
		return
	end
	offer.Visible = false
	setArmed(not armed)
end

-- Everyone's beam: a quick neon bolt from the shooter's car to the target.
local function beam(from: Vector3, to: Vector3)
	local length = (to - from).Magnitude
	if length < 1 or length > LC.Range * 1.5 then
		return
	end
	local bolt = Instance.new("Part")
	bolt.Name = "LaserBolt"
	bolt.Anchored = true
	bolt.CanCollide = false
	bolt.CanQuery = false
	bolt.CanTouch = false
	bolt.CastShadow = false
	bolt.Material = Enum.Material.Neon
	bolt.Color = LC.HighlightColor
	bolt.Size = Vector3.new(0.6, 0.6, length)
	bolt.CFrame = CFrame.lookAt(from, to) * CFrame.new(0, 0, -length / 2)
	bolt.Parent = workspace
	local flash = bolt:Clone()
	flash.Name = "LaserFlash"
	flash.Shape = Enum.PartType.Ball
	flash.Size = Vector3.new(3, 3, 3)
	flash.CFrame = CFrame.new(to)
	flash.Color = Color3.fromRGB(255, 220, 120)
	flash.Parent = workspace
	TweenService:Create(bolt, TweenInfo.new(0.3), { Transparency = 1, Size = Vector3.new(0.1, 0.1, length) }):Play()
	TweenService:Create(flash, TweenInfo.new(0.35), { Transparency = 1, Size = Vector3.new(14, 14, 14) }):Play()
	Debris:AddItem(bolt, 0.4)
	Debris:AddItem(flash, 0.45)
end

local function buildOffer(root: GuiObject)
	local width, height = if isTouch then 250 else 300, if isTouch then 150 else 170
	offer = UI.glass({
		Name = "LaserOffer",
		-- Phones: above the button. Computers: to its left (the 👥 button is above it there).
		AnchorPoint = if isTouch then Vector2.new(1, 1) else Vector2.new(1, 0.5),
		Position = if isTouch
			then UDim2.new(L.laser.position.X.Scale, L.laser.position.X.Offset + L.laser.size / 2, L.laser.position.Y.Scale, L.laser.position.Y.Offset - L.laser.size / 2 - 10)
			else UDim2.new(L.laser.position.X.Scale, L.laser.position.X.Offset - L.laser.size / 2 - 12, L.laser.position.Y.Scale, L.laser.position.Y.Offset),
		Size = UDim2.fromOffset(width, height),
		Visible = false,
		Parent = root,
	}, C.Rage)
	UI.padding(12).Parent = offer
	UI.label({ Text = "🔫 LASER BLASTER", Size = UDim2.new(1, -30, 0, 26), TextXAlignment = Enum.TextXAlignment.Left, Font = UI.DisplayFont, Parent = offer })
	UI.label({
		Text = "Blow up any car in range, NPC or player. No ammo, just a cooldown. Buy it in the 🎒 ITEMS menu, win it from crates as a Legendary, or trade for it.",
		Position = UDim2.fromOffset(0, 30),
		Size = UDim2.new(1, 0, 0, if isTouch then 44 else 54),
		TextScaled = false,
		TextSize = if isTouch then 13 else 15,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		Parent = offer,
	})
	local close = UI.button({ Text = "X", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = C.PanelLight, Parent = offer })
	close.Activated:Connect(function()
		offer.Visible = false
	end)
	local open = UI.button({ Text = "🎒 OPEN ITEMS", AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, 36), BackgroundColor3 = C.Blue, Parent = offer })
	open.Activated:Connect(function()
		offer.Visible = false
		-- The POWERS shop sells it (ShopController); the GARAGE book as a fallback.
		local event = player:FindFirstChild("RoadRageOpenShop") or player:FindFirstChild("RoadRageOpenGarage")
		if event and event:IsA("BindableEvent") then
			event:Fire()
		end
	end)
end

function Laser.start(ctx)
	controllers = ctx or {}
	if not LC.Enabled then
		return
	end
	remote = Remotes.event("Laser")
	gui = UI.new("ScreenGui", {
		Name = "RoadRageLaser",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		icon = "🔫",
		caption = "LASER",
		key = LC.Key.Name,
		color = LOCKED,
		size = L.power.size,
		anchor = L.power.anchor,
		position = L.power.position,
		parent = root,
	})
	action.button.Activated:Connect(toggle)
	buildOffer(root)
	refreshButton()
	PowerSlot.start(ctx)
	-- 😈 A free shot back shows the LASER button until it is used or runs out, whatever is equipped
	-- except the 🛡️ Force Field: passive mode keeps FIELD on screen (the L key still takes the shot).
	-- PowerSlot polls this, since the window just running out changes no attribute.
	PowerSlot.register("Laser", 1, action.button, owned, function()
		return revengeTarget() ~= nil and PowerSlot.equipped() ~= "Shield"
	end)
	PowerSlot.onChange(function(name)
		if name ~= "Laser" then
			Laser.disarm()
		end
	end)

	local function access()
		if canShoot() then
			offer.Visible = false
		else
			setArmed(false)
		end
		PowerSlot.refresh()
		refreshButton()
	end
	player:GetAttributeChangedSignal("RoadRageLaser"):Connect(access)
	player:GetAttributeChangedSignal("RoadRageLaserRevenge"):Connect(access)

	remote.OnClientEvent:Connect(function(kind, data)
		if kind == "shot" and type(data) == "table" and typeof(data.from) == "Vector3" and typeof(data.to) == "Vector3" then
			beam(data.from, data.to)
			if data.shooter == player.UserId then
				readyAt = os.clock() + ItemLevels.cooldown(player, "Laser", LC.Cooldown)
				setHovered(nil)
				refreshButton()
			end
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if input.KeyCode == LC.Key and not processed then
			-- Only the power in the slot answers its key (and a 😈 free shot back, whatever is equipped).
			if PowerSlot.active("Laser") or revengeTarget() ~= nil then
				toggle()
			end
			return
		end
		if processed or not armed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			fireAt(hovered)
		elseif input.UserInputType == Enum.UserInputType.Touch then
			-- Phones: tap a car to shoot it (it lights up for a moment so you see what you hit).
			local car = carAt(Vector2.new(input.Position.X, input.Position.Y) + GuiService:GetGuiInset())
			setHovered(car)
			fireAt(car)
			task.delay(0.4, function()
				if hovered == car then
					setHovered(nil)
				end
			end)
		end
	end)

	local lastButton = 0
	RunService.RenderStepped:Connect(function()
		-- The lobby hides this layer: nothing to aim at there.
		if armed and not gui.Enabled then
			setArmed(false)
		end
		if armed and not isTouch then
			setHovered(carAt(UserInputService:GetMouseLocation()))
		elseif hovered and highlight then
			setHovered(hovered) -- keeps the colour right for the phone's brief tap outline
		end
		if os.clock() - lastButton > 0.2 then
			lastButton = os.clock()
			if armed and not canShoot() then
				setArmed(false) -- the revenge window ran out
			end
			refreshButton()
		end
	end)
end

return Laser
