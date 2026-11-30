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
	  Main      true on the jam road (commutes, joining, standstills). Config.Map.MainRoadName wins.
	  Features  "bridge:1012-1332;tunnel:4900-5574;city:0-400": what kind of stretch a spot is on.
	  Next      the road NPCs continue onto at this road's end (a ramp into a street, an on-ramp
	            into the highway). A street without Next turns onto whichever street it ends at.
	  NextLane  "right" (merge into the rightmost lane of Next) or "left"; default keeps the lane number.
	  Signals   "383:NS;183:EW": stop lines (distance along this road) and the traffic light group
	            each follows. CityService runs the lights.
	  Gate      distance of a boom gate across this road (an exit into downtown). CityService opens it.

	A helper module, not a service: TrafficService.init() calls load(). Other services and threads
	should use this API instead of reading waypoints themselves.
	  RoadNetwork.getRoads() / getMainRoad() / getRoad(name)
	  RoadNetwork.cframeAt(lane, s, lateral?, height?) / positionAt(lane, s)
	  RoadNetwork.project(position) -> { road, lane, s, distance } | nil
	  RoadNetwork.featureAt(road, s) -> "bridge" | "tunnel" | "overpass" | "underpass" | "raised" | "city" | nil
	A road is { name, kind, main, lanes = { lane }, length, features, signals = { { s, group } },
	gateS? }; a lane is { road, index, name, path (LaneMath.Path), speedLimit, links, linkFrom }.
	lane.links lists where a car at the end of the lane can go next: { lane, fromS, toS, turn, side,
	corner? }. A car hands over from this lane at fromS to link.lane at toS. turn is 1 (right), -1
	(left) or 0 (straight on or merging); side is the way it moves (its blinker: a merge has turn 0
	but side -1 or 1); corner, when set, is the point a turning car curves around. lane.linkFrom is
	the earliest fromS (the lane's length when it leads nowhere): no NPC spawns past it.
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
	local kindText = string.lower(stringAttribute(roadInst, "Kind") or "highway")
	local gate = roadInst:GetAttribute("Gate")
	local road = {
		name = roadInst.Name,
		kind = KINDS[kindText] or "highway",
		main = roadInst:GetAttribute("Main") == true,
		lanes = {},
		length = 0,
		features = parseFeatures(roadInst:GetAttribute("Features")),
		signals = parseSignals(roadInst:GetAttribute("Signals")),
		gateS = if typeof(gate) == "number" and gate == gate then gate else nil,
		nextName = stringAttribute(roadInst, "Next"),
		nextLane = stringAttribute(roadInst, "NextLane"),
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
			path = LaneMath.build(points, stations),
			speedLimit = inst:GetAttribute("SpeedLimit") or roadInst:GetAttribute("SpeedLimit") or Config.Map.DefaultSpeedLimit,
			links = {},
		})
	end
	road.length = road.lanes[1].path.length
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
	-- studs before it and finishing TurnRadius studs after it.
	if d:Dot(e) < TURN_ANGLE then
		local corner = meetPoint(endPoint, d, landPoint, e)
		if corner then
			local radius = Config.Map.TurnRadius
			local fromS = path.length + (corner - endPoint):Dot(d) - radius
			local toS = landS + (corner - landPoint):Dot(e) + radius
			if fromS > 0 and fromS <= path.length and toS > 0 and toS < nextPath.length then
				local turn = if d:Cross(e).Y < 0 then 1 else -1
				return { lane = nextLane, fromS = fromS, toS = toS, turn = turn, side = turn, corner = corner }
			end
		end
	end

	-- Straight on (a ramp running into a street), or a merge (an on-ramp beside the highway): the
	-- hand-over starts where the lane begins to run alongside the next one, at most MergeLength
	-- before its end, and the car eases sideways into its new lane from there.
	local fromS = path.length
	local across = Vector3.new(landPoint.X - endPoint.X, 0, landPoint.Z - endPoint.Z)
	local side = 0
	if across.Magnitude > 3 then
		side = if across:Dot(d:Cross(Vector3.yAxis)) > 0 then 1 else -1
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

-- A street with no Next turns onto any other street whose lane passes its end: never the street it
-- came down (its other half), and never onto the last stretch of a lane.
local function streetLinks(road, lane)
	local links = {}
	local endPoint, endForward = LaneMath.sample(lane.path, lane.path.length)
	local d = flat(endForward)
	for _, other in roads do
		if other ~= road and other.kind == "street" then
			for _, nextLane in other.lanes do
				local s, distance = LaneMath.project(nextLane.path, endPoint)
				if distance < Config.Map.LaneWidth * 1.2 and s <= nextLane.path.length - 20 then
					local _, forward = LaneMath.sample(nextLane.path, s)
					if d:Dot(flat(forward)) > -0.9 then
						table.insert(links, computeLink(lane, nextLane))
					end
				end
			end
		end
	end
	return links
end

local function resolveLinks()
	for _, road in roads do
		local target = if road.nextName then roadsByName[road.nextName] else nil
		if road.nextName and not target then
			warn(string.format("[RoadRage] %s: Next = \"%s\" isn't a road", road.name, road.nextName))
		end
		for _, lane in road.lanes do
			if target then
				local index = if road.nextLane == "right" then #target.lanes elseif road.nextLane == "left" then 1 else math.min(lane.index, #target.lanes)
				lane.links = { computeLink(lane, target.lanes[index]) }
			elseif road.kind == "street" and not road.nextName then
				lane.links = streetLinks(road, lane)
			end
			lane.linkFrom = lane.path.length
			for _, link in lane.links do
				lane.linkFrom = math.min(lane.linkFrom, link.fromS)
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
function RoadNetwork.project(position: Vector3)
	local best, bestDist = nil, Config.Map.LaneWidth * 0.75
	for _, road in roads do
		for _, lane in road.lanes do
			local s, dist = LaneMath.project(lane.path, position)
			if dist < bestDist and s > 0.5 and s < lane.path.length - 0.5 then
				best, bestDist = { road = road, lane = lane, s = s, distance = dist }, dist
			end
		end
	end
	return best
end

-- What kind of stretch distance s of a road is on ("bridge", "tunnel", ...), or nil.
function RoadNetwork.featureAt(road, s: number): string?
	if not road then
		return nil
	end
	for _, feature in road.features do
		if s >= feature.from and s <= feature.to then
			return feature.kind
		end
	end
	return nil
end

return RoadNetwork
