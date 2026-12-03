--[[
	CommuteService: the core loop. Start a commute, beat the clock to work, get paid.

	Flow: the player taps START COMMUTE -> their car drops in behind the on-ramp line ("staged")
	-> crossing Workspace.RoadRage.StartLine starts the timer ("driving")
	-> crossing FinishLine pays out and posts the time.
	Also keeps live standings, which sabotage targeting ("Leader", "Ahead", "Behind") uses.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local GarageService = require(script.Parent:WaitForChild("GarageService")) -- collection stats (car unlocks)
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local CC = Config.Commute

local CommuteService = {}

local road = nil
local startS, finishS = 0, 0
local runs = {} -- [Player] = { state = "staged" | "driving", startTime, progress, sabotagesLanded, lastSeen, lastS }
local rng = Random.new()
local startLimit = RateLimiter.new(1, 3)

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- Distance along the main road (measured on lane 1), or nil if not driving on it.
local function distanceAlong(player: Player): number?
	if not road then
		return nil
	end
	local track = TrafficService.getTrack(player)
	if not track or track.road ~= road then
		return nil
	end
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return nil
	end
	-- The track is already on the right level (RoadNetwork.project counts height), and every lane
	-- shares one distance axis, so its s is the progress along the road.
	return track.s
end

local function playerNear(lane, s: number): boolean
	for _, other in Players:GetPlayers() do
		local track = TrafficService.getTrack(other)
		if track and track.lane == lane and math.abs(track.s - s) < 22 then
			return true
		end
	end
	return false
end

local function onStart(player: Player)
	if not startLimit:allow(player) then
		return
	end
	if not road then
		toast(player, "No road is set up yet - see README > Map setup")
		return
	end
	if not VehicleService.getVehicle(player) then
		toast(player, "Hop in a car first! 🚗")
		return
	end

	-- Find a free spot behind the on-ramp line, in a random lane.
	local lanes = table.clone(road.lanes)
	for i = #lanes, 2, -1 do
		local j = rng:NextInteger(1, i)
		lanes[i], lanes[j] = lanes[j], lanes[i]
	end
	local chosenLane, chosenS = lanes[1], math.max(8, startS - 25)
	local found = false
	for back = 0, 4 do
		for _, lane in lanes do
			local s = math.max(8, startS - 25 - back * 22)
			if not playerNear(lane, s) then
				chosenLane, chosenS, found = lane, s, true
				break
			end
		end
		if found then
			break
		end
	end

	TrafficService.clearSpot(chosenLane, chosenS, 30)
	if not VehicleService.placeOnLane(player, LaneMath.cframeAt(chosenLane.path, chosenS)) then
		toast(player, "Couldn't move your car - try again")
		return
	end
	runs[player] = { state = "staged", startTime = nil, progress = 0, sabotagesLanded = 0, lastSeen = serverNow(), lastS = nil }
	toast(player, "Floor it past the on-ramp sign to clock in! ⏱️")
end

local function finish(player: Player, run)
	runs[player] = nil
	local elapsed = serverNow() - run.startTime
	local onTime = elapsed <= CC.ParTime
	local reward = CC.BaseReward
		+ math.max(0, math.floor((CC.ParTime - elapsed) * CC.OnTimeBonusPerSecond))
		+ run.sabotagesLanded * CC.SabotageHitBonus
	DataService.addCash(player, reward)
	local personalBest = DataService.recordCommute(player, elapsed)
	GarageService.addStat(player, "commutes", 1)
	RageService.reset(player)
	Effect:FireClient(player, "CommuteFinished", {
		elapsed = elapsed,
		reward = reward,
		onTime = onTime,
		personalBest = personalBest,
	})
	Announce:FireAllClients({
		kind = "finish",
		text = string.format(
			"🏁 %s clocked in at %s%s",
			player.DisplayName,
			DataService.formatTime(elapsed),
			if personalBest then " - NEW PB!" elseif onTime then "" else " (LATE 😬)"
		),
	})
end

local function tick()
	local now = serverNow()
	for player, run in runs do
		if not player.Parent then
			runs[player] = nil
			continue
		end
		local s = distanceAlong(player)
		if s then
			-- A client that owns its car's physics can teleport it. Compare progress against the
			-- last good sample: a forward jump faster than any car can drive, that we didn't cause, voids the run.
			if run.lastS and VehicleService.secondsSinceTeleport(player) > CC.TeleportGraceSeconds then
				local elapsed = math.max(now - run.lastSeen, 0.2)
				if s - run.lastS > CC.MaxPlausibleSpeed * elapsed + 30 then
					runs[player] = nil
					toast(player, "Commute voided - your car jumped down the road 🤨 Tap START COMMUTE to try again")
					continue
				end
			end
			run.lastS = s
			run.lastSeen = now
		end
		if run.state == "staged" then
			if s and s >= startS then
				run.state = "driving"
				run.startTime = now
				Effect:FireClient(player, "CommuteStarted", { startTime = now })
			end
		elseif s then
			run.progress = math.clamp((s - startS) / math.max(finishS - startS, 1), 0, 1)
			if s >= finishS then
				finish(player, run)
				continue
			end
		end
		if now - run.lastSeen > CC.AbandonAfterNoVehicle then
			runs[player] = nil
			toast(player, "Commute abandoned 🚶 Tap START COMMUTE to try again")
		end
	end
end

-- Public API ----------------------------------------------------------------------------------

-- Drivers currently on the clock, best progress first: { { player, progress } }
function CommuteService.getStandings()
	local list = {}
	for player, run in runs do
		if run.state == "driving" and player.Parent then
			table.insert(list, { player = player, progress = run.progress })
		end
	end
	table.sort(list, function(a, b)
		return a.progress > b.progress
	end)
	return list
end

local function indexIn(list, player: Player): number?
	for i, entry in list do
		if entry.player == player then
			return i
		end
	end
	return nil
end

function CommuteService.getLeader(exclude: Player?): Player?
	for _, entry in CommuteService.getStandings() do
		if entry.player ~= exclude then
			return entry.player
		end
	end
	return nil
end

function CommuteService.getAhead(player: Player): Player?
	local list = CommuteService.getStandings()
	local i = indexIn(list, player)
	if not i then
		return CommuteService.getLeader(player)
	end
	return if i > 1 then list[i - 1].player else nil
end

function CommuteService.getBehind(player: Player): Player?
	local list = CommuteService.getStandings()
	local i = indexIn(list, player)
	local entry = if i then list[i + 1] else nil
	return if entry then entry.player else nil
end

function CommuteService.isCommuting(player: Player): boolean
	local run = runs[player]
	return run ~= nil and run.state == "driving"
end

function CommuteService.creditSabotage(player: Player)
	local run = runs[player]
	if run then
		run.sabotagesLanded += 1
	end
end

function CommuteService.getRunInfo(player: Player)
	local run = runs[player]
	if not run then
		return { state = "none" }
	end
	local position, total = nil, 0
	if run.state == "driving" then
		local list = CommuteService.getStandings()
		total = #list
		position = indexIn(list, player)
	end
	return {
		state = run.state,
		startTime = run.startTime,
		progress = run.progress,
		position = position,
		total = total,
	}
end

function CommuteService.init()
	road = TrafficService.getMainRoad()
	if not road then
		return
	end
	local lane1 = road.lanes[1].path
	startS = CC.StartOffset
	finishS = lane1.length - CC.FinishOffset
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local startPart = root and root:FindFirstChild("StartLine")
	if startPart and startPart:IsA("BasePart") then
		startS = (LaneMath.project(lane1, startPart.Position))
	end
	local finishPart = root and root:FindFirstChild("FinishLine")
	if finishPart and finishPart:IsA("BasePart") then
		finishS = (LaneMath.project(lane1, finishPart.Position))
	end
	if finishS <= startS + 100 then
		warn("[RoadRage] FinishLine must be well past StartLine - using the road's defaults instead")
		startS = CC.StartOffset
		finishS = lane1.length - CC.FinishOffset
	end
end

function CommuteService.start()
	Remotes.event("StartCommute").OnServerEvent:Connect(onStart)
	Players.PlayerRemoving:Connect(function(player)
		runs[player] = nil
	end)
	local Standings = Remotes.event("Standings")
	local sinceStandings = 0
	while true do
		local dt = task.wait(0.2)
		tick()
		sinceStandings += dt
		if sinceStandings >= CC.StandingsInterval then
			sinceStandings = 0
			local payload = {}
			for i, entry in CommuteService.getStandings() do
				if i > 8 then
					break
				end
				table.insert(payload, {
					userId = entry.player.UserId,
					name = entry.player.DisplayName,
					progress = entry.progress,
				})
			end
			Standings:FireAllClients(payload)
		end
	end
end

return CommuteService
