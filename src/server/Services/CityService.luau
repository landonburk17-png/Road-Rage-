--[[
	CityService: runs downtown on the City map: the traffic lights, the exit gates, and the patrol
	that keeps downtown from becoming a way out of the jam.

	Traffic lights. Every road with a Signals attribute has stop lines, each in a group (the City
	map uses NS and EW). The groups take turns: green, amber, a moment of all red, then the next
	group (Config.City). NPCs stop at a red light, and at an amber one when they can stop
	comfortably (TrafficService.setSignal); players can run it if they dare. The lamps on the signal
	heads in Workspace.RoadRage.CitySignals light to match.

	Exit gates. Downtown sits inside the jam's loop, so a free exit would be a way out of the jam.
	With Config.City.ExitsGated, a boom gate closes each exit (road attribute Gate): an invisible
	Block across the ramp stops cars (the arm is only the picture) and NPCs wait behind it. A gate
	opens only when something asks for it: the plan is a match route, where the traffic sends one of
	two matched players through downtown to meet the other. It lifts for everyone there, stays up at
	least GateOpenSeconds, then closes once nobody is under the arm, or GateMaxHoldSeconds later
	regardless (the Block only turns solid again once the way is clear).

	Patrol. Barriers and gates can't cover everything (a launched car, a squeeze past a wall end), so
	twice a second the server checks every driver on a downtown road: they must have come through an
	open gate. Anyone downtown without that pass, or driving an on-ramp backwards up from the jam,
	is put back in the jam where they left it, with a toast. Leaving downtown by an on-ramp is always
	fine, and getting back onto the jam road ends the pass.

	API (server only):
	  CityService.getShortcuts() -> { { exit, fromS, onRamp, toS } }
	      Every exit and on-ramp pair on the main road: the main-road distance where the exit leaves
	      (fromS) and where the on-ramp merges back in (toS). Downtown links every exit to every
	      on-ramp, so one exit is both a shortcut forward (toS > fromS) and a way back (toS < fromS).
	  CityService.openExit(name, seconds?) -> boolean   lifts that exit's gate (false: no such exit)
	  CityService.isExitOpen(name) -> boolean
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local CITY = Config.City
local Effect = Remotes.event("Effect")
local LAMP_ON = {
	Red = Color3.fromRGB(255, 45, 35),
	Amber = Color3.fromRGB(255, 170, 20),
	Green = Color3.fromRGB(40, 235, 90),
}
local LAMP_OFF = Color3.fromRGB(40, 40, 40)
local BOARD_CLOSED = Color3.fromRGB(150, 25, 25)
local BOARD_OPEN = Color3.fromRGB(25, 130, 55)
local GATE_HOLD = 4 -- NPCs stop this many studs before a closed gate
local ARM_LIFT = math.rad(80)
local ARM_TIME = 1.2 -- seconds to lift or lower the arm
local GATE_CHECK = 0.5 -- seconds between "can this gate close yet?" checks
local PATROL_EVERY = 0.5 -- seconds between downtown checks
local PASS_ZONE = 20 -- studs before an open gate from where a driver counts as going through it
local SEND_BACK_EVERY = 3 -- seconds: at most one send-back per player this often
local RETURN_STEP = 20 -- studs to step back when the spot to return a player to is taken
local RETURN_TRIES = 10
local CLOSED_TOAST = "⛔ Downtown's closed! Back into the jam you go 🚗"

local CityService = {}

local signals = {} -- { { road, s, group } }: every stop line
local groups = {} -- signal groups in the order they take turns
local heads = {} -- { { group, lamps = { [lampName] = BasePart } } }
-- [exit name] = { road, s, open, openUntil, closedAt, solidPending, model?, block?, arm?, hinge?,
--                 length?, angle? (NumberValue the arm follows), tween?, board?, label? }
local gates = {}
local exits = {} -- [exit name] = road: ramps that leave the main road
local onRamps = {} -- [road] = distance from which the on-ramp runs right beside the main road
local shortcuts = {}
local passes = {} -- [Player] = true: came downtown through an open gate (or an ungated exit)
local lastMain = {} -- [Player] = { lane, s, at }: their last spot on the jam road
local sentBackAt = {} -- [Player] = os.clock() of their last send-back

--------------------------------------------------------------------------------------------------
-- Traffic lights
--------------------------------------------------------------------------------------------------

local function findSignals()
	local seen = {}
	local function addGroup(group: string)
		if not seen[group] then
			seen[group] = true
			table.insert(groups, group)
		end
	end
	for _, road in RoadNetwork.getRoads() do
		for _, entry in road.signals do
			table.insert(signals, { road = road, s = entry.s, group = entry.group })
			addGroup(entry.group)
		end
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local folder = root and root:FindFirstChild("CitySignals")
	if folder then
		for _, model in folder:GetChildren() do
			local group = model:GetAttribute("SignalGroup")
			if typeof(group) == "string" then
				local lamps = {}
				for name in LAMP_ON do
					local lamp = model:FindFirstChild(name)
					if lamp and lamp:IsA("BasePart") then
						lamps[name] = lamp
					end
				end
				table.insert(heads, { group = group, lamps = lamps })
				addGroup(group)
			end
		end
	end
	table.sort(groups) -- the same order on every server
end

-- green / amber: the group showing that colour (nil = nobody). Everyone else is red. NPCs close
-- to the line when it turns amber carry on; the rest stop (TrafficService.setSignal).
local function showPhase(green: string?, amber: string?)
	for _, signal in signals do
		local state = if signal.group == green then false elseif signal.group == amber then "amber" else "red"
		TrafficService.setSignal(signal.road, signal.s, state)
	end
	for _, head in heads do
		local lit = if head.group == green then "Green" elseif head.group == amber then "Amber" else "Red"
		for name, lamp in head.lamps do
			local on = name == lit
			lamp.Color = if on then LAMP_ON[name] else LAMP_OFF
			lamp.Material = if on then Enum.Material.Neon else Enum.Material.SmoothPlastic
		end
	end
end

local function runLights()
	while true do
		for _, group in groups do
			showPhase(group, nil)
			task.wait(CITY.GreenSeconds)
			showPhase(nil, group)
			task.wait(CITY.AmberSeconds)
			showPhase(nil, nil)
			task.wait(CITY.AllRedSeconds)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Exit gates
--------------------------------------------------------------------------------------------------

local function findGates()
	for _, road in RoadNetwork.getRoads() do
		if road.gateS then
			gates[road.name] = { road = road, s = road.gateS, open = false, openUntil = 0, closedAt = -math.huge, solidPending = false }
		end
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local folder = root and root:FindFirstChild("ExitGates")
	if not folder then
		return
	end
	for _, model in folder:GetChildren() do
		local gate = gates[model:GetAttribute("Road") :: any]
		if gate then
			gate.model = model
			local block = model:FindFirstChild("Block")
			if block and block:IsA("BasePart") then
				gate.block = block
			end
			local arm = model:FindFirstChild("Arm")
			if arm and arm:IsA("BasePart") then
				-- The arm swings up round a hinge at its post end (its +X end). It never collides:
				-- a car's only collider can be a flat chassis low enough to slide under it.
				arm.CanCollide = false
				arm.CanQuery = false
				gate.arm = arm
				gate.length = arm.Size.X
				gate.hinge = arm.CFrame * CFrame.new(arm.Size.X / 2, 0, 0)
				local angle = Instance.new("NumberValue")
				angle.Name = "ArmAngle"
				angle.Changed:Connect(function(value: number)
					arm.CFrame = gate.hinge * CFrame.Angles(0, 0, -value) * CFrame.new(-gate.length / 2, 0, 0)
				end)
				angle.Parent = model
				gate.angle = angle
			end
			local board = model:FindFirstChild("Board")
			if board and board:IsA("BasePart") then
				gate.board = board
				local gui = board:FindFirstChildWhichIsA("SurfaceGui")
				gate.label = gui and gui:FindFirstChildWhichIsA("TextLabel")
			end
		end
	end
end

-- Lifts or lowers the arm from wherever it is now (an open request can catch it coming down).
local function swingArm(gate, open: boolean)
	if not gate.angle then
		return
	end
	if gate.tween then
		gate.tween:Cancel()
	end
	local info = TweenInfo.new(ARM_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	gate.tween = TweenService:Create(gate.angle, info, { Value = if open then ARM_LIFT else 0 })
	gate.tween:Play()
end

local function setOpen(gate, open: boolean)
	gate.open = open
	-- NPCs are held a little before the gate while it's shut.
	TrafficService.setSignal(gate.road, math.max(0, gate.s - GATE_HOLD), not open)
	if gate.board then
		gate.board.Color = if open then BOARD_OPEN else BOARD_CLOSED
	end
	if gate.label then
		gate.label.Text = if open then "✅ OPEN" else "⛔ CLOSED"
	end
	if open then
		gate.solidPending = false
		if gate.block then
			gate.block.CanCollide = false
		end
	else
		gate.closedAt = os.clock()
		gate.solidPending = true -- runGates makes the Block solid once the arm is down and nobody's under it
	end
	swingArm(gate, open)
end

-- Is anything that moves (a car, a player) where the gate closes?
local function underArm(gate): boolean
	local box, size
	if gate.block then
		box, size = gate.block.CFrame, Vector3.new(gate.block.Size.X, gate.block.Size.Y, 8)
	elseif gate.hinge then
		box, size = gate.hinge * CFrame.new(-gate.length / 2, 1, 0), Vector3.new(gate.length + 2, 10, 8)
	else
		return false
	end
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { gate.model }
	for _, hit in workspace:GetPartBoundsInBox(box, size, params) do
		if not hit.Anchored then
			return true
		end
	end
	return false
end

local function runGates()
	while true do
		task.wait(GATE_CHECK)
		local now = os.clock()
		for _, gate in gates do
			if gate.open and now >= gate.openUntil then
				-- Wait for whoever is under the arm, but not forever: parking there mustn't hold the
				-- exit open (the Block stays passable until they move; the patrol still checks).
				if not underArm(gate) or now >= gate.openUntil + CITY.GateMaxHoldSeconds then
					setOpen(gate, false)
				end
			elseif gate.solidPending and (gate.angle == nil or gate.angle.Value < 0.01) and not underArm(gate) then
				gate.solidPending = false
				if gate.block then
					gate.block.CanCollide = true
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Shortcuts
--------------------------------------------------------------------------------------------------

-- Exits are ramps that start beside the main road; on-ramps are ramps that lead onto it.
local function findShortcuts()
	local main = RoadNetwork.getMainRoad()
	if not main then
		return
	end
	local rightLane = main.lanes[#main.lanes] -- ramps leave and join on the right
	local outs, ins = {}, {}
	for _, road in RoadNetwork.getRoads() do
		if road.kind == "ramp" then
			local path = road.lanes[1].path
			local link = road.lanes[1].links[1]
			if link and link.lane.road == main then
				local endPoint = LaneMath.sample(path, path.length)
				table.insert(ins, { name = road.name, s = (LaneMath.project(rightLane.path, endPoint)) })
				-- Walk back from its end while it still runs right beside the main road: drifting onto
				-- that part from the jam is fine, any further back is driving into downtown backwards.
				local from = path.length
				while from > 0 do
					local _, distance = LaneMath.project(rightLane.path, (LaneMath.sample(path, math.max(0, from - 4))))
					if distance >= Config.Map.LaneWidth * 2.5 then
						break
					end
					from = math.max(0, from - 4)
				end
				onRamps[road] = from
			else
				local startPoint = LaneMath.sample(path, 0)
				local s, distance = LaneMath.project(rightLane.path, startPoint)
				if distance < Config.Map.LaneWidth * 3 or gates[road.name] then
					exits[road.name] = road
					table.insert(outs, { name = road.name, s = s })
				end
			end
		end
	end
	for _, out in outs do
		for _, back in ins do
			table.insert(shortcuts, { exit = out.name, fromS = out.s, onRamp = back.name, toS = back.s })
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Patrol: nobody gets downtown without an open gate
--------------------------------------------------------------------------------------------------

-- Puts a player back on the jam road where they last were (or, with no recent spot, the nearest
-- bit of it), never onto roadwork or a paid convoy, and tells them why.
local function sendBack(player: Player, track, now: number)
	if now - (sentBackAt[player] or -math.huge) < SEND_BACK_EVERY then
		return
	end
	sentBackAt[player] = now
	local main = RoadNetwork.getMainRoad()
	local last = lastMain[player]
	local lane, s = nil, 0
	if last and now - last.at < CITY.ReturnMemorySeconds then
		lane, s = last.lane, last.s
	else
		local position = (LaneMath.sample(track.lane.path, track.s))
		local best = math.huge
		for _, candidate in main.lanes do
			local candidateS, distance = LaneMath.project(candidate.path, position)
			if distance < best then
				best, lane, s = distance, candidate, candidateS
			end
		end
	end
	if not lane then
		return
	end
	s = math.clamp(s, 30, math.max(30, lane.path.length - 60))
	local found = false
	for _ = 1, RETURN_TRIES do
		if TrafficService.canPlaceAt(lane, s, RETURN_STEP) then
			found = true
			break
		end
		s = math.max(30, s - RETURN_STEP) -- back, never ahead: no shortcut through here
	end
	if not found then
		return -- a paid roadblock or convoy right there: try again in a moment
	end
	TrafficService.clearSpot(lane, s, RETURN_STEP)
	if VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
		Effect:FireClient(player, "Toast", { text = CLOSED_TOAST })
	end
end

local function patrol()
	local main = RoadNetwork.getMainRoad()
	while true do
		task.wait(PATROL_EVERY)
		local now = os.clock()
		for _, player in Players:GetPlayers() do
			local track = TrafficService.getTrack(player)
			if not track then
				continue
			end
			local road = track.road
			if road == main then
				passes[player] = nil
				lastMain[player] = { lane = track.lane, s = track.s, at = now }
			elseif road.kind ~= "highway" and not passes[player] then
				local gate = gates[road.name]
				if gate then
					-- Through while it was open, or just as the arm came down (between two checks).
					local passable = gate.open or now - gate.closedAt < ARM_TIME + PATROL_EVERY
					if passable and track.s > gate.s - PASS_ZONE then
						passes[player] = true
					elseif track.s > gate.s + 2 then
						sendBack(player, track, now) -- past a shut gate
					end
				elseif exits[road.name] then
					passes[player] = true -- an exit without a gate is always open
				elseif onRamps[road] then
					if track.s < onRamps[road] - 5 then
						sendBack(player, track, now) -- up an on-ramp the wrong way
					end
				else
					sendBack(player, track, now) -- a downtown street, reached some other way
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------------------------

-- Every exit -> on-ramp pair: { exit, fromS, onRamp, toS } (main-road distances). A copy, safe to keep.
function CityService.getShortcuts()
	local list = {}
	for i, shortcut in shortcuts do
		list[i] = table.clone(shortcut)
	end
	return list
end

-- Lifts an exit's gate for at least `seconds` (default Config.City.GateOpenSeconds). Calling it again
-- keeps the gate up longer. An exit without a gate is always open. Returns false if there's no such exit.
function CityService.openExit(name: string, seconds: number?): boolean
	if typeof(name) ~= "string" or not (exits[name] or gates[name]) then
		return false
	end
	local gate = gates[name]
	if not gate then
		return true
	end
	local hold = if typeof(seconds) == "number" and seconds == seconds then math.clamp(seconds, 1, 600) else CITY.GateOpenSeconds
	gate.openUntil = math.max(gate.openUntil, os.clock() + hold)
	if not gate.open then
		setOpen(gate, true)
	end
	return true
end

function CityService.isExitOpen(name: string): boolean
	if typeof(name) ~= "string" or not (exits[name] or gates[name]) then
		return false
	end
	local gate = gates[name]
	return gate == nil or gate.open
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function CityService.init()
	-- TrafficService.init() (earlier in the boot order) has already loaded the roads.
	findSignals()
	findGates()
	findShortcuts()
	for _, gate in gates do
		if CITY.ExitsGated then
			TrafficService.setSignal(gate.road, math.max(0, gate.s - GATE_HOLD), true) -- gates start closed
			if gate.block then
				gate.block.CanCollide = true
			end
		else
			-- Exits aren't gated on this server (a hand-built map may still have gates): they stay up.
			gate.openUntil = math.huge
			setOpen(gate, true)
		end
	end
end

function CityService.start()
	Players.PlayerRemoving:Connect(function(player)
		passes[player] = nil
		lastMain[player] = nil
		sentBackAt[player] = nil
	end)
	if next(gates) ~= nil then
		task.spawn(runGates)
		-- Only a gated downtown is patrolled: with free exits there's nothing to enforce.
		if CITY.ExitsGated and RoadNetwork.getMainRoad() then
			task.spawn(patrol)
		end
	end
	if #groups > 0 then
		runLights()
	end
end

return CityService
