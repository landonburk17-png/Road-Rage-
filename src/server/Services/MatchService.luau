--[[
	MatchService: "looking to chat". Chat rooms in bumper-to-bumper traffic.

	Flip the 🔍 toggle and you're in the queue. The server pairs you with another driver who is also
	looking, and then the TRAFFIC brings you together:
	  - Close by (Config.Match.DriveUpRange along the road, the short way round a loop): the NPCs
	    between you pull aside, the cars ahead of the driver in front are held to a crawl, and the
	    one behind drives up.
	  - Far apart, on another road, or not on the road yet: the jam shuffles one of you in right
	    beside the other (the same landing as joining the jam).
	Like Neighbors (Landon 2026-12-10, Config.Match.TeleportOnMatch): the pair is picked at random from
	everyone looking in the server (RandomPairing), and a moment after MATCH FOUND one of them is
	teleported in beside the other. Side by side, the two share a sealed traffic room (TrafficRooms):
	nobody gets out but by 🚪 LEAVE (the Drive Away button), which skips the match, drops the leaver far
	behind and keeps them apart from the room for a while. Someone already in a room is never moved out
	of it: their match comes to them, into the room, while it has space (Config.Rooms.MaxPlayers).
	Once you're side by side it's a normal jam pairing (neighbours card, voice, quick chat, snacks,
	jam buddies), and both lanes ahead of you roll at the same speed so you stay level.

	Leaving
	  - DRIVE AWAY is SKIP (JamService asks us through its skip hook). Side by side it's free. Before
	    you've met it still skips, but the lane only parts if your normal Drive Away charge is ready,
	    so a match is never a way around Drive Away's cost. Both of you go back in the queue and
	    aren't paired again for a while.
	  - Toggle 🔍 off to leave the queue. Your match keeps looking.
	  - Drift out of chat range for a few seconds and the match just ends: nobody is ever chased.

	Who gets paired
	  - Only players who asked. Never someone who tuned the other out, never two players Roblox says
	    can't chat with each other (unless both are on voice), and never a pair that just skipped.
	  - A client that has the other player blocked in the Roblox menu passes on the match ("pass"),
	    and that pair is never matched again this session. A pass, and a tune-out of your match, look
	    like an ordinary skip to the other side ("moved on", after a short random pause), and the
	    queue count they see leaves out anyone they can't be paired with: a block or a mute is never
	    given away.
	  - Voice is 13+ and age-checked, so nothing here needs it: the match, the merge and the HUD are
	    the same for a text-only player, who talks with quick chat (pillar 5).

	Path-agnostic: every distance here is lane distance from TrafficService.getTrack (s, one axis
	shared by every lane of a road, on the right level where roads cross: see RoadNetwork), never a
	world axis, so it works on curves, bridges, tunnels and overpasses.

	Server authoritative: the client only sends "seek" (true / false) and "pass" (a UserId), through
	JamAction's type check and rate limit. Who is matched, where anyone is put and when a skip is free
	are all decided here.

	Pillars: 1 (traffic is the matchmaker), 2 (every match is a frenemy), 4 (the jam parts and your
	match rolls up beside you), 5 (works without voice).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath")) -- gaps on a loop road are measured the short way round
local Remotes = require(Shared:WaitForChild("Remotes"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local GarageService = require(script.Parent:WaitForChild("GarageService")) -- collection stats (car unlocks)
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local TrafficRooms = require(script.Parent:WaitForChild("TrafficRooms")) -- a match shares a sealed traffic room (Config.Rooms)
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local MC = Config.Match
local ENABLED = MC.Enabled and Config.Jam.Enabled

local MatchService = {}

local rng = Random.new()

local seeking = {} -- [Player] = { since, readyAt }: everyone with the toggle on, matched or not
local matchOf = {} -- [Player] = match
local matches = {} -- { { a, b, state = "merging" | "together", createdAt, togetherAt, apartSince, returnedAt, pendingEnd, passedBy, closest, closerAt } }
local avoid = {} -- [Player] = { [UserId] = os.clock() until which they aren't paired again }
local toggledAt = {} -- [Player] = os.clock() of their last toggle
local skipReadyAt = {} -- [Player] = os.clock() when their next free skip is allowed
local shuffleReadyAt = {} -- [Player] = os.clock() when the traffic may shuffle them again
local noCarSince = {} -- [Player] = os.clock() a matched player lost their car
local met = {} -- [Player] = { [UserId] = true }: partners already counted toward the "chats" collection stat this session

local Effect = Remotes.event("Effect")
local JamEvent = Remotes.event("JamEvent")

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- In a car: can be matched and moved.
local function eligible(player: Player): boolean
	return VehicleService.getVehicle(player) ~= nil and not JamService.isHeld(player) -- not in the party lobby
end

local function partnerOf(match, player: Player): Player
	return if match.a == player then match.b else match.a
end

local function avoiding(a: Player, b: Player, now: number): boolean
	local mine, theirs = avoid[a], avoid[b]
	return (mine ~= nil and (mine[b.UserId] or 0) > now) or (theirs ~= nil and (theirs[a.UserId] or 0) > now)
end

-- A pass (a Roblox block): never paired again this session, whatever else happens.
local function passedOn(a: Player, b: Player): boolean
	local mine, theirs = avoid[a], avoid[b]
	return (mine ~= nil and mine[b.UserId] == math.huge) or (theirs ~= nil and theirs[a.UserId] == math.huge)
end

-- Not paired again for `seconds` (math.huge = for the rest of the session).
local function remember(a: Player, b: Player, seconds: number, now: number)
	for _, pair in { { a, b }, { b, a } } do
		local who, other = pair[1], pair[2]
		if who.Parent then
			local set = avoid[who] or {}
			avoid[who] = set
			set[other.UserId] = math.max(set[other.UserId] or 0, now + seconds)
		end
	end
end

local function areNeighbors(a: Player, b: Player): boolean
	for _, entry in JamService.getNeighbors(a) do
		if entry.player == b then
			return true
		end
	end
	return false
end

-- Where `other` is compared to `player`, in lane distance:
-- { sameRoad, gap (+ = other is ahead, by the short way round a loop), laneOffset (+ = other is further right), track, otherTrack, otherRoot }
local function geometry(player: Player, other: Player)
	local track, otherTrack = TrafficService.getTrack(player), TrafficService.getTrack(other)
	local _, otherRoot = VehicleService.getVehicle(other)
	if not track or not otherTrack or not otherRoot or track.road ~= otherTrack.road then
		return { sameRoad = false, track = track, otherTrack = otherTrack, otherRoot = otherRoot }
	end
	return {
		sameRoad = true,
		-- Every lane of a road shares one distance axis, so the two are comparable on a curve too.
		-- On a loop it is the signed shorter arc, so two drivers either side of the seam are close
		-- and the one behind on that arc is the chaser.
		gap = LaneMath.delta(track.lane.path, track.s, otherTrack.s), -- + = other is ahead by the short way round
		laneOffset = otherTrack.lane.index - track.lane.index,
		track = track,
		otherTrack = otherTrack,
		otherRoot = otherRoot,
	}
end

--------------------------------------------------------------------------------------------------
-- Ending a match
--------------------------------------------------------------------------------------------------

-- What each side is told, per reason. `by` is the player whose action ended it (nil = nobody's).
-- A pass (a Roblox block) and a tune-out read as an ordinary skip to the other side. "fellThrough"
-- only ever happens at GiveUpAfter, so using it for those would give the block or the mute away.
local ENDINGS = {
	skip = { mine = "skipped", theirs = "theySkipped", memory = MC.SkipMemory },
	leave = { mine = "left", theirs = "theyLeft", memory = MC.LeaveMemory },
	gone = { mine = "paused", theirs = "theyGone", memory = 0 },
	drift = { mine = "drifted", theirs = "drifted", memory = MC.DriftMemory },
	fellThrough = { mine = "fellThrough", theirs = "fellThrough", memory = MC.DriftMemory },
	pass = { mine = "passed", theirs = "theySkipped", memory = math.huge },
	muted = { mine = "left", theirs = "theySkipped", memory = MC.DriftMemory },
}

local function endMatch(match, reason: string, by: Player?)
	local index = table.find(matches, match)
	if not index then
		return
	end
	table.remove(matches, index)
	local now = os.clock()
	local ending = ENDINGS[reason]
	if ending.memory > 0 then
		remember(match.a, match.b, ending.memory, now)
	end
	for _, player in { match.a, match.b } do
		matchOf[player] = nil
		noCarSince[player] = nil
		local other = partnerOf(match, player)
		local record = seeking[player]
		if record then
			-- Back in the queue with a fresh wait. The skipper drives off first.
			record.since = now
			record.readyAt = now + (if reason == "skip" and player == by then MC.SkipRequeueDelay else MC.PartnerRequeueDelay)
		end
		if player.Parent then
			JamEvent:FireClient(player, "MatchEnded", {
				reason = if player == by then ending.mine else ending.theirs,
				userId = other.UserId, -- every match event carries it, so a client can hide a player it blocked
				name = other.DisplayName,
				seeking = record ~= nil,
			})
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Bringing a pair together
--------------------------------------------------------------------------------------------------

-- Where a player is along the jam (road, s), for the paid-obstacle rule: on it or on a ramp lane
-- beside it (TrafficService.jamSpot), on the shoulder or verge right beside it (no track there, so
-- their car's position), or else where they last were in it, if that was within LastSpotMemory (a
-- RESET, round an on-ramp's bend). nil for someone who hasn't been in the jam lately.
local function jamSpotOf(player: Player, track)
	local road, s = TrafficService.jamSpot(track)
	if not road and not track then
		local _, root = VehicleService.getVehicle(player)
		if root then
			road, s = TrafficService.jamSpotAt(root.Position)
		end
	end
	if not road then
		road, s = TrafficService.recentJamSpot(player, Config.Jam.LastSpotMemory)
	end
	return road, s
end

-- The traffic shuffles one of them in beside the other. The one who isn't on the road moves first,
-- then the one behind (so nobody loses ground). Each player can only be shuffled every ShuffleCooldown.
local function shuffle(match, g, now: number)
	if now - match.createdAt < MC.ShuffleDelay then
		return
	end
	local a, b = match.a, match.b
	-- Nobody is pulled out of a traffic room: the one who isn't in one goes to the other. (Two players in
	-- different rooms are never paired: see pairScore.)
	local aRoom, bRoom = TrafficRooms.roomOf(a), TrafficRooms.roomOf(b)
	if aRoom and bRoom and aRoom ~= bRoom then
		return
	end
	-- Both are measured along the jam (jamSpotOf), so stepping off its lanes (onto a ramp lane beside
	-- it or the shoulder, or out of the car with a RESET) changes nothing here.
	local aRoad, aS = jamSpotOf(a, g.track)
	local bRoad, bS = jamSpotOf(b, g.otherTrack)
	local sameJam = aRoad ~= nil and aRoad == bRoad
	local aFirst = true -- g is from a's point of view
	if g.track and not g.otherTrack then
		aFirst = false -- b isn't on the road: b moves
	elseif g.sameRoad and g.gap < 0 then
		aFirst = false -- b is behind a: b moves up
	elseif not g.sameRoad and sameJam and LaneMath.delta(aRoad, aS, bS) < 0 then
		aFirst = false -- the same, with one of them off the jam's lanes
	end
	-- Never lift someone past a paid roadblock, train or convoy: a match isn't a free counter to a
	-- bought sabotage. They wait it out (or the match is dropped at GiveUpAfter).
	if g.sameRoad and TrafficService.paidObstacleBetween(g.track.road, g.track.s, g.track.s + g.gap) then
		return
	end
	if not g.sameRoad and sameJam and TrafficService.paidObstacleBetween(aRoad, aS, bS) then
		return
	end
	local order = if aFirst then { { a, b }, { b, a } } else { { b, a }, { a, b } }
	if aRoom and not bRoom then
		order = { { b, a } }
	elseif bRoom and not aRoom then
		order = { { a, b } }
	end
	for _, pair in order do
		local mover, anchor = pair[1], pair[2]
		local moverTrack, anchorTrack = TrafficService.getTrack(mover), TrafficService.getTrack(anchor)
		-- Moving to another road leaves every paid obstacle ahead of the mover behind, the same free
		-- counter as lifting them past it. That one stays put (the other one may still go to them).
		-- Paid obstacles spawn well inside AheadWindow of their target.
		local leavesPaidObstacle = moverTrack ~= nil
			and anchorTrack ~= nil
			and moverTrack.road ~= anchorTrack.road
			and TrafficService.paidObstacleBetween(moverTrack.road, moverTrack.s, moverTrack.s + Config.Jam.AheadWindow)
		-- The anchor's room must still take them (it may have filled since MATCH FOUND): never a teleport
		-- that leaves someone pressed against a room they can't get into, or beside people they left.
		local anchorRoom = TrafficRooms.roomOf(anchor)
		local roomOk = anchorRoom == nil or TrafficRooms.canEnter(mover, anchorRoom)
		if roomOk and not leavesPaidObstacle and now >= (shuffleReadyAt[mover] or 0) and anchorTrack and JamService.placeBeside(mover, anchor) then
			shuffleReadyAt[mover] = now + MC.ShuffleCooldown
			-- Into the room at once (the anchor's, or a new one for the two of them), so the traffic seals
			-- round them from the first wall pass, as Neighbors puts a pair in one house.
			TrafficRooms.pair(mover, anchor)
			JamEvent:FireClient(mover, "Shuffled", { userId = anchor.UserId, name = anchor.DisplayName, moved = true })
			JamEvent:FireClient(anchor, "Shuffled", { userId = mover.UserId, name = mover.DisplayName, moved = false })
			return
		end
	end
end

-- Close enough, and early enough, for the lane to part so one of them drives up? (Otherwise the
-- traffic shuffles one of them over.) Used by assist and by the HUD hint, so they can't disagree.
local function canDriveUp(match, g, now: number): boolean
	if MC.TeleportOnMatch and not (g.sameRoad and not TrafficService.isJamRoad(g.track.road)) then
		return false -- the match comes straight to you (shuffle). Not on a city street: placeBeside only lands in the jam
	end
	return g.sameRoad and math.abs(g.gap) <= MC.DriveUpRange and now - match.createdAt < MC.MergeTimeout
end

-- One assist pass for a pair that isn't side by side yet.
local function assist(match, now: number)
	local a, b = match.a, match.b
	local g = geometry(a, b)
	if not canDriveUp(match, g, now) then
		shuffle(match, g, now)
		return
	end
	-- The traffic wall opens for both of them while they're brought together (Config.Wall): this is
	-- the one time the jam makes room on its own. Only while they really are getting closer, though:
	-- a match that's stuck, or one of them driving off the other way, opens nothing. It closes again
	-- once they're side by side, as a shared pocket.
	local apart = math.abs(g.gap) + math.abs(g.laneOffset) * Config.Map.LaneWidth
	if not match.closest or apart < match.closest - Config.Wall.MatchProgressStuds then
		match.closest = apart
		match.closerAt = now
	end
	if now - match.closerAt <= Config.Wall.MatchProgressGrace then
		TrafficService.openWall(a, Config.Wall.MatchOpenSeconds)
		TrafficService.openWall(b, Config.Wall.MatchOpenSeconds)
	end
	-- The one behind drives up (chaser); the one in front is held to a crawl (anchor).
	local chaser, anchor = a, b
	if g.gap < 0 then
		chaser, anchor = b, a
		g = geometry(b, a)
		if not g.sameRoad then
			return
		end
	end
	local lane = g.track.lane
	local level = g.track.s + g.gap -- the anchor's distance along the road
	local offset = g.laneOffset
	if offset == 0 then
		-- Same lane: clear everything between them, and the chaser ends up right behind.
		TrafficService.partLane(lane, g.track.s, level - 2, MC.CorridorSeconds, chaser, nil)
	else
		-- Clear the chaser's lane up to a slot level with the anchor. Next to the anchor, cars pull
		-- over AWAY from the anchor's lane, so nothing gets shoved into them.
		local away = if offset > 0 then -1 else 1
		TrafficService.partLane(lane, g.track.s, level + MC.SlotRadius, MC.CorridorSeconds, chaser, if math.abs(offset) == 1 then away else nil)
		if math.abs(offset) >= 2 then
			-- Two or more lanes over: also open the slot right beside the anchor, on the chaser's side.
			local anchorLane = g.otherTrack.lane
			local slotLane = anchorLane.road.lanes[anchorLane.index + away]
			if slotLane then
				local slotS = g.otherTrack.s
				TrafficService.partLane(slotLane, slotS - MC.SlotRadius, slotS + MC.SlotRadius, MC.CorridorSeconds, chaser, away)
			end
		end
	end
	TrafficService.paceAhead(anchor, MC.HoldRange, MC.HoldSpeed, MC.TickInterval * 2 + 0.2)
end

-- Side by side: both lanes ahead of the pair roll at the slower lane's speed, so two players who
-- simply follow the traffic stay level instead of being pulled apart by the stop-and-go waves.
local function syncLanes(match)
	if not MC.SyncLanes then
		return
	end
	local ta, tb = TrafficService.getTrack(match.a), TrafficService.getTrack(match.b)
	if not ta or not tb or ta.lane == tb.lane then
		return
	end
	local speed = math.min(TrafficService.crawlSpeedAt(ta.lane, ta.s), TrafficService.crawlSpeedAt(tb.lane, tb.s))
	local duration = MC.TickInterval * 2 + 0.2
	TrafficService.paceAhead(match.a, MC.HoldRange, speed, duration)
	TrafficService.paceAhead(match.b, MC.HoldRange, speed, duration)
end

-- Ends the match a moment from now. Used for a pass and a tune-out, so the other side's "moved on"
-- never lands in the same instant as the block or the mute that caused it. Nothing brings the two
-- together while it's pending.
local function endSoon(match, reason: string, by: Player?, now: number)
	if not match.pendingEnd then
		match.pendingEnd = { reason = reason, by = by, at = now + rng:NextNumber(MC.QuietEndMin, MC.QuietEndMax) }
	end
end

-- Side by side: the neighbours card takes over. Nobody is told while their own pass or tune-out is
-- quietly ending the match (a passer's HUD hides it, and a muter just turned the other one off).
local function setTogether(match, now: number)
	match.state = "together"
	match.togetherAt = now
	-- Counts toward the "meet N chat partners" cars. Each partner counts once per session: the same
	-- pair comes together again after a drift, a skip or a respawn, and that must not be farmable.
	for _, pair in { { match.a, match.b }, { match.b, match.a } } do
		local who, other = pair[1], pair[2]
		local seen = met[who] or {}
		met[who] = seen
		if not seen[other.UserId] then
			seen[other.UserId] = true
			GarageService.addStat(who, "chats", 1)
		end
	end
	local quietBy = if match.pendingEnd then match.pendingEnd.by else nil
	for _, player in { match.a, match.b } do
		local other = partnerOf(match, player)
		-- Nor a second muter, whose tune-out rides on the first quiet end (endSoon keeps one).
		if player ~= quietBy and not (match.passedBy and match.passedBy[player]) and not JamService.isTunedOut(player, other) then
			JamEvent:FireClient(player, "MatchTogether", {
				userId = other.UserId,
				name = other.DisplayName,
				mic = JamService.hasMic(other) and JamService.hasMic(player),
			})
		end
	end
end

local function updateMatch(match, now: number)
	local a, b = match.a, match.b
	for _, player in { a, b } do
		if not player.Parent or not seeking[player] then
			endMatch(match, "gone", player)
			return
		end
	end
	local pending = match.pendingEnd
	if pending and pending.reason == "muted" and pending.by and not JamService.isTunedOut(pending.by, partnerOf(match, pending.by)) then
		-- Tuned back in before the quiet end landed (a mis-tap): nothing happened, and the other side
		-- was never told anything. But a pass that came in during the pause rode on this end (endSoon
		-- keeps the first one): it still stands, so it gets its own quiet end.
		match.pendingEnd = nil
		local passer = if match.passedBy then next(match.passedBy) else nil
		if passer then
			endSoon(match, "pass", passer, now)
		end
		pending = match.pendingEnd
	end
	if pending then
		if now >= pending.at then
			endMatch(match, pending.reason, pending.by)
		elseif match.state == "merging" and areNeighbors(a, b) then
			-- They meet during the pause. To the player who mustn't learn of the block or the mute it
			-- must look like any meeting (the toast, a free SKIP), but the traffic does nothing more.
			setTogether(match, now)
		end
		return
	end
	for _, player in { a, b } do
		if not eligible(player) then
			-- Exploded or respawning: give them a moment.
			noCarSince[player] = noCarSince[player] or now
			if now - noCarSince[player] > MC.NoCarGrace then
				endMatch(match, "gone", player)
			end
			return
		end
		if noCarSince[player] and match.state == "together" and not match.apartSince then
			-- Lost the car mid-chat and back in a new one, which can be anywhere (RageCity, another spot
			-- in the jam). Only if they were still side by side when it went: the host destroys a car
			-- at once, so apartSince is set only if someone was already driving off, and nobody is chased.
			match.returnedAt = now
		elseif noCarSince[player] and match.state == "merging" then
			-- Back in a new car while being brought together: it can be anywhere, so progress is measured
			-- afresh (see assist) and the walls open again as they close in.
			match.closest = nil
		end
		noCarSince[player] = nil
	end
	-- Tuned out your match (before or after meeting): the traffic stops holding you together. To them
	-- it reads as an ordinary skip.
	for _, player in { a, b } do
		if JamService.isTunedOut(player, partnerOf(match, player)) then
			endSoon(match, "muted", player, now)
			return
		end
	end
	local together = areNeighbors(a, b)
	if match.state == "merging" then
		if together then
			setTogether(match, now)
			TrafficRooms.pair(a, b) -- (not while a pass or a tune-out is pending: that branch returned above)
		elseif now - match.createdAt > MC.GiveUpAfter then
			endMatch(match, "fellThrough", nil)
		else
			assist(match, now)
		end
	elseif together then
		match.apartSince = nil
		match.returnedAt = nil
		TrafficRooms.pair(a, b) -- idempotent: back in one room after a respawn, or the room it lost
		syncLanes(match)
	elseif match.returnedAt and now - match.returnedAt <= MC.ApartGrace then
		-- A respawn split them up (not a choice to leave): the traffic brings them back together.
		match.state = "merging"
		match.createdAt = now
		match.closest = nil -- progress is measured afresh (see assist)
		match.apartSince = nil
		match.returnedAt = nil
	else
		match.apartSince = match.apartSince or now
		if now - match.apartSince > MC.ApartGrace then
			endMatch(match, "drift", nil)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Pairing
--------------------------------------------------------------------------------------------------

-- Could these two ever be paired? false = no (skipped each other, a tune-out, or Roblox says they
-- can't talk), nil = Roblox hasn't answered yet (asked in the background), true = yes.
-- relaxed = true: a skip, a drift or a LEAVE between them doesn't count (the empty-server rematch,
-- see tick). A pass and a tune-out always do.
local function compatible(a: Player, b: Player, now: number, relaxed: boolean?): boolean?
	local avoided = if relaxed then passedOn(a, b) else avoiding(a, b, now)
	if avoided or JamService.isTunedOut(a, b) or JamService.isTunedOut(b, a) then
		return false
	end
	return JamService.canTalk(a, b)
end

-- Lower is better. nil = these two can't be paired (right now).
local function pairScore(a: Player, b: Player, now: number, relaxed: boolean?): number?
	if compatible(a, b, now, relaxed) ~= true then
		return nil
	end
	-- Traffic rooms: one of them may be in a room with space (the other comes to it), never both (one
	-- would be pulled out of theirs, or they share one already), never anyone they LEFT a room with.
	local roomA, roomB = TrafficRooms.roomOf(a), TrafficRooms.roomOf(b)
	if (roomA and roomB) or (TrafficRooms.keptApart(a, b) and not (relaxed and not roomA and not roomB)) then
		return nil
	elseif (roomA and not TrafficRooms.canEnter(b, roomA)) or (roomB and not TrafficRooms.canEnter(a, roomB)) then
		return nil -- full, or someone in it is kept from them (a recent LEAVE, a mute, a block)
	end
	local g = geometry(a, b)
	if not g.track and not g.otherTrack then
		return nil -- neither is on the road: nobody to bring the other to (see tick)
	end
	local score
	if MC.RandomPairing then
		-- Like Neighbors: anyone looking in the server. The teleport makes the distance meaningless.
		score = rng:NextNumber(0, MC.RandomSpread)
	else
		score = if g.sameRoad then math.abs(g.gap) else MC.OtherRoadPenalty
	end
	if JamService.hasMic(a) == JamService.hasMic(b) then
		score -= MC.SameMicBonus
	end
	return score
end

local function createMatch(a: Player, b: Player, now: number)
	local match = { a = a, b = b, state = "merging", createdAt = now, togetherAt = nil, apartSince = nil }
	table.insert(matches, match)
	matchOf[a], matchOf[b] = match, match
	for _, player in { a, b } do
		local other = partnerOf(match, player)
		JamEvent:FireClient(player, "MatchFound", {
			userId = other.UserId,
			name = other.DisplayName,
			mic = JamService.hasMic(other) and JamService.hasMic(player),
		})
	end
end

local function tick()
	local now = os.clock()
	for i = #matches, 1, -1 do
		local match = matches[i]
		if match then
			updateMatch(match, now)
		end
	end
	-- Longest wait first, each paired with their best available partner.
	local pool = {}
	for player, record in seeking do
		if not matchOf[player] and now >= record.readyAt and eligible(player) then
			table.insert(pool, player)
		end
	end
	table.sort(pool, function(x, y)
		local sx, sy = seeking[x].since, seeking[y].since
		if sx ~= sy then
			return sx < sy
		end
		return x.UserId < y.UserId
	end)
	local taken = {}
	local broughtIn = false
	local function relaxedReady(player: Player): boolean
		return now - seeking[player].since >= MC.RematchWait
	end
	for _, a in pool do
		if not taken[a] then
			local best, bestScore = nil, math.huge
			for _, b in pool do
				if b ~= a and not taken[b] then
					local score = pairScore(a, b, now)
					if score and score < bestScore then
						best, bestScore = b, score
					end
				end
			end
			if not best and relaxedReady(a) then
				-- Nobody else is looking (Landon 2026-12-10: "in an empty server you should be able to match
				-- with the same person"): someone they skipped or LEFT will do, after RematchWait in the
				-- queue. Never someone either of them passed on (a block) or tuned out.
				for _, b in pool do
					if b ~= a and not taken[b] and relaxedReady(b) then
						local score = pairScore(a, b, now, true)
						if score and score < bestScore then
							best, bestScore = b, score
						end
					end
				end
				if best then
					for _, pair in { { a, best }, { best, a } } do
						local set = avoid[pair[1]]
						if set and set[pair[2].UserId] ~= math.huge then
							set[pair[2].UserId] = nil
						end
					end
					TrafficRooms.forgive(a, best) -- so the teleport puts them in one room again
				end
			end
			if best then
				taken[a], taken[best] = true, true
				createMatch(a, best, now)
			elseif not broughtIn and not TrafficService.getTrack(a) then
				-- Off the road (free-roaming RageCity), and so is everyone they could be paired with:
				-- there's nobody to bring them to. Drop this one into the jam; the next pass pairs them.
				-- One per pass, so two of them aren't dropped at two random spots at once.
				for _, b in pool do
					if b ~= a and not taken[b] and not TrafficService.getTrack(b) and compatible(a, b, now) == true then
						broughtIn = true
						JamService.join(a, true)
						break
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Client intents (through JamService's JamAction: already type-checked and rate-limited there)
--------------------------------------------------------------------------------------------------

local function setSeeking(player: Player, on: any)
	if typeof(on) ~= "boolean" then
		return
	end
	local now = os.clock()
	if on and JamService.isHeld(player) then
		toast(player, "🔍 Matching starts once you're in traffic")
		return
	end
	if (seeking[player] ~= nil) == on or now - (toggledAt[player] or -math.huge) < MC.SeekToggleCooldown then
		return
	end
	toggledAt[player] = now
	if not on then
		seeking[player] = nil
		local match = matchOf[player]
		if match then
			endMatch(match, "leave", player)
		else
			toast(player, "🔍 Stopped looking. The jam is still full of people, though.")
		end
		return
	end
	if JamService.canSocialise(player) == false then
		-- No voice and Roblox chat is off for this account: a match would have nobody to talk to.
		toast(player, "🔍 Chat is off for your account, so there's nobody to match you with. Honk 📯 and pass 🍩 instead!")
		return
	end
	seeking[player] = { since = now, readyAt = now + MC.MinWait }
	toast(player, "🔍 Looking for someone to chat with. The traffic will bring you together.")
end

-- The client has this player blocked in the Roblox menu (the server can't read block lists). Only
-- the current match can be passed on, so this can't be used to probe or to dodge anyone else.
local function pass(player: Player, userId: any)
	local match = matchOf[player]
	if typeof(userId) ~= "number" or userId ~= userId or not match then
		return
	end
	local partner = partnerOf(match, player)
	if partner.UserId == userId then
		local now = os.clock()
		-- Never paired again this session, recorded now: a skip, a leave, a disconnect or an earlier
		-- tune-out can end the match before the quiet end does. Nobody can see it yet: avoid only
		-- affects pairing and the queue count, and neither applies while they're matched.
		remember(player, partner, math.huge, now)
		-- A set: in a mutual block both clients pass, and both HUDs already hide the match.
		match.passedBy = match.passedBy or {}
		match.passedBy[player] = true
		endSoon(match, "pass", player, now)
		JamService.offerEscape(player, partner) -- never stuck in a pocket beside someone you blocked
	end
end

-- JamService's skip hook. commit = false: "would this Drive Away skip a match?" commit = true: do it.
-- Returns "free" (side by side: the parting costs nothing), "plain" (not met yet: the match is
-- skipped, but the lane only parts on the normal Drive Away charge), or nil (no match to skip, or
-- the skip cooldown is running: an ordinary Drive Away).
-- A pass or a tune-out waiting out its quiet pause changes nothing for the other player: if their SKIP
-- turned into a paid Drive Away during those seconds, they could tell a block or a mute had just
-- happened. The passer's own HUD already shows no match, so for them it's an ordinary Drive Away
-- (the pass ends the match on its own, and pass() has stored its memory).
local function skip(player: Player, commit: boolean): string?
	local match = matchOf[player]
	local now = os.clock()
	if not match or now < (skipReadyAt[player] or 0) or (match.passedBy and match.passedBy[player]) then
		return nil
	end
	local kind = if match.state == "together" then "free" else "plain"
	if commit then
		skipReadyAt[player] = now + MC.SkipCooldown
		endMatch(match, "skip", player)
	end
	return kind
end

--------------------------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------------------------

-- HUD state (StateService adds it to the State packet as `match`). Never yields.
function MatchService.getState(player: Player)
	if not ENABLED then
		return nil
	end
	local now = os.clock()
	local record = seeking[player]
	local match = matchOf[player]
	if not match then
		-- Only drivers this player could actually be paired with: counting someone who tuned them out
		-- or passed on them would show "1 driver is looking" forever, and give the mute or block away.
		local others = 0
		for other in seeking do
			-- (relaxed: someone you just skipped still counts, the empty-server rematch can pair you again)
			if other ~= player and not matchOf[other] and compatible(player, other, now, true) ~= false then
				others += 1
			end
		end
		return {
			seeking = record ~= nil,
			state = if not record then "idle" elseif eligible(player) then "searching" else "paused",
			waited = if record then math.floor(now - record.since) else 0,
			others = others, -- other drivers in the queue right now that you could be paired with
		}
	end
	local other = partnerOf(match, player)
	local g = geometry(player, other)
	return {
		seeking = true,
		state = match.state,
		userId = other.UserId,
		name = other.DisplayName,
		mic = JamService.hasMic(other) and JamService.hasMic(player), -- voice works between you two
		car = g.otherRoot, -- for the 💬 marker (nil on the client if that car isn't streamed in)
		gap = if g.sameRoad then math.floor(g.gap + 0.5) else nil, -- studs along the road (the short way round a loop), + = they're ahead
		laneOffset = if g.sameRoad then g.laneOffset else nil, -- lanes over, + = to your right
		driveUp = canDriveUp(match, g, now), -- the lane is parting (false = the traffic shuffles you together)
		seconds = if match.togetherAt then math.floor(now - match.togetherAt) else 0,
		skipIn = math.max(0, math.ceil((skipReadyAt[player] or 0) - now)),
		-- You passed on them (a Roblox block): your HUD keeps hiding the match until it ends, even if
		-- you unblock them meanwhile, because your Drive Away stays an ordinary one (see skip).
		passed = match.passedBy ~= nil and match.passedBy[player] == true,
	}
end

-- LobbyService's 🔍 FIND SOMEONE (Neighbors' green button): looking to chat from the garage on. Allowed
-- while they're still held in the lobby: eligible() keeps them out of the pool until they're on the
-- road. false (with a word why) for an account that can't chat with anyone.
function MatchService.startLooking(player: Player): boolean
	if not ENABLED then
		return false
	end
	if seeking[player] then
		return true
	end
	if JamService.canSocialise(player) == false then
		toast(player, "🔍 Chat is off for your account, so there's nobody to match you with. DRIVE, honk 📯 and pass 🍩 instead!")
		return false
	end
	local now = os.clock()
	toggledAt[player] = now
	seeking[player] = { since = now, readyAt = now + MC.MinWait }
	toast(player, "🔍 Looking for someone to chat with. You'll be put right in with them.")
	return true
end

-- The player this one is matched with (merging or together), or nil.
function MatchService.getPartner(player: Player): Player?
	local match = matchOf[player]
	return if match then partnerOf(match, player) else nil
end

function MatchService.isSeeking(player: Player): boolean
	return seeking[player] ~= nil
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function MatchService.init()
	if not ENABLED then
		return
	end
	JamService.registerAction("seek", setSeeking)
	JamService.registerAction("pass", pass)
	JamService.setSkipHook(skip)
	-- A room doesn't swallow someone on their way to a match somewhere else.
	TrafficRooms.setJoinFilter(function(player: Player, room): boolean
		local match = matchOf[player]
		if match and match.state == "merging" then
			return TrafficRooms.roomOf(partnerOf(match, player)) == room
		end
		return true
	end)
	-- Nobody shares a traffic-wall pocket with someone either of them passed on (blocked): a pass is
	-- remembered for the whole session (math.huge in avoid).
	TrafficService.addPocketFilter(function(a: Player, b: Player): boolean
		local mine, theirs = avoid[a], avoid[b]
		return not ((mine ~= nil and mine[b.UserId] == math.huge) or (theirs ~= nil and theirs[a.UserId] == math.huge))
	end)
end

function MatchService.start()
	if not ENABLED then
		return
	end
	Players.PlayerRemoving:Connect(function(player)
		local match = matchOf[player]
		seeking[player] = nil
		if match then
			endMatch(match, "gone", player)
		end
		matchOf[player], avoid[player], toggledAt[player], met[player] = nil, nil, nil, nil
		skipReadyAt[player], shuffleReadyAt[player], noCarSince[player] = nil, nil, nil
	end)
	while true do
		local ok, err = pcall(tick)
		if not ok then
			warn("[RoadRage] MatchService tick failed: " .. tostring(err))
		end
		task.wait(MC.TickInterval)
	end
end

return MatchService
