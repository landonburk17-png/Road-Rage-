--[[
	SirenController: the 🚨 Used Police Siren boost on every device (Config.Boosts.Siren; Landon
	2026-12-10: "rework the current boost to be a used police siren and lights, that's why people move
	out of the way and you can boost past them").

	The server's Drive Away (JamService, the F slot) sets the car attribute `RoadRageSirenUntil`
	(server time) on a player's car in workspace.RageCars when the traffic ahead pulls aside. Here,
	while that time hasn't passed, the car wears a small light bar on its roof with a red and a blue
	lamp flashing in turn (each with a PointLight), and a looped 3D siren plays from the car, fading
	out by HearRadius. Local parts only: nothing goes over the network, and they never touch physics
	(anchored, no collision, no queries), moved to the car every frame.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))

local SIREN = (Config.Boosts and Config.Boosts.Siren) or {}
local RED, BLUE = Color3.fromRGB(255, 40, 40), Color3.fromRGB(40, 100, 255)
local FLASH = 0.22 -- seconds per lamp
local ATTR = "RoadRageSirenUntil"

local Siren = {}

local active = {} -- [Model] = { bar = Model, red = Part, blue = Part, sound = Sound?, untilTime = number, offset = CFrame }
local render: RBXScriptConnection? = nil

local function part(name: string, size: Vector3, color: Color3, material: Enum.Material, parent: Instance): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Size = size
	p.Color = color
	p.Material = material
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Parent = parent
	return p
end

local function stop(car: Model)
	local entry = active[car]
	if not entry then
		return
	end
	active[car] = nil
	entry.bar:Destroy()
	if entry.sound then
		entry.sound:Destroy()
	end
end

local function step()
	local now = workspace:GetServerTimeNow()
	local redOn = (os.clock() % (FLASH * 2)) < FLASH
	for car, entry in active do
		local root = car.PrimaryPart
		if not car.Parent or not root or now >= entry.untilTime then
			stop(car)
		else
			local cf = root.CFrame * entry.offset
			entry.base.CFrame = cf
			entry.red.CFrame = cf * CFrame.new(-entry.half, 0.35, 0)
			entry.blue.CFrame = cf * CFrame.new(entry.half, 0.35, 0)
			entry.red.Transparency = if redOn then 0 else 0.7
			entry.blue.Transparency = if redOn then 0.7 else 0
			entry.redLight.Enabled = redOn
			entry.blueLight.Enabled = not redOn
		end
	end
	if next(active) == nil and render then
		render:Disconnect()
		render = nil
	end
end

local function start(car: Model, untilTime: number)
	local root = car.PrimaryPart
	if not root then
		return
	end
	local entry = active[car]
	if entry then
		entry.untilTime = untilTime
		return
	end
	-- The roof: the top of the car's bounding box, in the root part's own frame.
	local boxCf, size = car:GetBoundingBox()
	local top = root.CFrame:ToObjectSpace(boxCf * CFrame.new(0, size.Y / 2, 0)).Position
	local width = math.clamp(size.X * 0.45, 2, 4)
	local bar = Instance.new("Model")
	bar.Name = "RoadRageSirenBar"
	local base = part("Base", Vector3.new(width, 0.35, 0.9), Color3.fromRGB(30, 30, 34), Enum.Material.SmoothPlastic, bar)
	local red = part("Red", Vector3.new(width / 2 - 0.1, 0.4, 0.8), RED, Enum.Material.Neon, bar)
	local blue = part("Blue", Vector3.new(width / 2 - 0.1, 0.4, 0.8), BLUE, Enum.Material.Neon, bar)
	local function lamp(at: Part, color: Color3): PointLight
		local light = Instance.new("PointLight")
		light.Color = color
		light.Range = 18
		light.Brightness = 4
		light.Parent = at
		return light
	end
	bar.Parent = workspace
	entry = {
		bar = bar,
		base = base,
		red = red,
		blue = blue,
		redLight = lamp(red, RED),
		blueLight = lamp(blue, BLUE),
		half = width / 4,
		offset = CFrame.new(Vector3.new(0, top.Y + 0.2, top.Z)),
		untilTime = untilTime,
	}
	local id = Config.Sounds and Config.Sounds.Siren
	if type(id) == "string" and id ~= "" then
		local sound = Instance.new("Sound")
		sound.Name = "RoadRageSiren"
		sound.SoundId = id
		sound.Looped = true
		sound.Volume = Sfx.volume("Siren")
		sound.SoundGroup = Sfx.group("effects") -- the player's SOUND settings
		sound.RollOffMode = Enum.RollOffMode.InverseTapered
		sound.RollOffMinDistance = 12
		sound.RollOffMaxDistance = SIREN.HearRadius or 180
		sound.Parent = root
		sound:Play()
		entry.sound = sound
	end
	active[car] = entry
	if not render then
		render = RunService.RenderStepped:Connect(step)
	end
	step()
end

local function check(car: Instance)
	if not car:IsA("Model") then
		return
	end
	local untilTime = car:GetAttribute(ATTR)
	if typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow() then
		start(car, untilTime)
	end
end

local watching: { [Instance]: RBXScriptConnection } = {}

local function watch(car: Instance)
	if not car:IsA("Model") or watching[car] then
		return
	end
	-- Kept so a car taken out of RageCars and put back (not destroyed) isn't listened to twice.
	watching[car] = car:GetAttributeChangedSignal(ATTR):Connect(function()
		check(car)
	end)
	check(car)
end

function Siren.start()
	-- Controllers start one after another (Main.client), so the wait for the host's car folder runs on
	-- its own thread.
	task.spawn(function()
		local folder = workspace:WaitForChild("RageCars", 60)
		if not folder then
			return
		end
		folder.ChildAdded:Connect(watch)
		folder.ChildRemoved:Connect(function(car)
			local conn = watching[car]
			if conn then
				conn:Disconnect()
				watching[car] = nil
			end
			if car:IsA("Model") then
				stop(car)
			end
		end)
		for _, car in folder:GetChildren() do
			watch(car)
		end
	end)
end

return Siren
