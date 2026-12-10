--[[
	CityService: runs downtown on the City map: the traffic lights, the exit gates, and the patrol
	that keeps downtown from becoming a way out of the jam.

	Traffic lights. Every road with a Signals attribute has stop lines, each in a group (the City
	map uses NS and EW). The groups take turns: green, amber, a moment of all red, then the next
	group (Config.City). NPCs stop at a red light, and at an amber one when they can stop
	comfortably (TrafficService.setSignal); players can run it if they dare. The lamps on the signal
	heads in Workspace.RoadRage.CitySignals light to match.

	Exit gates. Off by default since 2026-12-05: the cities are part of the normal traffic loop, so
	every exit is open and there is no patrol (Config.City.ExitsGated = false). The rest of this
	section is how it works with ExitsGated on. With Config.City.ExitsGated, a boom gate closes each exit (road attribute Gate): an invisible
	Block across the ramp stops cars (the arm is only the picture) and NPCs wait behind it. A gate
	opens only when something asks for it: the plan is a match route, where the traffic sends one of
	two matched players through downtown to meet the other. It lifts for everyone there, stays up at
	least GateOpenSeconds, then closes once nobody is under the arm, or GateMaxHoldSeconds later
	regardless (the Block only turns solid again once the way is clear).

	Left-hand ramps. A ramp may leave or join the jam on either side (Uptown's do both), so nothing
	here takes "the right lane" as the ramp's lane: an exit is measured against the jam lane nearest
	its start, an on-ramp against the lane its link merges into, and a driver on a ramp lane beside
	the jam is paced by, and put back into, the jam lane nearest them.

	Patrol. Barriers and gates can't cover everything (a launched car, a squeeze past a wall end), so
	twice a second the server checks every driver on a downtown road: they must have come through an
	open gate. Anyone downtown without that pass, or driving an on-ramp backwards up from the jam,
	is put back in the jam where they left it, with a toast. Leaving downtown by an on-ramp is always
	fine, and getting back onto the jam road ends the pass.

	API (server only):
	  CityService.getShortcuts() -> { { exit, fromS, onRamp, toS, forward, district } }
	      Every exit and on-ramp pair on the main road: the main-road distance where the exit leaves
	      (fromS) and where the on-ramp merges back in (toS). A city links every exit to every
	      on-ramp, so one exit is both a shortcut forward (toS > fromS) and a way back (toS < fromS).
	      Only exits and on-ramps of the same district (road.district: Downtown, Uptown) are paired:
	      the two cities aren't joined by streets, so there is no route from one's exit to the other's.
	      `forward` is how far along the main road the on-ramp is past the exit: toS - fromS on an
	      open road (negative for a way back). On a loop main road there is no "back", only further
	      round, so it is the distance going forward round the ring, [0, length), and toS < fromS
	      just means the on-ramp is past the lap line: compare with `forward`, not toS and fromS.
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
local RETURN_PLAYER_GAP = 24 -- studs: never return a car this close to another player's car in that lane
local CLOSED_TOAST = "⛔ Downtown's closed! Back into the jam you go 🚗"
local SIDE_TOAST = "🚧 No skipping the jam on the ramp lane! Back where you were 🚗"
local SIDE_SPEED_RADIUS = 30 -- studs either side: the cars right beside a driver set the jam's pace
local SIDE_LINK_SECONDS = 3 -- a side run counts from where they left the jam only if that was this recent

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
local justPlaced = {} -- { { lane, s, at } }: where players were just put back (their tracks lag a moment)
local lastMain = {} -- [Player] = { lane, s, at }: their last spot on the jam road
local sentBackAt = {} -- [Player] = os.clock() of their last send-back
local sideRuns = {} -- [Player] = { s, at, lane? }: how far along the jam a driver beside it (on a ramp lane) may
-- be; lane is the jam lane beside them (the side the ramp is on), where they go back to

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

-- The main-road lane nearest a point, with the distance along it and how far off it the point is.
-- Ramps can run on either side of the jam: this is the edge lane on the ramp's side.
local function nearestMainLane(main, point: Vector3)
	local bestLane, bestS, bestDistance = main.lanes[#main.lanes], 0, math.huge
	for _, lane in main.lanes do
		local s, distance = LaneMath.project(lane.path, point)
		if distance < bestDistance then
			bestLane, bestS, bestDistance = lane, s, distance
		end
	end
	return bestLane, bestS, bestDistance
end

-- Exits are ramps that start beside the main road; on-ramps are ramps that lead onto it. Either may
-- be on the left or the right of it.
local function findShortcuts()
	local main = RoadNetwork.getMainRoad()
	if not main then
		return
	end
	local outs, ins = {}, {}
	for _, road in RoadNetwork.getRoads() do
		if road.kind == "ramp" then
			-- A multi-lane ramp hands over from one lane only (road.exitLane): measure an on-ramp with
			-- that one.
			local feed = road.lanes[road.exitLane or 1]
			local path = feed.path
			local link = feed.links[1]
			local district = road.district or "Downtown"
			if link and link.lane.road == main then
				-- Measured against the lane it merges into: the right lane for a right-hand on-ramp,
				-- lane 1 for one that joins from the left (NextLane "left").
				local mergeLane = link.lane
				local endPoint = LaneMath.sample(path, path.length)
				table.insert(ins, { name = road.name, s = (LaneMath.project(mergeLane.path, endPoint)), district = district })
				-- Walk back from its end while it still runs right beside the main road: drifting onto
				-- that part from the jam is fine, any further back is driving into the city backwards.
				local from = path.length
				while from > 0 do
					local _, distance = LaneMath.project(mergeLane.path, (LaneMath.sample(path, math.max(0, from - 4))))
					if distance >= Config.Map.LaneWidth * 2.5 then
						break
					end
					from = math.max(0, from - 4)
				end
				onRamps[road] = from
			else
				-- An exit leaves from whichever lane starts nearest the main road (on Uptown's
				-- four-lane links that's the shoulder lane, not the exit lane at the far end).
				local s, distance = 0, math.huge
				for _, lane in road.lanes do
					local _, laneS, laneDistance = nearestMainLane(main, (LaneMath.sample(lane.path, 0)))
					if laneDistance < distance then
						s, distance = laneS, laneDistance
					end
				end
				if distance < Config.Map.LaneWidth * 3 or gates[road.name] then
					exits[road.name] = road
					table.insert(outs, { name = road.name, s = s, district = district })
				end
			end
		end
	end
	local ring = main.lanes[1].path -- (every lane shares one distance axis, so one lap length)
	for _, out in outs do
		for _, back in ins do
			if out.district == back.district then
				table.insert(shortcuts, {
					exit = out.name,
					fromS = out.s,
					onRamp = back.name,
					toS = back.s,
					-- (on a loop the on-ramp may be past the lap line, where toS - fromS is meaningless)
					forward = LaneMath.ahead(ring, out.s, back.s),
					district = out.district,
				})
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Patrol: nobody gets downtown without an open gate
--------------------------------------------------------------------------------------------------

-- Is another player's car in this lane within RETURN_PLAYER_GAP of distance s? Counts the spots
-- other players were put back at a moment ago, before their tracks catch up.
local function playerNear(lane, s: number, exclude: Player, now: number): boolean
	for _, spot in justPlaced do
		-- (delta: on a loop a spot just past the lap line is near one just before it)
		if spot.lane == lane and now - spot.at < 2 and math.abs(LaneMath.delta(lane.path, spot.s, s)) < RETURN_PLAYER_GAP then
			return true
		end
	end
	for _, other in Players:GetPlayers() do
		if other ~= exclude then
			local track = TrafficService.getTrack(other)
			if
				track
				and track.lane == lane
				and math.abs(LaneMath.delta(lane.path, s, track.s + track.v * (now - track.at))) < RETURN_PLAYER_GAP
			then
				return true
			end
		end
	end
	return false
end

-- Puts a player back on the jam road where they last were (or, with no recent spot, the nearest
-- bit of it), and tells them why. `target` ({ lane, s }, optional) puts them there instead (then
-- `track` may be nil). Never onto roadwork, a train, a paid convoy or another player's car: it tries
-- every lane at that distance, then steps back (never ahead: no shortcut through here) until a spot
-- is free: toward the start of an open road, or back round a loop (across the lap line if need be)
-- for at most one lap.
local function sendBack(player: Player, track, now: number, message: string?, target)
	if now - (sentBackAt[player] or -math.huge) < SEND_BACK_EVERY then
		return
	end
	local main = RoadNetwork.getMainRoad()
	local last = lastMain[player]
	local first, s = nil, 0
	if target then
		first, s = target.lane, target.s
	elseif last and now - last.at < CITY.ReturnMemorySeconds then
		first, s = last.lane, last.s
		local run = sideRuns[player]
		if run then
			-- Mid side run: never ahead of that allowance (their last spot may be). "Ahead" by the
			-- short way round, so it still holds when the two are either side of a loop's lap line.
			if LaneMath.delta(first.path, s, run.s) < 0 then
				s = run.s
			end
		end
	elseif track then
		local position = (LaneMath.sample(track.lane.path, track.s))
		local best = math.huge
		for _, candidate in main.lanes do
			local candidateS, distance = LaneMath.project(candidate.path, position)
			if distance < best then
				best, first, s = distance, candidate, candidateS
			end
		end
	end
	if not first then
		return
	end
	local lanes = { first } -- their own lane first; every lane shares one distance axis
	for _, lane in first.road.lanes do
		if lane ~= first then
			table.insert(lanes, lane)
		end
	end
	local path = first.path
	-- A loop has no ends to keep clear of: the spot only has to be a real distance on the ring.
	s = if path.loop then LaneMath.wrap(path, s) else math.clamp(s, 30, math.max(30, path.length - 60))
	local spotLane = nil
	-- On a loop "back" never reaches a start, so the walk is counted and stops short of a full lap
	-- (one more step would be the spot it began at).
	local back, maxBack = 0, if path.loop then path.length - RETURN_STEP else math.huge
	while true do
		for _, lane in lanes do
			if TrafficService.canPlaceAt(lane, s, RETURN_STEP) and not playerNear(lane, s, player, now) then
				spotLane = lane
				break
			end
		end
		if spotLane or (not path.loop and s <= 30) or back >= maxBack then
			break
		end
		back += RETURN_STEP
		s = if path.loop then LaneMath.wrap(path, s - RETURN_STEP) else math.max(30, s - RETURN_STEP)
	end
	if not spotLane then
		return -- nowhere free all the way back to the start (a whole lap, on a loop): try again on the next check
	end
	TrafficService.clearSpot(spotLane, s, RETURN_STEP)
	if VehicleService.placeOnLane(player, LaneMath.cframeAt(spotLane.path, s)) then
		sentBackAt[player] = now
		for i = #justPlaced, 1, -1 do
			if now - justPlaced[i].at >= 2 then
				table.remove(justPlaced, i)
			end
		end
		table.insert(justPlaced, { lane = spotLane, s = s, at = now })
		Effect:FireClient(player, "Toast", { text = message or CLOSED_TOAST })
	end
end

-- On a ramp lane right beside the jam without a pass (an exit before its shut gate, an on-ramp's last
-- stretch: they share the jam's asphalt) a driver may roll along with the jam, but not drive past it,
-- or that lane would be a way round the traffic. Their allowance (a side run) starts where they left
-- the jam and grows as fast as the jam beside them is really moving (a queue behind roadwork counts
-- as stopped); more than SideLaneSlack past it and they go back to it. It follows them onto the
-- shoulder past the ramp's end and back into the jam: they're only let go once they're level with it.

-- Starts a side run for a driver at (road, s) along the jam, beside its lane `sideLane` (optional).
local function startRun(player: Player, road, s: number, now: number, sideLane)
	local left = lastMain[player]
	local run
	if left and left.lane.road == road and now - left.at <= SIDE_LINK_SECONDS then
		-- From where they left the jam, with the clock from then too, so the jam's movement since counts.
		-- (The further back of the two by the short way round, kept as a real distance on a loop.)
		local path = road.lanes[1].path
		run = { s = LaneMath.wrap(path, math.min(LaneMath.near(path, s, left.s), s)), at = left.at }
	else
		run = { s = s, at = now } -- (not straight from the jam: from here)
	end
	run.lane = sideLane
	sideRuns[player] = run
	return run
end

-- Is this driver free to pass the jam right now: with their traffic wall open (DRIVE AWAY, Rage
-- Mode, a Siren, a Nitro, a match), or moved by the server since the run was last checked (a match
-- shuffle, a Helicopter, a send-back; not an unstick, which leaves them where they were)? Then their allowance just moves up to them.
local function freeToPass(player: Player, run, now: number): boolean
	return TrafficService.isWallOpen(player) or VehicleService.secondsSinceRelocation(player) <= now - run.at
end

-- Moves the run on to now and enforces it for a driver at (road, s) along the jam. `lenient`: only
-- keep counting (an exit's gate is up, so they may be heading through it). `sideLane`: the jam lane
-- nearest them (the ramp's side: lane 1 beside a left-hand ramp), remembered on the run; it sets the
-- pace and is where they go back to. `paceLane`: the lane whose traffic sets the pace instead (back
-- in the jam, their own lane).
local function checkRun(player: Player, run, road, s: number, now: number, lenient: boolean, track, paceLane, sideLane)
	-- run.s is kept as a real distance on the road (wrapped on a loop), so "past the allowance" is
	-- always asked with the driver's distance brought next to it: across a loop's lap line the raw
	-- numbers are a whole lap apart.
	local path = road.lanes[1].path
	if freeToPass(player, run, now) then
		if LaneMath.near(path, run.s, s) > run.s then
			run.s = s
		end
		run.at = now
		return
	end
	if sideLane and sideLane.road == road then
		run.lane = sideLane
	end
	-- The lane the ramp runs beside: the one they were last seen next to, else the right lane (where
	-- every ramp ran before left-hand ones).
	local lane = if run.lane and run.lane.road == road then run.lane else road.lanes[#road.lanes]
	run.s = LaneMath.wrap(path, run.s + TrafficService.trafficSpeedAt(paceLane or lane, s, SIDE_SPEED_RADIUS) * (now - run.at))
	run.at = now
	if not lenient and LaneMath.near(path, run.s, s) > run.s + CITY.SideLaneSlack then
		-- Back level with the jam beside them: no gain, and no more than that as a penalty.
		sendBack(player, track, now, SIDE_TOAST, { lane = lane, s = run.s })
	end
end

-- A driver without a pass on a ramp lane: their side run, if that lane runs beside the jam here.
local function checkSideRun(player: Player, track, now: number, lenient: boolean)
	local road, s, sideLane = TrafficService.jamSpot(track)
	if not road then
		return -- not beside the jam here (round a ramp's bend): the patrol's other rules apply
	end
	local run = sideRuns[player] or startRun(player, road, s, now, sideLane)
	checkRun(player, run, road, s, now, lenient, track, nil, sideLane)
end

local function patrol()
	local main = RoadNetwork.getMainRoad()
	while true do
		task.wait(PATROL_EVERY)
		local now = os.clock()
		for _, player in Players:GetPlayers() do
			local track = TrafficService.getTrack(player)
			local run = sideRuns[player]
			if not track then
				-- Off the lanes partway through a side run (out on the shoulder past a ramp's end, say):
				-- still beside the jam, so still held to it. Gone from beside it (a RESET), the run ends.
				if run then
					local _, root = VehicleService.getVehicle(player)
					local road, s, sideLane = nil, nil, nil
					if root then
						road, s, sideLane = TrafficService.jamSpotAt(root.Position)
					end
					if road then
						-- (With a pass from an open gate it only keeps counting: a jump at the gate isn't a skip.)
						checkRun(player, run, road, s, now, passes[player] == true, nil, nil, sideLane)
					else
						sideRuns[player] = nil
					end
				end
				continue
			end
			local road = track.road
			if road == main then
				if run then
					-- Back in the jam from a side run: let go only once level with it (SideLaneRelease), so a
					-- dash along the ramp lane and a swerve back in (or onto the shoulder and back), or a run
					-- of them, keeps no gain. Meanwhile it moves at the pace of their own lane.
					-- In a pocket the walls bound how far they can go, and moving about in it is fine: let go.
					if freeToPass(player, run, now) or TrafficService.getWall(player) == "pocket" or TrafficService.getWall(player) == "room" then
						sideRuns[player] = nil
					else
						checkRun(player, run, road, track.s, now, false, track, track.lane)
						-- (Their distance next to the allowance's: see checkRun.)
						local mine = LaneMath.near(track.lane.path, run.s, track.s)
						if mine > run.s + CITY.SideLaneSlack then
							continue -- (sent back, or will be once the send-back throttle allows)
						end
						if mine <= run.s + CITY.SideLaneRelease then
							sideRuns[player] = nil
						end
					end
				end
				passes[player] = nil
				lastMain[player] = { lane = track.lane, s = track.s, at = now }
			elseif run and passes[player] and road.kind ~= "highway" then
				-- Through an open gate, but their run stays until the ramp leaves the jam's side: swerving
				-- back into the jam from the pass zone is still held to it.
				local jamRoad, jamS, sideLane = TrafficService.jamSpot(track)
				if jamRoad then
					checkRun(player, run, jamRoad, jamS, now, true, track, nil, sideLane) -- keeps counting, never sends back
				else
					sideRuns[player] = nil
				end
			elseif road.kind ~= "highway" and not passes[player] then
				local gate = gates[road.name]
				if gate then
					-- Through while it was open, or just as the arm came down (between two checks).
					local passable = gate.open or now - gate.closedAt < ARM_TIME + PATROL_EVERY
					if passable and track.s > gate.s - PASS_ZONE then
						passes[player] = true
					elseif track.s > gate.s + 2 then
						sendBack(player, track, now) -- past a shut gate
					else
						-- No driving past the jam on the exit lane. While the gate's up they may be heading
						-- through it, so the allowance only keeps counting (back into the jam, it's enforced).
						checkSideRun(player, track, now, passable)
					end
				elseif exits[road.name] then
					passes[player] = true -- an exit without a gate is always open
				elseif onRamps[road] then
					if track.s < onRamps[road] - 5 then
						sendBack(player, track, now) -- up an on-ramp the wrong way
					else
						checkSideRun(player, track, now, false) -- or past the jam on its last stretch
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
		sideRuns[player] = nil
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
