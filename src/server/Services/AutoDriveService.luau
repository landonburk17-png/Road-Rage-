--[[
	AutoDriveService: 🚗 AUTO DRIVE. Your car crawls along with the jam by itself, so you can talk.

	Turn it on and the server steers your car down the middle of its lane, matches the jam's speed
	and keeps a safe gap to whatever is ahead (NPC, another player, roadwork, a train). Touch the
	drive controls (whatever the host game sends as "input": WASD and the arrow keys today) and
	you have the wheel back at once. It never changes lanes and never chooses where you go: the traffic still decides that
	(DRIVE AWAY, matches and shuffles move you exactly as before, and Auto Drive carries on from
	wherever you land).

	How it drives a Road_Rage_V2 car
	  The host script simulates each car on the server: every Heartbeat it writes the car's
	  VectorForce (speed) and AngularVelocity (steering) from the driver's last WASD input. We write
	  the same two constraints in PreSimulation, which runs after that Heartbeat and before the next
	  physics step, so for an auto-driving car our values are the ones the physics uses, with the
	  host's own formula (force = speed error * mass * 2.5, the same upright correction). Nothing in
	  the host script changes, and when Auto Drive is off we write nothing at all.

	Handing control back
	  We listen (read only) to the host's RoadRageEvent: any non-zero "input" (keyboard, gamepad and
	  touch all arrive there) or a "reset" turns Auto Drive off on the spot. The host's CHAOS still
	  lands on an auto-driver: a Spin is left alone while it lasts, and a Brake / EMP aimed at them
	  (from within the host's ability range) pauses Auto Drive for the host's stop time so the car
	  really stops.

	Fair play (Config.AutoDrive)
	  - Never during a commute race: a car that finishes the commute by itself is an AFK payout.
	  - Turns itself off after MaxMinutes, and can't come back on until the player has driven
	    themselves again, so nobody idles all night earning the host's driving cash.
	  - Speed never above MaxSpeed (the jam's crawl) and never above the jam's own speed there.
	  - Only for server-simulated cars (Road_Rage_V2's). A car whose physics the client owns can't be
	    driven from here, so the button answers "not available in this car".

	Server authoritative: the client only sends JamAction("autodrive", true / false), through
	JamAction's type check and rate limit (and our own toggle limit). Where the car goes, how fast and
	when it stops are decided here.

	Pillars: 5 (fun without voice or a keyboard: phone players crawl hands-free and use quick chat),
	2 (you can actually look at the frenemy beside you). The 10-second clip: two players hands-off,
	arguing through open windows while their cars inch along by themselves.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local Services = script.Parent
local CommuteService = require(Services:WaitForChild("CommuteService"))
local JamService = require(Services:WaitForChild("JamService"))
local TrafficService = require(Services:WaitForChild("TrafficService"))
local VehicleService = require(Services:WaitForChild("VehicleService"))
local RateLimiter = require(Services.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))

local AC = Config.AutoDrive

local AutoDriveService = {}

-- [Player] = {
--   since, lane, s, speed (target, studs/s), yaw (target rad/s),
--   pausedUntil (Brake/EMP), lastPauseAt, progressS, progressAt (stuck check)
-- }
local drivers = {}
local mustDrive = {} -- [Player] = true after a timeout, until they send real drive input
local toggleLimit = RateLimiter.new(3, 2)
local senseList = {} -- folders that can hold something in front of us (refreshSenseList)
local castParams = RaycastParams.new()
castParams.FilterType = Enum.RaycastFilterType.Include
local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude

-- What can be in front of us: NPC traffic, player cars, paid roadwork and freight trains.
-- Refreshed once a second, because roadwork and trains come and go.
local function refreshSenseList()
	local list = {}
	local root = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	for _, child in root:GetChildren() do
		if table.find(AC.SenseFolders, child.Name) then
			table.insert(list, child)
		end
	end
	if root ~= workspace then
		for _, child in workspace:GetChildren() do
			if table.find(AC.SenseFolders, child.Name) then
				table.insert(list, child)
			end
		end
	end
	senseList = list
end

-- The constraints the host's arcade rig drives the car with, or nil for any other car kit.
local function rigOf(root: BasePart): (VectorForce?, AngularVelocity?)
	return root:FindFirstChildOfClass("VectorForce"), root:FindFirstChildOfClass("AngularVelocity")
end

local function notify(player: Player, data)
	Remotes.event("JamEvent"):FireClient(player, "AutoDrive", data)
end

local function stop(player: Player, reason: string)
	if not drivers[player] then
		return
	end
	drivers[player] = nil
	-- The host writes its own values again from the next Heartbeat on; nothing to restore.
	notify(player, { on = false, reason = reason })
end

-- Why this player can't use Auto Drive right now, or nil if they can.
local function blocker(player: Player): string?
	local model, root = VehicleService.getVehicle(player)
	if not model or not root then
		return "nocar"
	end
	local force, turn = rigOf(root)
	if not force or not turn or not VehicleService.isServerOwned(root) then
		return "unsupported"
	end
	if not TrafficService.getTrack(player) then
		return "offroad"
	end
	if CommuteService.getRunInfo(player).state == "driving" then
		return "commute"
	end
	if mustDrive[player] then
		return "drivefirst"
	end
	return nil
end

local function start(player: Player)
	if drivers[player] then
		return
	end
	local reason = blocker(player)
	if reason then
		notify(player, { on = false, reason = reason })
		return
	end
	local now = os.clock()
	drivers[player] = {
		since = now,
		speed = 0,
		yaw = 0,
		pausedUntil = 0,
		spinUntil = 0,
		lastPauseAt = -math.huge,
		progressS = nil,
		progressAt = now,
	}
	notify(player, { on = true, minutes = AC.MaxMinutes })
end

local function onToggle(player: Player, arg: any)
	if typeof(arg) ~= "boolean" or not toggleLimit:allow(player) then
		return
	end
	if arg then
		start(player)
	else
		stop(player, "off")
	end
end

-- Signed angle (radians) to turn `from` into `to` around +Y. Positive = turn left, the same sign
-- as AngularVelocity.Y.
local function signedYaw(from: Vector3, to: Vector3): number
	return math.atan2(from.Z * to.X - from.X * to.Z, from.X * to.X + from.Z * to.Z)
end

local function flat(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.new(0, 0, -1)
end

-- Free road ahead of the front bumper, measured along the lane (so it follows bends), up to
-- AC.SenseRange. A few short box casts from lane point to lane point.
local function gapAhead(lane, s: number, half: number, lateral: number, model: Model): number
	local path = lane.path
	-- Our own car is in RageCars: cast through every folder except it, plus every OTHER player car.
	-- The cast starts at our own centre (inside our excluded car) because a box cast ignores parts it
	-- already overlaps when it starts: starting at the bumper would miss a car right on it.
	local include = {}
	for _, inst in senseList do
		if model:IsDescendantOf(inst) then
			for _, child in inst:GetChildren() do
				if child ~= model then
					table.insert(include, child)
				end
			end
		else
			table.insert(include, inst)
		end
	end
	castParams.FilterDescendantsInstances = include
	local frontS = s + half
	local step = (AC.SenseRange + half) / AC.SenseSegments
	local width = Config.Map.LaneWidth * AC.SenseWidth
	local size = Vector3.new(width, AC.SenseHeight, 1)
	local fromS = s
	for _ = 1, AC.SenseSegments do
		local toS = math.min(fromS + step, path.length - 0.5)
		if toS <= fromS + 0.1 then
			break
		end
		local a = LaneMath.cframeAt(path, fromS, lateral, AC.SenseHeight / 2 + 0.5)
		local b = LaneMath.cframeAt(path, toS, lateral, AC.SenseHeight / 2 + 0.5)
		local offset = b.Position - a.Position
		if offset.Magnitude > 0.1 then
			local hit = workspace:Blockcast(CFrame.lookAt(a.Position, b.Position), size, offset, castParams)
			if hit then
				return math.max(0, (fromS - frontS) + hit.Distance)
			end
		end
		fromS = toS
	end
	return math.max(0, fromS - frontS)
end

-- 10 Hz: work out where to steer and how fast to go. Cheap enough for a full server.
local function plan(player: Player, d, now: number)
	local reason = blocker(player)
	if reason and reason ~= "drivefirst" then
		stop(player, reason)
		return
	end
	if now - d.since > AC.MaxMinutes * 60 then
		mustDrive[player] = true
		stop(player, "timeout")
		return
	end
	if now < d.spinUntil then
		return -- spun by CHAOS: don't call that "wrong way", let the spin finish
	end
	local model, root = VehicleService.getVehicle(player)
	local track = TrafficService.getTrack(player)
	if not model or not root or not track then
		return
	end
	local lane = track.lane
	local path = lane.path
	-- Our own projection: track.s can be up to TrackInterval old.
	local s = (LaneMath.project(path, root.Position))
	local centre, forward = LaneMath.sample(path, s)
	local heading = flat(root.CFrame.LookVector)
	local laneDir = flat(forward)
	if math.abs(signedYaw(heading, laneDir)) > math.rad(AC.WrongWayDegrees) then
		stop(player, "wrongway")
		return
	end

	-- Steering: aim at a point on the lane centre a little ahead (pure pursuit). The look-ahead
	-- grows with speed so the car doesn't weave.
	local planar = root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
	local speed = planar.Magnitude
	local lookS = math.min(s + math.clamp(AC.LookAhead + speed * AC.LookAheadPerSpeed, AC.LookAhead, AC.LookAheadMax), path.length - 0.5)
	local aim = (LaneMath.sample(path, lookS))
	local toAim = flat(aim - root.Position)
	d.yaw = math.clamp(signedYaw(heading, toAim) * AC.SteerGain, -AC.MaxYawRate, AC.MaxYawRate)

	-- Speed: the jam's own crawl here, capped, and eased off by the gap to whatever is ahead.
	local half = VehicleService.getLength(model) / 2
	local right = laneDir:Cross(Vector3.yAxis)
	local lateral = (root.Position - centre):Dot(right)
	local gap = gapAhead(lane, s, half, lateral, model)
	local cap = math.min(AC.MaxSpeed, TrafficService.crawlSpeedAt(lane, s) + AC.CrawlMargin)
	local target = math.clamp((gap - AC.StopGap) * AC.GapGain, 0, cap)
	if s >= path.length - AC.EndMargin then
		target = 0 -- end of the road: stop rather than drive off it
	end
	d.speed = target
	d.lane = lane

	-- Stuck (wedged on a kerb, pinned by a wreck): give the wheel back instead of pushing forever.
	if target < AC.StuckSpeed or not d.progressS or s - d.progressS > AC.StuckDistance then
		d.progressS, d.progressAt = s, now
	elseif now - d.progressAt > AC.StuckSeconds then
		stop(player, "stuck")
	end
end

-- Every physics step: write the host rig's two constraints from the plan (see the header).
local function drive(player: Player, d, now: number)
	if now < d.pausedUntil then
		return -- Brake / EMP: let the host's own stop play out
	end
	local model, root = VehicleService.getVehicle(player)
	if not model or not root then
		return
	end
	local force, turn = rigOf(root)
	if not force or not turn then
		return
	end
	if not force.Enabled or not turn.Enabled or math.abs(turn.AngularVelocity.Y - AC.HostSpinYaw) < 0.01 then
		-- A sabotage push/spin has paused the rig (VehicleService.pauseConstraints), or the host's
		-- CHAOS Spin is running: don't steer out of it, and give the car a moment to settle after.
		d.spinUntil = now + AC.SpinSettle
		return
	end
	local forward = flat(root.CFrame.LookVector)
	local planar = root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
	groundParams.FilterDescendantsInstances = { model }
	local grounded = workspace:Raycast(root.Position, Vector3.new(0, -AC.GroundProbe, 0), groundParams) ~= nil
	local delta = forward * d.speed - planar
	force.Force = if grounded then delta * root.AssemblyMass * AC.Accel else Vector3.zero
	local correction = root.CFrame.UpVector:Cross(Vector3.yAxis) * AC.UprightGain
	-- Same speed scaling as the host's steering: no turning on the spot.
	local yaw = d.yaw * math.clamp(planar.Magnitude / AC.FullSteerSpeed, AC.MinSteerFactor, 1)
	turn.AngularVelocity = Vector3.new(correction.X, yaw, correction.Z)
end

-- The host's RoadRageEvent, read only: driver input hands control back; Brake / EMP pause us.
local function watchHost()
	local name = Config.Integration.HornRemoteName
	if name == "" then
		return
	end
	local remote = ReplicatedStorage:WaitForChild(name, 30)
	if not remote or not remote:IsA("RemoteEvent") then
		return
	end
	remote.OnServerEvent:Connect(function(player, action, a, b)
		if action == "input" then
			if typeof(a) == "number" and typeof(b) == "number" and a == a and b == b then
				if math.abs(a) > AC.InputDeadzone or math.abs(b) > AC.InputDeadzone then
					mustDrive[player] = nil -- they drove themselves: Auto Drive may come back on
					stop(player, "input")
				end
			end
		elseif action == "reset" then
			stop(player, "reset")
		elseif action == "ability" and typeof(a) == "string" and typeof(b) == "number" and b == b then
			local pause = AC.HostStopSeconds[a]
			local target = Players:GetPlayerByUserId(b)
			local d = target and target ~= player and drivers[target]
			local _, fromRoot = VehicleService.getVehicle(player)
			local _, toRoot = if target then VehicleService.getVehicle(target) else nil
			local inRange = fromRoot and toRoot and (fromRoot.Position - toRoot.Position).Magnitude <= AC.HostAbilityRange
			if pause and d and inRange then
				-- We can't see whether the host accepted it (cash, protection), so a spammer with no cash
				-- could fake it: one pause per target per PauseCooldown keeps that harmless.
				local now = os.clock()
				if now - d.lastPauseAt >= AC.PauseCooldown then
					d.lastPauseAt = now
					d.pausedUntil = now + pause
				end
			end
		end
	end)
end

-- For StateService's HUD packet: nil when the feature is off.
function AutoDriveService.getState(player: Player)
	if not AC.Enabled then
		return nil
	end
	local d = drivers[player]
	if not d then
		return { on = false }
	end
	return { on = true, left = math.max(0, math.floor(AC.MaxMinutes * 60 - (os.clock() - d.since))) }
end

function AutoDriveService.isOn(player: Player): boolean
	return drivers[player] ~= nil
end

function AutoDriveService.init()
	if not AC.Enabled then
		return
	end
	JamService.registerAction("autodrive", onToggle)
end

function AutoDriveService.start()
	if not AC.Enabled then
		return
	end
	Players.PlayerRemoving:Connect(function(player)
		drivers[player] = nil
	end)
	task.spawn(watchHost)
	refreshSenseList()
	local planAcc, senseAcc = 0, 0
	RunService.PreSimulation:Connect(function(dt)
		if next(drivers) == nil then
			return
		end
		local now = os.clock()
		senseAcc += dt
		if senseAcc >= 1 then
			senseAcc = 0
			refreshSenseList()
		end
		planAcc += dt
		local replan = planAcc >= 1 / AC.PlanHz
		if replan then
			planAcc = 0
		end
		for player, d in drivers do
			if replan then
				local ok, err = pcall(plan, player, d, now)
				if not ok then
					warn("[RoadRage] Auto Drive failed: " .. tostring(err))
					stop(player, "error")
				end
			end
			if drivers[player] then
				drive(player, d, now)
			end
		end
	end)
end

return AutoDriveService
