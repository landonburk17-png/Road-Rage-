--[[
	MatchService: "looking to chat". Chat rooms in bumper-to-bumper traffic.

	Flip the 🔍 toggle and you're in the queue. The server pairs you with another driver who is also
	looking, and then the TRAFFIC brings you together:
	  - Close by (Config.Match.DriveUpRange along the road): the NPCs between you pull aside, the
	    cars ahead of the driver in front are held to a crawl, and the one behind drives up.
	  - Far apart, on another road, or not on the road yet: the jam shuffles one of you in right
	    beside the other (the same landing as joining the jam).
	Once you're side by side it's a normal jam pairing (neighbours card, voice, quick chat, snacks,
	jam buddies), and both lanes ahead of you roll at the same speed so you stay level.

	Leaving
	  - DRIVE AWAY is SKIP: free while matched (JamService asks us through its skip hook). Both of
	    you go back in the queue and aren't paired again for a while.
	  - Toggle 🔍 off to leave the queue. Your match keeps looking.
	  - Drift out of chat range for a few seconds and the match just ends: nobody is ever chased.

	Who gets paired
	  - Only players who asked. Never someone who tuned the other out, never two players Roblox says
	    can't chat with each other (unless both are on voice), and never a pair that just skipped.
	  - A client that has the other player blocked in the Roblox menu passes on the match ("pass"),
	    and that pair is never matched again this session. The other side only sees a match that
	    fell through.
	  - Voice is 13+ and age-checked, so nothing here needs it: the match, the merge and the HUD are
	    the same for a text-only player, who talks with quick chat (pillar 5).

	Path-agnostic: every distance here is lane distance from TrafficService (getTrack, distanceOnLane),
	never a world axis, so it works on curves, bridges, tunnels and overpasses.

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
local Remotes = require(Shared:WaitForChild("Remotes"))
local CommuteService = require(script.Parent:WaitForChild("CommuteService"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local MC = Config.Match
local ENABLED = MC.Enabled and Config.Jam.Enabled

local MatchService = {}

local seeking = {} -- [Player] = { since, readyAt }: everyone with the toggle on, matched or not
local matchOf = {} -- [Player] = match
local matches = {} -- { { a, b, state = "merging" | "together", createdAt, togetherAt, apartSince } }
local avoid = {} -- [Player] = { [UserId] = os.clock() until which they aren't paired again }
local toggledAt = {} -- [Player] = os.clock() of their last toggle
local skipReadyAt = {} -- [Player] = os.clock() when their next free skip is allowed
local shuffleReadyAt = {} -- [Player] = os.clock() when the traffic may shuffle them again
local noCarSince = {} -- [Player] = os.clock() a matched player lost their car / started a commute

local Effect = Remotes.event("Effect")
local JamEvent = Remotes.event("JamEvent")

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- In a car and not racing: can be matched and moved.
local function eligible(player: Player): boolean
	return VehicleService.getVehicle(player) ~= nil and CommuteService.getRunInfo(player).state == "none"
end

local function partnerOf(match, player: Player): Player
	return if match.a == player then match.b else match.a
end

local function avoiding(a: Player, b: Player, now: number): boolean
	local mine, theirs = avoid[a], avoid[b]
	return (mine ~= nil and (mine[b.UserId] or 0) > now) or (theirs ~= nil and (theirs[a.UserId] or 0) > now)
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
-- { sameRoad, gap (+ = other is ahead), laneOffset (+ = other is further right), track, otherTrack, otherRoot }
local function geometry(player: Player, other: Player)
	local track, otherTrack = TrafficService.getTrack(player), TrafficService.getTrack(other)
	local _, otherRoot = VehicleService.getVehicle(other)
	if not track or not otherTrack or not otherRoot or track.road ~= otherTrack.road then
		return { sameRoad = false, track = track, otherTrack = otherTrack, otherRoot = otherRoot }
	end
	return {
		sameRoad = true,
		-- Both measured on the player's own lane, so the two numbers are comparable on a curve too.
		gap = TrafficService.distanceOnLane(track.lane, otherRoot.Position) - track.s,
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
-- "fellThrough" covers a timeout and a pass alike, so a pass (a Roblox block) is never revealed.
local ENDINGS = {
	skip = { mine = "skipped", theirs = "theySkipped", memory = MC.SkipMemory },
	leave = { mine = "left", theirs = "theyLeft", memory = MC.LeaveMemory },
	gone = { mine = "paused", theirs = "theyGone", memory = 0 },
	drift = { mine = "drifted", theirs = "drifted", memory = MC.DriftMemory },
	fellThrough = { mine = "fellThrough", theirs = "fellThrough", memory = MC.DriftMemory },
	pass = { mine = "passed", theirs = "fellThrough", memory = math.huge },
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
				name = other.DisplayName,
				seeking = record ~= nil,
			})
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Bringing a pair together
--------------------------------------------------------------------------------------------------

-- The traffic shuffles one of them in beside the other. The one who isn't on the road moves first,
-- then the one behind (so nobody loses ground). Each player can only be shuffled every ShuffleCooldown.
local function shuffle(match, g, now: number)
	if now - match.createdAt < MC.ShuffleDelay then
		return
	end
	local a, b = match.a, match.b
	local aFirst = true -- g is from a's point of view
	if g.track and not g.otherTrack then
		aFirst = false -- b isn't on the road: b moves
	elseif g.sameRoad and g.gap < 0 then
		aFirst = false -- b is behind a: b moves up
	end
	local order = if aFirst then { { a, b }, { b, a } } else { { b, a }, { a, b } }
	for _, pair in order do
		local mover, anchor = pair[1], pair[2]
		if now >= (shuffleReadyAt[mover] or 0) and TrafficService.getTrack(anchor) and JamService.placeBeside(mover, anchor) then
			shuffleReadyAt[mover] = now + MC.ShuffleCooldown
			JamEvent:FireClient(mover, "Shuffled", { name = anchor.DisplayName, moved = true })
			JamEvent:FireClient(anchor, "Shuffled", { name = mover.DisplayName, moved = false })
			return
		end
	end
end

-- One assist pass for a pair that isn't side by side yet.
local function assist(match, now: number)
	local a, b = match.a, match.b
	local g = geometry(a, b)
	local canDriveUp = g.sameRoad and math.abs(g.gap) <= MC.DriveUpRange and now - match.createdAt < MC.MergeTimeout
	if not canDriveUp then
		shuffle(match, g, now)
		return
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
	local level = g.track.s + g.gap -- the anchor's position, measured on the chaser's lane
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
				local slotS = TrafficService.distanceOnLane(slotLane, g.otherRoot.Position)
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

local function updateMatch(match, now: number)
	local a, b = match.a, match.b
	for _, player in { a, b } do
		if not player.Parent or not seeking[player] then
			endMatch(match, "gone", player)
			return
		end
		if not eligible(player) then
			-- Exploded, respawning, or just started a commute: give them a moment.
			noCarSince[player] = noCarSince[player] or now
			if now - noCarSince[player] > MC.NoCarGrace then
				endMatch(match, "gone", player)
			end
			return
		end
		noCarSince[player] = nil
	end
	local together = areNeighbors(a, b)
	if match.state == "merging" then
		if together then
			match.state = "together"
			match.togetherAt = now
			for _, player in { a, b } do
				local other = partnerOf(match, player)
				JamEvent:FireClient(player, "MatchTogether", {
					name = other.DisplayName,
					mic = JamService.hasMic(other) and JamService.hasMic(player),
				})
			end
		elseif JamService.isTunedOut(a, b) or JamService.isTunedOut(b, a) or now - match.createdAt > MC.GiveUpAfter then
			-- Tuned out before they met: stop bringing them together. It reads as a match that fell
			-- through, so the mute isn't given away.
			endMatch(match, "fellThrough", nil)
		else
			assist(match, now)
		end
	elseif together then
		match.apartSince = nil
		syncLanes(match)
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

-- Lower is better. nil = these two can't be paired (right now).
local function pairScore(a: Player, b: Player, now: number): number?
	if avoiding(a, b, now) or JamService.isTunedOut(a, b) or JamService.isTunedOut(b, a) then
		return nil
	end
	local g = geometry(a, b)
	if not g.track and not g.otherTrack then
		return nil -- neither is on the road: nobody to bring the other to
	end
	if JamService.canTalk(a, b) ~= true then
		return nil -- can't talk to each other, or Roblox hasn't answered yet (asked in the background)
	end
	local score = if g.sameRoad then math.abs(g.gap) else MC.OtherRoadPenalty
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
			if best then
				taken[a], taken[best] = true, true
				createMatch(a, best, now)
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
	if partnerOf(match, player).UserId == userId then
		endMatch(match, "pass", player)
	end
end

-- JamService's skip hook. commit = false: "is this Drive Away a free skip?" commit = true: do it.
local function skip(player: Player, commit: boolean): boolean
	local match = matchOf[player]
	local now = os.clock()
	if not match or now < (skipReadyAt[player] or 0) then
		return false
	end
	if commit then
		skipReadyAt[player] = now + MC.SkipCooldown
		endMatch(match, "skip", player)
	end
	return true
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
		local others = 0
		for other in seeking do
			if other ~= player and not matchOf[other] then
				others += 1
			end
		end
		return {
			seeking = record ~= nil,
			state = if not record then "idle" elseif eligible(player) then "searching" else "paused",
			waited = if record then math.floor(now - record.since) else 0,
			others = others, -- other drivers in the queue right now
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
		gap = if g.sameRoad then math.floor(g.gap + 0.5) else nil, -- studs along the road, + = they're ahead
		laneOffset = if g.sameRoad then g.laneOffset else nil, -- lanes over, + = to your right
		seconds = if match.togetherAt then math.floor(now - match.togetherAt) else 0,
		skipIn = math.max(0, math.ceil((skipReadyAt[player] or 0) - now)),
	}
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
		matchOf[player], avoid[player], toggledAt[player] = nil, nil, nil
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
