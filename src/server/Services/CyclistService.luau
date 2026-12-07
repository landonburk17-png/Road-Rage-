--[[
	CyclistService: NPC bicyclists in the jam (numbers: Config.Cyclists).

	Pillar: traffic is the villain. While you sit in a parking lot, a smug cyclist in lycra rides
	up the edge of your lane, squeezes past your mirror faster than the whole jam is moving and rings
	the bell at you (🔔, a little rage). Swerve into one and they ragdoll into the street, lie there a
	moment seeing stars, then vanish in a cartoon puff of smoke (💨 POOF!). The 10-second clip: the
	cyclist dings past, you nudge the wheel, they cartwheel off the bike across the lane, then poof.

	Kept cartoonish on purpose (Roblox maturity rating): blocky riders, no blood, nobody gets hurt,
	they leave in a comic poof (never a body that just disappears), and hitting one gives NOTHING
	(no score, cash, rage or challenge count),
	so it's never a reason to hunt them. Only the bell (them annoying you) fills the rage meter.

	How it fits the jam:
	  - A cyclist rides lane.path at Lateral studs right of the lane centre (between the lane's cars
	    and the next lane's), so it never takes a lane slot: the IDM traffic, the traffic wall, pockets
	    and matches don't know it exists. It's a ghost while riding (CanCollide off); only player cars
	    can knock it over, tested here on the server against each car's bounding box, and only when
	    the car itself is moving toward it (MinHitSpeed). It rides round a parked player car (out onto the
	    lane line, or waits and rings, then crosses the lane), so a hit means you swerved into it.
	  - It stops before roadwork, a train crossing or a paid convoy (TrafficService.canPlaceAt).
	  - Spawned only on jam roads, behind players who are driving in the jam (never anyone in the
	    party lobby), at most MaxCyclists in the server; removed once nobody is near.

	Server authoritative and physical, like the NPC cars: the bike is a server-owned assembly steered
	by AlignPosition/AlignOrientation (smooth replication, never CFrame-teleported). A hit breaks the
	rider's welds into ball sockets, cuts the aligns and throws the parts with the car's momentum;
	server physics does the tumbling, so everyone sees the same fall. Ragdoll parts are light and
	don't collide with each other. After DownSeconds a puff of smoke swells where the rider lies, the
	rider and bike fade out over PoofSeconds, and the cyclist is gone (Landon, 2026-12-03: despawn
	instead of getting back up). A new one may come along later.

	Testing in Studio (Play, on the server): set the attribute CyclistNow (any value) on
	ReplicatedStorage.RoadRageWorld: a cyclist starts behind every player driving in the jam.
]]

local Debris = game:GetService("Debris")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Sfx = require(Shared:WaitForChild("Sfx"))

local Services = script.Parent
local TrafficService = require(Services:WaitForChild("TrafficService"))
local VehicleService = require(Services:WaitForChild("VehicleService"))
local RageService = require(Services:WaitForChild("RageService"))
local LobbyService = require(Services:WaitForChild("LobbyService"))

local CyclistService = {}

local C = Config.Cyclists
local GROUP = "RoadRageCyclist" -- ragdoll parts never collide with each other (joints would fight)
-- ...or with NPC cars: their rigid aligns would pinch a lying ragdoll against the road and fire limbs off
local NPC_GROUP = "RoadRageNPC"
local COLLIDE_DELAY = 0.2 -- seconds after a hit before the ragdoll collides (it starts inside the car)
local MANAGE_INTERVAL = 1
local BLOCK_CHECK_INTERVAL = 0.5
local ROOT_HEIGHT = 2.4 -- the bike's root part above the road
local FACE = "rbxasset://textures/face.png" -- ships with Roblox
local SMOKE = "rbxasset://textures/particles/smoke_main.dds" -- ships with Roblox

local JERSEYS = {
	Color3.fromRGB(255, 70, 160),
	Color3.fromRGB(60, 220, 255),
	Color3.fromRGB(190, 255, 40),
	Color3.fromRGB(255, 200, 30),
	Color3.fromRGB(150, 90, 255),
	Color3.fromRGB(255, 110, 40),
}
local BIKES = {
	Color3.fromRGB(230, 30, 40),
	Color3.fromRGB(30, 30, 35),
	Color3.fromRGB(240, 240, 240),
	Color3.fromRGB(20, 120, 255),
}
local SKINS = {
	Color3.fromRGB(255, 220, 180),
	Color3.fromRGB(225, 175, 130),
	Color3.fromRGB(160, 110, 75),
	Color3.fromRGB(100, 65, 45),
}
local SHORTS = Color3.fromRGB(25, 25, 30)

local rng = Random.new()
local folder: Folder? = nil
local cyclists = {} -- list of cyclist records (see spawnCyclist)
local nextSpawn = {} -- [Player] = os.clock() before which they get no new cyclist
local carBoxes = setmetatable({}, { __mode = "k" }) -- [car Model] = { offset = CFrame, half = Vector3 }
local nextId = 0

--------------------------------------------------------------------------------------------------
-- Building a cyclist (model space: ground at y = 0, X right, Y up, forward is -Z)
--------------------------------------------------------------------------------------------------

-- A box CFrame whose Z axis runs from a to b (limbs, tubes).
local function between(a: Vector3, b: Vector3): CFrame
	local mid = (a + b) / 2
	local dir = b - a
	local up = if math.abs(dir.Unit.Y) > 0.98 then Vector3.zAxis else Vector3.yAxis
	return CFrame.lookAt(mid, b, up)
end

local function newPart(model: Model, name: string, size: Vector3, color: Color3, material: Enum.Material?): BasePart
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Anchored = false
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.Massless = true
	part.CollisionGroup = GROUP
	part.CustomPhysicalProperties = PhysicalProperties.new(C.RagdollDensity, 0.6, 0.3)
	part.Parent = model
	return part
end

local function limb(model: Model, name: string, a: Vector3, b: Vector3, width: number, color: Color3): BasePart
	local part = newPart(model, name, Vector3.new(width, width, (b - a).Magnitude + width * 0.5), color)
	part.CFrame = between(a, b)
	return part
end

-- The rider's pose on the bike, in model space: on the saddle, leaning forward, hands on the bars.
local function ridePose()
	local neck = Vector3.new(0, 4.9, -0.4)
	return {
		hips = Vector3.new(0, 3.3, 0.9),
		neck = neck,
		head = Vector3.new(0, 5.55, -0.75),
		shoulders = { neck + Vector3.new(-0.85, -0.15, 0), neck + Vector3.new(0.85, -0.15, 0) },
		hands = { Vector3.new(-0.8, 3.45, -1.6), Vector3.new(0.8, 3.45, -1.6) },
		hipJoints = { Vector3.new(-0.4, 3.3, 0.9), Vector3.new(0.4, 3.3, 0.9) },
		feet = { Vector3.new(-0.45, 1.9, -0.25), Vector3.new(0.45, 1.0, 0.35) },
	}
end

local function weldTo(root: BasePart, part: BasePart): WeldConstraint
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = part
	weld.Parent = part
	return weld
end

local function addBubble(adornee: BasePart, height: number): TextLabel
	local gui = Instance.new("BillboardGui")
	gui.Name = "Bubble"
	gui.Size = UDim2.fromOffset(150, 44)
	gui.StudsOffsetWorldSpace = Vector3.new(0, height, 0)
	gui.MaxDistance = 140
	gui.Enabled = false
	gui.Adornee = adornee
	gui.Parent = adornee
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.new(1, 1, 1)
	label.BackgroundTransparency = 0.05
	label.TextColor3 = Color3.fromRGB(20, 20, 25)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = ""
	label.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.4, 0)
	corner.Parent = label
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 8)
	padding.PaddingRight = UDim.new(0, 8)
	padding.PaddingTop = UDim.new(0, 4)
	padding.PaddingBottom = UDim.new(0, 4)
	padding.Parent = label
	return label
end

-- Builds the model at groundCFrame (a point on the road, facing down the lane) and rigs it to be
-- steered. Returns the parts the ragdoll needs.
local function buildModel(c, groundCFrame: CFrame)
	local model = Instance.new("Model")
	model.Name = "Cyclist"
	local look = c.look

	local root = newPart(model, "Root", Vector3.new(0.6, 0.6, 0.6), look.bike)
	root.Transparency = 1
	root.Massless = false
	root.CFrame = CFrame.new(0, ROOT_HEIGHT, 0)

	-- The bike: two wheels and a frame, welded to the root.
	local bikeParts = {}
	local function bike(part: BasePart)
		weldTo(root, part)
		table.insert(bikeParts, part)
	end
	for _, z in { -1.9, 1.9 } do
		local wheel = newPart(model, "Wheel", Vector3.new(0.3, 2.6, 2.6), Color3.fromRGB(25, 25, 25))
		wheel.Shape = Enum.PartType.Cylinder
		wheel.CFrame = CFrame.new(0, 1.3, z)
		bike(wheel)
	end
	local tubes = {
		{ Vector3.new(0, 2.9, 0.8), Vector3.new(0, 3.0, -1.5) }, -- top tube
		{ Vector3.new(0, 1.5, 0.1), Vector3.new(0, 3.0, -1.5) }, -- down tube
		{ Vector3.new(0, 1.5, 0.1), Vector3.new(0, 3.1, 0.9) }, -- seat tube
		{ Vector3.new(0, 1.3, 1.9), Vector3.new(0, 1.5, 0.1) }, -- chain stay
		{ Vector3.new(0, 1.3, 1.9), Vector3.new(0, 2.95, 0.8) }, -- seat stay
		{ Vector3.new(0, 1.3, -1.9), Vector3.new(0, 3.0, -1.5) }, -- fork
		{ Vector3.new(0, 3.0, -1.5), Vector3.new(0, 3.45, -1.6) }, -- stem
	}
	for _, tube in tubes do
		bike(limb(model, "Frame", tube[1], tube[2], 0.25, look.bike))
	end
	bike(limb(model, "Bars", Vector3.new(-0.9, 3.45, -1.6), Vector3.new(0.9, 3.45, -1.6), 0.2, Color3.fromRGB(40, 40, 40)))
	local saddle = newPart(model, "Saddle", Vector3.new(0.5, 0.2, 0.9), Color3.fromRGB(30, 30, 30))
	saddle.CFrame = CFrame.new(0, 3.15, 0.9)
	bike(saddle)

	-- The rider.
	local p = ridePose()
	local torso = limb(model, "Torso", p.hips, p.neck, 1.4, look.jersey)
	local head = newPart(model, "Head", Vector3.new(1.2, 1.2, 1.2), look.skin)
	head.Shape = Enum.PartType.Ball
	head.CFrame = CFrame.new(p.head)
	local face = Instance.new("Decal")
	face.Texture = FACE
	face.Face = Enum.NormalId.Front
	face.Parent = head
	local helmet = newPart(model, "Helmet", Vector3.new(1.3, 0.55, 1.5), look.helmet)
	helmet.CFrame = head.CFrame * CFrame.new(0, 0.55, 0.1)
	weldTo(head, helmet) -- stays on the head through the fall
	local arms = {
		limb(model, "LeftArm", p.shoulders[1], p.hands[1], 0.45, look.jersey),
		limb(model, "RightArm", p.shoulders[2], p.hands[2], 0.45, look.jersey),
	}
	local legs = {
		limb(model, "LeftLeg", p.hipJoints[1], p.feet[1], 0.55, SHORTS),
		limb(model, "RightLeg", p.hipJoints[2], p.feet[2], 0.55, SHORTS),
	}

	local riderParts = { torso, head, arms[1], arms[2], legs[1], legs[2] }
	for _, part in riderParts do
		weldTo(root, part)
	end
	-- Where the ragdoll's joints go (model space): { the limb, the point }; everything hangs off the torso.
	local joints = {
		{ head, p.neck },
		{ arms[1], p.shoulders[1] },
		{ arms[2], p.shoulders[2] },
		{ legs[1], p.hipJoints[1] },
		{ legs[2], p.hipJoints[2] },
	}

	-- Steering, like the NPC cars: rigid aligns toward targets set every frame.
	local attachment = Instance.new("Attachment")
	attachment.Parent = root
	local alignPos = Instance.new("AlignPosition")
	alignPos.Mode = Enum.PositionAlignmentMode.OneAttachment
	alignPos.Attachment0 = attachment
	alignPos.RigidityEnabled = true
	alignPos.Parent = root
	local alignOri = Instance.new("AlignOrientation")
	alignOri.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOri.Attachment0 = attachment
	alignOri.RigidityEnabled = true
	alignOri.Parent = root

	local bubble = addBubble(root, 5.2)

	model.PrimaryPart = root
	model:PivotTo(groundCFrame * root.CFrame) -- root sits ROOT_HEIGHT above the road point
	local rootCFrame = groundCFrame * CFrame.new(0, ROOT_HEIGHT, 0)
	alignPos.Position = rootCFrame.Position
	alignOri.CFrame = rootCFrame
	model.Parent = folder
	pcall(function()
		root:SetNetworkOwner(nil) -- the server simulates cyclists, like NPC cars
	end)

	c.model = model
	c.root = root
	c.alignPos = alignPos
	c.alignOri = alignOri
	c.bikeParts = bikeParts
	c.riderParts = riderParts
	c.torso = torso
	c.joints = joints
	c.bubble = bubble
	c.bubbleUntil = 0
end

local function say(c, text: string, seconds: number)
	local bubble = c.bubble
	if bubble and bubble.Parent then
		bubble.Text = text
		local gui = bubble.Parent :: BillboardGui
		gui.Enabled = true
		c.bubbleUntil = os.clock() + seconds
	end
end

local function playSound(parent: Instance, key: string)
	Sfx.play(key, parent, { range = 90, lifetime = 4 })
end

--------------------------------------------------------------------------------------------------
-- Where things are
--------------------------------------------------------------------------------------------------

local function groundCFrame(c, lateral: number?): CFrame
	return LaneMath.cframeAt(c.lane.path, c.s, lateral or c.lateral or C.Lateral, 0)
end

-- Players driving in the jam right now: { player, track, model, root }.
local function jamDrivers()
	local list = {}
	for _, player in Players:GetPlayers() do
		local track = TrafficService.getTrack(player)
		if track and TrafficService.isJamRoad(track.road) and not LobbyService.isInLobby(player) then
			local model, root = VehicleService.getVehicle(player)
			if model and root then
				table.insert(list, { player = player, track = track, model = model, root = root })
			end
		end
	end
	return list
end

-- Every player car on the map, for hit tests: { player, model, root }.
local function playerCars()
	local list = {}
	for _, player in Players:GetPlayers() do
		local model, root = VehicleService.getVehicle(player)
		if model and root then
			table.insert(list, { player = player, model = model, root = root })
		end
	end
	return list
end

-- The car's bounding box relative to its root part (cached; host cars don't change shape).
local function carBox(model: Model, root: BasePart)
	local box = carBoxes[model]
	if not box then
		local boxCFrame, size = model:GetBoundingBox()
		box = { offset = root.CFrame:ToObjectSpace(boxCFrame), half = size / 2 }
		carBoxes[model] = box
	end
	return box
end

local function inCar(car, point: Vector3, margin: number): boolean
	local box = carBox(car.model, car.root)
	local cf = car.root.CFrame * box.offset
	local localPoint = cf:PointToObjectSpace(point)
	local half = box.half
	return math.abs(localPoint.X) <= half.X + margin
		and math.abs(localPoint.Z) <= half.Z + margin
		and math.abs(localPoint.Y) <= half.Y + 2.5
end

-- Ways past, in order of preference: its own edge of the lane, out onto the lane line; then, only
-- after waiting WaitSeconds (crossing the lane goes through the cars in it), the lane's other edge.
local NEAR_WAYS = { C.Lateral, C.Lateral + 1.8 }
local FAR_WAYS = { -C.Lateral, -C.Lateral - 1.8 }

-- Is the stretch from here to LookAhead ahead clear of player cars at this lateral offset?
local function wayClear(c, lateral: number, cars): boolean
	local length = c.lane.path.length
	for _, ahead in { 0, C.LookAhead / 3, C.LookAhead * 2 / 3, C.LookAhead } do
		-- (On a loop the look-ahead runs on past the lap line: cframeAt takes it round the ring.)
		local sAhead = if c.lane.path.loop then c.s + ahead else math.min(c.s + ahead, length)
		local point = LaneMath.cframeAt(c.lane.path, sAhead, lateral, 2.5).Position
		for _, car in cars do
			if (car.root.Position - point).Magnitude < 40 and inCar(car, point, C.AvoidMargin) then
				return false
			end
		end
	end
	return true
end

-- The lateral offset to ride at (keeps the current one while it stays clear), or nil to wait.
local function pickWay(c, cars, now: number): number?
	if wayClear(c, c.targetLateral, cars) then
		c.waitSince = nil
		c.ghost = false
		return c.targetLateral
	end
	c.waitSince = c.waitSince or now
	if now - c.waitSince >= C.WaitSeconds * 2 then
		c.ghost = true -- boxed in for good: ride on through the car as a ghost (no hit test)
		return c.targetLateral
	end
	local ways = if now - c.waitSince >= C.WaitSeconds then { NEAR_WAYS, FAR_WAYS } else { NEAR_WAYS }
	for _, list in ways do
		for _, lateral in list do
			if lateral ~= c.targetLateral and wayClear(c, lateral, cars) then
				c.waitSince = nil
				return lateral
			end
		end
	end
	return nil
end

--------------------------------------------------------------------------------------------------
-- Life cycle
--------------------------------------------------------------------------------------------------

local function remove(c)
	c.dead = true
	if c.model then
		c.model:Destroy()
		c.model = nil
	end
end

local function spawnCyclist(lane, s: number)
	nextId += 1
	local look = {
		jersey = JERSEYS[rng:NextInteger(1, #JERSEYS)],
		helmet = JERSEYS[rng:NextInteger(1, #JERSEYS)],
		bike = BIKES[rng:NextInteger(1, #BIKES)],
		skin = SKINS[rng:NextInteger(1, #SKINS)],
	}
	local c = {
		id = nextId,
		look = look,
		lane = lane,
		s = s,
		v = 0,
		lateral = C.Lateral, -- where it rides now (studs right of the lane centre)...
		targetLateral = C.Lateral, -- ...and where it's steering to
		ghost = false, -- riding on through a car it was boxed in by: no hit test until the way is clear
		speed = rng:NextNumber(C.Speed[1], C.Speed[2]),
		swaySeed = rng:NextNumber(0, 100),
		state = "ride",
		stateUntil = 0,
		graceUntil = os.clock() + C.GraceSeconds, -- never knocked down on its first frames
		born = os.clock(),
		rung = {}, -- [Player] = os.clock() when it last rang at them
		blocked = false,
		blockCheckAt = 0,
		dead = false,
	}
	buildModel(c, groundCFrame(c))
	table.insert(cyclists, c)
	return c
end

-- Thrown off the bike: welds become ball sockets, the steering lets go, and physics takes over.
local function knockDown(c, car)
	local now = os.clock()
	c.state = "down"
	c.stateUntil = now + C.DownSeconds
	c.alignPos.Enabled = false
	c.alignOri.Enabled = false

	local root = c.root
	local modelCFrame = root.CFrame * CFrame.new(0, -ROOT_HEIGHT, 0) -- model space -> world
	for _, part in c.riderParts do
		for _, child in part:GetChildren() do
			if child:IsA("WeldConstraint") or child:IsA("Weld") then
				child:Destroy()
			end
		end
	end
	for _, joint in c.joints do
		local part, point = joint[1], modelCFrame:PointToWorldSpace(joint[2])
		local a0 = Instance.new("Attachment")
		a0.CFrame = CFrame.new(c.torso.CFrame:PointToObjectSpace(point))
		a0.Parent = c.torso
		local a1 = Instance.new("Attachment")
		a1.CFrame = CFrame.new(part.CFrame:PointToObjectSpace(point))
		a1.Parent = part
		local socket = Instance.new("BallSocketConstraint")
		socket.Attachment0 = a0
		socket.Attachment1 = a1
		socket.Parent = part
	end

	-- A cartoon slide whistle and the bike clattering (cartoonish on purpose: no pain sounds, no reward sting).
	Sfx.play("CyclistHit", c.torso, { range = 120, lifetime = 5, pitch = 0.95 + rng:NextNumber() * 0.15 })
	Sfx.play("BikeCrash", c.root, { range = 120, lifetime = 5 })
	local carVelocity = car.root.AssemblyLinearVelocity
	local away = c.torso.Position - car.root.Position
	away = Vector3.new(away.X, 0, away.Z)
	away = if away.Magnitude > 0.1 then away.Unit else root.CFrame.RightVector
	local fling = carVelocity * C.CarCarry + away * C.Push + Vector3.yAxis * C.Up
	local function spin(): Vector3
		return Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * C.Spin
	end

	for _, part in c.riderParts do
		part.Massless = false
		part.AssemblyLinearVelocity = fling + Vector3.new(rng:NextNumber(-3, 3), rng:NextNumber(-2, 2), rng:NextNumber(-3, 3))
		part.AssemblyAngularVelocity = spin()
		pcall(function()
			part:SetNetworkOwner(nil)
		end)
	end
	for _, part in c.bikeParts do
		part.Massless = false
	end
	-- Collide once the parts have flown clear of the car that hit them (they start inside its box,
	-- and the solver would shove them out violently and kick the car).
	local model = c.model
	task.delay(COLLIDE_DELAY, function()
		if c.state ~= "down" or c.model ~= model then
			return
		end
		for _, list in { c.riderParts, c.bikeParts } do
			for _, part in list do
				if part.Parent then
					part.CanCollide = true
				end
			end
		end
	end)
	root.AssemblyLinearVelocity = carVelocity * C.CarCarry * 0.6 + away * C.Push * 0.6 + Vector3.yAxis * C.Up * 0.5
	root.AssemblyAngularVelocity = spin()
	pcall(function()
		root:SetNetworkOwner(nil)
	end)

	-- Dizzy stars over the rider (not the bike, which flies its own way).
	local bubble = c.bubble
	if bubble and bubble.Parent then
		local gui = bubble.Parent :: BillboardGui
		gui.Adornee = c.torso
		gui.Parent = c.torso
		gui.StudsOffsetWorldSpace = Vector3.new(0, 3, 0)
	end
	local lines = C.DownLines
	say(c, if lines and #lines > 0 then lines[rng:NextInteger(1, #lines)] else "💫 WHOA!", C.DownSeconds)
end

-- The cartoon exit: a puff of smoke swells where the rider lies while the rider and the bike fade
-- out, then the cyclist is removed (remove() once PoofSeconds are up). A body that just vanished
-- would read as something darker; a POOF reads as a cartoon.
local function poof(c)
	local now = os.clock()
	c.state = "poof"
	c.stateUntil = now + C.PoofSeconds
	local centre = if c.torso and c.torso.Parent then c.torso.Position else c.root.Position

	local cloud = Instance.new("Model")
	cloud.Name = "CyclistPoof"
	local grow = TweenInfo.new(C.PoofSeconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local first: BasePart? = nil
	for _ = 1, 5 do
		local puff = Instance.new("Part")
		puff.Name = "Puff"
		puff.Shape = Enum.PartType.Ball
		puff.Anchored = true
		puff.CanCollide = false
		puff.CanTouch = false
		puff.CanQuery = false
		puff.Material = Enum.Material.SmoothPlastic
		puff.Color = Color3.fromRGB(245, 245, 245)
		puff.Transparency = 0.1
		puff.Size = Vector3.one * rng:NextNumber(2, 3)
		puff.Position = centre + Vector3.new(rng:NextNumber(-1.5, 1.5), rng:NextNumber(0, 1.5), rng:NextNumber(-1.5, 1.5))
		puff.Parent = cloud
		TweenService:Create(puff, grow, { Size = Vector3.one * rng:NextNumber(6, 8), Transparency = 1 }):Play()
		first = first or puff
	end
	if first then
		-- A short burst of smoke on top (Enabled for a moment, so it replicates like any property).
		local smoke = Instance.new("ParticleEmitter")
		smoke.Texture = SMOKE
		smoke.Color = ColorSequence.new(Color3.new(1, 1, 1))
		smoke.Size = NumberSequence.new(2, 6)
		smoke.Transparency = NumberSequence.new(0.2, 1)
		smoke.Lifetime = NumberRange.new(0.5, 0.9)
		smoke.Speed = NumberRange.new(6, 12)
		smoke.SpreadAngle = Vector2.new(180, 180)
		smoke.Rate = 80
		smoke.Parent = first
		task.delay(0.15, function()
			smoke.Enabled = false
		end)
	end
	cloud.Parent = folder
	Debris:AddItem(cloud, C.PoofSeconds + 1.5)

	local fade = TweenInfo.new(C.PoofSeconds * 0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	for _, list in { c.riderParts, c.bikeParts } do
		for _, part in list do
			if part.Parent and part.Transparency < 1 then
				TweenService:Create(part, fade, { Transparency = 1 }):Play()
			end
			for _, child in part:GetChildren() do
				if child:IsA("Decal") then
					TweenService:Create(child, fade, { Transparency = 1 }):Play()
				end
			end
		end
	end
	say(c, "💨 POOF!", C.PoofSeconds)
end

--------------------------------------------------------------------------------------------------
-- Spawning and clean-up (once a second)
--------------------------------------------------------------------------------------------------

local function spawnBehind(driver): boolean
	local track = driver.track
	local road = track.road
	-- On a loop "behind" a driver just past the lap line is before it, and there are no road ends
	-- to stay clear of.
	local path = track.lane.path
	local s = LaneMath.wrap(path, track.s - rng:NextNumber(C.SpawnBehind[1], C.SpawnBehind[2]))
	if not path.loop and s < 20 then
		return false
	end
	local index = track.lane.index
	if rng:NextNumber() > C.OwnLaneChance then
		index += if rng:NextNumber() < 0.5 then -1 else 1
	end
	local lane = road.lanes[math.clamp(index, 1, #road.lanes)]
	if not lane or (not lane.path.loop and s > lane.path.length - 40) or not TrafficService.canPlaceAt(lane, s, 10) then
		return false
	end
	-- canPlaceAt ignores player cars: never start inside one (two players nose to tail).
	local point = LaneMath.cframeAt(lane.path, s, C.Lateral, 2.5).Position
	for _, car in playerCars() do
		if (car.root.Position - point).Magnitude < 40 and inCar(car, point, 3) then
			return false
		end
	end
	spawnCyclist(lane, s)
	return true
end

local function manage(now: number)
	local drivers = jamDrivers()

	-- Clean-up: only riders (never mid-fall), once nobody in the jam is near or the road ends
	-- (a loop never ends: its riders go round, and "near" is by the short way round).
	for _, c in cyclists do
		if not c.dead and c.state == "ride" then
			local nearest = math.huge
			for _, driver in drivers do
				if driver.track.road == c.lane.road then
					nearest = math.min(nearest, math.abs(LaneMath.delta(c.lane.path, c.s, driver.track.s)))
				end
			end
			local old = now - c.born > C.MaxLife and nearest > 60
			if nearest > C.DespawnRange or old or (not c.lane.path.loop and c.s > c.lane.path.length - 15) then
				remove(c)
			end
		end
	end

	-- Spawning: one per driver who has nobody near, now and then.
	local alive = 0
	for _, c in cyclists do
		if not c.dead then
			alive += 1
		end
	end
	for _, driver in drivers do
		if alive >= C.MaxCyclists then
			break
		end
		local player = driver.player
		if now >= (nextSpawn[player] or 0) then
			local near = false
			for _, c in cyclists do
				if
					not c.dead
					and c.lane.road == driver.track.road
					and math.abs(LaneMath.delta(c.lane.path, c.s, driver.track.s)) <= C.NearRange
				then
					near = true
					break
				end
			end
			if not near and spawnBehind(driver) then
				alive += 1
				nextSpawn[player] = now + rng:NextNumber(C.SpawnEvery[1], C.SpawnEvery[2])
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Every frame: ride, ring, get hit, poof
--------------------------------------------------------------------------------------------------

local function step(dt: number, now: number)
	local cars = nil
	for _, c in cyclists do
		if c.dead then
			continue
		end
		if c.bubbleUntil > 0 and now >= c.bubbleUntil and c.bubble and c.bubble.Parent then
			c.bubbleUntil = 0
			local gui = c.bubble.Parent :: BillboardGui
			gui.Enabled = false
		end
		if not c.model or not c.model.Parent then
			c.dead = true
			continue
		end
		cars = cars or playerCars()

		if c.state == "down" then
			if now >= c.stateUntil then
				poof(c)
			end
			continue
		end
		if c.state == "poof" then
			if now >= c.stateUntil then
				remove(c)
			end
			continue
		end

		-- Riding: up to its own speed, stopping before roadwork / a train / a paid convoy.
		if now >= c.blockCheckAt then
			c.blockCheckAt = now + BLOCK_CHECK_INTERVAL
			c.blocked = not TrafficService.canPlaceAt(c.lane, c.s + C.StopAhead / 2, C.StopAhead / 2)
		end
		local way = pickWay(c, cars, now)
		if way then
			c.targetLateral = way
		end
		local target = if c.blocked or not way then 0 else c.speed
		if math.abs(c.targetLateral - c.lateral) > 2 then
			target = math.min(target, C.CrossSpeed) -- crossing the lane: creep until it's on its new line
		end
		if c.v < target then
			c.v = math.min(target, c.v + C.Accel * dt)
		else
			c.v = math.max(target, c.v - C.Accel * 2 * dt)
		end
		-- (A loop rider carries on round the ring; on an open road it stops a stud short of the end.)
		local path = c.lane.path
		c.s = if path.loop then LaneMath.wrap(path, c.s + c.v * dt) else math.min(c.s + c.v * dt, path.length - 1)
		local steer = math.clamp(c.targetLateral - c.lateral, -C.SteerSpeed * dt, C.SteerSpeed * dt)
		c.lateral += steer
		local lateral = c.lateral + math.sin(now * 1.3 + c.swaySeed) * C.Sway
		local ground = groundCFrame(c, lateral)
		local rootCFrame = ground * CFrame.new(0, ROOT_HEIGHT, 0)
		c.alignPos.Position = rootCFrame.Position
		c.alignOri.CFrame = rootCFrame

		local riderPoint = (ground * CFrame.new(0, 2.5, 0)).Position
		for _, car in cars do
			local distance = (car.root.Position - riderPoint).Magnitude
			if distance > 40 then
				continue
			end
			if now >= c.graceUntil and not c.ghost and inCar(car, riderPoint, C.HitMargin) then
				-- Only the car's own motion toward the rider counts (never the rider's speed), so a
				-- cyclist that meets a parked car just ghosts past it: a hit means you drove into them.
				local toward = riderPoint - car.root.Position
				toward = Vector3.new(toward.X, 0, toward.Z)
				local closing = if toward.Magnitude > 0.1 then car.root.AssemblyLinearVelocity:Dot(toward.Unit) else 0
				if closing >= C.MinHitSpeed then
					knockDown(c, car)
					break
				end
			end
			if distance <= C.BellRange and now - (c.rung[car.player] or -math.huge) >= C.BellCooldown then
				c.rung[car.player] = now
				say(c, "🔔 Ding ding!", C.BellBubbleSeconds)
				playSound(c.root, "Bell")
				RageService.add(car.player, C.RageFromBell, "Cyclist")
			end
		end
	end
end

-- Drops removed records now and then, so the list doesn't grow.
local function compact()
	local kept = {}
	for _, c in cyclists do
		if not c.dead then
			table.insert(kept, c)
		end
	end
	cyclists = kept
end

--------------------------------------------------------------------------------------------------
-- Service
--------------------------------------------------------------------------------------------------

local function spawnNow()
	for _, driver in jamDrivers() do
		if not spawnBehind(driver) then
			warn("[RoadRage] CyclistNow: no room behind " .. driver.player.Name)
		end
	end
end

function CyclistService.init()
	if not C.Enabled then
		return
	end
	if not PhysicsService:IsCollisionGroupRegistered(GROUP) then
		PhysicsService:RegisterCollisionGroup(GROUP)
	end
	PhysicsService:CollisionGroupSetCollidable(GROUP, GROUP, false)
	if PhysicsService:IsCollisionGroupRegistered(NPC_GROUP) then -- TrafficService.init registers it first
		PhysicsService:CollisionGroupSetCollidable(GROUP, NPC_GROUP, false)
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	local newFolder = Instance.new("Folder")
	newFolder.Name = "Cyclists"
	newFolder.Parent = root
	folder = newFolder
end

function CyclistService.start()
	if not C.Enabled or not TrafficService.getMainRoad() then
		return
	end
	Players.PlayerRemoving:Connect(function(player)
		nextSpawn[player] = nil
		for _, c in cyclists do
			c.rung[player] = nil
		end
	end)

	local data = ReplicatedStorage:WaitForChild("RoadRageWorld", 30)
	if data then
		data:GetAttributeChangedSignal("CyclistNow"):Connect(function()
			if data:GetAttribute("CyclistNow") ~= nil then
				data:SetAttribute("CyclistNow", nil)
				spawnNow()
			end
		end)
	end

	local manageAcc, compactAcc = 0, 0
	RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		manageAcc += dt
		if manageAcc >= MANAGE_INTERVAL then
			manageAcc = 0
			manage(now)
		end
		step(dt, now)
		compactAcc += dt
		if compactAcc >= 10 then
			compactAcc = 0
			compact()
		end
	end)
end

return CyclistService
