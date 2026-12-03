--[[
	RoadsideEventService: now and then, something happens beside the jam near a player: a breakdown
	and a tow truck, a police chase down the shoulder, a cow on the loose, a parade, a UFO at night,
	hot-air balloons at dawn (content: WorldCatalog.Events, numbers: Config.World.Events...).

	The server only decides what, where and when. It writes one small JSON string per slot as the
	attribute Event1, Event2... on ReplicatedStorage.RoadRageWorld:
	  { id, name, start (server time), seconds, seed, side (+1 right / -1 left of the traffic),
	    half (studs from the road's centre to its outer edge), shoulder (studs), step, centre
	    (studs along the path), points = { x, y, z, x, y, z, ... } (the road's centreline) }
	and clears it when the event ends. RoadsideEventController builds and animates it on every
	device from that alone, timed by the server clock, so everyone nearby sees the same cow at the
	same moment and can point at it. Nothing collides and traffic isn't touched.

	Events happen ahead of a random player who's in the jam (never one in the party lobby), and two
	running at once are at least EventApart apart along the jam, so they reach different people.
	Phase and weather rules come from the catalog (UFOs only at night, balloons only on calm
	mornings). A shoulder event takes the side whose shoulder doesn't run into another road (the
	exits and on-ramps share the highway's right shoulder), and a sky event needs open sky above
	the road (never under the overpass).

	Testing in Studio (Play, on the server): set the attribute EventNow on
	ReplicatedStorage.RoadRageWorld to an event name ("UFO", "Cow"...). It starts beside a player
	right away, whatever the time of day, then the attribute clears.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local WorldCatalog = require(Shared:WaitForChild("WorldCatalog"))

local Services = script.Parent
local RoadNetwork = require(Services:WaitForChild("RoadNetwork"))
local TrafficService = require(Services:WaitForChild("TrafficService"))
local WorldService = require(Services:WaitForChild("WorldService"))
local LobbyService = require(Services:WaitForChild("LobbyService"))

local RoadsideEventService = {}

local W = Config.World
local STEP = 20 -- studs between published path points
local rng = Random.new()

local data: Instance? = nil
local nextId = 0
local active = {} -- [slot] = { road, s, name } while an event runs in that slot
local lastName: string? = nil

local function listHas(list: { string }?, value: string): boolean
	if not list then
		return false
	end
	for _, item in list do
		if item == value then
			return true
		end
	end
	return false
end

local function findEvent(name: string)
	for _, event in WorldCatalog.Events do
		if event.name == name then
			return event
		end
	end
	return nil
end

-- A weighted pick among the events allowed right now (time of day, weather), avoiding a repeat.
local function pickEvent()
	local phase = WorldService.getPhase()
	local phaseName = phase and phase.name or ""
	local weather = WorldService.getWeather()
	local options, total = {}, 0
	for _, event in WorldCatalog.Events do
		local timeOk = event.phases == nil or listHas(event.phases, phaseName)
		local weatherOk = not listHas(event.noWeather, weather)
		if timeOk and weatherOk and event.name ~= lastName then
			table.insert(options, event)
			total += event.weight
		end
	end
	if total <= 0 then
		return nil
	end
	local roll = rng:NextNumber() * total
	for _, event in options do
		roll -= event.weight
		if roll <= 0 then
			return event
		end
	end
	return options[#options]
end

local function roadHalf(road): (number, number)
	local shoulder = if road.kind == "highway" then Config.Demo.Shoulder elseif road.kind == "ramp" then Config.City.RampShoulder else 0
	return #road.lanes * Config.Map.LaneWidth / 2 + shoulder, shoulder
end

-- Is this spot far enough from every other running event (other than ignoreSlot's)?
local function apart(road, s: number, ignoreSlot: number?): boolean
	for slot, other in active do
		if slot ~= ignoreSlot and other.road == road and math.abs(other.s - s) < W.EventApart then
			return false
		end
	end
	return true
end

-- Where players in the jam are: { road, s } for each one who's driving in it.
local function jamSpots()
	local spots = {}
	for _, player in Players:GetPlayers() do
		if not LobbyService.isInLobby(player) then
			local road, s = TrafficService.jamSpot(TrafficService.getTrack(player))
			if road and s then
				table.insert(spots, { road = road, s = s })
			end
		end
	end
	return spots
end

-- The middle of the road and its right-hand direction at distance s.
local function centreAt(road, s: number): (Vector3, Vector3)
	local a = RoadNetwork.cframeAt(road.lanes[1], s)
	local b = RoadNetwork.cframeAt(road.lanes[#road.lanes], s)
	return (a.Position + b.Position) / 2, a.RightVector
end

-- Does this side's shoulder stay clear of every other road's lanes along the stretch the event
-- uses? (City exits and on-ramps run right beside the highway's right shoulder.)
local function shoulderClear(road, s: number, side: number): boolean
	local half, shoulder = roadHalf(road)
	local lateral = side * (half - shoulder / 2)
	local reach = Config.Map.LaneWidth / 2 + 6
	local from = math.max(0, s - W.EventReach)
	local to = math.min(road.length, s + W.EventReach)
	local at = from
	while at <= to do
		local centre, right = centreAt(road, at)
		local point = centre + right * lateral
		for _, other in RoadNetwork.getRoads() do
			if other ~= road then
				for _, lane in other.lanes do
					local _, distance = LaneMath.project(lane.path, point)
					if distance < reach then
						return false
					end
				end
			end
		end
		at += 40
	end
	return true
end

-- Nothing overhead (an overpass deck, a bridge) for a UFO or balloons to fly through?
local function openSky(road, s: number): boolean
	local centre = centreAt(road, s)
	return workspace:Raycast(centre + Vector3.new(0, 20, 0), Vector3.new(0, 400, 0)) == nil
end

-- A centre and side for the event: ahead of a random player, not in a tunnel, not too near the
-- road's end, apart from other running events, and meeting the event's shoulder / sky needs.
local function chooseSpot(event, ignoreSlot: number?): (any, number?, number?)
	local spots = jamSpots()
	for _ = 1, 10 do
		if #spots == 0 then
			return nil, nil, nil
		end
		local index = rng:NextInteger(1, #spots)
		local spot = spots[index]
		local road = spot.road
		-- Keep room ahead for things that leave down the road (the tow truck, the parade).
		local last = if road.length > 600 then road.length - 300 else road.length
		local s = math.clamp(spot.s + rng:NextNumber(W.EventAhead[1], W.EventAhead[2]), 0, last)
		local ok = apart(road, s, ignoreSlot)
		if ok then
			for probe = s - 120, s + 120, 40 do
				if RoadNetwork.featureAt(road, math.clamp(probe, 0, road.length)) == "tunnel" then
					ok = false
					break
				end
			end
		end
		if ok and event.openSky and not openSky(road, s) then
			ok = false
		end
		local side = if rng:NextNumber() < 0.5 then 1 else -1
		if ok and event.onShoulder then
			if not shoulderClear(road, s, side) then
				side = -side
				ok = shoulderClear(road, s, side)
			end
		end
		if ok then
			return road, s, side
		end
		table.remove(spots, index)
	end
	return nil, nil, nil
end

local function round(x: number): number
	return math.floor(x * 10 + 0.5) / 10
end

-- The road's centreline (the middle of its outer lanes) from s - reach to s + reach.
local function pathAround(road, s: number)
	local first, last = road.lanes[1], road.lanes[#road.lanes]
	local from = math.max(0, s - W.EventReach)
	local to = math.min(road.length, s + W.EventReach)
	local points = {}
	local at = from
	while true do
		local a = RoadNetwork.positionAt(first, at)
		local b = RoadNetwork.positionAt(last, at)
		local p = (a + b) / 2
		table.insert(points, round(p.X))
		table.insert(points, round(p.Y))
		table.insert(points, round(p.Z))
		if at >= to then
			break
		end
		at = math.min(at + STEP, to)
	end
	return points, s - from
end

local function startEvent(slot: number, event, road, s: number, side: number)
	local folder = data :: Instance
	local points, centre = pathAround(road, s)
	if #points < 6 then
		return false
	end
	local half, shoulder = roadHalf(road)
	nextId += 1
	local id = nextId
	local packet = {
		id = id,
		name = event.name,
		start = workspace:GetServerTimeNow(),
		seconds = event.seconds,
		seed = rng:NextInteger(1, 1e6),
		side = side,
		half = half,
		shoulder = shoulder,
		step = STEP,
		centre = round(centre),
		points = points,
	}
	local ok, text = pcall(HttpService.JSONEncode, HttpService, packet)
	if not ok then
		warn("[RoadRage] Roadside event couldn't be encoded: " .. tostring(text))
		return false
	end
	active[slot] = { road = road, s = s, name = event.name, id = id }
	lastName = event.name
	folder:SetAttribute("Event" .. slot, text)
	task.delay(event.seconds, function()
		-- Only clear it if this slot still holds this event (EventNow may have replaced it).
		if active[slot] and active[slot].id == id then
			active[slot] = nil
			folder:SetAttribute("Event" .. slot, "")
		end
	end)
	return true
end

-- A test hook: start this event now in slot 1, ignoring the time of day and weather rules.
-- Slot 1's current event keeps running if no spot is found.
function RoadsideEventService.trigger(name: string): boolean
	local event = findEvent(name)
	if not event or not data then
		return false
	end
	local road, s, side = chooseSpot(event, 1)
	if not road or not s or not side then
		warn("[RoadRage] EventNow: no spot for " .. name .. " (no player driving in the jam, another event within EventApart, or no clear shoulder / open sky near them)")
		return false
	end
	return startEvent(1, event, road, s, side)
end

function RoadsideEventService.init()
	data = ReplicatedStorage:FindFirstChild("RoadRageWorld")
end

function RoadsideEventService.start()
	if not W.Enabled or not W.Events then
		return
	end
	data = data or ReplicatedStorage:WaitForChild("RoadRageWorld", 30)
	local folder = data
	if not folder then
		return
	end
	local slots = math.max(1, math.floor(W.EventSlots or 1))
	for slot = 1, slots do
		folder:SetAttribute("Event" .. slot, "")
	end
	folder:SetAttribute("EventSlots", slots)

	folder:GetAttributeChangedSignal("EventNow"):Connect(function()
		local name = folder:GetAttribute("EventNow")
		if typeof(name) == "string" and name ~= "" then
			if not findEvent(name) then
				warn("[RoadRage] EventNow: there's no event called " .. name)
			else
				RoadsideEventService.trigger(name)
			end
			folder:SetAttribute("EventNow", nil)
		end
	end)

	for slot = 1, slots do
		task.spawn(function()
			-- Stagger the slots so two events don't start together.
			task.wait(W.EventFirstDelay + (slot - 1) * rng:NextNumber(W.EventEvery[1], W.EventEvery[2]) / 2)
			while true do
				if not active[slot] then
					local event = pickEvent()
					local road, s, side = nil, nil, nil
					if event then
						road, s, side = chooseSpot(event, slot)
					end
					if event and road and s and side and startEvent(slot, event, road, s, side) then
						task.wait(event.seconds)
					else
						task.wait(10)
						continue
					end
				end
				task.wait(rng:NextNumber(W.EventEvery[1], W.EventEvery[2]))
			end
		end)
	end
end

return RoadsideEventService
