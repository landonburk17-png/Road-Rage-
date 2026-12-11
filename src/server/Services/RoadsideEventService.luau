--[[
	RoadsideEventService: now and then, something happens beside the jam near a player: a breakdown
	and a tow truck, a police chase down the shoulder, a cow on the loose, a parade, a UFO at night,
	hot-air balloons at dawn (content: WorldCatalog.Events, numbers: Config.World.Events...).

	The server only decides what, where and when. It writes one small JSON string per slot as the
	attribute Event1, Event2... on ReplicatedStorage.RoadRageWorld:
	  { id, name, start (server time), seconds, seed, side (+1 right / -1 left of the traffic),
	    half (studs from the road's centre to its outer edge), shoulder (studs), step, centre
	    (studs along the path), points = { x, y, z, x, y, z, ... } (the road's centreline),
	    spots = { x, y, z, ... } (Balloons only: where each balloon stands, picked here because the
	    server has every part and all the Terrain loaded) }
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
local PhysicsService = game:GetService("PhysicsService")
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
local RAGDOLL_GROUP = "RoadRageStreetRagdoll" -- same name as client StreetKnockdown.GROUP
local rng = Random.new()

local data: Instance? = nil
local nextId = 0
local active = {} -- [slot] = { road, s, points (its stretch), name, id } while an event runs in that slot
-- [slot] = { road, s, points, quietUntil }: where a slot's last event was. The timed slots keep
-- that area quiet for EventEvery[1] after it ends, so one cluster doesn't get events back to back.
local recent = {}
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
		local switch = event.switch and W[event.switch]
		local switchOk = not (typeof(switch) == "table" and switch.Enabled == false)
		if timeOk and weatherOk and switchOk and event.name ~= lastName then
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

-- The middle of the road and its right-hand direction at distance s.
local function centreAt(road, s: number): (Vector3, Vector3)
	local a = RoadNetwork.cframeAt(road.lanes[1], s)
	local b = RoadNetwork.cframeAt(road.lanes[#road.lanes], s)
	return (a.Position + b.Position) / 2, a.RightVector
end

-- The stretch of road an event uses. A ring has no ends to stop at: the stretch runs through the
-- seam, so its bounds may be < 0 or >= road.length (cframeAt / positionAt take any s round the
-- ring). Capped under half a lap so a short ring's stretch never meets its own other end.
local function stretchBounds(road, s: number): (number, number)
	local reach = W.EventReach
	if road.loop then
		reach = math.min(reach, road.length / 2 - STEP)
		return s - reach, s + reach
	end
	return math.max(0, s - reach), math.min(road.length, s + reach)
end

-- Centreline points every 40 studs over the stretch an event may use (s +/- EventReach).
local function stretchPoints(road, s: number): { Vector3 }
	local list = {}
	local at, to = stretchBounds(road, s)
	while at <= to do
		table.insert(list, (centreAt(road, at)))
		at += 40
	end
	return list
end

-- Does any part of one stretch come within `margin` studs of the other? (The City highway runs
-- back beside itself and over its own start, so two stretches far apart along the road can still
-- be side by side.)
local function stretchesNear(a: { Vector3 }, b: { Vector3 }, margin: number): boolean
	for _, p in a do
		for _, q in b do
			if (p - q).Magnitude < margin then
				return true
			end
		end
	end
	return false
end

-- Two events' stretches never share road (along it: at least 2 x EventReach apart, whatever the
-- Config says) and never run side by side (in the world: both roads plus a gap).
local function clashes(road, s: number, mine: { Vector3 }, other): boolean
	local gap = math.max(W.EventApart, 2 * W.EventReach + 40)
	-- The short way round on a loop: two events either side of the seam are close, not a lap apart.
	if other.road == road and math.abs(LaneMath.delta(road, other.s, s)) < gap then
		return true
	end
	local margin = 2 * (roadHalf(road)) + 60
	return other.points ~= nil and stretchesNear(other.points, mine, margin)
end

-- Is this spot clear of every other running event (other than ignoreSlot's)? With `quiet`, the
-- stretches of recently ended events count too.
local function apart(road, s: number, ignoreSlot: number?, quiet: boolean?): boolean
	local mine = stretchPoints(road, s)
	for slot, other in active do
		if slot ~= ignoreSlot and clashes(road, s, mine, other) then
			return false
		end
	end
	if quiet then
		local now = os.clock()
		for slot, other in recent do
			if slot ~= ignoreSlot and now < other.quietUntil and clashes(road, s, mine, other) then
				return false
			end
		end
	end
	return true
end

-- Where players in the jam are: { road, s, lateral } for each one who's driving in it (lateral:
-- studs right of the road's middle, from their car's position when known).
local function jamSpots()
	local spots = {}
	for _, player in Players:GetPlayers() do
		if not LobbyService.isInLobby(player) then
			local track = TrafficService.getTrack(player)
			local road, s = TrafficService.jamSpot(track)
			if road and s then
				local lateral = 0
				if track.position then
					local centre, right = centreAt(road, s)
					lateral = (track.position - centre):Dot(right)
				end
				table.insert(spots, { road = road, s = s, lateral = lateral })
			end
		end
	end
	return spots
end

-- Does this side's shoulder stay clear of every other road's lanes along the stretch the event
-- uses? (City exits and on-ramps run right beside the highway's right shoulder.)
local function shoulderClear(road, s: number, side: number): boolean
	local half, shoulder = roadHalf(road)
	local lateral = side * (half - shoulder / 2)
	local reach = Config.Map.LaneWidth / 2 + 6
	local from, to = stretchBounds(road, s)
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

-- Is a player out on this side's shoulder, or riding the outer line of its edge lane, along the
-- event's stretch? (A parked breakdown there would have them driving through it.)
local function shoulderOccupied(road, s: number, side: number): boolean
	local half, shoulder = roadHalf(road)
	local edge = half - shoulder - 3
	for _, player in Players:GetPlayers() do
		local track = TrafficService.getTrack(player)
		if track and track.road == road and track.position and math.abs(LaneMath.delta(road, s, track.s)) <= W.EventReach then
			local centre, right = centreAt(road, track.s)
			if (track.position - centre):Dot(right) * side > edge then
				return true
			end
		end
	end
	return false
end

-- Nothing overhead (an overpass deck, a bridge) for a UFO or balloons to fly through?
local function openSky(road, s: number): boolean
	local centre = centreAt(road, s)
	return workspace:Raycast(centre + Vector3.new(0, 20, 0), Vector3.new(0, 400, 0)) == nil
end

-- A centre and side for the event: ahead of a random player, not in a tunnel, not too near the
-- road's end (a loop has no end: there the spot is simply that far ahead, through the seam if
-- need be), apart from other running events, and meeting the event's shoulder / sky needs.
-- `quiet` also avoids recently used areas (the timed slots); `anywhere` skips the apart test
-- (the EventNow test hook, which then replaces whatever runs near the spot).
local function chooseSpot(event, ignoreSlot: number?, quiet: boolean?, anywhere: boolean?): (any, number?, number?)
	local spots = jamSpots()
	for _ = 1, 10 do
		if #spots == 0 then
			return nil, nil, nil
		end
		local index = rng:NextInteger(1, #spots)
		local spot = spots[index]
		local road = spot.road
		local ahead = rng:NextNumber(W.EventAhead[1], W.EventAhead[2])
		local s
		if road.loop then
			-- A ring always has road ahead and behind: never steer an event away from the seam.
			s = LaneMath.wrap(road, spot.s + ahead)
		else
			-- Keep room ahead for things that leave down the road (the tow truck, the parade).
			local last = if road.length > 600 then road.length - 300 else road.length
			-- At least 100 in, so a still event never sits in the stretch's start fade.
			s = math.clamp(spot.s + ahead, math.min(100, last), last)
		end
		local ok = anywhere or apart(road, s, ignoreSlot, quiet)
		if ok then
			for probe = s - 120, s + 120, 40 do
				if RoadNetwork.featureAt(road, if road.loop then probe else math.clamp(probe, 0, road.length)) == "tunnel" then
					ok = false
					break
				end
			end
		end
		if ok and event.openSky and not openSky(road, s) then
			ok = false
		end
		local side = if rng:NextNumber() < 0.5 then 1 else -1
		-- A player in an edge lane has cars pulling onto their own shoulder (Drive Away, the wall
		-- leaning in): start with the far side for them.
		if math.abs(spot.lateral) > Config.Map.LaneWidth then
			side = if spot.lateral > 0 then -1 else 1
		end
		if ok and event.onShoulder then
			local function sideOk(which: number): boolean
				return shoulderClear(road, s, which) and not shoulderOccupied(road, s, which)
			end
			if not sideOk(side) then
				side = -side
				ok = sideOk(side)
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

-- The road's centreline (the middle of its outer lanes) from s - reach to s + reach. On a loop it
-- is one continuous polyline through the seam, so devices need to know nothing about the ring.
local function pathAround(road, s: number)
	local first, last = road.lanes[1], road.lanes[#road.lanes]
	local from, to = stretchBounds(road, s)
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

-- Where the hot-air balloons stand: picked here, where every part and all the Terrain is loaded
-- (devices may not have streamed it in), and published so every device puts them in the same
-- place. Open ground only (Terrain that isn't water, or the demo map's Ground tiles), well away
-- from the road and the rail line, with room for the whole balloon above it.
local function balloonSpots(road, s: number): { number }
	local half = roadHalf(road)
	local stretch = stretchPoints(road, s)
	local rayParams = RaycastParams.new()
	rayParams.IgnoreWater = false
	local roomParams = OverlapParams.new()
	roomParams.FilterType = Enum.RaycastFilterType.Exclude
	roomParams.FilterDescendantsInstances = { workspace.Terrain }
	-- The same wind as RoadsideEventController's balloons: along the road, a little to the right.
	local _, right = centreAt(road, s)
	local along = Vector3.yAxis:Cross(right)
	local wind = Vector3.new(along.X, 0, along.Z).Unit * 0.7 + right * 0.25
	local downwind = Vector3.new(wind.X, 0, wind.Z).Unit
	-- By the time the slowest balloon (1.3 studs/s) clears the tallest scenery (wind farm rotors,
	-- about 136 studs) it has drifted about 110 s of wind. Rotor blades can't be queried, only
	-- their towers, so the column is widened by a blade's reach.
	local drift = wind.Magnitude * 110
	local REACH = 54 -- envelope radius + wind farm blade + hub
	local APART = 46 -- studs between two balloons: the envelope plus their different drift
	local chosen = {}
	local spots = {}
	for i = 1, 4 do
		for k = 1, 10 do
			local side = if (i + k) % 2 == 0 then 1 else -1
			local offset = rng:NextNumber(55, 190)
			if math.abs(offset - W.TrainOffset) < 25 then
				offset += 50
			end
			local d = s + (i - 2.5) * 90 + rng:NextNumber(-30, 30)
			if not road.loop then
				d = math.clamp(d, 0, road.length) -- a ring carries on through the seam instead
			end
			local centre, right = centreAt(road, d)
			local point = centre + right * side * (half + offset)
			local clear = true
			for _, p in stretch do
				if Vector2.new(point.X - p.X, point.Z - p.Z).Magnitude < half + 35 then
					clear = false
					break
				end
			end
			for _, other in chosen do
				if clear and Vector2.new(point.X - other.X, point.Z - other.Z).Magnitude < APART then
					clear = false
				end
			end
			if clear then
				local hit = workspace:Raycast(point + Vector3.new(0, 400, 0), Vector3.new(0, -800, 0), rayParams)
				local inst = hit and hit.Instance
				local open = hit ~= nil and ((inst == workspace.Terrain and hit.Material ~= Enum.Material.Water) or (inst:IsA("BasePart") and inst.Name == "Ground"))
				if open and hit then
					local room = CFrame.new(hit.Position + Vector3.new(0, 24, 0)) -- 2 to 46 studs up
					local mid = hit.Position + downwind * (drift / 2) + Vector3.new(0, 85, 0) -- 30 to 140 up
					local column = CFrame.lookAt(mid, mid + downwind)
					if
						#workspace:GetPartBoundsInBox(room, Vector3.new(30, 44, 30), roomParams) == 0
						and #workspace:GetPartBoundsInBox(column, Vector3.new(REACH * 2, 110, drift + REACH * 2), roomParams) == 0
					then
						table.insert(chosen, hit.Position)
						table.insert(spots, round(hit.Position.X))
						table.insert(spots, round(hit.Position.Y))
						table.insert(spots, round(hit.Position.Z))
						break
					end
				end
			end
		end
	end
	return spots
end

local function startEvent(slot: number, event, road, s: number, side: number)
	local folder = data :: Instance
	local points, centre = pathAround(road, s)
	if #points < 6 then
		return false
	end
	local half, shoulder = roadHalf(road)
	local spots = nil
	if event.name == "Balloons" then
		spots = balloonSpots(road, s)
		if #spots == 0 then
			return false
		end
	end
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
		spots = spots, -- Balloons only: x, y, z of each balloon's ground
	}
	local ok, text = pcall(HttpService.JSONEncode, HttpService, packet)
	if not ok then
		warn("[RoadRage] Roadside event couldn't be encoded: " .. tostring(text))
		return false
	end
	local stretch = stretchPoints(road, s)
	active[slot] = { road = road, s = s, points = stretch, name = event.name, id = id }
	recent[slot] = { road = road, s = s, points = stretch, quietUntil = os.clock() + event.seconds + W.EventEvery[1] }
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

-- A test hook: start this event now in slot 1, ignoring the time of day and weather rules. It
-- replaces any event already running near the spot, so a solo tester always gets it. Slot 1's
-- current event keeps running if no spot is found.
function RoadsideEventService.trigger(name: string): boolean
	local event = findEvent(name)
	local folder = data
	if not event or not folder then
		return false
	end
	local road, s, side = chooseSpot(event, 1, false, true)
	if not road or not s or not side then
		warn("[RoadRage] EventNow: no spot for " .. name .. " (no player driving in the jam, or no clear shoulder / open sky near them)")
		return false
	end
	if not startEvent(1, event, road, s, side) then
		warn("[RoadRage] EventNow: couldn't start " .. name .. " there (for balloons: no open ground beside the road)")
		return false
	end
	-- Started: clear anything else running beside it (no yield in between, same frame).
	local mine = stretchPoints(road, s)
	for slot, other in active do
		if slot ~= 1 and clashes(road, s, mine, other) then
			-- Its own delayed clear checks the id, so it won't clear anything later.
			active[slot] = nil
			folder:SetAttribute("Event" .. slot, "")
		end
	end
	return true
end

function RoadsideEventService.init()
	data = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	-- The collision group each device puts a knocked-over event person or cow in (client
	-- StreetKnockdown): its parts never collide with each other (the joints would fight) or with NPC
	-- cars (events never touch traffic). Groups made on the server replicate to every device.
	if W.Knockdown and W.Knockdown.Enabled then
		local ok, err = pcall(function()
			if not PhysicsService:IsCollisionGroupRegistered(RAGDOLL_GROUP) then
				PhysicsService:RegisterCollisionGroup(RAGDOLL_GROUP)
			end
			PhysicsService:CollisionGroupSetCollidable(RAGDOLL_GROUP, RAGDOLL_GROUP, false)
			if PhysicsService:IsCollisionGroupRegistered("RoadRageNPC") then -- TrafficService.init registers it first
				PhysicsService:CollisionGroupSetCollidable(RAGDOLL_GROUP, "RoadRageNPC", false)
			end
		end)
		if not ok then
			warn("[RoadRage] Roadside knockdowns are off: couldn't set up their collision group: " .. tostring(err))
		end
	end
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
						road, s, side = chooseSpot(event, slot, true)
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
