--[[
	JamService: the social traffic jam. The jam IS the game.

	Traffic crawls bumper to bumper (TrafficService jam mode). You end up stuck next to other
	players, close enough to talk: proximity voice if you have it, quick-chat bubbles and honks if
	you don't. If you like them, stick around (jam buddies earn a small cash drip). If you don't,
	DRIVE AWAY: the cars in front of you pull aside and you squeeze out.

	What this service owns
	  - Neighbours: every ScanInterval, which players are within Config.Jam.ChatRadius of you, and
	    on which side. Sent to the HUD in the State packet (getState).
	  - Pairings: when someone pulls up next to you, when you've been together a while (buddy cash),
	    and when one of you drove away (the other gets a little rage: being ditched is annoying).
	  - Quick chat: preset lines (shared/QuickChat) shown as a bubble over your car to players near you.
	  - Tune out: a personal mute. Stops a player's voice reaching you (AudioDeviceInput access
	    list), hides their bubbles, and ignores their honks for rage. Roblox's own mute/block still
	    work as normal.
	  - Joining: drops a player into the jam right next to another player (or into the thick of it
	    if they're alone), automatically on spawn and after falling off the road.

	Pillars: 1 (the jam traps you), 2 (every neighbour is a frenemy), 3 (Drive Away spends rage),
	4 (the jam parting as you leave is the clip), 5 (quick chat + honks work without voice).

	Voice is never recorded or transmitted by this script. Tune out only changes who can hear whom.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local QuickChat = require(Shared:WaitForChild("QuickChat"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local CommuteService = require(script.Parent:WaitForChild("CommuteService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local JC = Config.Jam

local JamService = {}

local rng = Random.new()
local neighbors = {} -- [Player] = { { player, distance, side } } nearest first
local pairings = {} -- [Player] = { [Player] = { since, lastSeen, paid } }
local lastAnnounced = {} -- [Player] = { [Player] = os.clock() } "X pulled up" toasts
local tunedOut = {} -- [Player listener] = { [speaker UserId] = true }
local escapeReadyAt = {} -- [Player] = os.clock() when the free Drive Away is back
local lastEscape = {} -- [Player] = os.clock() of their last Drive Away
local buddyCash = {} -- [Player] = { windowStart, earned } per-minute cap
local seenCar = {} -- [Player] = the car Model we last saw them in (spawn detection)
local joinAt = {} -- [Player] = os.clock() to auto-join at
local offRoadSince = {} -- [Player] = os.clock() they left the road (auto rejoin)
local lastTracked = {} -- [Player] = { at = os.clock(), position } last time they were in traffic
local hadCar = {} -- [Player] = true once their first car of the session has been seen

local actionLimit = RateLimiter.new(4, 1)
local chatLimit = RateLimiter.new(1, JC.QuickChatCooldown)
local joinLimit = RateLimiter.new(1, 2)

local Effect = Remotes.event("Effect")
local JamEvent = Remotes.event("JamEvent")

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- Staged at the on-ramp or racing: never teleport them.
local function inCommute(player: Player): boolean
	return CommuteService.getRunInfo(player).state ~= "none"
end

local function isTunedOut(listener: Player, speaker: Player): boolean
	local set = tunedOut[listener]
	return set ~= nil and set[speaker.UserId] == true
end

--------------------------------------------------------------------------------------------------
-- Tune out (personal voice + chat mute)
--------------------------------------------------------------------------------------------------

-- With VoiceChatService.UseAudioApi, each voice player has an AudioDeviceInput under their
-- Player. Its access list (Deny mode) names the listeners who must NOT hear it. We rebuild the
-- list from everyone who tuned this speaker out. VERIFY in a live server with two voice accounts.
local function applyVoiceBlocks(speaker: Player)
	local device = speaker:FindFirstChildOfClass("AudioDeviceInput")
	if not device then
		return
	end
	local deny = {}
	for listener, set in tunedOut do
		if set[speaker.UserId] and listener.Parent then
			table.insert(deny, listener.UserId)
		end
	end
	local ok, err = pcall(function()
		device.AccessType = Enum.AccessModifierType.Deny
		device:SetUserIdAccessList(deny)
	end)
	if not ok and Config.Debug then
		warn("[RoadRage] Couldn't update voice access list: " .. tostring(err))
	end
end

local function setTunedOut(listener: Player, speaker: Player, on: boolean)
	local set = tunedOut[listener]
	if not set then
		set = {}
		tunedOut[listener] = set
	end
	set[speaker.UserId] = if on then true else nil
	applyVoiceBlocks(speaker)
	JamEvent:FireClient(listener, "Tuned", { userId = speaker.UserId, name = speaker.DisplayName, on = on })
end

--------------------------------------------------------------------------------------------------
-- Joining the jam
--------------------------------------------------------------------------------------------------

local function playerNear(lane, s: number, exclude: Player): boolean
	for _, other in Players:GetPlayers() do
		if other ~= exclude then
			local track = TrafficService.getTrack(other)
			if track and track.lane == lane and math.abs(track.s - s) < 22 then
				return true
			end
		end
	end
	return false
end

local function shuffled(list)
	local copy = table.clone(list)
	for i = #copy, 2, -1 do
		local j = rng:NextInteger(1, i)
		copy[i], copy[j] = copy[j], copy[i]
	end
	return copy
end

-- Where to drop a joining player: right beside someone already in the jam (the whole point),
-- or behind them if both side lanes are taken, or anywhere in the first part of the road.
-- Returns (lane, s, buddy?).
local function pickJoinSpot(player: Player, road)
	local candidates = {}
	for _, other in Players:GetPlayers() do
		local track = if other ~= player then TrafficService.getTrack(other) else nil
		-- Not racers or fast movers (we'd prefill traffic in their face), and not someone who tuned you out.
		if
			track
			and track.road == road
			and track.s > 80
			and track.s < road.length - JC.JoinEndMargin
			and math.abs(track.v) <= JC.CrawlMax + 6
			and not inCommute(other)
			and not isTunedOut(other, player)
		then
			table.insert(candidates, other)
		end
	end
	for _, buddy in shuffled(candidates) do
		local track = TrafficService.getTrack(buddy)
		local _, root = VehicleService.getVehicle(buddy)
		if track and root then
			local options = {}
			for _, offset in shuffled({ -1, 1 }) do
				local lane = road.lanes[track.lane.index + offset]
				if lane then
					table.insert(options, { lane = lane, s = (LaneMath.project(lane.path, root.Position)) })
				end
			end
			table.insert(options, { lane = track.lane, s = track.s - 30 })
			for _, option in options do
				if option.s > 20 and not playerNear(option.lane, option.s, player) then
					return option.lane, option.s, buddy
				end
			end
		end
	end
	local lanes = shuffled(road.lanes)
	for _ = 1, 8 do
		local lane = lanes[rng:NextInteger(1, #lanes)]
		local s = rng:NextNumber(150, math.max(200, road.length * 0.35))
		if not playerNear(lane, s, player) then
			return lane, s, nil
		end
	end
	return nil, nil, nil
end

function JamService.join(player: Player, auto: boolean?): boolean
	if not JC.Enabled then
		return false
	end
	local road = TrafficService.getMainRoad()
	if not road then
		return false
	end
	if not VehicleService.getVehicle(player) then
		if not auto then
			toast(player, "Hop in a car first! 🚗")
		end
		return false
	end
	if inCommute(player) then
		if not auto then
			toast(player, "You're mid-commute! Finish the run first ⏱️")
		end
		return false
	end
	if TrafficService.getTrack(player) then
		return false -- already in traffic
	end
	local lane, s, buddy = pickJoinSpot(player, road)
	if not lane then
		return false
	end
	TrafficService.clearSpot(lane, s, JC.JoinPocket)
	TrafficService.prefillAround(road, s, JC.PrefillRadius, lane, s, player)
	if not VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
		return false
	end
	offRoadSince[player] = nil
	JamEvent:FireClient(player, "Joined", { buddy = if buddy then buddy.DisplayName else nil })
	return true
end

--------------------------------------------------------------------------------------------------
-- Drive Away
--------------------------------------------------------------------------------------------------

local function driveAway(player: Player)
	if not VehicleService.getVehicle(player) or not TrafficService.getTrack(player) then
		toast(player, "You're not stuck in traffic right now 🚗")
		return
	end
	local now = os.clock()
	if now - (lastEscape[player] or -math.huge) < JC.EscapeMinInterval then
		return
	end
	if TrafficService.openEscape(player, JC.EscapeDuration, true) == 0 then
		toast(player, "💨 The lane ahead is already clear. Floor it!")
		return -- nothing to part: don't burn the charge or the rage
	end
	local free = now >= (escapeReadyAt[player] or 0)
	if not free and not RageService.spend(player, JC.EscapeRageCost) then
		toast(player, string.format(
			"💨 Drive Away recharging (%ds), or build %d rage to force it",
			math.ceil(escapeReadyAt[player] - now),
			JC.EscapeRageCost
		))
		return
	end
	if free then
		escapeReadyAt[player] = now + JC.EscapeCooldown
	end
	lastEscape[player] = now

	local parted = TrafficService.openEscape(player, JC.EscapeDuration)
	-- Racers only get the parted lane, not the shove: Drive Away is for leaving people, not a free Nitro.
	local boost = if inCommute(player) then 0 else JC.EscapeBoost
	local serverPhysics = boost > 0
		and VehicleService.applyServerPhysics(player, "push", {
			boost = boost,
			duration = 1.2,
		})
	Effect:FireClient(player, "DriveAway", {
		boost = boost,
		duration = 1.2,
		serverPhysics = serverPhysics,
		parted = parted,
		paidWithRage = not free,
	})
end

--------------------------------------------------------------------------------------------------
-- Quick chat
--------------------------------------------------------------------------------------------------

local function quickChat(player: Player, lineId: any)
	if typeof(lineId) ~= "string" or #lineId > 32 then
		return
	end
	local line = QuickChat.ById[lineId]
	if not line or not chatLimit:allow(player) then
		return
	end
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return
	end
	local payload = {
		userId = player.UserId,
		name = player.DisplayName,
		text = line.text,
		color = line.color,
		adornee = root,
	}
	for _, other in Players:GetPlayers() do
		if other == player then
			JamEvent:FireClient(other, "Bubble", payload)
		elseif not isTunedOut(other, player) then
			local _, otherRoot = VehicleService.getVehicle(other)
			if otherRoot and (otherRoot.Position - root.Position).Magnitude <= JC.BubbleRange then
				JamEvent:FireClient(other, "Bubble", payload)
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Client intents: JamAction(action, arg)
--------------------------------------------------------------------------------------------------

local function onAction(player: Player, action: any, arg: any)
	if typeof(action) ~= "string" or not actionLimit:allow(player) then
		return
	end
	if action == "chat" then
		quickChat(player, arg)
	elseif action == "escape" then
		driveAway(player)
	elseif action == "join" then
		if joinLimit:allow(player) then
			JamService.join(player, false)
		end
	elseif action == "tune" then
		if typeof(arg) ~= "number" or arg ~= arg or arg % 1 ~= 0 then
			return
		end
		local speaker = Players:GetPlayerByUserId(arg)
		if speaker and speaker ~= player then
			setTunedOut(player, speaker, not isTunedOut(player, speaker))
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Neighbours, pairings and auto-join (one scan every Config.Jam.ScanInterval)
--------------------------------------------------------------------------------------------------

local function sideOf(seatCFrame: CFrame, position: Vector3): string
	local rel = seatCFrame:PointToObjectSpace(position)
	if math.abs(rel.X) > math.abs(rel.Z) * 0.6 then
		return if rel.X > 0 then "right" else "left"
	end
	return if rel.Z < 0 then "ahead" else "behind"
end

local function payBuddy(player: Player, buddy: Player, amount: number, firstTick: boolean)
	local now = os.clock()
	local window = buddyCash[player]
	if not window or now - window.windowStart >= 60 then
		window = { windowStart = now, earned = 0 }
		buddyCash[player] = window
	end
	amount = math.min(amount, JC.BuddyMaxCashPerMinute - window.earned)
	if amount <= 0 then
		return
	end
	window.earned += amount
	DataService.addCash(player, amount)
	if firstTick then
		JamEvent:FireClient(player, "Buddy", { name = buddy.DisplayName, cash = amount })
	end
end

local function updatePairings(player: Player, list, now: number)
	local known = pairings[player]
	if not known then
		known = {}
		pairings[player] = known
	end
	local announced = lastAnnounced[player]
	if not announced then
		announced = {}
		lastAnnounced[player] = announced
	end

	for _, entry in list do
		local other = entry.player
		local record = known[other]
		if not record then
			record = { since = now, lastSeen = now, paid = 0 }
			known[other] = record
			if now - (announced[other] or -math.huge) > JC.NewNeighborCooldown then
				announced[other] = now
				JamEvent:FireClient(player, "NewNeighbor", {
					userId = other.UserId,
					name = other.DisplayName,
					side = entry.side,
					tunedOut = isTunedOut(player, other),
				})
			end
		end
		record.lastSeen = now

		-- Jam buddies: a small drip for every BuddyInterval spent side by side in traffic.
		local ticks = math.floor((now - record.since) / JC.BuddyInterval)
		if ticks > record.paid then
			local track = TrafficService.getTrack(player)
			-- Pay only if you've actually crept forward since the last payout (two parked alts earn nothing).
			if
				track
				and TrafficService.getTrack(other)
				and not isTunedOut(player, other)
				and (record.lastS == nil or track.s - record.lastS >= JC.BuddyMinProgress)
			then
				payBuddy(player, other, (ticks - record.paid) * JC.BuddyCash, not record.everPaid)
				record.everPaid = true
			end
			record.lastS = if track then track.s else record.lastS
			record.paid = ticks
		end
	end

	for other, record in known do
		if now - record.lastSeen > JC.PairGrace then
			known[other] = nil
			-- Ended because this player hit DRIVE AWAY? Tell both sides. The one left behind gets a
			-- little rage: being ditched in traffic is annoying (and rage is a resource).
			if
				other.Parent
				and record.lastSeen - record.since >= JC.DitchMinSeconds
				and now - (lastEscape[player] or -math.huge) < JC.DroveAwayWindow
			then
				JamEvent:FireClient(player, "DroveAway", { name = other.DisplayName })
				JamEvent:FireClient(other, "Ditched", { name = player.DisplayName })
				RageService.add(other, JC.RageFromDitched, "ditched")
			end
		end
	end
end

local function autoJoin(player: Player, model: Model?, now: number)
	if not model then
		seenCar[player] = nil
		joinAt[player] = nil
		offRoadSince[player] = nil
		return
	end
	local track = TrafficService.getTrack(player)
	if seenCar[player] ~= model then
		seenCar[player] = model
		-- Auto-join the first car of the session, and respawns of players who were in the jam just
		-- now (exploded, reset). A garage swap out in RageCity leaves you where you are.
		local recent = lastTracked[player] ~= nil and now - lastTracked[player].at < JC.RejoinMemory
		if JC.AutoJoinOnSpawn and (not hadCar[player] or recent) then
			joinAt[player] = now + JC.AutoJoinDelay
		end
		hadCar[player] = true
	end
	if track then
		lastTracked[player] = { at = now, position = model:GetPivot().Position }
		joinAt[player] = nil
		offRoadSince[player] = nil
		return
	end
	if inCommute(player) then
		offRoadSince[player] = nil
		return
	end
	if joinAt[player] and now >= joinAt[player] then
		joinAt[player] = nil
		JamService.join(player, true)
		return
	end
	local last = lastTracked[player]
	local nearRoad = last ~= nil
		and now - last.at < JC.RejoinMemory + JC.AutoRejoinAfterOffRoad
		and (model:GetPivot().Position - last.position).Magnitude < JC.RejoinMaxDistance
	if JC.AutoRejoinAfterOffRoad > 0 and not joinAt[player] and nearRoad then
		offRoadSince[player] = offRoadSince[player] or now
		if now - offRoadSince[player] >= JC.AutoRejoinAfterOffRoad then
			offRoadSince[player] = nil
			JamService.join(player, true)
		end
	elseif not nearRoad then
		offRoadSince[player] = nil
	end
end

local function scan()
	local now = os.clock()
	local cars = {}
	for _, player in Players:GetPlayers() do
		local model, root, seat = VehicleService.getVehicle(player)
		if root and seat then
			cars[player] = { position = root.Position, seatCFrame = seat.CFrame }
		end
		autoJoin(player, model, now)
	end
	for _, player in Players:GetPlayers() do
		local mine = cars[player]
		local list = {}
		if mine then
			for other, theirs in cars do
				if other ~= player then
					local distance = (theirs.position - mine.position).Magnitude
					if distance <= JC.ChatRadius then
						table.insert(list, {
							player = other,
							distance = distance,
							side = sideOf(mine.seatCFrame, theirs.position),
						})
					end
				end
			end
			table.sort(list, function(a, b)
				return a.distance < b.distance
			end)
		end
		neighbors[player] = list
		updatePairings(player, list, now)
	end
end

--------------------------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------------------------

-- Players next to `player`, nearest first: { { player, distance, side } }.
function JamService.getNeighbors(player: Player)
	return neighbors[player] or {}
end

-- HUD state (StateService adds it to the State packet as `jam`).
function JamService.getState(player: Player)
	if not JC.Enabled then
		return nil
	end
	local now = os.clock()
	local known = pairings[player] or {}
	local shown = {}
	for i, entry in neighbors[player] or {} do
		if i > JC.MaxNeighborsShown then
			break
		end
		local other = entry.player
		local record = known[other]
		table.insert(shown, {
			userId = other.UserId,
			name = other.DisplayName,
			side = entry.side,
			distance = math.floor(entry.distance),
			seconds = if record then math.floor(now - record.since) else 0,
			mic = other:FindFirstChildOfClass("AudioDeviceInput") ~= nil,
			tunedOut = isTunedOut(player, other),
		})
	end
	local readyAt = escapeReadyAt[player] or 0
	return {
		neighbors = shown,
		escapeReady = now >= readyAt,
		escapeIn = math.max(0, math.ceil(readyAt - now)),
		escapeRageCost = JC.EscapeRageCost,
		canJoin = TrafficService.getMainRoad() ~= nil
			and not TrafficService.getTrack(player)
			and not inCommute(player),
	}
end

function JamService.isTunedOut(listener: Player, speaker: Player): boolean
	return isTunedOut(listener, speaker)
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function JamService.start()
	if not JC.Enabled then
		return
	end
	Remotes.event("JamAction").OnServerEvent:Connect(onAction)

	-- Honking at the player next to you annoys them a little (unless they tuned you out).
	RageService.Honked.Event:Connect(function(player: Player)
		for _, entry in neighbors[player] or {} do
			local other = entry.player
			if other.Parent and not isTunedOut(other, player) then
				RageService.add(other, JC.RageFromNeighborHonk, "neighborHonk")
				JamEvent:FireClient(other, "HonkedAt", { name = player.DisplayName })
			end
		end
	end)

	-- Re-apply voice blocks when a player's voice input appears (it can arrive after join).
	local function watch(player: Player)
		player.ChildAdded:Connect(function(child)
			if child:IsA("AudioDeviceInput") then
				task.defer(applyVoiceBlocks, player)
			end
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		neighbors[player], pairings[player], lastAnnounced[player] = nil, nil, nil
		escapeReadyAt[player], lastEscape[player], buddyCash[player] = nil, nil, nil
		seenCar[player], joinAt[player], offRoadSince[player] = nil, nil, nil
		lastTracked[player], hadCar[player] = nil, nil
		for _, known in pairings do
			known[player] = nil
		end
		for _, announced in lastAnnounced do
			announced[player] = nil
		end
		-- Drop the leaver's own tune-outs and refresh the voice lists they were on.
		local theirs = tunedOut[player]
		tunedOut[player] = nil
		if theirs then
			for userId in theirs do
				local speaker = Players:GetPlayerByUserId(userId)
				if speaker then
					applyVoiceBlocks(speaker)
				end
			end
		end
	end)

	while true do
		local ok, err = pcall(scan)
		if not ok then
			warn("[RoadRage] JamService scan failed: " .. tostring(err))
		end
		task.wait(JC.ScanInterval)
	end
end

return JamService
