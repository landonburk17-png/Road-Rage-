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
	    and when one of you drove away (a neutral "found a gap and moved on", no reward).
	  - Quick chat: preset lines (shared/QuickChat) shown as a bubble over your car to players near you.
	    Follows Roblox's preset rules: filtered by TextService, one line per 10 s, chat permissions.
	  - Tune out: a personal mute. Voice is blocked both ways (AudioDeviceInput access lists), their
	    bubbles and honk rage stop reaching you, and neither of you can throw at the other (except a
	    free revenge balloon from someone you splashed first, which still lands). To them your window
	    just looks up: a mute is never announced. Roblox's own mute/block still work.
	  - Joining: drops a player into the jam right next to another player (or into the thick of it
	    if they're alone), automatically on spawn and after falling off the road.
	  - Windows (Config.Window): roll yours up or down. Up muffles your voice for everyone else and
	    blocks window-to-window stuff. Down lets you pass a 🍩 snack (calms the other driver) or
	    lob a 💦 water balloon (splashes their windshield, costs rage, bounces off a closed window).
	  - Fender bender (Config.Standstill): every few minutes the whole jam stops dead. A HONK CHORUS
	    from enough different players clears it early, and the jam surges forward after.

	  - Hooks for MatchService ("looking to chat"): registerAction, setSkipHook, canTalk, placeBeside.
	    While you're matched, DRIVE AWAY is a free skip.
	  - Hooks for LobbyService (the party lobby): setJoinHold keeps a player in their garage bay (no
	    auto-join, no join, no placeBeside), addVoiceFilter adds who can't hear whom, refreshVoice.

	Pillars: 1 (the jam traps you), 2 (every neighbour is a frenemy), 3 (Drive Away spends rage),
	4 (the jam parting as you leave is the clip), 5 (quick chat + honks work without voice).

	Voice is never recorded or transmitted by this script. Tune out only changes who can hear whom.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TextChatService = game:GetService("TextChatService")
local TextService = game:GetService("TextService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels")) -- ⬆️ the Siren's recharge by level (Config.ItemLevels)
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local QuickChat = require(Shared:WaitForChild("QuickChat"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local TrafficRooms = require(script.Parent:WaitForChild("TrafficRooms")) -- sealed rooms (Config.Rooms): 🚪 LEAVE
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local JC = Config.Jam
local WC = Config.Window
local SC = Config.Standstill
local MUFFLE_NAME = "RoadRageWindowMuffle"
local IS_STUDIO = RunService:IsStudio()

local JamService = {}
-- Fires with (thrower, target) when a water balloon lands. PhoneService offers both a post.
JamService.Splashed = Instance.new("BindableEvent")

local rng = Random.new()
local neighbors = {} -- [Player] = { { player, distance, side } } nearest first
local pairings = {} -- [Player] = { [Player] = { since, lastSeen, paid } }
local lastAnnounced = {} -- [Player] = { [Player] = os.clock() } "X pulled up" toasts
local tunedOut = {} -- [Player listener] = { [speaker UserId] = true }
local escapeReadyAt = {} -- [Player] = os.clock() when the free Drive Away is back
local lastEscape = {} -- [Player] = os.clock() of their last Drive Away
local lastLeave = {} -- [Player] = os.clock() of their last 🚪 LEAVE from a traffic room
local toldBoxed = setmetatable({}, { __mode = "k" }) -- [Player] = true once they've been told about the traffic wall
local toldPocket = setmetatable({}, { __mode = "k" }) -- [Player] = true once they've been told what a pocket is for
local toldRoom = setmetatable({}, { __mode = "k" }) -- [Player] = true once they've been told how a traffic room works
local muteEscapes = setmetatable({}, { __mode = "k" }) -- [Player] = { [other UserId] = os.clock() }: see offerEscape
local buddyCash = {} -- [Player] = { windowStart, earned } per-minute cap
local seenCar = {} -- [Player] = the car Model we last saw them in (spawn detection)
local joinAt = {} -- [Player] = os.clock() to auto-join at
local offRoadSince = {} -- [Player] = os.clock() they left the road (auto rejoin)
local lastTracked = {} -- [Player] = { at = os.clock(), position } last time they were in traffic
local hadCar = {} -- [Player] = true once their first car of the session has been seen
local retryJoin = {} -- [Player] = true: a respawn keeps trying to rejoin the jam until it lands (Jam.RejoinEveryRespawn)
local windowUp = {} -- [Player] = true while their window is rolled up
local joinHold: ((Player) -> boolean)? = nil -- LobbyService: true while the player is in the lobby
local voiceFilters: { (Player, Player) -> boolean } = {} -- (speaker, listener) -> true = listener can't hear
local lastWindow = {} -- [Player] = os.clock() of their last window toggle
local snackReadyAt = {} -- [Player] = os.clock()
local balloonReadyAt = {} -- [Player] = os.clock()
local snackPairAt = {} -- [Player giver] = { [Player receiver] = os.clock() of the last calming snack }
local splashLog = {} -- [Player] = { { at = os.clock(), seen = { [UserId] = true } } } splashes in the last minute
local inFlight = {} -- [Player] = true while a balloon is in the air toward them
local balloonRevenge = {} -- [Player victim] = { attacker = Player, untilTime } one free balloon back
local joinedJamAt = {} -- [Player] = os.clock() they were last dropped into the jam (balloon grace)
local watchConnections = {} -- [Player] = { RBXScriptConnection } so leavers don't leak connections
local standstill = nil -- the running fender bender: { endsAt, opensAt, needed, honks, notified }
local chatAllowed = {} -- [Player] = { ok, untilTime } cached TextChatService:CanUserChatAsync
local chatChecking = {} -- [Player] = true while a background CanUserChatAsync refresh is running
local pairChatAllowed = {} -- [Player sender] = { [Player listener] = { ok, untilTime } } cached CanUsersChatAsync
local filteredLines = {} -- [Player sender] = { [line id] = filtered text } (TextService, once per sender)
local chatReadyAt = {} -- [Player] = os.clock() when their next quick-chat line is allowed

local talkChecking = {} -- ["lowId:highId"] = true while a CanUsersChatAsync check for that pair is running
local extraActions = {} -- [action name] = handler(player, arg): JamAction intents owned by other services
local skipHook = nil -- MatchService: (player, commit) -> "free" | "plain" | nil. Does this Drive Away skip a match?
local talkChecks = 0 -- CanUsersChatAsync checks running for canTalk right now (capped: MAX_TALK_CHECKS)
local MAX_TALK_CHECKS = 6

local windowBubbleAt = {} -- [Player toggler] = { [Player viewer] = os.clock() of the last window bubble shown }

local actionLimit = RateLimiter.new(4, 1)
local joinLimit = RateLimiter.new(1, 2)

local Effect = Remotes.event("Effect")
local JamEvent = Remotes.event("JamEvent")

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- A whole-number UserId. Live ids are positive, but Studio's multi-client test players are -1, -2...
-- Rejects NaN, infinities and fractions before they reach GetPlayerByUserId.
local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value ~= 0 and math.abs(value) < 2 ^ 53
end

local function isTunedOut(listener: Player, speaker: Player): boolean
	local set = tunedOut[listener]
	return set ~= nil and set[speaker.UserId] == true
end

local function eitherTunedOut(a: Player, b: Player): boolean
	return isTunedOut(a, b) or isTunedOut(b, a)
end

-- In the party lobby? Nothing in here moves them into the jam while they are.
local function held(player: Player): boolean
	return joinHold ~= nil and joinHold(player) == true
end

--------------------------------------------------------------------------------------------------
-- Roblox chat permissions
--------------------------------------------------------------------------------------------------

-- Roblox's chat guidelines class preset phrases for gameplay as "not chat", but quick chat still
-- follows Roblox chat permissions (age checks, parental controls) as the stricter choice: a player
-- who can't chat can't send lines, and two players who can't chat with each other never see each
-- other's. Relaxing this is a product decision, not a bug fix.
-- The calls yield, so results are cached. On an error: allowed in Studio (test ids), blocked live,
-- and asked again after ChatPermissionRetrySeconds (refreshChat, from getState).
local function cachedChatAnswer(entry): boolean?
	if entry and os.clock() < entry.untilTime then
		return entry.ok
	end
	return nil
end

local function chatAnswer(call: () -> boolean)
	local ok, result = pcall(call)
	local allowed = if ok then result == true else IS_STUDIO
	local ttl = if ok then JC.ChatPermissionCacheSeconds else JC.ChatPermissionRetrySeconds
	return { ok = allowed, untilTime = os.clock() + ttl }
end

local function canChat(player: Player): boolean
	local known = cachedChatAnswer(chatAllowed[player])
	if known ~= nil then
		return known
	end
	local entry = chatAnswer(function()
		return TextChatService:CanUserChatAsync(player.UserId)
	end)
	if player.Parent then
		chatAllowed[player] = entry
	end
	return entry.ok
end

-- Asks Roblox again in the background once the cached answer expires. The HUD only reads the cache
-- (getState must never yield), and a client told "chat is off" never sends a line again, so without
-- this one passing error would switch quick chat off for the rest of the session.
local function refreshChat(player: Player)
	if chatChecking[player] then
		return
	end
	chatChecking[player] = true
	task.spawn(function()
		canChat(player) -- never throws: chatAnswer wraps the web call in pcall
		chatChecking[player] = nil
	end)
end

local function canChatWith(sender: Player, listener: Player): boolean
	local byListener = pairChatAllowed[sender]
	local known = cachedChatAnswer(byListener and byListener[listener])
	if known ~= nil then
		return known
	end
	local entry = chatAnswer(function()
		return TextChatService:CanUsersChatAsync(sender.UserId, listener.UserId)
	end)
	if sender.Parent and listener.Parent then
		byListener = pairChatAllowed[sender] or {}
		pairChatAllowed[sender] = byListener
		byListener[listener] = entry
	end
	return entry.ok
end

--------------------------------------------------------------------------------------------------
-- Tune out (personal voice + chat mute)
--------------------------------------------------------------------------------------------------

-- With VoiceChatService.UseAudioApi, each voice player has an AudioDeviceInput under their
-- Player. Its access list (Deny mode) names the listeners who must NOT hear it. Tune out blocks
-- voice both ways, so the list is everyone who tuned this speaker out plus everyone this speaker
-- tuned out: the person you muted can't keep listening to you either. (setTunedOut is below the
-- window code, because it also fakes a window bubble.) VERIFY in a live server with two voice accounts.
local function applyVoiceBlocks(speaker: Player)
	local device = speaker:FindFirstChildOfClass("AudioDeviceInput")
	if not device then
		return
	end
	local deny, seen = {}, {}
	local function add(userId: number)
		if not seen[userId] then
			seen[userId] = true
			table.insert(deny, userId)
		end
	end
	for listener, set in tunedOut do
		if set[speaker.UserId] and listener.Parent then
			add(listener.UserId)
		end
	end
	for userId in tunedOut[speaker] or {} do
		add(userId)
	end
	-- Other services' rules (the party lobby: only your party hears you in your garage bay).
	if #voiceFilters > 0 then
		for _, listener in Players:GetPlayers() do
			if listener ~= speaker then
				for _, filter in voiceFilters do
					local ok, denied = pcall(filter, speaker, listener)
					if ok and denied then
						add(listener.UserId)
						break
					end
				end
			end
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

--------------------------------------------------------------------------------------------------
-- Joining the jam
--------------------------------------------------------------------------------------------------

local function playerNear(lane, s: number, exclude: Player): boolean
	for _, other in Players:GetPlayers() do
		if other ~= exclude then
			local track = TrafficService.getTrack(other)
			-- (delta: on a loop two cars either side of the seam are close, whatever their numbers say.)
			if track and track.lane == lane and math.abs(LaneMath.delta(lane.path, track.s, s)) < 22 then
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

-- A free spot right beside `buddy`: level with them one lane over (either side), or just behind
-- them if both side lanes are taken by players. Returns (lane, s) or nil.
local function spotBeside(player: Player, buddy: Player)
	local track = TrafficService.getTrack(buddy)
	local _, root = VehicleService.getVehicle(buddy)
	if not track or not root then
		return nil, nil
	end
	local options = {}
	for _, offset in shuffled({ -1, 1 }) do
		local lane = track.road.lanes[track.lane.index + offset]
		if lane then
			table.insert(options, { lane = lane, s = track.s }) -- lanes share one distance axis
		end
	end
	-- (wrap: on a loop "just behind" a buddy right after the seam is the end of the lap.)
	table.insert(options, { lane = track.lane, s = LaneMath.wrap(track.lane.path, track.s - 30) })
	for _, option in options do
		if
			-- A loop has no ends to keep clear of.
			(option.lane.path.loop or (option.s > 20 and option.s < option.lane.path.length - 40))
			and not playerNear(option.lane, option.s, player)
			-- Never onto roadwork cones or a train crossing, and never by deleting a paid convoy car.
			and TrafficService.canPlaceAt(option.lane, option.s, JC.JoinPocket)
		then
			return option.lane, option.s
		end
	end
	return nil, nil
end

-- Where to drop a joining player: right beside someone already in the jam (the whole point),
-- or behind them if both side lanes are taken, or anywhere in the first part of the road.
-- Someone back moments after leaving the jam (a RESET, off the road) is never dropped past a paid
-- roadblock, train or convoy that was ahead of where they left it: that would dodge what was bought
-- on them. If that leaves nowhere else, they go back where they left (or a little behind).
-- On a loop "past" and "ahead" mean by the short way round.
-- Returns (lane, s, buddy?).
local function pickJoinSpot(player: Player, road)
	local lastRoad, lastS, lastLane = TrafficService.recentJamSpot(player, JC.LastSpotMemory)
	local function pastObstacle(s: number): boolean
		return lastRoad == road and LaneMath.delta(road, lastS, s) > 0 and TrafficService.paidObstacleBetween(road, lastS, s)
	end
	local candidates = {}
	for _, other in Players:GetPlayers() do
		local track = if other ~= player then TrafficService.getTrack(other) else nil
		-- Not fast movers (we'd prefill traffic in their face), not someone who tuned you out,
		-- and not someone parked or AFK (the traffic wall would leave you stuck beside a car that never moves).
		if
			track
			and track.road == road
			and (road.loop or (track.s > 80 and track.s < road.length - JC.JoinEndMargin)) -- a loop has no ends
			and math.abs(track.v) <= JC.CrawlMax + 6
			and not eitherTunedOut(other, player)
			and not TrafficRooms.keptApart(other, player) -- never back beside people you just LEFT
			and not TrafficService.isIdle(other)
		then
			table.insert(candidates, other)
		end
	end
	-- Still in a traffic room (back in a new car after a crash or a RESET): beside the room first, so
	-- it gets them back before they count as gone (Config.Rooms.LostGrace).
	local order = shuffled(candidates)
	for _, mate in TrafficRooms.mates(player) do
		local at = table.find(order, mate)
		if at then
			table.remove(order, at)
			table.insert(order, 1, mate)
		end
	end
	for _, buddy in order do
		local lane, s = spotBeside(player, buddy)
		if lane and not pastObstacle(s) then
			return lane, s, buddy
		end
	end
	local lanes = shuffled(road.lanes)
	for _ = 1, 8 do
		local lane = lanes[rng:NextInteger(1, #lanes)]
		local s = rng:NextNumber(150, math.max(200, road.length * 0.35))
		-- Same rule as spotBeside: never onto roadwork or a train crossing, never by deleting a paid convoy.
		if not pastObstacle(s) and not playerNear(lane, s, player) and TrafficService.canPlaceAt(lane, s, JC.JoinPocket) then
			return lane, s, nil
		end
	end
	if lastRoad == road then
		local order = { lastLane }
		for _, lane in road.lanes do
			if lane ~= lastLane then
				table.insert(order, lane)
			end
		end
		local loop = road.loop
		for step = 0, 6 do
			-- (On a road that isn't a loop, never in its first 20 studs: someone who left from right at
			-- the start goes back just past it, which is still short of anything that was bought ahead
			-- of them. A loop has no start: the walk back simply carries on over the seam.)
			local raw = lastS - step * 20
			local s = if loop then LaneMath.wrap(road, raw) else math.max(raw, 21)
			for _, lane in order do
				if
					(loop or s < lane.path.length - 40)
					and not pastObstacle(s)
					and not playerNear(lane, s, player)
					and TrafficService.canPlaceAt(lane, s, JC.JoinPocket)
				then
					return lane, s, nil
				end
			end
			if not loop and raw <= 21 then
				break
			end
		end
	end
	return nil, nil, nil
end

function JamService.join(player: Player, auto: boolean?): boolean
	if not JC.Enabled or held(player) then
		return false
	end
	local road = TrafficService.getMainRoad()
	if not road then
		return false
	end
	-- Back moments after leaving another jam road (a RESET on a city's own ring, Maps.CityRing):
	-- rejoin on that road, so pickJoinSpot keeps them behind any paid obstacle that was ahead of them
	-- there. Rejoining on the main loop instead would be a free way past it.
	local lastRoad = TrafficService.recentJamSpot(player, JC.LastSpotMemory)
	if lastRoad and lastRoad ~= road and TrafficService.isJamRoad(lastRoad) then
		road = lastRoad
	end
	if not VehicleService.getVehicle(player) then
		if not auto then
			toast(player, "Hop in a car first! 🚗")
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
	-- A pending auto-join must not fire before the traffic has tracked the new spot (a second teleport).
	joinAt[player] = nil
	offRoadSince[player] = nil
	joinedJamAt[player] = os.clock()
	JamEvent:FireClient(player, "Joined", { buddy = if buddy then buddy.DisplayName else nil })
	return true
end

-- The traffic shuffles `player` in right beside `buddy` (MatchService: two matched players who are
-- too far apart to drive to each other). Same landing as joining the jam: the spot is cleared, traffic
-- is packed around it, and the car is teleported by the server.
function JamService.placeBeside(player: Player, buddy: Player): boolean
	-- Never someone parked in the party lobby: the lobby places its own drivers.
	if not JC.Enabled or held(player) or not VehicleService.getVehicle(player) then
		return false
	end
	local track = TrafficService.getTrack(buddy)
	-- Only into the jam: a buddy downtown (or on an exit ramp) would make this a free way past the
	-- exit gates. They drive back out, or the match waits.
	if not track or not TrafficService.isJamRoad(track.road) then
		return false
	end
	local lane, s = spotBeside(player, buddy)
	if not lane then
		return false
	end
	TrafficService.clearSpot(lane, s, JC.JoinPocket)
	TrafficService.prefillAround(track.road, s, JC.PrefillRadius, lane, s, player)
	if not VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
		return false
	end
	joinAt[player] = nil -- same as join: no second teleport from a pending auto-join
	offRoadSince[player] = nil
	joinedJamAt[player] = os.clock()
	return true
end

-- 🚪 LEAVE (Config.Rooms): drops `player` far behind where they are on the same jam road, well away
-- from everyone in `awayFrom` (the room they just left), in full traffic. Behind, never ahead: a jump
-- forward could be a free way past a paid obstacle. false if there's nowhere (a short road that isn't
-- a loop, a city street): the caller falls back to an ordinary Drive Away.
function JamService.sendAway(player: Player, awayFrom: { Player }): boolean
	local track = TrafficService.getTrack(player)
	if not JC.Enabled or held(player) or not VehicleService.getVehicle(player) or not track or not TrafficService.isJamRoad(track.road) then
		return false
	end
	local road = track.road
	local RC = Config.Rooms
	local maxBack = if road.loop then math.min(RC.LeaveBehindMax, road.length * 0.45) else RC.LeaveBehindMax
	local minBack = math.min(RC.LeaveBehindMin, maxBack * 0.8)
	for _ = 1, 12 do
		local raw = track.s - rng:NextNumber(minBack, maxBack)
		if road.loop or raw > 150 then
			local s = if road.loop then LaneMath.wrap(road, raw) else raw
			local lane = road.lanes[rng:NextInteger(1, #road.lanes)]
			local far = true
			for _, other in awayFrom do
				local otherTrack = TrafficService.getTrack(other)
				if otherTrack and otherTrack.road == road and math.abs(LaneMath.delta(road, otherTrack.s, s)) < minBack * 0.75 then
					far = false
					break
				end
			end
			-- Clear of every other player in any lane, so the landing never clears away someone's wall
			-- cars or drops the leaver into another room.
			for _, other in Players:GetPlayers() do
				local otherTrack = if far and other ~= player then TrafficService.getTrack(other) else nil
				if otherTrack and otherTrack.road == road and math.abs(LaneMath.delta(road, otherTrack.s, s)) < RC.LeaveClearance then
					far = false
				end
			end
			if far and TrafficService.canPlaceAt(lane, s, JC.JoinPocket) then
				TrafficService.clearSpot(lane, s, JC.JoinPocket)
				TrafficService.prefillAround(road, s, JC.PrefillRadius, lane, s, player)
				if VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
					joinAt[player] = nil -- no second teleport from a pending auto-join
					offRoadSince[player] = nil
					joinedJamAt[player] = os.clock()
					return true
				end
				return false
			end
		end
	end
	return false
end

-- The Drive Away button inside a traffic room is 🚪 LEAVE (Landon 2026-12-10): free, never on the
-- Drive Away charge (nobody is ever stuck beside someone), out of the room, kept apart from everyone
-- in it for Config.Rooms.KeepApartSeconds, and dropped far behind it so they can't catch you up. A
-- match with someone in it is skipped as well (you both go back in the queue).
local function leaveRoom(player: Player)
	local now = os.clock()
	if now - (lastLeave[player] or -math.huge) < Config.Rooms.LeaveCooldown then
		return
	end
	lastLeave[player] = now
	lastEscape[player] = now
	local mates = TrafficRooms.mates(player)
	if skipHook ~= nil and skipHook(player, false) ~= nil then
		skipHook(player, true)
	end
	TrafficRooms.leave(player, "left") -- before anything opens: a room member's wall never does
	if JamService.sendAway(player, mates) then
		Effect:FireClient(player, "Toast", { text = "🚪 You left the room. The traffic carried you far away." })
		return
	end
	-- Nowhere behind them (a city street, a short road): anywhere else in the jam, like joining it, never
	-- beside anyone they just left (pickJoinSpot skips them).
	local road = TrafficService.getMainRoad()
	local track = TrafficService.getTrack(player)
	if road and track and track.road ~= road and not TrafficService.isJamRoad(track.road) then
		local lane, s = pickJoinSpot(player, road)
		if lane then
			TrafficService.clearSpot(lane, s, JC.JoinPocket)
			TrafficService.prefillAround(road, s, JC.PrefillRadius, lane, s, player)
			if VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
				joinAt[player] = nil
				offRoadSince[player] = nil
				joinedJamAt[player] = os.clock()
				Effect:FireClient(player, "Toast", { text = "🚪 You left the room. The traffic carried you far away." })
				return
			end
		end
	end
	-- Nowhere at all: they've left, and they're kept apart from the room all the same, so the next wall
	-- pass gives them a box of their own. Nothing is parted: the room's front car in their lane is still
	-- the wall of everyone in it.
	Effect:FireClient(player, "Toast", { text = "🚪 You left the room. Hang back and let them roll on." })
end

--------------------------------------------------------------------------------------------------
-- Drive Away
--------------------------------------------------------------------------------------------------

local function driveAway(player: Player)
	if TrafficRooms.roomOf(player) then
		leaveRoom(player) -- in a traffic room the button is 🚪 LEAVE
		return
	end
	-- Matched through "looking to chat"? Then this is a SKIP, and MatchService puts both players back
	-- in the queue. "free": side by side with your match, so the parting costs nothing. "plain": you
	-- haven't met yet, so the match is skipped but the lane only parts on your normal free charge
	-- (a match must never be a way around Drive Away's cost). nil: an ordinary Drive Away (no match,
	-- or the skip cooldown is running).
	local skip = if skipHook ~= nil then skipHook(player, false) else nil
	local skipping = skip ~= nil
	local freeSkip = skip == "free"
	if not VehicleService.getVehicle(player) or not TrafficService.getTrack(player) then
		if skipping then
			skipHook(player, true)
		else
			toast(player, "You're not stuck in traffic right now 🚗")
		end
		return
	end
	local now = os.clock()
	if now - (lastEscape[player] or -math.huge) < JC.EscapeMinInterval then
		if skipping then
			-- Matched right after an ordinary Drive Away: too soon to part the lane again, but the skip
			-- itself still goes through (the button said SKIP).
			skipHook(player, true)
		end
		return
	end
	local inLane, othersAside, reach, why = TrafficService.openEscape(player, JC.EscapeDuration, true)
	local blocked = reach < JC.EscapeMinReach
	if inLane == 0 or blocked then
		-- Nothing to part, or the opening would end right in front of you (closer than
		-- Config.Jam.EscapeMinReach) at another player, the car right behind them, or a car with nowhere
		-- to pull over: don't burn the charge or the rage, and no shove into them. Cars already aside for
		-- someone else's Drive Away or a match corridor only wait for THAT player, so they'd pull back in
		-- on top of you once they're past: they wait for you too (free, and no shove). That doesn't open
		-- your traffic wall: someone else's opening isn't your way out of the box.
		if othersAside > 0 and not blocked then
			lastEscape[player] = now
			TrafficService.openEscape(player, JC.EscapeDuration, false, true)
		end
		if skipping then
			lastEscape[player] = now
			skipHook(player, true) -- nothing to part, but the skip still counts
		elseif why == "player" then
			toast(player, "🚗 Another player is ahead of you in this lane, so there's nothing to part.")
		elseif why == "stuck" then
			toast(player, "🚗 The car in front of you has nowhere to pull over. Try again in a moment!")
		else
			toast(player, "💨 The lane ahead is already clear. Floor it!")
		end
		return
	end
	local free = now >= (escapeReadyAt[player] or 0)
	if skip == "plain" and not free then
		-- Skipping a match you haven't met, with the charge recharging: the skip goes through, but
		-- nothing parts and no rage is spent.
		lastEscape[player] = now
		skipHook(player, true)
		return
	end
	if not free and not freeSkip and not RageService.spend(player, JC.EscapeRageCost) then
		if RageService.getState(player).ready then
			-- A full meter is Rage Mode's (RageService.spend never takes from it).
			toast(player, string.format("🚨 Siren recharging (%ds). Your full meter is for RAGE MODE!", math.ceil(escapeReadyAt[player] - now)))
			return
		end
		toast(player, string.format(
			"🚨 Siren recharging (%ds), or build %d rage to force it",
			math.ceil(escapeReadyAt[player] - now),
			JC.EscapeRageCost
		))
		return
	end
	if free then
		escapeReadyAt[player] = now + ItemLevels.cooldown(player, "Siren", JC.EscapeCooldown) -- ⬆️ longer below the top level
	end
	lastEscape[player] = now

	local parted = TrafficService.openEscape(player, JC.EscapeDuration)
	-- A free skip made while the charge is recharging only parts the lane, with no shove: Drive Away
	-- is for leaving people, not a free Nitro.
	local paidWithRage = not free and not freeSkip
	local boost = if freeSkip and not free then 0 else JC.EscapeBoost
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
		paidWithRage = paidWithRage,
		skipped = skipping,
	})
	-- 🚨 The equipped BOOST's look (Config.Boosts; PowerLoadout keeps RoadRageBoost). The Used Police
	-- Siren, free for everyone: a flashing light bar and a wailing siren on your car that every device
	-- draws from this attribute (SirenController), so it's clear why the traffic pulled over.
	local boostName = player:GetAttribute("RoadRageBoost")
	local look = Config.Boosts and Config.Boosts[if type(boostName) == "string" then boostName else "Siren"]
	if (boost > 0 or (parted or 0) > 0) and type(look) == "table" and (look.LightsTime or 0) > 0 then
		local car = VehicleService.getVehicle(player)
		if car then
			car:SetAttribute("RoadRageSirenUntil", workspace:GetServerTimeNow() + look.LightsTime)
		end
	end
	if skipping then
		skipHook(player, true)
	end
end

-- Muting or blocking someone you're walled in with (a shared pocket, Config.Wall) makes your Drive
-- Away free right now, so the traffic wall never keeps you beside someone you've blocked. Once per
-- pair per Config.Wall.MuteEscapeMemory, so muting and unmuting can't farm free Drive Aways.
local function offerEscape(player: Player, other: Player)
	if not TrafficService.sharesPocket(player, other) then
		return
	end
	local now = os.clock()
	if now >= (escapeReadyAt[player] or 0) then
		return -- it's free already
	end
	local given = muteEscapes[player]
	if not given then
		given = {}
		muteEscapes[player] = given
	end
	local last = given[other.UserId]
	if last and now - last < Config.Wall.MuteEscapeMemory then
		return
	end
	given[other.UserId] = now
	escapeReadyAt[player] = now
	toast(player, "🚨 Your Siren is ready, if you'd rather not be stuck beside them")
end

--------------------------------------------------------------------------------------------------
-- Quick chat
--------------------------------------------------------------------------------------------------

-- Roblox's preset-system guidelines: every preset goes through TextService filtering, even lines we
-- wrote. FilterStringAsync needs the sender in the server, so each line is filtered once per sender
-- and cached. If filtering fails, the line isn't shown: unfiltered text must never reach anyone
-- (Studio's test players can't be filtered, so there it falls back to the line as written).
local function filteredLine(player: Player, line): string?
	local cache = filteredLines[player]
	local known = cache and cache[line.id]
	if known then
		return known
	end
	-- Two tries: live servers sometimes get an error or an empty string back for a moment.
	local text = nil
	for attempt = 1, 2 do
		local ok, result = pcall(function()
			local filtered = TextService:FilterStringAsync(line.text, player.UserId, Enum.TextFilterContext.PublicChat)
			return filtered:GetNonChatStringForBroadcastAsync()
		end)
		if ok and typeof(result) == "string" and result ~= "" then
			text = result
			break
		end
		if Config.Debug then
			warn("[RoadRage] Quick chat filter failed (try " .. attempt .. "): " .. tostring(result))
		end
		if attempt < 2 then
			task.wait(0.5)
		end
	end
	if not text then
		return if IS_STUDIO then line.text else nil -- a failure is never cached: the next send tries again
	end
	if player.Parent then
		cache = filteredLines[player] or {}
		filteredLines[player] = cache
		cache[line.id] = text
	end
	return text
end

local function quickChat(player: Player, lineId: any)
	if typeof(lineId) ~= "string" or #lineId > 32 then
		return
	end
	local line = QuickChat.ById[lineId]
	local now = os.clock()
	if not line or now < (chatReadyAt[player] or 0) then
		return -- the HUD shows the countdown (chatIn), so an early line is a stale tap or an exploit
	end
	local _, carRoot = VehicleService.getPresence(player) -- a passenger's bubble sits on the car they ride in
	if not carRoot then
		-- The bubble sits on your car (e.g. it just exploded). Nothing goes out, so only the short wait.
		chatReadyAt[player] = now + JC.QuickChatRetryCooldown
		toast(player, "💬 Get back in your car to use quick chat")
		return
	end
	-- Spent before anything yields, so a second line can't slip in while we ask Roblox.
	local spentUntil = now + JC.QuickChatCooldown
	chatReadyAt[player] = spentUntil
	if not canChat(player) then
		toast(player, "💬 Chat is off for your account. Honk 📯 or roll your window down instead!")
		return
	end
	local text = filteredLine(player, line)
	local _, root = VehicleService.getPresence(player)
	if not player.Parent or chatReadyAt[player] ~= spentUntil then
		-- Left, or Roblox was so slow that a newer line was handled meanwhile: drop this one and
		-- leave the newer cooldown alone (never two lines less than 10 s apart).
		return
	end
	if not text or not root then
		-- Nothing went out, so this didn't count as a send: a short wait instead of the full cooldown
		-- (still long enough that a filter outage can't be hammered).
		chatReadyAt[player] = os.clock() + JC.QuickChatRetryCooldown
		toast(player, if root then "💬 That line didn't go through. Try again in a moment" else "💬 Get back in your car to use quick chat")
		return
	end
	-- The 10 s run from when the bubble actually shows, even if Roblox took a moment.
	chatReadyAt[player] = os.clock() + JC.QuickChatCooldown
	local payload = {
		userId = player.UserId,
		name = player.DisplayName,
		text = text,
		color = line.color,
		adornee = root,
	}
	JamEvent:FireClient(player, "Bubble", payload)
	for _, other in Players:GetPlayers() do
		if other ~= player and not isTunedOut(other, player) then
			local _, otherRoot = VehicleService.getPresence(other)
			if otherRoot and (otherRoot.Position - root.Position).Magnitude <= JC.BubbleRange then
				-- One thread per listener: an uncached permission check is a web call, and nobody's
				-- bubble should wait behind everyone else's.
				task.spawn(function()
					if canChatWith(player, other) and other.Parent and player.Parent then
						JamEvent:FireClient(other, "Bubble", payload)
					end
				end)
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Windows: up muffles your voice, down lets you pass snacks and throw balloons
--------------------------------------------------------------------------------------------------

local function isWindowDown(player: Player): boolean
	return windowUp[player] ~= true
end

-- Every Wire whose source is `source`. The default voice setup wires each player's
-- AudioDeviceInput (under the Player) to an AudioEmitter on their character, and makes a new
-- emitter + wire on every respawn. GetConnectedWires is the direct way to ask; the descendant search
-- is a fallback in case that method isn't available. VERIFY both in a live voice server.
local function wiresFrom(player: Player, source: Instance)
	local found = {}
	local ok, connected = pcall(function()
		return (source :: any):GetConnectedWires("Output")
	end)
	if ok and typeof(connected) == "table" then
		for _, wire in connected do
			if typeof(wire) == "Instance" and wire:IsA("Wire") and wire.SourceInstance == source then
				found[wire] = true
			end
		end
	end
	for _, root in { player, player.Character } do
		if root then
			for _, child in root:GetDescendants() do
				if child:IsA("Wire") and child.SourceInstance == source then
					found[child] = true
				end
			end
		end
	end
	local list = {}
	for wire in found do
		table.insert(list, wire)
	end
	return list
end

-- Window up = a low-pass AudioFilter between your mic and everything it feeds, so you sound like
-- you're behind glass. Window down = the filter is bypassed. Only the sound's tone changes: no audio
-- is recorded, stored or sent anywhere by this. VERIFY in a live server with two voice accounts.
local function applyWindowMuffle(player: Player)
	local device = player:FindFirstChildOfClass("AudioDeviceInput")
	if not device then
		return
	end
	local up = windowUp[player] == true
	local ok, result = pcall(function(): number?
		local filter = device:FindFirstChild(MUFFLE_NAME)
		if not filter then
			if not up then
				return nil -- never muffled: nothing to undo
			end
			filter = Instance.new("AudioFilter")
			filter.Name = MUFFLE_NAME
			filter.FilterType = Enum.AudioFilterType.Lowpass12dB
			filter.Frequency = WC.MuffleFrequency
			filter.Parent = device
			local feed = Instance.new("Wire")
			feed.Name = MUFFLE_NAME .. "Feed"
			feed.SourceInstance = device
			feed.TargetInstance = filter
			feed.Parent = filter
		end
		-- Re-route every wire that leaves the mic (except our own feed) through the filter. Runs
		-- again after respawns, because the new emitter gets a fresh wire straight from the mic.
		for _, wire in wiresFrom(player, device) do
			if wire.Parent ~= filter then
				wire.SourceInstance = filter
			end
		end
		filter.Bypass = not up
		return #wiresFrom(player, filter)
	end)
	if not ok then
		if Config.Debug then
			warn("[RoadRage] Couldn't update window muffle: " .. tostring(result))
		end
	elseif up and result == 0 and Config.Debug then
		-- Nothing to muffle: the default voice wires live somewhere we don't look, or haven't been
		-- made yet. Snacks, balloons and the bubble still work; only the voice part is missing.
		warn("[RoadRage] Window muffle found no voice wires for " .. player.Name)
	end
end

local function inBubbleRange(viewer: Player, root: BasePart): boolean
	local _, viewerRoot = VehicleService.getVehicle(viewer)
	return viewerRoot ~= nil and (viewerRoot.Position - root.Position).Magnitude <= JC.BubbleRange
end

-- The quiet "⬆ Window up" bubble over a car.
local function windowBubble(player: Player, root: BasePart, down: boolean)
	return {
		userId = player.UserId,
		name = player.DisplayName,
		text = if down then "⬇ Window down" else "⬆ Window up",
		color = Color3.fromRGB(170, 200, 230),
		adornee = root,
		quiet = true,
	}
end

-- Each viewer gets at most one window bubble from a given player every BubbleThrottle seconds, so
-- toggling (or tuning people out) can't become bubble spam. It's counted per viewer, so the fake
-- bubble one muted player gets (setTunedOut) never uses up anyone else's.
local function sendWindowBubble(toggler: Player, viewer: Player, payload)
	local seen = windowBubbleAt[toggler]
	if not seen then
		seen = {}
		windowBubbleAt[toggler] = seen
	end
	local now = os.clock()
	if now - (seen[viewer] or -math.huge) < WC.BubbleThrottle then
		return
	end
	seen[viewer] = now
	JamEvent:FireClient(viewer, "Bubble", payload)
end

local function setWindow(player: Player, down: boolean)
	if isWindowDown(player) == down then
		return
	end
	windowUp[player] = if down then nil else true
	applyWindowMuffle(player)
	-- The state change always happens; only the bubble is throttled.
	local _, root = VehicleService.getVehicle(player)
	if root then
		local payload = windowBubble(player, root, down)
		for _, other in Players:GetPlayers() do
			-- Either way round: someone you tuned out always sees your window as up (windowOpenFor),
			-- and someone who tuned you out doesn't get your bubbles.
			if other == player or (not eitherTunedOut(other, player) and inBubbleRange(other, root)) then
				sendWindowBubble(player, other, payload)
			end
		end
	end
end

local function toggleWindow(player: Player)
	local now = os.clock()
	if now - (lastWindow[player] or -math.huge) < WC.ToggleCooldown then
		return
	end
	lastWindow[player] = now
	setWindow(player, not isWindowDown(player))
end

-- Tune out (personal mute). The muted player is never told: to them your window simply looks up
-- from now on (windowOpenFor). If it's really down, they get the same quiet bubble a real roll-up
-- shows, through the same per-viewer throttle, so on the HUD a mute looks like a roll-up. With voice
-- it doesn't quite: they hear silence (the two-way block), not the muffle a real roll-up makes.
local function setTunedOut(listener: Player, speaker: Player, on: boolean)
	local set = tunedOut[listener]
	if not set then
		set = {}
		tunedOut[listener] = set
	end
	set[speaker.UserId] = if on then true else nil
	if on then
		offerEscape(listener, speaker)
	end
	-- Voice is blocked both ways, so both devices' lists change.
	applyVoiceBlocks(speaker)
	applyVoiceBlocks(listener)
	JamEvent:FireClient(listener, "Tuned", { userId = speaker.UserId, name = speaker.DisplayName, on = on })
	if isWindowDown(listener) and not isTunedOut(speaker, listener) then
		local _, root = VehicleService.getVehicle(listener)
		if root and inBubbleRange(speaker, root) then
			sendWindowBubble(listener, speaker, windowBubble(listener, root, not on))
		end
	end
end

-- The neighbour entry for `target` if they're right beside `player` (left/right, within reach).
local function besideMe(player: Player, target: Player)
	for _, entry in neighbors[player] or {} do
		if entry.player == target then
			if (entry.side == "left" or entry.side == "right") and entry.distance <= WC.PassRadius then
				return entry
			end
			return nil
		end
	end
	return nil
end

-- The arc of a snack or balloon flying window to window, for everyone close enough to see it
-- (or only the thrower, when the target mustn't learn about it). Returns who saw it, so the same
-- people see it bounce, if it does.
local function showToss(player: Player, target: Player, kind: string, onlyThrower: boolean?): { Player }
	local viewers = {}
	local _, fromRoot = VehicleService.getVehicle(player)
	local _, toRoot = VehicleService.getVehicle(target)
	if not fromRoot or not toRoot then
		return viewers
	end
	local payload = { kind = kind, from = fromRoot, to = toRoot }
	if onlyThrower then
		JamEvent:FireClient(player, "Toss", payload)
		return { player }
	end
	for _, other in Players:GetPlayers() do
		-- Hidden from anyone the thrower or the target tuned out: to them that window always looks
		-- up (windowOpenFor), so something flying through it would give the mute away.
		local hidden = other ~= player and (isTunedOut(player, other) or isTunedOut(target, other))
		if not hidden and inBubbleRange(other, fromRoot) then
			table.insert(viewers, other)
			JamEvent:FireClient(other, "Toss", payload)
		end
	end
	return viewers
end

-- It hit a closed window and drops onto the road.
local function showBounce(viewers: { Player }, player: Player, target: Player, kind: string)
	local _, fromRoot = VehicleService.getVehicle(player)
	local _, toRoot = VehicleService.getVehicle(target)
	if not toRoot then
		return
	end
	for _, other in viewers do
		if other.Parent then
			JamEvent:FireClient(other, "TossBounced", { kind = kind, from = fromRoot, to = toRoot })
		end
	end
end

-- `target`'s splashes in the last minute: when the latest one landed (target grace) and how many
-- (per-target cap). With `viewer`, only the splashes that viewer was shown.
local function recentSplashes(target: Player, now: number, viewer: Player?): (number, number)
	local kept, latest, count = {}, -math.huge, 0
	for _, entry in splashLog[target] or {} do
		if now - entry.at < 60 then
			table.insert(kept, entry)
			if viewer == nil or entry.seen[viewer.UserId] then
				latest = math.max(latest, entry.at)
				count += 1
			end
		end
	end
	splashLog[target] = kept
	return latest, count
end

-- Their free revenge balloon is aimed at exactly this player and hasn't expired.
local function hasBalloonRevenge(player: Player, target: Player, now: number): boolean
	local r = balloonRevenge[player]
	return r ~= nil and r.attacker == target and now < r.untilTime
end

-- What the thrower sees as the target's window. Someone who tuned you out looks like they have
-- their window up, so a mute is never revealed (Roblox's own mute is silent too).
local function windowOpenFor(viewer: Player, target: Player): boolean
	return isWindowDown(target) and not isTunedOut(target, viewer)
end

local function passSnack(player: Player, target: Player, now: number)
	if not windowOpenFor(player, target) then
		toast(player, "🔒 " .. target.DisplayName .. "'s window is up. Try again when it's down")
		return
	end
	setWindow(player, true) -- you can't pass anything through glass: roll yours down
	snackReadyAt[player] = now + WC.SnackCooldown
	local viewers = showToss(player, target, "snack")
	toast(player, "🍩 You passed " .. target.DisplayName .. " a donut. Wholesome.")
	task.delay(WC.TossSeconds, function()
		if not target.Parent then
			return
		end
		if not windowOpenFor(player, target) then
			-- They rolled up on your donut mid-air.
			showBounce(viewers, player, target, "snack")
			if player.Parent then
				toast(player, "😢 " .. target.DisplayName .. " rolled the window up. The donut hit the glass.")
			end
			return
		end
		-- Calming the same person over and over does nothing new: one calm per pair per cooldown.
		local given = snackPairAt[player] or {}
		local calmed = 0
		if now - (given[target] or -math.huge) >= WC.SnackPairCooldown then
			calmed = RageService.calm(target, WC.SnackCalm)
			if calmed > 0 then
				given[target] = now
			end
		end
		if player.Parent then
			snackPairAt[player] = given -- never re-create bookkeeping for a giver who already left
		end
		JamEvent:FireClient(target, "Snack", { name = player.DisplayName, calm = math.floor(calmed + 0.5) })
	end)
end

-- 💦 Water balloon: a jam prank, not a shop sabotage, so it keeps its own anti-grief counters
-- (docs/MONETIZATION.md rule 3) instead of touching the sabotage ones. Otherwise a friend could
-- splash you on purpose to make you immune to a paid Car Swap.
local function throwBalloon(player: Player, target: Player, now: number)
	-- A free revenge balloon (they splashed you first) can't be dodged: the attacker gave up their
	-- protection, grace, per-minute cap, closed window and tune-out by throwing first. Only the
	-- in-flight check still applies. It can't be farmed: each one needs a landed paid hit from the
	-- target, is used up on the throw, and earns no revenge back.
	local free = hasBalloonRevenge(player, target, now)
	local mutedByTarget = isTunedOut(target, player) and not free
	if not free then
		local protected = SabotageService.isProtected(target)
		if protected then
			toast(player, "💦 " .. protected)
			return
		end
		if now - (joinedJamAt[target] or -math.huge) < WC.BalloonJoinGrace then
			toast(player, "💦 " .. target.DisplayName .. " just pulled in. Let them settle first.")
			return
		end
		-- A hidden throw only counts the splashes its thrower was shown: anything else would tell
		-- them about a splash that happened behind a window that looks closed to them.
		local lastSplash, splashCount = recentSplashes(target, now, if mutedByTarget then player else nil)
		if now - lastSplash < WC.BalloonTargetGrace then
			toast(player, "💦 " .. target.DisplayName .. " is still drying off. Give them a sec.")
			return
		end
		if splashCount >= WC.BalloonTargetMaxPerMinute then
			toast(player, "💦 " .. target.DisplayName .. " has been splashed enough this minute.")
			return
		end
	end
	-- A hidden throw (they tuned you out) never touches them, so it neither waits for nor blocks
	-- anyone else's balloon: you couldn't see those anyway (showToss hides them from you).
	if inFlight[target] and not mutedByTarget then
		toast(player, "💦 One's already in the air. Give it a sec.")
		return
	end
	if not free and not RageService.spend(player, WC.BalloonRageCost) then
		toast(player, if RageService.getState(player).ready
			then "💦 Your full meter is for RAGE MODE! Use it first."
			else string.format("💦 Water balloons cost %d rage. Get angrier.", WC.BalloonRageCost))
		return
	end
	if free then
		balloonRevenge[player] = nil
	end
	setWindow(player, true)
	balloonReadyAt[player] = now + WC.BalloonCooldown
	local wasOpen = windowOpenFor(player, target)
	-- Thrown at someone who tuned you out: it plays out exactly like a closed window, for you only.
	local viewers = showToss(player, target, "balloon", mutedByTarget)
	if not mutedByTarget then
		inFlight[target] = true
	end
	-- Hit or bounce is decided when it lands, so rolling the window up mid-air saves you. That's the clip.
	task.delay(WC.TossSeconds, function()
		if not mutedByTarget then
			inFlight[target] = nil
		end
		if not target.Parent then
			return
		end
		-- A throw that started hidden stays hidden even if they tune you back in mid-air; tuning you
		-- out mid-air still saves them.
		local muted = mutedByTarget or (isTunedOut(target, player) and not free)
		if muted or (not free and not isWindowDown(target)) then
			showBounce(viewers, player, target, "balloon")
			if player.Parent then
				toast(player, if wasOpen
					then "😱 " .. target.DisplayName .. " rolled the window up JUST in time. It bounced off."
					else "😎 " .. target.DisplayName .. " had the window up. It bounced off the glass.")
			end
			if not muted then
				JamEvent:FireClient(target, "Bounced", { name = player.DisplayName, justInTime = wasOpen })
			end
			return
		end
		local landedAt = os.clock()
		-- Who saw it (the toss viewers), for later hidden throws. UserIds, so no leaver is kept alive.
		local seen = {}
		for _, viewer in viewers do
			seen[viewer.UserId] = true
		end
		local history = splashLog[target] or {}
		table.insert(history, { at = landedAt, seen = seen })
		splashLog[target] = history
		-- Counterplay: the victim gets one free balloon back at the thrower for a little while
		-- (not after a revenge hit, so it can't ping-pong forever for free).
		local revengeSeconds = 0
		if player.Parent and not free then
			balloonRevenge[target] = { attacker = player, untilTime = landedAt + WC.BalloonRevengeWindow }
			revengeSeconds = WC.BalloonRevengeWindow
		end
		if player.Parent then
			toast(player, if free then "💦 REVENGE SPLASH on " .. target.DisplayName .. "!" else "💦 SPLASH! Direct hit on " .. target.DisplayName)
		end
		Effect:FireClient(target, "Splash", {
			from = player.DisplayName,
			duration = WC.BalloonSplashSeconds,
			revengeSeconds = revengeSeconds,
		})
		RageService.add(target, WC.BalloonRage, "balloon")
		JamService.Splashed:Fire(player, target)
	end)
end

local function passItem(player: Player, kind: string, userId: any)
	if not isUserId(userId) then
		return
	end
	local target = Players:GetPlayerByUserId(userId)
	if not target or target == player then
		return
	end
	local now = os.clock()
	local readyTable = if kind == "snack" then snackReadyAt else balloonReadyAt
	if now < (readyTable[player] or 0) then
		toast(player, string.format("%s Ready again in %ds", if kind == "snack" then "🍩" else "💦", math.ceil(readyTable[player] - now)))
		return
	end
	if not besideMe(player, target) then
		toast(player, "Pull up right beside " .. target.DisplayName .. " first (window to window) 🚗")
		return
	end
	-- You can't pelt someone you've muted: muting must never be a shield for attacking, and a toss
	-- out of a window that looks closed to them would tell them they're muted. That includes your
	-- free revenge balloon: tune them back in to use it. If THEY muted you, it simply plays out like a
	-- closed window (throwBalloon).
	if isTunedOut(player, target) then
		toast(player, "🔇 You tuned " .. target.DisplayName .. " out. Tune them back in first.")
		return
	end
	if kind == "snack" then
		passSnack(player, target, now)
	else
		throwBalloon(player, target, now)
	end
end

--------------------------------------------------------------------------------------------------
-- Fender bender: the whole jam stops; a honk chorus clears it
--------------------------------------------------------------------------------------------------

-- In the jam right now: on the jam road, or on a ramp lane right beside it (an exit's lane before its
-- gate). Not downtown: downtown keeps moving in a fender bender.
local function inJam(player: Player): boolean
	local track = TrafficService.getTrack(player)
	return track ~= nil and (TrafficService.isJamRoad(track.road) or TrafficService.isBesideJam(track))
end

local function playersInJam()
	local list = {}
	for _, player in Players:GetPlayers() do
		if inJam(player) then
			table.insert(list, player)
		end
	end
	return list
end

-- Honkers needed right now: never more than the players still in the jam (people leave mid-jam).
local function chorusNeeded(jam): number
	return math.max(1, math.min(jam.needed, #playersInJam()))
end

local function chorusHonkers(jam, now: number)
	local honkers = {}
	for honker, at in jam.honks do
		if honker.Parent and now - at <= SC.ChorusWindow then
			table.insert(honkers, honker)
		end
	end
	return honkers
end

local function finishStandstill(chorus)
	local jam = standstill
	if not jam then
		return
	end
	standstill = nil
	TrafficService.endStandstill(SC.SurgeDuration, SC.SurgeSpeed)
	local names = {}
	if chorus then
		for _, honker in chorus do
			if honker.Parent then
				table.insert(names, honker.DisplayName)
				DataService.earnBolts(honker, SC.ChorusBonusCash) -- play money: 🔩 Bolts (cash before the split)
			end
		end
	end
	-- Only the people who were in it (or are in the jam now) hear that it's over.
	local audience = table.clone(jam.notified)
	for _, player in playersInJam() do
		audience[player] = true
	end
	for player in audience do
		if player.Parent then
			JamEvent:FireClient(player, "StandstillOver", {
				chorus = if chorus then names else nil,
				cash = if chorus and table.find(chorus, player) then SC.ChorusBonusCash else 0,
			})
		end
	end
end

local function onStandstillHonk(player: Player)
	local jam = standstill
	if not jam or not inJam(player) then
		return
	end
	local now = os.clock()
	if now < jam.opensAt then
		return
	end
	jam.honks[player] = now
	local honkers = chorusHonkers(jam, now)
	if #honkers >= chorusNeeded(jam) then
		finishStandstill(honkers)
	end
end

-- Required lazily: TutorialService boots after JamService (Main.server ORDER) and needs nothing from it.
local tutorialModule = nil
local function tutorialService()
	if tutorialModule == nil then
		local module = script.Parent:FindFirstChild("TutorialService")
		local ok, result = pcall(function()
			return if module then require(module) else nil
		end)
		tutorialModule = if ok and result then result else false
	end
	return tutorialModule or nil
end

local function standstillTick(now: number, nextAt: number): number
	local jam = standstill
	if jam then
		-- Re-checked every tick too: when someone leaves the road, fewer honkers are needed, and the
		-- ones already honking shouldn't have to honk again.
		if now >= jam.opensAt then
			local honkers = chorusHonkers(jam, now)
			if #honkers >= chorusNeeded(jam) then
				finishStandstill(honkers)
				return nextAt
			end
		end
		if now >= jam.endsAt then
			finishStandstill(nil)
		end
		return nextAt
	end
	if now < nextAt then
		return nextAt
	end
	local onRoad = playersInJam()
	if #onRoad < SC.MinPlayersOnRoad then
		return now + SC.RetryDelay -- nobody to strand right now: check again soon
	end
	if SC.WaitForTutorial then
		-- A new player's coach cards are up: the fender bender waits (playtest 2026-12-10, first-minute clutter).
		local Tutorial = tutorialService()
		for _, player in onRoad do
			if Tutorial and Tutorial.isRunning(player) then
				return now + SC.RetryDelay
			end
		end
	end
	TrafficService.startStandstill(SC.Duration)
	local jam = {
		endsAt = now + SC.Duration,
		opensAt = now + SC.ChorusOpensAfter,
		needed = math.clamp(#onRoad, 1, SC.ChorusMaxHonkers),
		honks = {},
		notified = {},
	}
	standstill = jam
	for _, player in onRoad do
		jam.notified[player] = true
		JamEvent:FireClient(player, "Standstill", {
			duration = SC.Duration,
			needed = jam.needed,
			opensIn = SC.ChorusOpensAfter,
		})
	end
	return now + SC.Duration + rng:NextNumber(SC.IntervalMin, SC.IntervalMax)
end

local function runStandstills()
	local nextAt = os.clock() + SC.FirstDelay
	while true do
		task.wait(0.5)
		local ok, result = pcall(standstillTick, os.clock(), nextAt)
		if ok then
			nextAt = result
		else
			warn("[RoadRage] Fender bender failed: " .. tostring(result))
			-- Never leave the whole road frozen because of an error.
			standstill = nil
			TrafficService.endStandstill(0, 0)
			nextAt = os.clock() + SC.IntervalMin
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
	elseif action == "window" then
		toggleWindow(player)
	elseif action == "snack" or action == "balloon" then
		passItem(player, action, arg)
	elseif action == "tune" then
		if not isUserId(arg) then
			return
		end
		local speaker = Players:GetPlayerByUserId(arg)
		if speaker and speaker ~= player then
			setTunedOut(player, speaker, not isTunedOut(player, speaker))
		end
	elseif extraActions[action] then
		extraActions[action](player, arg)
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
	DataService.earnBolts(player, amount) -- play money: 🔩 Bolts (cash before the split)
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
			-- One way only: you earn nothing beside someone you tuned out, but they still earn beside
			-- you, so the mute stays invisible to them. Progress is measured along the jam (a ramp lane
			-- beside it counts at the spot level with you), and only on the road it was last measured
			-- on: distances on two roads can't be compared. (delta: creeping over a loop's seam is
			-- progress too, not a lap backwards.)
			local road, s = TrafficService.jamSpot(track)
			if track and not road then
				road, s = track.road, track.s
			end
			if
				track
				and TrafficService.getTrack(other)
				and not isTunedOut(player, other)
				and (record.lastS == nil or (road == record.lastRoad and LaneMath.delta(road, record.lastS, s) >= JC.BuddyMinProgress))
			then
				payBuddy(player, other, (ticks - record.paid) * JC.BuddyCash, not record.everPaid)
				record.everPaid = true
			end
			if track then
				record.lastS, record.lastRoad = s, road
			end
			record.paid = ticks
		end
	end

	for other, record in known do
		if now - record.lastSeen > JC.PairGrace then
			known[other] = nil
			-- Ended because this player hit DRIVE AWAY? Tell both sides, with no blame and no reward:
			-- nobody should earn anything for making someone leave. Each message is skipped only if its
			-- receiver tuned the other one out. (Skipping both would itself give a mute away: everyone
			-- can see the lane part, so a missing message is the tell.)
			if
				other.Parent
				and record.lastSeen - record.since >= JC.DitchMinSeconds
				and now - (lastEscape[player] or -math.huge) < JC.DroveAwayWindow
			then
				if not isTunedOut(player, other) then
					JamEvent:FireClient(player, "DroveAway", { name = other.DisplayName })
				end
				if not isTunedOut(other, player) then
					JamEvent:FireClient(other, "Ditched", { name = player.DisplayName })
				end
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
		-- now (exploded, reset). With Jam.RejoinEveryRespawn every later car joins too (a garage swap
		-- included): RageCity free-roam is no longer a place players are meant to stay.
		local recent = lastTracked[player] ~= nil and now - lastTracked[player].at < JC.RejoinMemory
		-- Every respawn after the first car goes back on the road too (a RESET after a long time
		-- stuck sideways used to leave you alone in the RageCity field: playtest 2026-12-10).
		local respawn = hadCar[player] == true and JC.RejoinEveryRespawn == true
		if JC.AutoJoinOnSpawn and (not hadCar[player] or recent or respawn) then
			joinAt[player] = now + (if respawn and not recent then JC.RespawnJoinDelay or JC.AutoJoinDelay else JC.AutoJoinDelay)
			retryJoin[player] = respawn or nil
		end
		hadCar[player] = true
	end
	if track then
		retryJoin[player] = nil
		lastTracked[player] = { at = now, position = model:GetPivot().Position }
		joinAt[player] = nil
		offRoadSince[player] = nil
		return
	end
	if held(player) then
		-- Parked in the party lobby: the lobby drives them in when they're ready.
		joinAt[player], offRoadSince[player] = nil, nil
		return
	end
	if joinAt[player] and now >= joinAt[player] then
		joinAt[player] = nil
		if JamService.join(player, true) then
			retryJoin[player] = nil
		elseif retryJoin[player] or TrafficService.recentJamSpot(player, JC.LastSpotMemory) then
			-- Nowhere to put them back yet (a paid obstacle filling the stretch behind where they left):
			-- try again shortly, while that spot is still remembered.
			joinAt[player] = now + JC.AutoJoinDelay
		end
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
		local model = VehicleService.getVehicle(player)
		-- Passengers (ride along) are next to whoever their car is next to, and never "next to" the
		-- people in their own car: no buddy cash for sitting in your friend's back seat.
		local carModel, root, seat = VehicleService.getPresence(player)
		if root and seat then
			cars[player] = { position = root.Position, seatCFrame = seat.CFrame, car = carModel }
		end
		autoJoin(player, model, now)
		-- First time the traffic wall closes around them: say what it is and how to get out (🔍 only
		-- for someone who can chat: MatchService turns the others away). First pocket: what it's for.
		local wall = TrafficService.getWall(player)
		if wall == "room" and not toldRoom[player] then
			toldRoom[player] = true
			toast(player, "🔒 You're in a room! The traffic won't let anyone out. 🚪 LEAVE to move on")
		elseif wall == "box" and not toldBoxed[player] then
			toldBoxed[player] = true
			if Config.Match.Enabled and JamService.canSocialise(player) ~= false then
				toast(player, "🚧 The traffic has you boxed in! Flip 🔍 to find someone to chat with, or hit 🚨 SIREN")
			else
				toast(player, "🚧 The traffic has you boxed in! Hit 🚨 SIREN, or build rage for 🤬 RAGE MODE")
			end
		elseif wall == "pocket" and not toldPocket[player] then
			toldPocket[player] = true
			toast(player, "🚗 The traffic gave you some room! Show off your car, pass a 🍩 or throw a 💦")
		end
	end
	for _, player in Players:GetPlayers() do
		local mine = cars[player]
		local list = {}
		if mine then
			for other, theirs in cars do
				if other ~= player and theirs.car ~= mine.car then
					local distance = (theirs.position - mine.position).Magnitude
					-- Someone on the overpass above you isn't "next to" you.
					local heightGap = math.abs(theirs.position.Y - mine.position.Y)
					if distance <= JC.ChatRadius and heightGap <= JC.NeighborMaxHeightGap then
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
		local riding = VehicleService.getRideDriver(other) ~= nil -- a passenger: nothing to pass to
		table.insert(shown, {
			userId = other.UserId,
			name = other.DisplayName,
			side = entry.side,
			distance = math.floor(entry.distance),
			seconds = if record then math.floor(now - record.since) else 0,
			mic = other:FindFirstChildOfClass("AudioDeviceInput") ~= nil,
			tunedOut = isTunedOut(player, other),
			windowDown = windowOpenFor(player, other), -- someone who tuned you out always looks "window up"
			canPass = not riding and (entry.side == "left" or entry.side == "right") and entry.distance <= WC.PassRadius,
			riding = riding,
		})
	end
	local readyAt = escapeReadyAt[player] or 0
	local jam = standstill
	local standstillInfo = nil
	if jam and inJam(player) then
		standstillInfo = {
			endsIn = math.max(0, math.ceil(jam.endsAt - now)),
			opensIn = math.max(0, math.ceil(jam.opensAt - now)),
			needed = chorusNeeded(jam),
			have = #chorusHonkers(jam, now),
		}
	end
	local revenge = balloonRevenge[player]
	local chat = chatAllowed[player]
	if not chat or now >= chat.untilTime then
		refreshChat(player) -- background: getState runs inside StateService's loop and must not yield
	end
	return {
		canChat = if chat then chat.ok else nil, -- nil until the first permission check comes back
		chatIn = math.max(0, math.ceil((chatReadyAt[player] or 0) - now)), -- quick-chat cooldown
		windowDown = isWindowDown(player),
		snackIn = math.max(0, math.ceil((snackReadyAt[player] or 0) - now)),
		balloonIn = math.max(0, math.ceil((balloonReadyAt[player] or 0) - now)),
		balloonRageCost = WC.BalloonRageCost,
		-- Your free revenge balloon (after being splashed) is aimed at this player.
		balloonRevengeUserId = if revenge and now < revenge.untilTime and revenge.attacker.Parent
			then revenge.attacker.UserId
			else nil,
		standstill = standstillInfo,
		neighbors = shown,
		escapeReady = now >= readyAt,
		escapeIn = math.max(0, math.ceil(readyAt - now)),
		escapeRageCost = JC.EscapeRageCost,
		wall = TrafficService.getWall(player), -- "box", "pocket", "room" or nil (the traffic wall, Config.Wall / Config.Rooms)
		room = TrafficRooms.size(TrafficRooms.roomOf(player)), -- players in your traffic room (0: none): the button is 🚪 LEAVE
		leaveIn = math.max(0, math.ceil((lastLeave[player] or -math.huge) + Config.Rooms.LeaveCooldown - now)),
		canJoin = TrafficService.getMainRoad() ~= nil
			and not TrafficService.getTrack(player)
			and VehicleService.getRideDriver(player) == nil, -- passengers ride; HOP OUT is theirs
	}
end

-- MatchService: a pass (a Roblox block of your match) frees you from a shared pocket the same way a mute does.
JamService.offerEscape = offerEscape

function JamService.isTunedOut(listener: Player, speaker: Player): boolean
	return isTunedOut(listener, speaker)
end

-- Lets another service own a JamAction intent (MatchService: "seek", "pass"). The handler runs
-- after JamAction's type check and rate limit, and must still validate its own argument.
function JamService.registerAction(action: string, handler: (Player, any) -> ())
	extraActions[action] = handler
end

-- MatchService's say in DRIVE AWAY: hook(player, false) answers "would this skip a match?" with
-- "free", "plain" or nil (see driveAway), and hook(player, true) carries the skip out.
function JamService.setSkipHook(hook: (Player, boolean) -> string?)
	skipHook = hook
end

-- Has voice (an AudioDeviceInput under the Player)? Voice is 13+ and age-checked by Roblox.
function JamService.hasMic(player: Player): boolean
	return player:FindFirstChildOfClass("AudioDeviceInput") ~= nil
end

-- Can this player talk to anyone at all: by voice, or by quick chat (Roblox chat permissions)?
-- nil = Roblox hasn't answered yet. Never yields.
function JamService.canSocialise(player: Player): boolean?
	if JamService.hasMic(player) then
		return true
	end
	local chat = chatAllowed[player]
	if not chat or os.clock() >= chat.untilTime then
		refreshChat(player)
	end
	return if chat then chat.ok else nil
end

-- Could these two actually talk: both on voice, or Roblox lets them see each other's chat
-- (TextChatService:CanUsersChatAsync, which also covers age groups and parental controls)?
-- Never yields: nil means "asking Roblox, try again in a moment".
function JamService.canTalk(a: Player, b: Player): boolean?
	if JamService.hasMic(a) and JamService.hasMic(b) then
		return true
	end
	local first, second = a, b
	if b.UserId < a.UserId then
		first, second = b, a
	end
	local byListener = pairChatAllowed[first]
	local known = cachedChatAnswer(byListener and byListener[second])
	if known ~= nil then
		return known
	end
	-- A few at a time: a full queue of text-only players would otherwise ask about every pair at once.
	-- The rest are asked on later passes (the matchmaker calls this again every tick).
	local key = first.UserId .. ":" .. second.UserId
	if not talkChecking[key] and talkChecks < MAX_TALK_CHECKS then
		talkChecking[key] = true
		talkChecks += 1
		task.spawn(function()
			canChatWith(first, second) -- never throws: chatAnswer wraps the web call in pcall
			talkChecking[key] = nil
			talkChecks -= 1
		end)
	end
	return nil
end

-- PhoneService's typed text (captions and comments) follows the same Roblox chat permissions as
-- quick chat, through these caches instead of a second copy of them.
-- canChat: may this player write text others see (TextChatService:CanUserChatAsync)? Yields the
-- first time; cached for ChatPermissionCacheSeconds after that.
function JamService.canChat(player: Player): boolean
	return canChat(player)
end

-- The cached answer to canChat, never yielding: nil until Roblox has answered once. A stale answer
-- is returned while a fresh one is asked for in the background.
function JamService.cachedChat(player: Player): boolean?
	local chat = chatAllowed[player]
	if not chat or os.clock() >= chat.untilTime then
		refreshChat(player)
	end
	return if chat then chat.ok else nil
end

-- canChatWith: may `listener` see text `sender` wrote (TextChatService:CanUsersChatAsync: age
-- groups, parental controls, blocks)? Yields the first time for a pair; cached after that.
function JamService.canChatWith(sender: Player, listener: Player): boolean
	return canChatWith(sender, listener)
end

-- The cached answer to canChatWith, never yielding: nil when this pair was never asked. A stale
-- answer is returned while a fresh one is asked for in the background.
local pairRefreshing = {} -- ["senderId:listenerId"] = true while cachedChatWith re-asks Roblox
function JamService.cachedChatWith(sender: Player, listener: Player): boolean?
	local byListener = pairChatAllowed[sender]
	local entry = byListener and byListener[listener]
	if not entry then
		return nil
	end
	if os.clock() >= entry.untilTime then
		local key = sender.UserId .. ":" .. listener.UserId
		if not pairRefreshing[key] then
			pairRefreshing[key] = true
			task.spawn(function()
				-- Expired, so this asks Roblox again (chatAnswer wraps the web call in pcall).
				canChatWith(sender, listener)
				pairRefreshing[key] = nil
			end)
		end
	end
	return entry.ok
end

-- LobbyService: `hold(player)` true = they're in the party lobby. Auto-join, join and placeBeside
-- leave them alone until it returns false (the lobby releases them, then places them itself).
function JamService.setJoinHold(hold: (Player) -> boolean)
	joinHold = hold
end

-- In the party lobby right now (MatchService leaves them out of matching).
function JamService.isHeld(player: Player): boolean
	return held(player)
end

-- Another rule for who can't hear whom: `filter(speaker, listener)` true = listener can't hear the
-- speaker. Applied with the tune-out lists; call refreshVoice when its answer changes.
function JamService.addVoiceFilter(filter: (Player, Player) -> boolean)
	table.insert(voiceFilters, filter)
end

function JamService.refreshVoice(speaker: Player)
	applyVoiceBlocks(speaker)
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function JamService.start()
	if not JC.Enabled then
		return
	end
	Remotes.event("JamAction").OnServerEvent:Connect(onAction)
	-- The traffic wall never keeps two people in one pocket when either tuned the other out: they get
	-- boxes of their own, and the jam soon carries them apart. (Muting someone you already share a
	-- pocket with also frees your Drive Away: offerEscape.)
	TrafficService.addPocketFilter(function(a: Player, b: Player): boolean
		return not eitherTunedOut(a, b)
	end)

	-- Honking at the player next to you annoys them a little (unless they tuned you out).
	RageService.Honked.Event:Connect(function(player: Player)
		if SC.Enabled then
			onStandstillHonk(player)
		end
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
		refreshChat(player) -- warm the cache so the HUD knows whether to show 💬 CHAT
		if not WC.StartsDown then
			windowUp[player] = true
			task.delay(1, applyWindowMuffle, player)
		end
		watchConnections[player] = {
			player.ChildAdded:Connect(function(child)
				if child:IsA("AudioDeviceInput") then
					task.defer(applyVoiceBlocks, player)
					task.delay(1, applyWindowMuffle, player)
				end
			end),
			-- A respawn gets a fresh AudioEmitter + Wire from the default voice setup: re-route it.
			player.CharacterAdded:Connect(function()
				task.delay(1, applyWindowMuffle, player)
				task.delay(4, applyWindowMuffle, player)
			end),
		}
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		neighbors[player], pairings[player], lastAnnounced[player] = nil, nil, nil
		escapeReadyAt[player], lastEscape[player], buddyCash[player] = nil, nil, nil
		lastLeave[player] = nil
		seenCar[player], joinAt[player], offRoadSince[player] = nil, nil, nil
		lastTracked[player], hadCar[player], retryJoin[player] = nil, nil, nil
		windowUp[player], lastWindow[player], snackPairAt[player] = nil, nil, nil
		snackReadyAt[player], balloonReadyAt[player] = nil, nil
		splashLog[player], inFlight[player], balloonRevenge[player], joinedJamAt[player] = nil, nil, nil, nil
		chatAllowed[player], chatChecking[player], pairChatAllowed[player] = nil, nil, nil
		filteredLines[player], chatReadyAt[player], windowBubbleAt[player] = nil, nil, nil
		for _, seen in windowBubbleAt do
			seen[player] = nil
		end
		for _, byListener in pairChatAllowed do
			byListener[player] = nil
		end
		for _, connection in watchConnections[player] or {} do
			connection:Disconnect()
		end
		watchConnections[player] = nil
		for _, known in pairings do
			known[player] = nil
		end
		for _, given in snackPairAt do
			given[player] = nil
		end
		for victim, r in balloonRevenge do
			if r.attacker == player then
				balloonRevenge[victim] = nil
			end
		end
		if standstill then
			standstill.honks[player] = nil
			standstill.notified[player] = nil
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

	if SC.Enabled then
		task.spawn(runStandstills)
	end

	while true do
		local ok, err = pcall(scan)
		if not ok then
			warn("[RoadRage] JamService scan failed: " .. tostring(err))
		end
		task.wait(JC.ScanInterval)
	end
end

return JamService
