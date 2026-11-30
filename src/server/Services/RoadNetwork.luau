--[[
	RoadNetwork: loads the roads and answers "where is the road?" questions.

	Map format (unchanged, see README > Map setup): Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN,
	each lane a folder of waypoint parts named 1, 2, 3 ... on the road surface. Lane1 = leftmost.
	Roads can twist, climb, cross over themselves and run through tunnels.

	One distance axis per road: when every lane of a road has the same number of waypoints (the
	demo builder always does this), each lane's distance s is measured along the road's centreline
	instead of the lane's own length. On a curve the inner lane is shorter than the outer one, so
	without this, "s = 1200" would be a few car lengths apart in neighbouring lanes. With it, s means
	the same spot across the road, so gaps, lane changes and "who is beside me" stay right.

	Optional road attribute Features = "bridge:1012-1332;tunnel:4900-5574" (written by the demo
	builder) lets featureAt() say what kind of stretch a spot is on.

	A helper module, not a service: TrafficService.init() calls load(). Other services and threads
	should use this API instead of reading waypoints themselves.
	  RoadNetwork.getRoads() / getMainRoad() / getRoad(name)
	  RoadNetwork.cframeAt(lane, s, lateral?, height?) / positionAt(lane, s)
	  RoadNetwork.project(position) -> { road, lane, s, distance } | nil
	  RoadNetwork.featureAt(road, s) -> "bridge" | "tunnel" | "overpass" | "underpass" | "raised" | nil
	A road is { name, lanes = { lane }, length, features }; a lane is
	{ road, index, name, path (LaneMath.Path), speedLimit }.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))

local RoadNetwork = {}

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
	if not stations and #laneSets > 1 then
		-- Matchmaking, joins, courtesy and convoys compare s across lanes, which needs the shared axis.
		warn(string.format(
			"[RoadRage] %s: its lanes don't line up (give every lane the same number of waypoints, side by side), so each lane measures its own distance and joins, matches and courtesy can land cars off level on curves. See README > Map setup.",
			roadInst.Name
		))
	end
	local road = { name = roadInst.Name, lanes = {}, length = 0, features = parseFeatures(roadInst:GetAttribute("Features")) }
	for i, points in laneSets do
		local inst = laneInsts[i]
		table.insert(road.lanes, {
			road = road,
			index = i,
			name = inst.Name,
			path = LaneMath.build(points, stations),
			speedLimit = inst:GetAttribute("SpeedLimit") or roadInst:GetAttribute("SpeedLimit") or Config.Map.DefaultSpeedLimit,
		})
	end
	road.length = road.lanes[1].path.length
	table.insert(roads, road)
	roadsByName[road.name] = road
end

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
	mainRoad = roadsByName[Config.Map.MainRoadName] or roads[1]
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
