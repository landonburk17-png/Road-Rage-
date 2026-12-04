--[[
	LotLifeController: car parks near you come alive. Now and then a parked car backs out of its
	stall, turns down the aisle and drives off through the entrance; later another car comes in
	and parks. Landon (2026-12-04): "make every parking lot either spawn cars or look like they
	have cars in them".

	Where the cars park comes from the server once, as attributes, and never changes: every car
	park pad tagged RoadRageLot (WorldKit.markLot: WorldBuildings.lotKit's plan car parks and
	DemoMapBuilder's city car parks) carries LotStalls ("x,z,nose,aisle,gate;...") and LotGates
	("x,z;..."), in the pad's own frame (-Z toward the street, on its top face), and each parked
	car's two parts carry LotStall. Everything that moves is a local copy on this device only:
	anchored, no collision, no queries, moved by CFrame. Nothing goes over the network, and nothing
	leaves the pad: a leaving car fades out on its driveway, an arriving car fades in there, so a
	car never drives onto a street, a ramp or the highway.

	The server's parked car is only ever hidden on this device (Transparency, locally) while its
	copy is away, and every car park is put back exactly as the server built it when it leaves
	Config.World.LotLife.Radius (or streams out), so the counts stay bounded: at most MaxMoving
	cars driving and MaxExtra parked in stalls the server left empty.

	Cheap: car parks are looked for every CheckSeconds, not every frame, and the Heartbeat runs only
	while a car is moving.
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))

local LotLife = {}

local CFG = Config.World.LotLife
local TAG = "RoadRageLot" -- WorldKit.Tags.Lot (a server module, so the name is repeated here)
local CAR_PARTS = { "ParkedCar", "ParkedCarCabin" }
local FADE_STUDS = 5 -- a car fades in or out over this much of its path at the driveway
local TURN_STUDS = 8 -- a car swings round to its new heading over this much of a leg
local BODY_SIZE, BODY_UP = Vector3.new(6.5, 2, 13), 1.6 -- WorldKit.car's look, for arriving cars
local CABIN_SIZE, CABIN_OFFSET = Vector3.new(6, 1.7, 7), Vector3.new(0, 3.45, 0.8)

type Stall = { x: number, z: number, nose: number, aisle: number, gate: number }
type Leg = { from: Vector3, to: Vector3, reverse: boolean, length: number, facing: Vector3 }
type Car = { parts: { BasePart }, offsets: { CFrame }, base: { number } }
type Lot = {
	pad: BasePart,
	stalls: { Stall },
	gates: { Vector3 },
	active: boolean,
	nextAt: number,
	originals: { [number]: { BasePart } },
	hidden: { [number]: { [BasePart]: number } }, -- stall -> the originals' own transparency
	extra: { [number]: Car }, -- local cars parked in stalls the server left empty
	busy: { [number]: boolean }, -- stalls a moving car is leaving or heading for
	moving: number,
}
type Mover = {
	lot: Lot,
	car: Car,
	legs: { Leg },
	leg: number,
	along: number,
	lastFacing: Vector3,
	fadeIn: boolean,
	fadeOut: boolean,
	stall: number,
	arriving: boolean,
}

local lots: { [BasePart]: Lot } = {}
local movers: { Mover } = {}
local extraCount = 0
local folder: Folder? = nil
local heartbeat: RBXScriptConnection? = nil
local rng = Random.new()

local function maxMoving(): number
	-- Phones get half, like the rest of the ambient life.
	if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then
		return math.max(1, math.floor(CFG.MaxMoving / 2))
	end
	return CFG.MaxMoving
end

local function parse(pad: BasePart): ({ Stall }?, { Vector3 }?)
	local stallText, gateText = pad:GetAttribute("LotStalls"), pad:GetAttribute("LotGates")
	if typeof(stallText) ~= "string" or typeof(gateText) ~= "string" then
		return nil, nil
	end
	local gates = {}
	for entry in string.gmatch(gateText, "[^;]+") do
		local x, z = string.match(entry, "^([%-%d%.]+),([%-%d%.]+)$")
		if x and z then
			table.insert(gates, Vector3.new(tonumber(x) :: number, 0, tonumber(z) :: number))
		end
	end
	local stalls = {}
	for entry in string.gmatch(stallText, "[^;]+") do
		local values = {}
		for v in string.gmatch(entry, "[^,]+") do
			table.insert(values, tonumber(v))
		end
		if #values == 5 then
			table.insert(stalls, { x = values[1], z = values[2], nose = if values[3] > 0 then 1 else -1, aisle = values[4], gate = values[5] })
		else
			-- Keep the numbering the server used, so LotStall still points at the right stall.
			table.insert(stalls, { x = 0, z = 0, nose = 1, aisle = 0, gate = 0 })
		end
	end
	return stalls, gates
end

-- The pad's frame at a point on its top face, facing `facing` (pad-local, flat).
local function padFrame(lot: Lot, x: number, z: number, facing: Vector3): CFrame
	local at = Vector3.new(x, lot.pad.Size.Y / 2, z)
	return lot.pad.CFrame * CFrame.lookAt(at, at + facing)
end

local function stallFacing(stall: Stall): Vector3
	return Vector3.new(0, 0, stall.nose)
end

local function setFade(car: Car, alpha: number)
	for i, p in car.parts do
		p.Transparency = 1 - (1 - car.base[i]) * alpha
	end
end

local function destroyCar(car: Car)
	for _, p in car.parts do
		p:Destroy()
	end
end

local function stopHeartbeat()
	if heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

-- Finds the server's parked cars on this pad, by their LotStall.
local function scanOriginals(lot: Lot)
	table.clear(lot.originals)
	local model = lot.pad.Parent
	if not model then
		return
	end
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") and table.find(CAR_PARTS, d.Name) then
			local index = d:GetAttribute("LotStall")
			if typeof(index) == "number" and lot.stalls[index] then
				local list = lot.originals[index] or {}
				table.insert(list, d)
				lot.originals[index] = list
			end
		end
	end
end

local function hide(lot: Lot, index: number)
	local saved = {}
	for _, p in lot.originals[index] or {} do
		if p.Parent then
			saved[p] = p.Transparency
			p.Transparency = 1
		end
	end
	lot.hidden[index] = saved
end

local function unhide(lot: Lot, index: number)
	for p, transparency in lot.hidden[index] or {} do
		if p.Parent then
			p.Transparency = transparency
		end
	end
	lot.hidden[index] = nil
end

-- Puts the car park back exactly as the server built it.
local function reset(lot: Lot)
	for i = #movers, 1, -1 do
		local mover = movers[i]
		if mover.lot == lot then
			destroyCar(mover.car)
			table.remove(movers, i)
		end
	end
	for index in lot.hidden do
		unhide(lot, index)
	end
	for _, car in lot.extra do
		destroyCar(car)
		extraCount -= 1
	end
	table.clear(lot.extra)
	table.clear(lot.busy)
	lot.moving = 0
	lot.active = false
	if #movers == 0 then
		stopHeartbeat()
	end
end

local function occupied(lot: Lot, index: number): boolean
	if lot.extra[index] then
		return true
	end
	local parts = lot.originals[index]
	return parts ~= nil and parts[1] ~= nil and parts[1].Parent ~= nil and lot.hidden[index] == nil
end

-- A local copy of the given parts, placed relative to `frame` exactly as they stand now.
local function copyOf(parts: { BasePart }, frame: CFrame): Car?
	local root = folder
	if not root then
		return nil
	end
	local car: Car = { parts = {}, offsets = {}, base = {} }
	for _, p in parts do
		if p.Parent then
			local copy = p:Clone()
			copy.Anchored = true
			copy.CanCollide = false
			copy.CanQuery = false
			copy.CanTouch = false
			copy.CastShadow = false
			copy.Parent = root
			table.insert(car.parts, copy)
			table.insert(car.offsets, frame:ToObjectSpace(p.CFrame))
			table.insert(car.base, p.Transparency)
		end
	end
	if #car.parts == 0 then
		return nil
	end
	return car
end

-- A new car in WorldKit.car's look, for a stall the server left empty.
local function newCar(): Car?
	local root = folder
	if not root then
		return nil
	end
	local function make(name: string, size: Vector3, color: Color3, material: Enum.Material): BasePart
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
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		p.Transparency = 1
		p.Parent = root
		return p
	end
	local palette = WorldPlan.Palettes.ParkedCar
	local body = make("LotCar", BODY_SIZE, palette[rng:NextInteger(1, #palette)], Enum.Material.SmoothPlastic)
	local cabin = make("LotCarCabin", CABIN_SIZE, WorldPlan.Colors.DarkGlass, Enum.Material.Glass)
	return {
		parts = { body, cabin },
		offsets = { CFrame.new(0, BODY_UP, 0), CFrame.new(CABIN_OFFSET) },
		base = { 0, 0 },
	}
end

local function leg(from: Vector3, to: Vector3, reverse: boolean): Leg?
	local delta = to - from
	if delta.Magnitude < 0.5 then
		return nil
	end
	local motion = delta.Unit
	return { from = from, to = to, reverse = reverse, length = delta.Magnitude, facing = if reverse then -motion else motion }
end

local function addLegs(list: { Leg }, points: { { any } })
	for i = 2, #points do
		local l = leg(points[i - 1][1], points[i][1], points[i][2])
		if l then
			table.insert(list, l)
		end
	end
end

local function startMover(mover: Mover)
	table.insert(movers, mover)
	mover.lot.moving += 1
	mover.lot.busy[mover.stall] = true
	if not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(function(dt)
			LotLife.step(dt)
		end)
	end
end

-- One parked car backs out, goes down the aisle and leaves by its driveway.
local function leave(lot: Lot, index: number): boolean
	local stall = lot.stalls[index]
	local gate = lot.gates[stall.gate]
	if not gate then
		return false
	end
	local facing = stallFacing(stall)
	local car: Car? = lot.extra[index]
	if car then
		lot.extra[index] = nil
		extraCount -= 1
	else
		car = copyOf(lot.originals[index] or {}, padFrame(lot, stall.x, stall.z, facing))
		if not car then
			return false
		end
		hide(lot, index)
	end
	local legs = {}
	addLegs(legs, {
		{ Vector3.new(stall.x, 0, stall.z) },
		{ Vector3.new(stall.x, 0, stall.aisle), true }, -- backing out
		{ Vector3.new(gate.X, 0, stall.aisle), false }, -- down the aisle
		{ Vector3.new(gate.X, 0, gate.Z), false }, -- out to the driveway
	})
	startMover({ lot = lot, car = car :: Car, legs = legs, leg = 1, along = 0, lastFacing = facing, fadeIn = false, fadeOut = true, stall = index, arriving = false })
	return true
end

-- A car comes in by the stall's driveway and parks nose in.
local function arrive(lot: Lot, index: number): boolean
	local stall = lot.stalls[index]
	local gate = lot.gates[stall.gate]
	if not gate then
		return false
	end
	local car: Car?
	if lot.hidden[index] then
		-- The car that left comes back: a copy of the server's, shown again once it's parked.
		local parts = {}
		for p in lot.hidden[index] do
			if p.Parent then -- copyOf skips the rest, and the two lists must line up
				table.insert(parts, p)
			end
		end
		car = copyOf(parts, padFrame(lot, stall.x, stall.z, stallFacing(stall)))
		if car then
			-- The hidden originals are see-through; the copy's own look is what they were.
			for i, p in car.parts do
				local saved = (lot.hidden[index] :: any)[parts[i]]
				car.base[i] = if typeof(saved) == "number" then saved else 0
			end
		end
	else
		car = newCar()
	end
	if not car then
		return false
	end
	local legs = {}
	addLegs(legs, {
		{ Vector3.new(gate.X, 0, gate.Z) },
		{ Vector3.new(gate.X, 0, stall.aisle), false },
		{ Vector3.new(stall.x, 0, stall.aisle), false },
		{ Vector3.new(stall.x, 0, stall.z), false }, -- nose in
	})
	if #legs == 0 then
		destroyCar(car)
		return false
	end
	setFade(car, 0)
	startMover({ lot = lot, car = car, legs = legs, leg = 1, along = 0, lastFacing = legs[1].facing, fadeIn = true, fadeOut = false, stall = index, arriving = true })
	return true
end

local function finish(mover: Mover)
	local lot = mover.lot
	lot.moving -= 1
	lot.busy[mover.stall] = nil
	if mover.arriving then
		if lot.hidden[mover.stall] then
			unhide(lot, mover.stall)
			destroyCar(mover.car)
		else
			setFade(mover.car, 1)
			lot.extra[mover.stall] = mover.car
			extraCount += 1
		end
	else
		destroyCar(mover.car)
	end
end

local function angleOf(v: Vector3): number
	return math.atan2(-v.X, -v.Z)
end

function LotLife.step(dt: number)
	for i = #movers, 1, -1 do
		local mover = movers[i]
		local lot = mover.lot
		if not lot.pad.Parent then
			continue -- reset() clears it on the next check
		end
		local current = mover.legs[mover.leg]
		local speed = if current.reverse then CFG.ReverseSpeed else CFG.Speed
		mover.along += speed * dt
		while mover.along >= current.length and mover.leg < #mover.legs do
			mover.along -= current.length
			mover.lastFacing = current.facing
			mover.leg += 1
			current = mover.legs[mover.leg]
		end
		local done = mover.leg == #mover.legs and mover.along >= current.length
		local t = math.min(mover.along, current.length)
		local position = current.from + (current.to - current.from) * (t / current.length)
		-- Swing round from the last heading to this leg's over the first few studs.
		local turn = math.clamp(t / math.min(TURN_STUDS, current.length * 0.6), 0, 1)
		turn = turn * turn * (3 - 2 * turn)
		local a0, a1 = angleOf(mover.lastFacing), angleOf(current.facing)
		local diff = (a1 - a0 + math.pi) % (2 * math.pi) - math.pi
		local yaw = a0 + diff * turn
		local frame = lot.pad.CFrame * CFrame.new(position.X, lot.pad.Size.Y / 2, position.Z) * CFrame.Angles(0, yaw, 0)
		for k, p in mover.car.parts do
			p.CFrame = frame * mover.car.offsets[k]
		end
		-- Fade at the driveway end of the trip.
		local alpha = 1
		if mover.fadeIn and mover.leg == 1 then
			alpha = math.clamp(t / FADE_STUDS, 0, 1)
		elseif mover.fadeOut and mover.leg == #mover.legs then
			alpha = math.clamp((current.length - t) / FADE_STUDS, 0, 1)
		end
		setFade(mover.car, alpha)
		if done then
			table.remove(movers, i)
			finish(mover)
		end
	end
	if #movers == 0 then
		stopHeartbeat()
	end
end

-- One coming or going in this car park, if there is room for it.
local function act(lot: Lot)
	if #movers >= maxMoving() or lot.moving > 0 then
		return
	end
	local full, empty = {}, {}
	for index, stall in lot.stalls do
		if stall.gate > 0 and not lot.busy[index] then
			if occupied(lot, index) then
				table.insert(full, index)
			elseif lot.hidden[index] or extraCount < CFG.MaxExtra then
				table.insert(empty, index)
			end
		end
	end
	local leaving = #full > 0 and (#empty == 0 or rng:NextNumber() < CFG.LeaveOdds)
	if leaving then
		leave(lot, full[rng:NextInteger(1, #full)])
	elseif #empty > 0 then
		arrive(lot, empty[rng:NextInteger(1, #empty)])
	end
end

local function check()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local eye = camera.CFrame.Position
	local radius = math.min(CFG.Radius, Config.World.AnimateRadius)
	local now = os.clock()
	for pad, lot in lots do
		local near = pad.Parent ~= nil and (pad.Position - eye).Magnitude < radius
		if near and not lot.active then
			lot.active = true
			scanOriginals(lot)
			lot.nextAt = now + rng:NextNumber(0, CFG.Every[2])
		elseif not near and lot.active then
			reset(lot)
		elseif near and now >= lot.nextAt then
			lot.nextAt = now + rng:NextNumber(CFG.Every[1], CFG.Every[2])
			act(lot)
		end
	end
end

local function add(pad: Instance)
	if not pad:IsA("BasePart") or lots[pad] then
		return
	end
	local stalls, gates = parse(pad)
	if not stalls or not gates or #stalls == 0 or #gates == 0 then
		return
	end
	lots[pad] = {
		pad = pad,
		stalls = stalls,
		gates = gates,
		active = false,
		nextAt = 0,
		originals = {},
		hidden = {},
		extra = {},
		busy = {},
		moving = 0,
	}
end

local function remove(pad: Instance)
	local lot = lots[pad :: BasePart]
	if lot then
		reset(lot)
		lots[pad :: BasePart] = nil
	end
end

function LotLife.start(_controllers)
	if not (CFG and CFG.Enabled) then
		return
	end
	local root = Instance.new("Folder")
	root.Name = "RoadRageLotLife" -- made on this device, so nothing in it replicates
	root.Parent = workspace
	folder = root
	for _, pad in CollectionService:GetTagged(TAG) do
		add(pad)
	end
	CollectionService:GetInstanceAddedSignal(TAG):Connect(add)
	CollectionService:GetInstanceRemovedSignal(TAG):Connect(remove)
	task.spawn(function()
		while true do
			task.wait(CFG.CheckSeconds)
			local ok, err = pcall(check)
			if not ok then
				warn("[RoadRage] Lot life: " .. tostring(err))
			end
		end
	end)
end

return LotLife
