--[[
	OilCannonController: the 🛢️ Oil Cannon on this device (server half: OilCannonService; numbers in
	Config.Powers.OilCannon, the puddle's in Config.Powers.Oil).

	The 🛢️ CANNON button, one of the items in the item slot (PowerSlot, UI.Hud.power): it shows while
	the Oil Cannon is the item you equipped in the 🎒 ITEMS menu, and the J key arms it only then. It
	aims and fires exactly like the 💣 Bomb (Landon 2026-12-11: "shot exactly like the bomb"):
	  * Not owned: opens the ITEMS menu on the Oil Cannon's card.
	  * Owned: arms it. A ring the size of the spill follows the cursor on the ground (the slide-only
	    film outside, the black middle inside; grey when it is out of range); a click fires there. On
	    phones a tap on the road fires. Arming it puts the 🔫 Laser and the 💣 Bomb away (they all
	    use the click).
	  * After a shot the button counts the cooldown down.
	Everyone sees every shot ("fired"): a glob of oil lobs from the shooter's car to the spot with a
	black trail and splats there. The puddle itself is the Oil Slick's: the server's "dropped" on the
	Oil remote (kind "cannon"), drawn by OilController. Nothing here decides a hit.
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
local Sfx = require(Shared:WaitForChild("Sfx"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot")) -- the one item slot on the HUD

local CC = Config.Powers.OilCannon
local OC = Config.Powers.Oil -- the puddle it leaves
local NAME = "OilCannon"
local player = Players.LocalPlayer
local C = UI.Colors
local isTouch = UI.isTouch
local L = UI.Hud

local Cannon = {}

local controllers = {}
local remote: RemoteEvent
local gui: ScreenGui
local action -- UI.actionButton
local armed = false
local readyAt = 0
local aimFilm: BasePart? = nil
local aimCore: BasePart? = nil
local aimSpot: Vector3? = nil
local folder: Folder -- this device's globs and rings (never replicated)
local live = {} -- [id] = { model, from, to, throwAt, landAt, arc }

local IDLE = UI.darken(C.Purple, 0.35)
local ARMED = C.Purple
local LOCKED = UI.darken(C.Steel, 0.2)
local OIL = Color3.fromRGB(16, 16, 22)
local FLAT = CFrame.Angles(0, 0, math.rad(90)) -- a cylinder lying flat on the road

local function owned(): boolean
	return player:GetAttribute("RoadRageOilCannon") == true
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

local function ringPart(name: string, radius: number, color: Color3, material: Enum.Material, transparency: number): Part
	local ring = Instance.new("Part")
	ring.Name = name
	ring.Shape = Enum.PartType.Cylinder
	ring.Size = Vector3.new(0.2, radius * 2, radius * 2)
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.CastShadow = false
	ring.Material = material
	ring.Color = color
	ring.Transparency = transparency
	ring.Parent = folder
	return ring
end

-- The ground under a screen point (viewport pixels): through cars to the road under them, as the
-- Bomb aims (the server does the same).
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
	return Vector3.new(spot.X - from.X, 0, spot.Z - from.Z).Magnitude <= CC.Range
end

-- The aim ring is the spill it will leave: the slide-only film out to SlickRadius, the black middle
-- (Radius) inside it.
local function setAim(spot: Vector3?)
	aimSpot = spot
	if not spot then
		for _, ring in { aimFilm, aimCore } do
			if ring then
				ring:Destroy()
			end
		end
		aimFilm, aimCore = nil, nil
		return
	end
	if not aimFilm then
		aimFilm = ringPart("OilCannonAim", OC.SlickRadius or OC.Radius, CC.RingColor, Enum.Material.SmoothPlastic, 0.6) -- not Neon: it draws solid and hides the road
	end
	if not aimCore then
		aimCore = ringPart("OilCannonAimCore", OC.Radius, OIL, Enum.Material.Glass, 0.35)
	end
	local film, core = aimFilm :: BasePart, aimCore :: BasePart
	local ok = inRange(spot)
	film.CFrame = CFrame.new(spot + Vector3.new(0, 0.15, 0)) * FLAT
	core.CFrame = CFrame.new(spot + Vector3.new(0, 0.2, 0)) * FLAT
	film.Color = if ok then CC.RingColor else C.Muted
	core.Color = if ok then OIL else UI.darken(C.Muted, 0.5)
end

local function refreshButton()
	if not action then
		return
	end
	local left = readyAt - os.clock()
	if not owned() then
		action.set("🛢️", "CANNON", LOCKED)
	elseif left > 0 then
		action.set("🛢️", string.format("%ds", math.ceil(left)), UI.darken(IDLE, 0.3))
	elseif armed then
		action.set("🎯", "FIRE", ARMED)
	else
		action.set("🛢️", "CANNON", IDLE)
	end
end

local function setArmed(on: boolean)
	armed = on and owned() and readyAt <= os.clock()
	if armed then
		-- One click, one item.
		for _, name in { "LaserController", "BombController" } do
			local other = controllers[name]
			if other and other.disarm then
				other.disarm()
			end
		end
	else
		setAim(nil)
	end
	refreshButton()
end

function Cannon.disarm()
	if armed then
		setArmed(false)
	end
end

local function fireAt(spot: Vector3?)
	if not spot or not armed or readyAt > os.clock() or not inRange(spot) then
		return
	end
	remote:FireServer("fire", spot)
	setArmed(false)
end

local function toggle()
	if not owned() then
		local shop = controllers.ShopController
		if shop and shop.openPower then
			shop.openPower(NAME) -- the ITEMS menu, on the Oil Cannon's card
		end
		return
	end
	setArmed(not armed)
end

-- A shot everyone sees ---------------------------------------------------------------------------

local function blob(name: string, size: Vector3, color: Color3, material: Enum.Material, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Shape = Enum.PartType.Ball
	part.Size = size
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Material = material
	part.Color = color
	part.Parent = parent
	return part
end

-- A puff of dark smoke out of the cannon, and the thump.
local function muzzle(at: Vector3)
	local puff = blob("CannonPuff", Vector3.new(2, 2, 2), Color3.fromRGB(60, 60, 66), Enum.Material.SmoothPlastic, folder)
	puff.Transparency = 0.3
	puff.CFrame = CFrame.new(at)
	TweenService:Create(puff, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = Vector3.new(6, 6, 6), Transparency = 1 }):Play()
	Debris:AddItem(puff, 0.5)
	-- The thump plays from a point that outlives the puff.
	local ear = Instance.new("Attachment")
	ear.Name = "OilCannonThump"
	ear.WorldPosition = at
	ear.Parent = workspace.Terrain
	Debris:AddItem(ear, 4)
	Sfx.play("OilCannon", ear, { range = 160, pitch = 0.8 })
end

-- Drops thrown up where the glob lands (the puddle itself comes from the server a moment later).
local function splat(at: Vector3)
	for _ = 1, 6 do
		local drop = blob("CannonDrop", Vector3.new(0.9, 0.9, 0.9), OIL, Enum.Material.Glass, folder)
		drop.CFrame = CFrame.new(at + Vector3.new(0, 1, 0))
		local out = Vector3.new(math.random() - 0.5, 0, math.random() - 0.5)
		out = if out.Magnitude > 0.01 then out.Unit else Vector3.xAxis
		TweenService:Create(drop, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ CFrame = CFrame.new(at + out * math.random(5, 10) + Vector3.new(0, 0.3, 0)), Transparency = 1 }):Play()
		Debris:AddItem(drop, 0.5)
	end
end

local function removeShot(id: number)
	local shot = live[id]
	if shot then
		live[id] = nil
		shot.model:Destroy()
	end
end

local function onFired(data)
	if typeof(data.from) ~= "Vector3" or typeof(data.to) ~= "Vector3" or type(data.id) ~= "number" or type(data.landAt) ~= "number" then
		return
	end
	if (data.to - data.from).Magnitude > CC.Range * 2 then
		return
	end
	-- A glossy black glob with a purple sheen, trailing oil.
	local model = Instance.new("Model")
	model.Name = "OilCannonShot"
	local glob = blob("Glob", Vector3.new(2.6, 2.6, 2.6), OIL, Enum.Material.Glass, model)
	glob.Reflectance = 0.3
	local sheen = blob("Sheen", Vector3.new(1.1, 1.1, 1.1), CC.RingColor, Enum.Material.Neon, model)
	sheen.Transparency = 0.4
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0.9, 0)
	a0.Parent = glob
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, -0.9, 0)
	a1.Parent = glob
	local trail = Instance.new("Trail")
	trail.Attachment0, trail.Attachment1 = a0, a1
	trail.Color = ColorSequence.new(OIL)
	trail.Transparency = NumberSequence.new(0.2, 1)
	trail.Lifetime = 0.3
	trail.FaceCamera = true
	trail.Parent = glob
	glob.CFrame = CFrame.new(data.from)
	sheen.CFrame = glob.CFrame * CFrame.new(-0.6, 0.6, -0.6)
	model.Parent = folder
	local arc = if type(data.arc) == "number" then math.clamp(data.arc, 0, 60) else (CC.Arc or 18)
	live[data.id] = {
		model = model,
		glob = glob,
		sheen = sheen,
		from = data.from,
		to = data.to,
		throwAt = data.landAt - (CC.FlightTime or 0.6),
		landAt = data.landAt,
		arc = arc,
	}
	muzzle(data.from)
	if data.shooter == player.UserId then
		readyAt = os.clock() + ItemLevels.cooldown(player, NAME, CC.Cooldown)
		refreshButton()
	end
end

local function step()
	local now = workspace:GetServerTimeNow()
	for id, shot in live do
		if now >= shot.landAt then
			splat(shot.to)
			removeShot(id)
		else
			-- The Bomb's lob: a parabola Arc studs over the straight line at its middle, tumbling.
			local t = math.clamp((now - shot.throwAt) / math.max(0.05, shot.landAt - shot.throwAt), 0, 1)
			local lift = 4 * shot.arc * t * (1 - t)
			local at = shot.from:Lerp(shot.to + Vector3.new(0, 1.3, 0), t) + Vector3.new(0, lift, 0)
			local spin = CFrame.new(at) * CFrame.Angles(t * 8, t * 4, 0)
			shot.glob.CFrame = spin
			shot.sheen.CFrame = spin * CFrame.new(-0.6, 0.6, -0.6)
		end
	end
end

function Cannon.start(ctx)
	controllers = ctx or {}
	if not (CC and CC.Enabled and OC.Enabled) then
		return -- its puddles are the Oil Slick's: off with it
	end
	remote = Remotes.event("OilCannon")
	folder = Instance.new("Folder")
	folder.Name = "RoadRageOilCannon"
	folder.Parent = workspace
	gui = UI.new("ScreenGui", {
		Name = "RoadRageOilCannon",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	action = UI.actionButton({
		icon = "🛢️",
		caption = "CANNON",
		key = CC.Key.Name,
		color = LOCKED,
		size = L.power.size,
		anchor = L.power.anchor,
		position = L.power.position,
		parent = root,
	})
	action.button.Activated:Connect(toggle)
	refreshButton()
	PowerSlot.start(ctx)
	PowerSlot.register(NAME, 4, action.button, owned)
	PowerSlot.onChange(function(name)
		if name ~= NAME then
			Cannon.disarm()
		end
	end)
	player:GetAttributeChangedSignal("RoadRageOilCannon"):Connect(function()
		if not owned() then
			setArmed(false)
		end
		PowerSlot.refresh()
		refreshButton()
	end)

	remote.OnClientEvent:Connect(function(kind, data)
		if kind == "fired" and type(data) == "table" then
			onFired(data)
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if input.KeyCode == CC.Key and not processed then
			-- Only the item in the slot answers its key; the lobby hides this layer.
			if gui.Enabled and PowerSlot.active(NAME) then
				toggle()
			end
			return
		end
		if processed or not armed then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			fireAt(aimSpot)
		elseif input.UserInputType == Enum.UserInputType.Touch then
			local spot = groundAt(Vector2.new(input.Position.X, input.Position.Y) + GuiService:GetGuiInset())
			if spot then
				setAim(spot) -- a glimpse of where it went
				fireAt(spot)
			end
		end
	end)

	local lastButton = 0
	RunService.RenderStepped:Connect(function()
		-- The lobby hides this layer: nothing to fire at there.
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

return Cannon
