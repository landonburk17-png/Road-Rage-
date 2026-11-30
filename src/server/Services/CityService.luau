--[[
	CityService: runs downtown on the City map: the traffic lights and the exit gates.

	Traffic lights. Every road with a Signals attribute has stop lines, each in a group (the City
	map uses NS and EW). The groups take turns: green, amber, a moment of all red, then the next
	group (Config.City). NPCs stop at a red or amber light (TrafficService.setSignal); players can run
	it if they dare. The lamps on the signal heads in Workspace.RoadRage.CitySignals light to match.

	Exit gates. Downtown sits inside the jam's loop, so a free exit would be a way out of the jam.
	With Config.City.ExitsGated, a boom gate closes each exit (road attribute Gate) and NPCs wait
	behind it. A gate opens only when something asks for it: the plan is a match route, where the
	traffic sends one of two matched players through downtown to meet the other. It lifts for
	everyone there, stays up at least GateOpenSeconds, then closes once nobody is under the arm.

	API (server only):
	  CityService.getShortcuts() -> { { exit, fromS, onRamp, toS } }
	      Every exit and on-ramp pair on the main road: the main-road distance where the exit leaves
	      (fromS) and where the on-ramp merges back in (toS). Downtown links every exit to every
	      on-ramp, so one exit is both a shortcut forward (toS > fromS) and a way back (toS < fromS).
	  CityService.openExit(name, seconds?) -> boolean   lifts that exit's gate (false: no such exit)
	  CityService.isExitOpen(name) -> boolean
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))

local CITY = Config.City
local LAMP_ON = {
	Red = Color3.fromRGB(255, 45, 35),
	Amber = Color3.fromRGB(255, 170, 20),
	Green = Color3.fromRGB(40, 235, 90),
}
local LAMP_OFF = Color3.fromRGB(40, 40, 40)
local BOARD_CLOSED = Color3.fromRGB(150, 25, 25)
local BOARD_OPEN = Color3.fromRGB(25, 130, 55)
local GATE_HOLD = 4 -- NPCs stop this many studs before a closed gate's arm
local ARM_LIFT = math.rad(80)
local ARM_TIME = 1.2 -- seconds to lift or lower the arm
local GATE_CHECK = 0.5 -- seconds between "can this gate close yet?" checks

local CityService = {}

local signals = {} -- { { road, s, group } }: every stop line
local groups = {} -- signal groups in the order they take turns
local heads = {} -- { { group, lamps = { [lampName] = BasePart } } }
local gates = {} -- [exit name] = { road, s, open, openUntil, arm?, closed?, hinge?, length?, board?, label? }
local exits = {} -- [exit name] = road: ramps that leave the main road
local shortcuts = {}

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
	for _, model in if folder then folder:GetChildren() else {} do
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
	table.sort(groups) -- the same order on every server
end

-- green / amber: the group showing that colour (nil = nobody). Everyone else is red.
local function showPhase(green: string?, amber: string?)
	for _, signal in signals do
		TrafficService.setSignal(signal.road, signal.s, signal.group ~= green) -- amber is red for NPCs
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
			gates[road.name] = { road = road, s = road.gateS, open = false, openUntil = 0 }
		end
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local folder = root and root:FindFirstChild("ExitGates")
	if not folder then
		return
	end
	for _, model in folder:GetChildren() do
		local gate = gates[model:GetAttribute("Road") :: any]
		local arm = model:FindFirstChild("Arm")
		if gate and arm and arm:IsA("BasePart") then
			-- The arm swings up round a hinge at its post end (the arm's +X end).
			gate.model = model
			gate.arm = arm
			gate.closed = arm.CFrame
			gate.length = arm.Size.X
			gate.hinge = arm.CFrame * CFrame.new(arm.Size.X / 2, 0, 0)
			local board = model:FindFirstChild("Board")
			if board and board:IsA("BasePart") then
				gate.board = board
				local gui = board:FindFirstChildWhichIsA("SurfaceGui")
				gate.label = gui and gui:FindFirstChildWhichIsA("TextLabel")
			end
		end
	end
end

local function setOpen(gate, open: boolean)
	gate.open = open
	-- NPCs are held a little before the arm while it's down (or coming down).
	TrafficService.setSignal(gate.road, math.max(0, gate.s - GATE_HOLD), not open)
	if gate.board then
		gate.board.Color = if open then BOARD_OPEN else BOARD_CLOSED
	end
	if gate.label then
		gate.label.Text = if open then "✅ OPEN" else "⛔ CLOSED"
	end
	local arm = gate.arm
	if not arm then
		return
	end
	local target = if open then gate.hinge * CFrame.Angles(0, 0, -ARM_LIFT) * CFrame.new(-gate.length / 2, 0, 0) else gate.closed
	if open then
		arm.CanCollide = false -- drive under it while it's still going up
	end
	local tween = TweenService:Create(arm, TweenInfo.new(ARM_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { CFrame = target })
	tween.Completed:Connect(function(state)
		if state == Enum.PlaybackState.Completed and not gate.open then
			arm.CanCollide = true
		end
	end)
	tween:Play()
end

-- Is anything that moves (a car, a player) under where the arm comes down?
local function underArm(gate): boolean
	if not gate.arm then
		return false
	end
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { gate.model }
	local box = gate.closed * CFrame.new(0, 1, 0)
	for _, hit in workspace:GetPartBoundsInBox(box, Vector3.new(gate.length + 2, 10, 10), params) do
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
			if gate.open and now >= gate.openUntil and not underArm(gate) then
				setOpen(gate, false)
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
	if typeof(name) ~= "string" or not exits[name] then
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
	if not exits[name] then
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
		TrafficService.setSignal(gate.road, math.max(0, gate.s - GATE_HOLD), true) -- gates start closed
	end
end

function CityService.start()
	if next(gates) ~= nil then
		task.spawn(runGates)
	end
	if #groups > 0 then
		runLights()
	end
end

return CityService
