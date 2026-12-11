--[[
	RoadNetwork: loads the roads and answers "where is the road?" questions.

	Map format (see README > Map setup): Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN, each lane
	a folder of waypoint parts named 1, 2, 3 ... on the road surface. Lane1 = leftmost. Roads can
	twist, climb, cross over themselves and run through tunnels.

	One distance axis per road: when every lane of a road has the same number of waypoints (the
	demo builder always does this), each lane's distance s is measured along the road's centreline
	instead of the lane's own length. On a curve the inner lane is shorter than the outer one, so
	without this, "s = 1200" would be a few car lengths apart in neighbouring lanes. With it, s means
	the same spot across the road, so gaps, lane changes and "who is beside me" stay right.

	Optional road attributes (the demo builder writes them; a hand-built map can too):
	  Kind      "Highway" (default), "Ramp" or "Street". Highways are where the jam happens; ramps
	            and streets are downtown roads with their own, lighter traffic.
	  Main      true on the jam road (joining, matches, standstills). Config.Map.MainRoadName wins.
	  Features  "bridge:1012-1332;tunnel:4900-5574;city:0-400": what kind of stretch a spot is on.
	  Next      the road NPCs continue onto at this road's end (a ramp into a street, an on-ramp
	            into the highway). A street without Next carries on, or turns onto whichever street
	            or ramp starts where it ends.
	  NextLane  "right" (merge into the rightmost lane of Next) or "left"; default keeps the lane number.
	  Signals   "383:NS;183:EW": stop lines (distance along this road) and the traffic light group
	            each follows. CityService runs the lights.
	  Gate      distance of a boom gate across this road (an exit into downtown). CityService opens it.
	  District  which city a ramp or street belongs to ("Downtown", "Uptown"...: Config.City.Districts).
	            Missing means "Downtown", so a hand-built map or an old one is one district, as before.
	            On a highway (a city's own ring) it only says which city's scenery it runs through.
	  Loop      true on a closed ring (highways only): the last waypoint of every lane meets its
	            first, and the road has no end. Lanes must line up (one shared distance axis, so
	            one lap length). A last waypoint within Config.Map.LoopSnap of the first is taken
	            as the same point; otherwise the lane is closed with one more segment.

	A helper module, not a service: TrafficService.init() calls load(). Other services and threads
	should use this API instead of reading waypoints themselves.
	  RoadNetwork.getRoads() / getMainRoad() / getRoad(name)
	  RoadNetwork.cframeAt(lane, s, lateral?, height?) / positionAt(lane, s)
	  RoadNetwork.project(position) -> { road, lane, s, distance } | nil
	  RoadNetwork.featureAt(road, s) -> "bridge" | "tunnel" | "overpass" | "underpass" | "raised" | "city" | nil
	A road is { name, kind, main, lanes = { lane }, length, loop?, features, signals = { { s, group } },
	gateS?, spawnFromS?, district?, exitLane? }; district is a ramp's or street's city ("Downtown" by default), nil on a highway unless it carries one;
	exitLane, on a multi-lane ramp, is the one lane that hands over at its end;
	a lane is { road, index, name, path (LaneMath.Path), speedLimit, links, linkFrom }.
	lane.links lists where a car at the end of the lane can go next: { lane, fromS, toS, turn, side,
	corner?, waitS }. A car hands over from this lane at fromS to link.lane at toS. turn is 1 (right),
	-1 (left) or 0 (straight on or merging); side is the way it moves (its blinker: a merge has turn 0
	but side -1 or 1); corner, when set, is the point a turning car curves around. waitS is where a
	car waits when its way on isn't clear: the stop line of the lights before the junction, or fromS.
	lane.linkFrom is the earliest fromS (the lane's length when it leads nowhere): no NPC spawns past
	it. There are no left turns where traffic comes the other way through the same junction: the lane
	simulation can't make a turning car give way to it, so those cars go straight on or turn right.

	Loops: road.loop is true (else nil) and road.length is one lap, so a road can be handed to
	LaneMath.wrap / delta / ahead / near / inSpan just like a path (lane.path.loop is set too).
	Distance s on a loop is canonical, in [0, length): s = 0 is the seam, project() returns it that
	way and featureAt() takes any s round the ring. A loop lane leads nowhere: links = {} and
	linkFrom = math.huge (no "last stretch before the end" to keep NPCs out of). Never subtract or
	compare two distances of a loop road raw: see the rules at the top of LaneMath.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))

local RoadNetwork = {}

local KINDS = { highway = "highway", ramp = "ramp", street = "street" }
local TURN_ANGLE = math.cos(math.rad(30)) -- ends meeting at more than 30 degrees turn; less is straight on
local PARALLEL = 0.995 -- a merging lane counts as running alongside while its direction dot is above this
local MERGE_STEP = 4 -- studs, when walking back along a merging lane
local SIGNAL_REACH = 40 -- studs: a stop line this close before a hand-over is where cars wait for it

local roads = {}
local roadsByName = {}
local mainRoad = nil
local loaded = false

-- Finds the road surface under a waypoint (so waypoints can be placed sloppily). Casts from just
-- above the waypoint, so a bridge or tunnel roof higher up is never mistaken for the road.
local function surfacePoint(inst: Instance, exclude: { Instance }): Vector3?
	local position
	if inst:IsA("BasePart") then
		position = inst.Position
	elseif inst:IsA("Attachment") then
		position = inst.WorldPosition
	else
		return nil
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	local hit = workspace:Raycast(position + Vector3.new(0, 4, 0), Vector3.new(0, -40, 0), params)
	if hit then
		return hit.Position
	end
	if inst:IsA("BasePart") then
		return position - Vector3.new(0, inst.Size.Y / 2, 0)
	end
	return position
end

local function hideWaypoint(inst: Instance)
	if inst:IsA("BasePart") then
		inst.Anchored = true
		inst.CanCollide = false
		inst.CanTouch = false
		inst.CanQuery = false
		inst.Transparency = 1
	end
end

-- "bridge:1012-1332;tunnel:4900-5574" -> { { kind, from, to } }
local function parseFeatures(text: any)
	local list = {}
	if typeof(text) ~= "string" then
		return list
	end
	for kind, from, to in string.gmatch(text, "(%a+):([%d%.]+)%-([%d%.]+)") do
		table.insert(list, { kind = kind, from = tonumber(from), to = tonumber(to) })
	end
	return list
end

-- "383:NS;183:EW" -> { { s = 383, group = "NS" }, ... }
local function parseSignals(text: any)
	local list = {}
	if typeof(text) ~= "string" then
		return list
	end
	for s, group in string.gmatch(text, "([%d%.]+):(%w+)") do
		local value = tonumber(s)
		if value then
			table.insert(list, { s = value, group = group })
		end
	end
	return list
end

local function stringAttribute(inst: Instance, name: string): string?
	local value = inst:GetAttribute(name)
	return if typeof(value) == "string" and value ~= "" then value else nil
end

-- Distances along the centreline (the average of all lanes' waypoints), shared by every lane.
-- Only when every lane has the same number of waypoints AND waypoint i of every lane sits across
-- the road from the others (hand-placed lanes may be staggered); otherwise lanes keep their own lengths.
local function sharedStations(laneSets: { { Vector3 } }): { number }?
	local count = #laneSets[1]
	for _, points in laneSets do
		if #points ~= count then
			return nil
		end
	end
	local maxSpread = #laneSets * Config.Map.LaneWidth
	for i = 1, count do
		local first = laneSets[1][i]
		for _, points in laneSets do
			if (points[i] - first).Magnitude > maxSpread then
				return nil
			end
		end
	end
	local stations = { 0 }
	local previous
	for i = 1, count do
		local sum = Vector3.zero
		for _, points in laneSets do
			sum += points[i]
		end
		local centre = sum / #laneSets
		if previous then
			stations[i] = stations[i - 1] + (centre - previous).Magnitude
		end
		previous = centre
	end
	return stations
end


-- An open exit's SpawnFrom attribute (DemoMapBuilder): the lane distance past where it leaves the
-- main road's shoulder, where a gate would stand. nil when missing or not a number.
local function spawnFromAttribute(roadInst: Instance): number?
	local value = roadInst:GetAttribute("SpawnFrom")
	return if typeof(value) == "number" and value == value then value else nil
end

local function loadRoad(roadInst: Instance)
	local laneEntries = {}
	for _, child in roadInst:GetChildren() do
		local number = tonumber(string.match(child.Name, "^Lane(%d+)$"))
		if number then
			table.insert(laneEntries, { number = number, inst = child })
		end
	end
	table.sort(laneEntries, function(a, b)
		return a.number < b.number
	end)
	local exclude = {}
	for _, entry in laneEntries do
		table.insert(exclude, entry.inst)
	end

	-- A closed ring? Only a highway can be one: ramps and streets hand cars on at their ends, and
	-- the street junction code measures against a lane's last stretch.
	local kindText = string.lower(stringAttribute(roadInst, "Kind") or "highway")
	local isLoop = roadInst:GetAttribute("Loop") == true
	if isLoop and (KINDS[kindText] or "highway") ~= "highway" then
		warn(string.format("[RoadRage] %s: only a Highway can be a Loop; treating it as an open road", roadInst.Name))
		isLoop = false
	end

	local laneSets, laneInsts = {}, {}
	for _, entry in laneEntries do
		local waypoints = {}
		for _, waypoint in entry.inst:GetChildren() do
			local order = tonumber(waypoint.Name)
			local point = if order then surfacePoint(waypoint, exclude) else nil
			if point then
				table.insert(waypoints, { order = order, point = point })
			end
			hideWaypoint(waypoint)
		end
		table.sort(waypoints, function(a, b)
			return a.order < b.order
		end)
		if #waypoints >= 2 then
			local points = {}
			for i, w in waypoints do
				points[i] = w.point
			end
			if isLoop then
				-- A ring's last point IS its first (LaneMath.build insists), so the closing stretch is
				-- an ordinary segment. Raycast noise leaves the demo builder's pair a hair apart.
				if (points[#points] - points[1]).Magnitude <= Config.Map.LoopSnap then
					points[#points] = points[1]
				else
					table.insert(points, points[1]) -- a hand-built ring may leave the closing stretch out
				end
			end
			table.insert(laneSets, points)
			table.insert(laneInsts, entry.inst)
		else
			warn(string.format("[RoadRage] %s.%s needs at least 2 waypoints named 1, 2, 3...", roadInst.Name, entry.inst.Name))
		end
	end
	if #laneSets == 0 then
		return
	end

	local stations = sharedStations(laneSets)
	if not stations and #laneSets > 1 then
		-- Matchmaking, joins, courtesy and convoys compare s across lanes, which needs the shared axis.
		warn(string.format(
			"[RoadRage] %s: its lanes don't line up (give every lane the same number of waypoints, side by side), so each lane measures its own distance and joins, matches and courtesy can land cars off level on curves. See README > Map setup.",
			roadInst.Name
		))
	end
	if isLoop and not stations and #laneSets > 1 then
		-- Without the shared axis every lane would have its own lap length, and s could not wrap
		-- at the same spot across the road.
		warn(string.format("[RoadRage] %s: Loop needs lanes that line up (same number of waypoints, side by side); treating it as an open road", roadInst.Name))
		isLoop = false
	end
	local gate = roadInst:GetAttribute("Gate")
	local road = {
		name = roadInst.Name,
		kind = KINDS[kindText] or "highway",
		main = roadInst:GetAttribute("Main") == true,
		lanes = {},
		length = 0,
		loop = isLoop or nil, -- with length, makes a road a LaneMath.Ring
		features = parseFeatures(roadInst:GetAttribute("Features")),
		signals = parseSignals(roadInst:GetAttribute("Signals")),
		gateS = if typeof(gate) == "number" and gate == gate then gate else nil,
		spawnFromS = spawnFromAttribute(roadInst), -- an open exit: NPCs appear only past here (no gate)
		nextName = stringAttribute(roadInst, "Next"),
		nextLane = stringAttribute(roadInst, "NextLane"),
		-- Which city a ramp or street serves: traffic budgets, shortcuts and scenery are per district.
		-- A road without the attribute is downtown, as every road was before. A highway belongs to
		-- none unless it says so (a city's own ring, Maps.CityRing), and even then only for
		-- scenery: its traffic is the jam's (TrafficService budgets every highway as the jam).
		district = if (KINDS[kindText] or "highway") == "highway" then stringAttribute(roadInst, "District") else (stringAttribute(roadInst, "District") or "Downtown"),
	}
	if not KINDS[kindText] then
		warn(string.format("[RoadRage] %s: Kind \"%s\" isn't Highway, Ramp or Street; treating it as Highway", road.name, kindText))
	end
	for i, points in laneSets do
		local inst = laneInsts[i]
		table.insert(road.lanes, {
			road = road,
			index = i,
			name = inst.Name,
			path = LaneMath.build(points, stations, isLoop),
			speedLimit = inst:GetAttribute("SpeedLimit") or roadInst:GetAttribute("SpeedLimit") or Config.Map.DefaultSpeedLimit,
			links = {},
		})
	end
	road.length = road.lanes[1].path.length
	if road.loop and road.length < 2000 then
		-- delta / near pick the shorter way round, which is only "the car near me" while every range
		-- the game uses (up to about 530 studs) stays far below half a lap.
		warn(string.format("[RoadRage] %s: a Loop of %d studs is short; under 2000 the traffic's ranges can reach round the far side", road.name, road.length))
	end
	table.insert(roads, road)
	roadsByName[road.name] = road
end

--------------------------------------------------------------------------------------------------
-- Links: where a lane leads at its end
--------------------------------------------------------------------------------------------------

local function flat(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return if f.Magnitude > 1e-6 then f.Unit else Vector3.zAxis
end

-- Where two horizontal lines meet: p + d * t = q + e * u. nil when they're (nearly) parallel.
local function meetPoint(p: Vector3, d: Vector3, q: Vector3, e: Vector3): Vector3?
	local denom = d.X * e.Z - d.Z * e.X
	if math.abs(denom) < 1e-6 then
		return nil
	end
	local t = ((q.X - p.X) * e.Z - (q.Z - p.Z) * e.X) / denom
	return Vector3.new(p.X + d.X * t, (p.Y + q.Y) / 2, p.Z + d.Z * t)
end

-- How a car gets from the end of `lane` onto `nextLane`.
local function computeLink(lane, nextLane)
	local path, nextPath = lane.path, nextLane.path
	local endPoint, endForward = LaneMath.sample(path, path.length)
	local landS = (LaneMath.project(nextPath, endPoint))
	local landPoint, landForward = LaneMath.sample(nextPath, landS)
	local d, e = flat(endForward), flat(landForward)

	-- A turn: the car curves round the corner where the two lane lines meet, starting TurnRadius
	-- studs before it and finishing TurnRadius studs after it. When the corner lies further past
	-- the lane's end than that, the curve starts at the end and is wider.
	if d:Dot(e) < TURN_ANGLE then
		local corner = meetPoint(endPoint, d, landPoint, e)
		if corner then
			local ahead = (corner - endPoint):Dot(d)
			local radius = math.max(Config.Map.TurnRadius, ahead)
			local fromS = path.length + ahead - radius
			local toS = landS + (corner - landPoint):Dot(e) + radius
			if nextPath.loop then
				toS = LaneMath.wrap(nextPath, toS) -- a ring has no end to land past
			end
			if fromS > 0 and fromS <= path.length and (nextPath.loop or (toS > 0 and toS < nextPath.length)) then
				local turn = if d:Cross(e).Y < 0 then 1 else -1
				return { lane = nextLane, fromS = fromS, toS = toS, turn = turn, side = turn, corner = corner }
			end
		end
	end

	-- Straight on (a ramp running into a street), or a merge (an on-ramp beside the highway): the
	-- hand-over starts where the lane begins to run alongside the next one, at most MergeLength
	-- before its end, and the car eases sideways into its new lane from there.
	local fromS = path.length
	-- Only a sideways offset makes a merge: a landing point further along the next lane (its start
	-- a little ahead of this lane's end) is still straight on.
	local across = Vector3.new(landPoint.X - endPoint.X, 0, landPoint.Z - endPoint.Z)
	local sideways = across:Dot(d:Cross(Vector3.yAxis))
	local side = 0
	if math.abs(sideways) > 3 then
		side = if sideways > 0 then 1 else -1
		local limit = math.max(0, path.length - Config.Map.MergeLength)
		local s = path.length
		while s - MERGE_STEP >= limit do
			local _, forward = LaneMath.sample(path, s - MERGE_STEP)
			if flat(forward):Dot(e) < PARALLEL then
				break
			end
			s -= MERGE_STEP
		end
		fromS = math.min(s, fromS)
	end
	local toS = (LaneMath.project(nextPath, (LaneMath.sample(path, fromS))))
	return { lane = nextLane, fromS = fromS, toS = toS, turn = 0, side = side, corner = nil }
end

-- Where a lane of a street with more than one lane each way (Maps.CityRing) may go, given a link
-- to some lane of `other`: like a real junction, only the leftmost lane turns left (into the other
-- road's leftmost lane), only the rightmost turns right (into its rightmost lane), and every lane
-- goes straight on into the lane lined up with it. nil = not from this lane.
local function laneRule(road, lane, other, probe)
	if probe.turn == 1 or probe.turn == -1 then
		if lane.index ~= (if probe.turn == 1 then #road.lanes else 1) then
			return nil
		end
		local link = computeLink(lane, other.lanes[if probe.turn == 1 then #other.lanes else 1])
		-- (If that lane's corner doesn't fit, computeLink falls back to a sideways jump: none of that.)
		return if link.turn == probe.turn then link else nil
	end
	-- Straight on: the lane with the same number (or the last one), and only if it lines up (a
	-- sideways jump across the junction would slide the car over the kerb line).
	local link = computeLink(lane, other.lanes[math.min(lane.index, #other.lanes)])
	if link.turn == 0 and link.side ~= 0 then
		return nil
	end
	return link
end

-- A street with no Next carries on or turns onto any other street or ramp whose lane passes or
-- starts at its end (an on-ramp starting in the junction): never the street it came down (its
-- other half), never onto the highway, and never onto the last stretch of a lane (so not up an exit).
-- Where either road has more than one lane each way, laneRule picks the lanes. A lane those rules
-- leave with nowhere to go keeps every real way on (never a sideways jump across the junction); one
-- with none at all (the outside lane at a grid corner, whose only way on is a left turn it can't
-- make) is a dead end that resolveLinks turns into a lane cars move out of (road.exitLane).
local function streetLinks(road, lane)
	local links, all = {}, {}
	local endPoint, endForward = LaneMath.sample(lane.path, lane.path.length)
	local d = flat(endForward)
	for _, other in roads do
		if other ~= road and other.kind ~= "highway" then
			local ruled = false
			for _, nextLane in other.lanes do
				local s, distance = LaneMath.project(nextLane.path, endPoint)
				if distance < Config.Map.LaneWidth * 1.2 and s <= nextLane.path.length - 20 then
					local _, forward = LaneMath.sample(nextLane.path, s)
					if d:Dot(flat(forward)) > -0.9 then
						local link = computeLink(lane, nextLane)
						table.insert(all, link)
						if #road.lanes == 1 and #other.lanes == 1 then
							table.insert(links, link)
						elseif not ruled then
							-- (Once per road: laneRule chooses its lane, whichever lane found it.)
							ruled = true
							local chosen = laneRule(road, lane, other, link)
							if chosen then
								table.insert(links, chosen)
							end
						end
					end
				end
			end
		end
	end
	if #links > 0 or #road.lanes == 1 then
		return if #links > 0 then links else all
	end
	local real = {}
	for _, link in all do
		if link.turn ~= 0 or link.side == 0 then
			table.insert(real, link)
		end
	end
	return real
end

-- No left turns across oncoming traffic: where another road's lane ends facing this one at the same
-- junction, this lane loses its left turns (unless turning left is its only way on). A car turning
-- left would cut through that traffic, and nothing in the lane simulation makes it give way.
local function dropConflictingLefts()
	local ends = {}
	for _, road in roads do
		if road.loop then
			continue -- a ring has no end, so nothing arrives at a junction from it
		end
		for _, lane in road.lanes do
			local point, forward = LaneMath.sample(lane.path, lane.path.length)
			table.insert(ends, { lane = lane, point = point, forward = flat(forward) })
		end
	end
	local reach = Config.Map.LaneWidth * 2.5
	for _, a in ends do
		local lefts = 0
		for _, link in a.lane.links do
			if link.turn == -1 then
				lefts += 1
			end
		end
		if lefts > 0 and lefts < #a.lane.links then
			for _, b in ends do
				local gap = Vector3.new(b.point.X - a.point.X, 0, b.point.Z - a.point.Z)
				local facing = a.forward:Dot(b.forward) < -0.9 and gap:Dot(a.forward) > -Config.Map.LaneWidth * 0.5
				if b.lane.road ~= a.lane.road and facing and gap.Magnitude < reach and math.abs(b.point.Y - a.point.Y) < 6 then
					local kept = {}
					for _, link in a.lane.links do
						if link.turn ~= -1 then
							table.insert(kept, link)
						end
					end
					a.lane.links = kept
					break
				end
			end
		end
	end
end

local function resolveLinks()
	for _, road in roads do
		if road.loop then
			-- A ring leads nowhere: NPCs wrap at the seam instead of handing over. linkFrom is the
			-- "no spawns past here" mark, and a ring has no such stretch.
			if road.nextName then
				warn(string.format("[RoadRage] %s: a Loop road has no end, Next is ignored", road.name))
			end
			for _, lane in road.lanes do
				lane.links = {}
				lane.linkFrom = math.huge
			end
			continue
		end
		local target = if road.nextName then roadsByName[road.nextName] else nil
		if road.nextName and not target then
			warn(string.format("[RoadRage] %s: Next = \"%s\" isn't a road", road.name, road.nextName))
		end
		for _, lane in road.lanes do
			if target then
				local index = if road.nextLane == "right" then #target.lanes elseif road.nextLane == "left" then 1 else math.min(lane.index, #target.lanes)
				lane.links = { computeLink(lane, target.lanes[index]) }
				-- A street of more than one lane each way that runs into a one-lane on-ramp (Maps.CityRing)
				-- does so from the lane lined up with it; the others turn there like any street end.
				local link = lane.links[1]
				if road.kind == "street" and #road.lanes > 1 and link.turn == 0 and link.side ~= 0 then
					lane.links = streetLinks(road, lane)
				end
			elseif road.kind == "street" and not road.nextName then
				lane.links = streetLinks(road, lane)
			end
		end
		-- A street of more than one lane each way where some lanes have no way on (Maps.CityRing: the
		-- outside lane at a grid corner, whose only way on is a left turn) gets an exit lane like a
		-- multi-lane ramp: TrafficService moves cars over to it and holds any that can't at the end of
		-- their lane (deadEndLane) instead of letting them vanish in the junction. The nearest lane
		-- that does lead on.
		if road.kind == "street" and #road.lanes > 1 then
			local dead = {}
			for _, lane in road.lanes do
				if #lane.links == 0 then
					table.insert(dead, lane.index)
				end
			end
			if #dead > 0 and #dead < #road.lanes then
				local best, bestGap = nil, math.huge
				for _, lane in road.lanes do
					if #lane.links > 0 then
						local gap = math.abs(lane.index - dead[1])
						if gap < bestGap then
							best, bestGap = lane.index, gap
						end
					end
				end
				road.exitLane = best
			end
		end
		-- A multi-lane ramp has one lane that hands over at its end: the lane closest to what it
		-- joins (Uptown's four-lane links: the lane lined up with the one-lane street they run into,
		-- or the lane on the loop's shoulder that merges into it). The others would "merge" across
		-- the lanes beside them, or onto a street that hasn't started yet, so a car would jump to its
		-- start and slide sideways across kerbs and lights. They lead nowhere instead, and
		-- road.exitLane tells TrafficService to move cars over to that lane before the end.
		if target and road.kind == "ramp" and #road.lanes > 1 then
			local aligned, best = nil, math.huge
			for _, lane in road.lanes do
				local link = lane.links[1]
				-- (By where each lane ends, whatever kind its link is: if they all turn, the lane
				-- that ends nearest the target lane still turns into it, and the rest don't.)
				if link then
					local _, distance = LaneMath.project(link.lane.path, (LaneMath.sample(lane.path, lane.path.length)))
					if distance < best then
						aligned, best = lane.index, distance
					end
				end
			end
			if aligned then
				road.exitLane = aligned
				for _, lane in road.lanes do
					if lane.index ~= aligned then
						lane.links = {}
					end
				end
			end
		end
	end
	dropConflictingLefts()
	for _, road in roads do
		if road.loop then
			continue -- keep linkFrom = math.huge (set above)
		end
		for _, lane in road.lanes do
			lane.linkFrom = lane.path.length
			for _, link in lane.links do
				lane.linkFrom = math.min(lane.linkFrom, link.fromS)
				-- Wait at the lights' stop line, not in the middle of the junction.
				link.waitS = link.fromS
				for _, signal in road.signals do
					if signal.s < link.waitS and signal.s >= link.fromS - SIGNAL_REACH then
						link.waitS = signal.s
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------------------------

-- Reads Workspace.RoadRage.Roads. Safe to call more than once (only the first call loads).
function RoadNetwork.load()
	if loaded then
		return
	end
	loaded = true
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local folder = root and root:FindFirstChild(Config.Map.RoadsFolderName)
	if not folder then
		warn(string.format(
			"[RoadRage] No Workspace.%s.%s folder - traffic is off. See README > Map setup.",
			Config.Map.RootFolderName,
			Config.Map.RoadsFolderName
		))
		return
	end
	for _, roadInst in folder:GetChildren() do
		loadRoad(roadInst)
	end
	mainRoad = roadsByName[Config.Map.MainRoadName]
	if not mainRoad then
		for _, road in roads do
			if road.main then
				mainRoad = road
				break
			end
		end
	end
	mainRoad = mainRoad or roads[1]
	resolveLinks()
end

function RoadNetwork.getRoads()
	return roads
end

function RoadNetwork.getMainRoad()
	return mainRoad
end

function RoadNetwork.getRoad(name: string)
	return roadsByName[name]
end

function RoadNetwork.cframeAt(lane, s: number, lateral: number?, height: number?): CFrame
	return LaneMath.cframeAt(lane.path, s, lateral, height)
end

function RoadNetwork.positionAt(lane, s: number): Vector3
	return (LaneMath.sample(lane.path, s))
end

-- The lane a world position is on (within 0.75 lane widths, height counted), or nil.
-- A spot within half a stud of a lane's end is off the road, except on a loop: there the seam is
-- ordinary road (s comes back in [0, length)), and a car parked on it must keep its track.
function RoadNetwork.project(position: Vector3)
	local best, bestDist = nil, Config.Map.LaneWidth * 0.75
	for _, road in roads do
		for _, lane in road.lanes do
			local s, dist = LaneMath.project(lane.path, position)
			if dist < bestDist and (lane.path.loop or (s > 0.5 and s < lane.path.length - 0.5)) then
				best, bestDist = { road = road, lane = lane, s = s, distance = dist }, dist
			end
		end
	end
	return best
end

-- The nearest lane of any road within `reach` studs (measured like project(), height included), for a
-- car that was in a lane a moment ago (TrafficService's tracks): where two roads split or join (an
-- exit's gore, a fork, a ramp's end) the asphalt between their lanes is more than 0.75 lane widths
-- from every lane centre, and a car driving through it must not drop out of traffic. Ends count, so
-- the gap past one road's end and before the next one's start is covered too; s stays half a stud
-- inside an open lane, as project() keeps it.
function RoadNetwork.nearest(position: Vector3, reach: number)
	local best, bestDist = nil, reach
	for _, road in roads do
		for _, lane in road.lanes do
			local s, dist = LaneMath.project(lane.path, position)
			if dist < bestDist then
				if not lane.path.loop then
					s = math.clamp(s, math.min(0.5, lane.path.length / 2), math.max(lane.path.length - 0.5, lane.path.length / 2))
				end
				best, bestDist = { road = road, lane = lane, s = s, distance = dist }, dist
			end
		end
	end
	return best
end

-- What kind of stretch distance s of a road is on ("bridge", "tunnel", ...), or nil.
-- On a loop any s is taken round the ring first (callers pass s + an offset).
function RoadNetwork.featureAt(road, s: number): string?
	if not road then
		return nil
	end
	if road.loop then
		s = LaneMath.wrap(road, s)
	end
	for _, feature in road.features do
		if s >= feature.from and s <= feature.to then
			return feature.kind
		end
	end
	return nil
end

return RoadNetwork
