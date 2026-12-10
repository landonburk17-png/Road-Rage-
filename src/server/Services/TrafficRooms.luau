--[[
	TrafficRooms: who shares a sealed traffic room (Config.Rooms, Landon 2026-12-10).

	A lone player is boxed in by the ordinary traffic wall (TrafficService "Traffic wall"), where good
	driving can still nudge them ahead. Matched players get a ROOM instead: their shared pocket of
	open road, sealed. This module only keeps the membership; TrafficService builds the walls
	(buildBox reads roomOf, marks the box `room`, and seals it):
	  - MatchService pairs two players into a room once they're side by side (pair), or the moment a
	    queue match teleports one of them in beside the other.
	  - A lone player who catches up with a room from behind, or that the room rolls up on, is let in
	    (update, every wall pass), up to MaxPlayers. Never someone kept apart from a member: a
	    mute or a block (TrafficService's pocket filters) or a recent LEAVE (keptApart).
	  - 🚪 LEAVE (JamService's Drive Away button inside a room) takes you out (leave "left"): you're
	    dropped far behind it, and you can't share a room or a pocket with anyone still in it for
	    KeepApartSeconds, so the player you skipped can't simply catch back up.
	  - A member who's gone (no car, off the room's road, far outside its walls) for LostGrace has left.
	A room of one is no room: the last member goes back to an ordinary box.

	The room's size on the road is remembered here between wall passes (noteBox / halfFor): it only
	stretches to fit someone who just joined, never because a member pushes on the front wall, so
	pushing never moves the walls ahead.

	Leaf module: required by TrafficService, JamService and MatchService, it requires none of them.
	Distances are lane distances (every lane of a road shares one s axis) through LaneMath, so it works
	on curves, crossings and over a loop's seam.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))

local RC = Config.Rooms
local ENABLED = RC ~= nil and RC.Enabled and Config.Wall.Enabled and Config.Jam.Enabled

local TrafficRooms = {}

local rooms = {} -- { room }: room = { id, members = { Player } (in the order they joined), half, growUntil, box }
local roomOf = {} -- [Player] = room
local lostSince = {} -- [Player] = os.clock() since a member was last seen inside their room
local apart = {} -- [Player] = { [UserId] = os.clock() until which these two can't share a room or pocket }
local joinFilter: ((Player, any) -> boolean)? = nil
local allowedFn: (Player, Player) -> boolean = function()
	return true
end
local nextId = 0

-- Fires (player, inRoom: boolean) whenever someone joins or leaves a room.
TrafficRooms.Changed = Instance.new("BindableEvent")

function TrafficRooms.enabled(): boolean
	return ENABLED == true
end

function TrafficRooms.roomOf(player: Player)
	return roomOf[player]
end

function TrafficRooms.sameRoom(a: Player, b: Player): boolean
	local room = roomOf[a]
	return room ~= nil and roomOf[b] == room
end

function TrafficRooms.size(room): number
	return if room then #room.members else 0
end

function TrafficRooms.isFull(room): boolean
	return room ~= nil and #room.members >= RC.MaxPlayers
end

-- Everyone in this player's room but them (empty if they're in none).
function TrafficRooms.mates(player: Player): { Player }
	local list = {}
	local room = roomOf[player]
	if room then
		for _, member in room.members do
			if member ~= player then
				table.insert(list, member)
			end
		end
	end
	return list
end

-- Did one of these two LEAVE a room the other was in, KeepApartSeconds ago or less?
function TrafficRooms.keptApart(a: Player, b: Player): boolean
	local now = os.clock()
	local mine, theirs = apart[a], apart[b]
	return (mine ~= nil and (mine[b.UserId] or 0) > now) or (theirs ~= nil and (theirs[a.UserId] or 0) > now)
end

-- MatchService's empty-server rematch: two players who LEFT each other are matched again because
-- nobody else is looking, so they may share a room again.
function TrafficRooms.forgive(a: Player, b: Player)
	local mine, theirs = apart[a], apart[b]
	if mine then
		mine[b.UserId] = nil
	end
	if theirs then
		theirs[a.UserId] = nil
	end
end

-- TrafficService's pocket filter: two players kept apart never share a box, so a wall of traffic always
-- stands between someone who left and the people they left.
function TrafficRooms.allowedTogether(a: Player, b: Player): boolean
	return not TrafficRooms.keptApart(a, b)
end

-- MatchService: may this player be let into this room by catching up with it? (A player whose match is
-- still being brought together somewhere else isn't swallowed by a room on the way.)
function TrafficRooms.setJoinFilter(filter: (Player, any) -> boolean)
	joinFilter = filter
end

-- TrafficService: its pocket-filter check (mutes, blocks, keptApart). Nobody is put in a room with
-- someone it keeps them from, so a match tick never adds back a player the wall pass just split out.
function TrafficRooms.setAllowed(fn: (Player, Player) -> boolean)
	allowedFn = fn
end

-- Could this player be put in this room right now? (Not full, and nobody in it kept from them.)
-- MatchService checks it before pairing someone with a room member, and again before the teleport.
function TrafficRooms.canEnter(player: Player, room): boolean
	if not ENABLED or not room or roomOf[player] or #room.members >= RC.MaxPlayers or not table.find(rooms, room) then
		return false
	end
	for _, member in room.members do
		if TrafficRooms.keptApart(player, member) or not allowedFn(player, member) then
			return false
		end
	end
	return true
end

-- How far apart (lane distance) two members can be and still be walled in together: the room's length
-- plus LoseReach. Further than that, one of them has been dropped elsewhere (a respawn).
function TrafficRooms.reach(room): number
	local half = if room and room.half then room.half else Config.Wall.PocketLength / 2
	return 2 * half + RC.LoseReach
end

local function setApart(a: Player, b: Player, untilTime: number)
	for _, pair in { { a, b }, { b, a } } do
		local who, other = pair[1], pair[2]
		local set = apart[who]
		if not set then
			set = {}
			apart[who] = set
		end
		set[other.UserId] = math.max(set[other.UserId] or 0, untilTime)
	end
end

local function dissolve(room)
	local index = table.find(rooms, room)
	if index then
		table.remove(rooms, index)
	end
	for _, member in room.members do
		if roomOf[member] == room then
			roomOf[member] = nil
			lostSince[member] = nil
			TrafficRooms.Changed:Fire(member, false)
		end
	end
	table.clear(room.members)
end

-- Adds a player to a room. false when it's full, they're in a room already, or they're kept apart from
-- a member (a recent LEAVE).
function TrafficRooms.add(player: Player, room): boolean
	if not TrafficRooms.canEnter(player, room) then
		return false
	end
	table.insert(room.members, player)
	roomOf[player] = room
	lostSince[player] = nil
	room.growUntil = os.clock() + RC.GrowSeconds -- the walls may stretch to take them in
	TrafficRooms.Changed:Fire(player, true)
	return true
end

-- Puts two players in one room: a new one, or the room one of them is already in. true if they share a
-- room afterwards. Idempotent (MatchService calls it every tick for a pair that's together).
function TrafficRooms.pair(a: Player, b: Player): boolean
	if not ENABLED or a == b or not a.Parent or not b.Parent then
		return false
	end
	local ra, rb = roomOf[a], roomOf[b]
	if ra and ra == rb then
		return true
	elseif ra and rb then
		return false -- two different rooms: nobody is pulled out of one
	elseif ra then
		return TrafficRooms.add(b, ra)
	elseif rb then
		return TrafficRooms.add(a, rb)
	end
	if TrafficRooms.keptApart(a, b) or not allowedFn(a, b) then
		return false
	end
	nextId += 1
	local room = { id = nextId, members = { a, b }, half = nil, growUntil = os.clock() + RC.GrowSeconds, box = nil }
	table.insert(rooms, room)
	roomOf[a], roomOf[b] = room, room
	lostSince[a], lostSince[b] = nil, nil
	TrafficRooms.Changed:Fire(a, true)
	TrafficRooms.Changed:Fire(b, true)
	return true
end

-- Takes a player out of their room. why = "left" (🚪 LEAVE: kept apart from everyone still in it for
-- KeepApartSeconds), or anything else ("lost", "gone", "moved", "split": no memory).
function TrafficRooms.leave(player: Player, why: string)
	local room = roomOf[player]
	if not room then
		return
	end
	local index = table.find(room.members, player)
	if index then
		table.remove(room.members, index)
	end
	roomOf[player] = nil
	lostSince[player] = nil
	if why == "left" then
		local untilTime = os.clock() + RC.KeepApartSeconds
		for _, member in room.members do
			setApart(player, member, untilTime)
		end
	end
	TrafficRooms.Changed:Fire(player, false)
	if #room.members < 2 then
		dissolve(room)
	end
end

-- TrafficService.buildBox: where this room's walls stood this pass (box frame values are fine: refS is
-- stored wrapped, and everything is measured from it through LaneMath.delta).
function TrafficRooms.noteBox(room, road, refS: number, half: number, lo: number, hi: number, now: number)
	room.box = { road = road, refS = refS, half = half, lo = lo, hi = hi, at = now }
end

-- A box from a recent wall pass (not one left behind while the room's members were split up).
local function freshBox(room, now: number)
	local box = room.box
	if box and now - box.at <= Config.Wall.Interval * 3 then
		return box
	end
	return nil
end

-- TrafficService.buildBox: how far the room's open road reaches from its middle. At least a pocket's
-- half-length; it grows to fit everyone only for GrowSeconds after someone joins, and otherwise only
-- shrinks as they close up, so a member pushing on the front wall never moves it ahead.
function TrafficRooms.halfFor(room, spread: number, minHalf: number, now: number): number
	local want = math.max(minHalf, spread / 2 + RC.Edge)
	local half = room.half or want
	if now < (room.growUntil or 0) then
		half = math.max(half, want)
	else
		half = math.min(half, want)
	end
	half = math.max(half, minHalf)
	room.half = half
	return half
end

-- Is this NPC holding a live room's wall? Powers, Rage Mode's fling and wipeouts leave those cars alone:
-- a room's walls never come down.
function TrafficRooms.holds(car, now: number): boolean
	local escort = car.escort
	return escort ~= nil and escort.box.room ~= nil and now < escort.box.aliveUntil
end

-- One pass, from TrafficService's wall pass, before it groups players. `entries` are the players it
-- will box this pass: { player, track, s, idle }. allowed(a, b) is TrafficService's pocket filter
-- check (mutes, blocks, keptApart). Drops members who've gone, splits anyone a filter now keeps apart,
-- and lets in lone players who've reached a room.
function TrafficRooms.update(entries, now: number, allowed: (Player, Player) -> boolean)
	if not ENABLED then
		return
	end
	local entryOf = {}
	for _, entry in entries do
		entryOf[entry.player] = entry
	end
	-- Gone, or now kept apart from someone in the room (a mute or a block mid-room: the later joiner
	-- goes; JamService already gives them a free way out).
	for r = #rooms, 1, -1 do
		local room = rooms[r]
		if not room then
			continue
		end
		local box = room.box
		for i = #room.members, 1, -1 do
			local member = room.members[i]
			if not member then
				continue
			end
			local entry = entryOf[member]
			local inside = entry ~= nil and member.Parent ~= nil
			if inside and box then
				local path = box.road.lanes[1].path
				inside = entry.track.road == box.road
					and math.abs(LaneMath.delta(path, box.refS, entry.s)) <= box.half + RC.LoseReach
			end
			if inside then
				lostSince[member] = nil
			else
				lostSince[member] = lostSince[member] or now
				if not member.Parent or now - lostSince[member] > RC.LostGrace then
					-- Still driving, on another road (an open exit off the room's edge lane): that's leaving,
					-- with the same keep-apart as 🚪 LEAVE, so they can't drive back in.
					local drove = entry ~= nil and box ~= nil and entry.track.road ~= box.road
					TrafficRooms.leave(member, if drove then "left" else "lost")
				end
			end
		end
		if #room.members >= 2 then -- (not dissolved by the losses above)
			local split = nil
			for i = 2, #room.members do
				for j = 1, i - 1 do
					if not allowed(room.members[i], room.members[j]) then
						split = room.members[i]
						break
					end
				end
				if split then
					break
				end
			end
			if split then
				TrafficRooms.leave(split, "split")
			end
		end
	end
	-- Catching up: a lone, moving player at a room's front or rear wall, in or beside its lanes.
	for _, entry in entries do
		local player = entry.player
		if roomOf[player] or entry.idle then
			continue
		end
		for _, room in rooms do
			local box = freshBox(room, now)
			if not box or #room.members >= RC.MaxPlayers or entry.track.road ~= box.road then
				continue
			end
			local laneIndex = entry.track.lane.index
			if laneIndex < box.lo - RC.JoinLanes or laneIndex > box.hi + RC.JoinLanes then
				continue
			end
			local path = box.road.lanes[1].path
			local d = math.abs(LaneMath.delta(path, box.refS, entry.s))
			if d > box.half + Config.Wall.PocketGap + RC.JoinReach then
				continue
			end
			local ok = joinFilter == nil or joinFilter(player, room)
			for _, member in room.members do
				if not ok then
					break
				end
				ok = allowed(player, member)
			end
			if ok and TrafficRooms.add(player, room) then
				break
			end
		end
	end
end

if ENABLED then
	Players.PlayerRemoving:Connect(function(player)
		TrafficRooms.leave(player, "gone")
		apart[player] = nil
	end)
end

return TrafficRooms
