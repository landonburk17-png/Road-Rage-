--[[ CityFlow: ties the cities' traffic to the loop's (helpers for TrafficService).

	Landon (2026-12-05): the cities should feel connected to the loop, with a jam on the way in and
	inside them, and NPCs must stop vanishing at certain spots. Three things here do that:

	1. Exits NPCs take (diverges). The loop's lanes have no links (a loop has no end), so before this
	   no NPC ever left the loop: exits only had cars that popped up past their shoulder. build() finds
	   every open exit whose first stretch runs beside a jam lane (the ramp lane shares the jam's
	   asphalt there) and records where a car in that jam lane can ease over onto it. TrafficService
	   rolls Config.City.ExitChance for each NPC coming up to one (pickExit) and hands it over like a
	   merge. A gated exit (road.gateS, Config.City.ExitsGated) never gets one: its gate is shut.

	2. City traffic round drivers (cityWindows). A district used to fill every one of its roads at once
	   while anyone was near it, so its budget was spread over every street and all four long Uptown
	   ramps, and the ramps you could see held two cars a lane. Now a ramp or street gets traffic on the
	   stretch within City.StreetRadius of a driver (City.TrafficRadius on a ramp; the chord of that
	   circle), so the whole budget is where someone can see it.

	4. Wall release (nearEnd). The traffic wall boxes players on city lanes too (Config.Wall.MainRoadOnly
	   off); its cars let go Config.Wall.CityEndRelease before a lane's end, so lights and turns come first.

	3. Traffic at the junctions (junctionWindows). An NPC merging off an on-ramp, or heading for an exit,
	   is on the loop where no loop driver may be, and the loop's bubble despawned it there in plain
	   view of a driver in the city. Now a junction within City.TrafficRadius of a driver keeps the loop
	   traffic round it: behind and ahead of a merge, and the approach to an exit.

	Kept out of TrafficService on purpose: that file is close to Luau's limit of 200 locals. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))

local CITY = Config.City
local LANE_WIDTH = Config.Map.LaneWidth

-- How far along an exit lane its diverge point is looked for (studs from its start), and how close
-- (centre to centre) the ramp lane must be to a jam lane there to count as sharing its asphalt.
local DIVERGE_PROBE = 24
local DIVERGE_REACH = LANE_WIDTH * 1.6
-- How far ahead of an NPC an exit can be when it decides to take it (studs), and how close (it must
-- have time to signal first).
local PLAN_FROM, PLAN_TO = 40, 260

local CityFlow = {}

local diverges = {} -- { { jamRoad, jamLane, fromS, rampLane, toS, side, point } }
local divergesByLane = {} -- [jamLane] = { diverge }
local junctions = {} -- [highway road] = { { s, point, merge: boolean } }
local roadBoxes = {} -- [road] = { minX, maxX, minZ, maxZ } grown by City.TrafficRadius

local function addJunction(road, s: number, point: Vector3, merge: boolean)
	junctions[road] = junctions[road] or {}
	table.insert(junctions[road], { s = s, point = point, merge = merge })
end

-- Works everything out from the loaded roads. isJam(road) -> true for a jam road (the loop).
function CityFlow.build(roads, isJam: (any) -> boolean)
	diverges, divergesByLane, junctions, roadBoxes = {}, {}, {}, {}
	local radius = CITY.TrafficRadius
	for _, road in roads do
		if road.kind == "highway" then
			continue
		end
		local box = { math.huge, -math.huge, math.huge, -math.huge }
		for _, lane in road.lanes do
			for _, point in lane.path.points do
				box[1] = math.min(box[1], point.X - radius)
				box[2] = math.max(box[2], point.X + radius)
				box[3] = math.min(box[3], point.Z - radius)
				box[4] = math.max(box[4], point.Z + radius)
			end
			-- An on-ramp's merge into the loop.
			for _, link in lane.links do
				if isJam(link.lane.road) then
					addJunction(link.lane.road, link.toS, (LaneMath.sample(link.lane.path, link.toS)), true)
				end
			end
		end
		roadBoxes[road] = box

		-- An open exit: its first stretch runs beside a jam lane, the same way.
		if road.kind ~= "ramp" or road.gateS then
			continue
		end
		local best, bestDistance = nil, DIVERGE_REACH
		for _, rampLane in road.lanes do
			local toS = math.min(DIVERGE_PROBE, rampLane.path.length * 0.25)
			local point, forward = LaneMath.sample(rampLane.path, toS)
			for _, jamRoad in roads do
				if isJam(jamRoad) then
					for _, jamLane in jamRoad.lanes do
						local fromS, distance = LaneMath.project(jamLane.path, point)
						if distance < bestDistance then
							local centre, jamForward = LaneMath.sample(jamLane.path, fromS)
							if jamForward:Dot(forward) > 0.8 then
								local right = jamForward:Cross(Vector3.yAxis)
								local side = if right.Magnitude > 1e-3 and (point - centre):Dot(right.Unit) < 0 then -1 else 1
								best = { jamRoad = jamRoad, jamLane = jamLane, fromS = fromS, rampLane = rampLane, toS = toS, side = side, point = point }
								bestDistance = distance
							end
						end
					end
				end
			end
		end
		if best then
			table.insert(diverges, best)
			divergesByLane[best.jamLane] = divergesByLane[best.jamLane] or {}
			table.insert(divergesByLane[best.jamLane], best)
			addJunction(best.jamRoad, best.fromS, best.point, false)
		end
	end
	return #diverges
end

-- Is s within `margin` studs of where the lane ends or hands on (on a road that ends: a loop has
-- no end)? The traffic wall lets its cars go there, so they stop at the lights and turn like
-- everyone else (Config.Wall.CityEndRelease).
function CityFlow.nearEnd(lane, s: number, margin: number): boolean
	if lane.path.loop then
		return false
	end
	return s > math.min(lane.linkFrom, lane.path.length) - margin
end

function CityFlow.getDiverges()
	return diverges
end

function CityFlow.hasExits(lane): boolean
	return divergesByLane[lane] ~= nil
end

-- An NPC at s in a jam lane: the exit coming up that it decides to take (Config.City.ExitChance per
-- exit, rolled once per exit: `rolled` is the last exit it rolled for), or nil. Second result: the
-- exit it rolled for this time (store it as `rolled`).
function CityFlow.pickExit(lane, s: number, rolled, roll: number): (any, any)
	local list = divergesByLane[lane]
	if not list then
		return nil, rolled
	end
	if rolled and LaneMath.delta(lane.path, s, rolled.fromS) < 0 then
		rolled = nil -- passed it: it may roll again next lap (lanes share one distance axis)
	end
	for _, diverge in list do
		local ahead = LaneMath.delta(lane.path, s, diverge.fromS)
		if ahead > PLAN_FROM and ahead < PLAN_TO and diverge ~= rolled then
			if roll < (CITY.ExitChance or 0) then
				return diverge, diverge
			end
			return nil, diverge
		end
	end
	return nil, rolled
end

-- A ramp's or street's windows: the stretch of the road within City.TrafficRadius of each driver
-- (City.StreetRadius on a street: the blocks round you get the whole budget, so they're a jam).
-- tracks: TrafficService's [player] = track; sOf(track) is where a driver on this road is now.
function CityFlow.cityWindows(road, tracks, sOf: (any) -> number): { { number } }
	local windows = {}
	local radius = if road.kind == "street" then CITY.StreetRadius or CITY.TrafficRadius else CITY.TrafficRadius
	local box = roadBoxes[road]
	for _, track in tracks do
		local s, distance
		if track.road == road then
			s, distance = sOf(track), 0
		else
			local position = track.position
			if position and box and position.X > box[1] and position.X < box[2] and position.Z > box[3] and position.Z < box[4] then
				distance = math.huge
				for _, lane in road.lanes do
					local laneS, laneDistance = LaneMath.project(lane.path, position)
					if laneDistance < distance then
						s, distance = laneS, laneDistance
					end
				end
			end
		end
		if s and distance < radius then
			-- The chord of the driver's circle along the road (exact on a straight road; on a bend the
			-- road stays inside the circle a little longer than this, which only costs a few cars).
			local half = math.sqrt(radius * radius - distance * distance)
			table.insert(windows, { math.max(0, s - half), math.min(road.length, s + half) })
		end
	end
	return windows
end

-- A highway's extra windows round its junctions with ramps near a driver (see the header): `ahead`
-- studs of loop on the side the cars come from or go to, and `behind` on the other.
function CityFlow.junctionWindows(road, tracks, ahead: number, behind: number): { { number } }
	local list = junctions[road]
	if not list then
		return {}
	end
	local windows = {}
	local radius = CITY.TrafficRadius
	for _, junction in list do
		for _, track in tracks do
			local position = track.position
			if position and (position - junction.point).Magnitude < radius then
				-- A merge: the cars it joins behind it, and the stretch they drive off into. An exit:
				-- the approach the cars taking it come down, and a little past it.
				local from = if junction.merge then junction.s - behind else junction.s - ahead
				local to = if junction.merge then junction.s + ahead else junction.s + behind
				if road.loop then
					local width = to - from
					from = LaneMath.wrap(road, from)
					to = from + width
				else
					from, to = math.max(0, from), math.min(road.length, to)
				end
				table.insert(windows, { from, to })
				break
			end
		end
	end
	return windows
end

return CityFlow
