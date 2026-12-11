--[[
	BombController: the 💣 Bomb on this device (server half: BombService; numbers in
	Config.Powers.Bomb).

	The 💣 BOMB button, one of the powers in the ⚡ power slot (PowerSlot, UI.Hud.power): it shows
	while the Bomb is the power you equipped in the ⚡ POWERS shop, and the X key arms it only then:
	  * Not owned: opens the ⚡ POWERS shop (ShopController's RoadRageOpenShop), which sells it.
	  * Owned: arms the throw. A red ring the size of the blast follows the cursor on the ground (grey
	    when it is out of range); a click throws the bomb there. On phones a tap on the road throws it.
	    Arming the bomb puts the 🔫 Laser away and the other way round (both use the click).
	  * After a throw the button counts the cooldown down.
	Everyone sees every bomb ("thrown"): it arcs from the thrower's car, lands, and ticks and flashes
	red faster and faster with its blast ring pulsing on the road, so the drivers inside it can see
	it coming. At "boom" (or a moment after its time, if that never arrives) it goes off in a big
	local cartoon blast. Nothing here decides a hit: the server checks the throw and does the damage.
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
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot")) -- the one power slot on the HUD

local BC = Config.Powers.Bomb
local player = Players.LocalPlayer
local C = UI.Colors
local isTouch = UI.isTouch
local L = UI.Hud

local Bomb = {}

local controllers = {}
local remote: RemoteEvent
local gui: ScreenGui
local action -- UI.actionButton
local armed = false
local readyAt = 0
local aimRing: BasePart? = nil
local aimSpot: Vector3? = nil
local folder: Folder -- this device's bombs and rings (never replicated)
local live = {} -- [id] = { model, body, ring, light, from, to, throwAt, landAt, boomAt, nextTick }

local IDLE = UI.darken(C.Rage, 0.35)
local ARMED = C.Rage
local LOCKED = UI.darken(C.Steel, 0.2)
local SCALE = 0.75 -- the bomb on the road: a ball about 3.5 studs across
local BOTTOM = 0.7 * SCALE -- how far its build origin sits above the bottom of the ball

local function owned(): boolean
	return player:GetAttribute("RoadRageBomb") == true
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

local function carCentre(model: Model): Vector3
	local root = model.PrimaryPart
	return if root then root.Position else model:GetPivot().Position
end

local function ringPart(name: string, radius: number, color: Color3): Part
	local ring = Instance.new("Part")
	ring.Name = name
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = Vector3.new(0.2, radius * 2, radius * 2)
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.CastShadow = false
	ring.Material = Enum.Material.Neon
	ring.Color = color
	ring.Transparency = 0.7
	ring.Parent = folder
	return ring
end

local FLAT = CFrame.Angles(0, 0, math.rad(90)) -- a cylinder lying flat on the road

-- The ground under a screen point (viewport pixels): through cars to the road under them.
local function groundAt(point: Vector2): Vector3?
	local camera = workspace.CurrentCamera
	if not camera then
		return nil
	end
	local skip: { Instance } = { folder }
	for _, other in Players:GetPlayers() do
		if other.Character then
			table.insert(skip, other.Character)
		end
	end
	local own = myCar()
	if own then
		table.insert(skip, own)
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = skip
	local ray = camera:ViewportPointToRay(point.X, point.Y)
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 1000, params)
	if not hit then
		return nil
	end
	-- Hovering a car: the road under it (the server does the same).
	local rageCars = workspace:FindFirstChild("RageCars")
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local npcs = root and root:FindFirstChild("TrafficCars")
	if rageCars then
		params:AddToFilter(rageCars)
	end
	if npcs then
		params:AddToFilter(npcs)
	end
	local down = workspace:Raycast(hit.Position + Vector3.new(0, 12, 0), Vector3.new(0, -60, 0), params)
	return if down then down.Position else hit.Position
end

local function inRange(spot: Vector3): boolean
	local own = myCar()
	if not own then
		return false
	end
	local from = carCentre(own)
	return Vector3.new(spot.X - from.X, 0, spot.Z - from.Z).Magnitude <= BC.Range
end

local function setAim(spot: Vector3?)
	aimSpot = spot
	if not spot then
		if aimRing then
			aimRing:Destroy()
			aimRing = nil
		end
		return
	end
	if not aimRing then
		aimRing = ringPart("BombAim", BC.Radius, BC.RingColor)
		-- Neon draws as a solid red disc however transparent it is set, and hid the road and the cars
		-- you were aiming at. Plain plastic really is see-through.
		aimRing.Material = Enum.Material.SmoothPlastic
		aimRing.Transparency = 0.55
	end
	local ring = aimRing :: BasePart
	ring.CFrame = CFrame.new(spot + Vector3.new(0, 0.15, 0)) * FLAT
	ring.Color = if inRange(spot) then BC.RingColor else C.Muted
end

local function refreshButton()
	if not action then
		return
	end
	local left = readyAt - os.clock()
	if not owned() then
		action.set("💣", "BOMB", LOCKED)
	elseif left > 0 then
		action.set("💣", string.format("%ds", math.ceil(left)), UI.darken(IDLE, 0.3))
	elseif armed then
		action.set("🎯", "THROW", ARMED)
	else
		action.set("💣", "BOMB", IDLE)
	end
end

local function setArmed(on: boolean)
	armed = on and owned() and readyAt <= os.clock()
	if armed then
		local laser = controllers.LaserController
		if laser and laser.disarm then
			laser.disarm() -- one click, one power
		end
	else
		setAim(nil)
	end
	refreshButton()
end

function Bomb.disarm()
	if armed then
		setArmed(false)
	end
end

local function throwAt(spot: Vector3?)
	if not spot or not armed or readyAt > os.clock() or not inRange(spot) then
		return
	end
	remote:FireServer("throw", spot)
	setArmed(false)
end

local function toggle()
	if not owned() then
		local shop = controllers.ShopController
		if shop and shop.openPower then
			shop.openPower("Bomb") -- the POWERS shop, on the Bomb's card
		else
			local event = player:FindFirstChild("RoadRageOpenShop") or player:FindFirstChild("RoadRageOpenGarage")
			if event and event:IsA("BindableEvent") then
				event:Fire()
			end
		end
		return
	end
	setArmed(not armed)
end

-- A bomb everyone sees ---------------------------------------------------------------------------

local function removeBomb(id: number)
	local bomb = live[id]
	if not bomb then
		return
	end
	live[id] = nil
	bomb.model:Destroy()
	bomb.ring:Destroy()
end

local function blast(at: Vector3, radius: number)
	local boom = Instance.new("Explosion")
	boom.Position = at + Vector3.new(0, 2, 0)
	boom.BlastRadius = radius
	boom.BlastPressure = 0 -- looks only: the server already did the damage
	boom.DestroyJointRadiusPercent = 0
	boom.ExplosionType = Enum.ExplosionType.NoCraters
	boom.Parent = workspace
	local flash = Instance.new("Part")
	flash.Name = "BombFlash"
	flash.Shape = Enum.PartType.Ball
	flash.Anchored = true
	flash.CanCollide = false
	flash.CanQuery = false
	flash.CanTouch = false
	flash.CastShadow = false
	flash.Material = Enum.Material.Neon
	flash.Color = Color3.fromRGB(255, 190, 80)
	flash.Size = Vector3.new(4, 4, 4)
	flash.CFrame = CFrame.new(at + Vector3.new(0, 2, 0))
	flash.Parent = folder
	TweenService:Create(flash, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Size = Vector3.one * radius * 2.2, Transparency = 1 }):Play()
	Debris:AddItem(flash, 0.6)
end

local function onThrown(data)
	if typeof(data.from) ~= "Vector3" or typeof(data.to) ~= "Vector3" or type(data.id) ~= "number" then
		return
	end
	if type(data.landAt) ~= "number" or type(data.boomAt) ~= "number" then
		return
	end
	if (data.to - data.from).Magnitude > BC.Range * 2 then
		return
	end
	local spec = CarCatalog.byId.Bomb
	if not spec then
		return
	end
	local model = Instance.new("Model")
	model.Name = "Bomb"
	CarBody.build(model, spec, nil, { scale = SCALE })
	model.WorldPivot = CFrame.identity -- the build origin, whatever pivot Roblox picked for the parts
	model.Parent = folder
	local body = model:FindFirstChild("Body") :: BasePart?
	local light = Instance.new("PointLight")
	light.Color = BC.RingColor
	light.Range = 18
	light.Brightness = 0
	light.Parent = body
	local radius = if type(data.radius) == "number" then math.clamp(data.radius, 4, 80) else BC.Radius
	local ring = ringPart("BombRing", radius, BC.RingColor)
	ring.CFrame = CFrame.new(data.to + Vector3.new(0, 0.12, 0)) * FLAT
	ring.Transparency = 1
	live[data.id] = {
		model = model,
		body = body,
		ring = ring,
		light = light,
		radius = radius,
		from = data.from,
		to = data.to,
		throwAt = data.landAt - (BC.FlightTime or 0.6),
		landAt = data.landAt,
		boomAt = data.boomAt,
		nextTick = 0,
	}
	if data.thrower == player.UserId then
		readyAt = os.clock() + ItemLevels.cooldown(player, "Bomb", BC.Cooldown)
		refreshButton()
	end
end

local function step()
	local now = workspace:GetServerTimeNow()
	for id, bomb in live do
		if now > bomb.boomAt + 1.5 then
			-- The "boom" never came (a late packet): go off anyway, on time as far as anyone can tell.
			blast(bomb.to, bomb.radius)
			removeBomb(id)
		elseif now < bomb.landAt then
			-- In the air: a lob from the car to the spot, spinning.
			local t = math.clamp((now - bomb.throwAt) / math.max(0.05, bomb.landAt - bomb.throwAt), 0, 1)
			local lift = 4 * 18 * t * (1 - t)
			local at = bomb.from:Lerp(bomb.to + Vector3.new(0, BOTTOM, 0), t) + Vector3.new(0, lift, 0)
			bomb.model:PivotTo(CFrame.new(at) * CFrame.Angles(t * 9, t * 5, 0))
		else
			-- Landed: ticking and flashing red, faster as the end comes, the ring pulsing on the road.
			bomb.model:PivotTo(CFrame.new(bomb.to + Vector3.new(0, BOTTOM, 0)))
			local left = math.max(0, bomb.boomAt - now)
			local fuse = math.max(0.5, bomb.boomAt - bomb.landAt)
			local period = 0.12 + 0.55 * (left / fuse)
			local phase = (now % period) / period
			local lit = phase < 0.45
			if bomb.body then
				bomb.body.Color = if lit then BC.RingColor else Color3.fromRGB(34, 34, 42)
				bomb.body.Material = if lit then Enum.Material.Neon else Enum.Material.SmoothPlastic
			end
			bomb.light.Brightness = if lit then 3 else 0
			bomb.ring.Transparency = if lit then 0.45 else 0.75
			if now >= bomb.nextTick then
				bomb.nextTick = now + period
				if bomb.body then
					Sfx.play("BombTick", bomb.body, { pitch = 1.5 + 0.6 * (1 - left / fuse) })
				end
			end
		end
	end
end

function Bomb.start(ctx)
	controllers = ctx or {}
	if not BC.Enabled then
		return
	end
	remote = Remotes.event("Bomb")
	folder = Instance.new("Folder")
	folder.Name = "RoadRageBombs"
	folder.Parent = workspace
	gui = UI.new("ScreenGui", {
		Name = "RoadRageBomb",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		icon = "💣",
		caption = "BOMB",
		key = BC.Key.Name,
		color = LOCKED,
		size = L.power.size,
		anchor = L.power.anchor,
		position = L.power.position,
		parent = root,
	})
	action.button.Activated:Connect(toggle)
	refreshButton()
	PowerSlot.start(ctx)
	PowerSlot.register("Bomb", 2, action.button, owned)
	PowerSlot.onChange(function(name)
		if name ~= "Bomb" then
			Bomb.disarm()
		end
	end)
	player:GetAttributeChangedSignal("RoadRageBomb"):Connect(function()
		if not owned() then
			setArmed(false)
		end
		PowerSlot.refresh()
		refreshButton()
	end)

	remote.OnClientEvent:Connect(function(kind, data)
		if type(data) ~= "table" then
			return
		end
		if kind == "thrown" then
			onThrown(data)
		elseif kind == "boom" and type(data.id) == "number" then
			local bomb = live[data.id]
			local at = if typeof(data.at) == "Vector3" then data.at elseif bomb then bomb.to else nil
			if at then
				blast(at, if bomb then bomb.radius else BC.Radius)
			end
			removeBomb(data.id)
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if input.KeyCode == BC.Key and not processed then
			if PowerSlot.active("Bomb") then -- only the power in the slot answers its key
				toggle()
			end
			return
		end
		if processed or not armed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			throwAt(aimSpot)
		elseif input.UserInputType == Enum.UserInputType.Touch then
			local spot = groundAt(Vector2.new(input.Position.X, input.Position.Y) + GuiService:GetGuiInset())
			if spot then
				setAim(spot) -- a glimpse of where it went
				throwAt(spot)
			end
		end
	end)

	local lastButton = 0
	RunService.RenderStepped:Connect(function()
		-- The lobby hides this layer: nothing to throw at there.
		if armed and not gui.Enabled then
			setArmed(false)
		end
		if armed and not isTouch then
			setAim(groundAt(UserInputService:GetMouseLocation()))
		end
		step()
		if os.clock() - lastButton > 0.2 then
			lastButton = os.clock()
			refreshButton()
		end
	end)
end

return Bomb
