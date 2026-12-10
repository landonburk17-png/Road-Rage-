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
	   stretch within City.StreetRadius of a driver (City.RampRadius on a ramp; the chord of that
	   circle), so the whole budget is where someone can see it.

	4. Cars in view (keep). A city car out of every window stays while a driver is within
	   City.KeepRadius, on spare budget only (takeKept gives it back), so nothing vanishes at a spot.

	5. Wall release (nearEnd). The traffic wall boxes players on city lanes too (Config.Wall.MainRoadOnly
	   off); its cars let go Config.Wall.CityEndRelease before a lane's end, so lights and turns come first.

	3. Traffic at the junctions (junctionWindows). An NPC merging off an on-ramp, or heading for an exit,
	   is on the loop where no loop driver may be, and the loop's bubble despawned it there in plain
	   view of a driver in the city. Now a junction within City.TrafficRadius of a driver keeps the loop
	   traffic round it: behind and ahead of a merge, and the approach to an exit.

	6. One flowing jam at the joins (Landon 2026-12-10: the cities' traffic should feel connected to the
	   loop). Measured in Studio: a driver beside a join saw the loop next to it churn, about 28 cars
	   popping up ~100 studs away and 14 vanishing ~160 studs away every 20 s, because a junction's
	   stretch of loop isn't that driver's own window: it refilled in plain view and dropped cars as soon
	   as they drove out of it. Now a loop car out of every window stays while a driver is within
	   City.LoopKeepRadius (keep, spare jam budget only), no loop or ramp car appears within
	   City.HiddenSpawnRadius of a driver unless it's in that driver's own jam window (inSight), and a
	   junction's stretch starts City.JunctionUpstream before a merge and refills from that upstream end
	   (TrafficService pickSpawn), so its cars drive in from out of sight and drive off out of sight.

	7. Wide streets drive like the loop (Maps.CityRing, Config.City.WideStreetJam; Landon 2026-12-10:
	   driving the city was "WAY different" from the loop, "I need it to be just like being stuck in the
	   main loop"). On a street with more than one lane each way the window round a driver is the loop's:
	   Jam.AheadWindow along their street and on across the crossings it runs straight into, Jam.BehindWindow
	   behind, the same stretch of the oncoming twin, and only City.WideStreetRadius round them for the
	   cross streets (wide()/cityWindows). TrafficService does the rest: the wall holds them right up to
	   the stop line and its cars obey the lights, the loop's spacing, and most cars go straight on. A
	   driver waiting in a queue or at a light isn't counted as parked, so their side columns stay
	   (waiting()).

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
local roadBoxes = {} -- [road] = { minX, maxX, minZ, maxZ } grown by the widest window radius
local straightNext = {} -- [ramp or street] = the street it runs straight on into at its end (header point 7)
local twins = {} -- [street] = the street over the centre line (same blocks, the other way)
local OPPOSITE = { N = "S", S = "N", E = "W", W = "E" }

local function addJunction(road, s: number, point: Vector3, merge: boolean)
	junctions[road] = junctions[road] or {}
	table.insert(junctions[road], { s = s, point = point, merge = merge })
end

-- Works everything out from the loaded roads. isJam(road) -> true for a jam road (the loop).
-- A street with more than one lane each way that drives like the loop (header point 7).
function CityFlow.wide(road): boolean
	return CITY.WideStreetJam == true and road.kind == "street" and #road.lanes > 1
end

function CityFlow.build(roads, isJam: (any) -> boolean)
	diverges, divergesByLane, junctions, roadBoxes = {}, {}, {}, {}
	straightNext, twins = {}, {}
	local byName = {}
	for _, road in roads do
		byName[road.name] = road
	end
	for _, road in roads do
		if road.kind == "highway" then
			continue
		end
		for _, lane in road.lanes do
			for _, link in lane.links do
				if link.turn == 0 and link.lane.road.kind == "street" then
					straightNext[road] = link.lane.road
				end
			end
		end
		local base, dir = string.match(road.name, "^(.+)_([NSEW])$")
		if road.kind == "street" and base then
			twins[road] = byName[base .. "_" .. OPPOSITE[dir]]
		end
	end
	-- (As wide as any window reaches, or a driver beside a ramp but outside its box gets none.)
	local radius = math.max(CITY.TrafficRadius, CITY.StreetRadius or 0, CITY.RampRadius or 0)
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

-- Does a traffic wall car let go of its box here? Near a city lane's end (Config.Wall.CityEndRelease),
-- or once it has picked its way on, it obeys the lights and turns like everyone else. On a wide
-- street (header point 7) it holds right up to the stop line instead (TrafficService has it stop for
-- the lights while it's in the wall) and only lets go as it starts its turn or its crossing; a lane
-- that leads nowhere (road.exitLane) never holds one, because its cars must be free to move over.
function CityFlow.wallLetsGo(car): boolean
	local link = car.link
	if CityFlow.wide(car.lane.road) then
		return #car.lane.links == 0 or (link ~= nil and car.s >= link.fromS - 2)
	end
	return link ~= nil or CityFlow.nearEnd(car.lane, car.s, Config.Wall.CityEndRelease)
end

-- Is a driver stopped on a wide street (header point 7) only because the traffic is: at the stop
-- line, or with a car right in front of them? Then the traffic wall doesn't count them as parked, so
-- its side columns stay beside them through a red light as they do through the loop's stops (a parked
-- box keeps only its own lane walled, Config.Wall.IdleSeconds).
function CityFlow.waiting(track, s: number, cars): boolean
	local lane = track.lane
	if not lane or not CityFlow.wide(lane.road) then
		return false
	end
	if s > math.min(lane.linkFrom, lane.path.length) - 40 then
		return true
	end
	for _, car in cars do
		if car.lane == lane and not car.dead then
			local ahead = car.s - s
			if ahead > 0 and ahead < 40 then
				return true
			end
		end
	end
	return false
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
	local wide = CityFlow.wide(road)
	local radius = if wide
		then CITY.WideStreetRadius or CITY.StreetRadius
		elseif road.kind == "street" then CITY.StreetRadius or CITY.TrafficRadius
		else CITY.RampRadius or CITY.TrafficRadius
	if wide then
		-- The loop's window along each driver's way (header point 7): this road, if it is (or is the
		-- twin of) a stretch of the street a driver is on or runs straight into within AheadWindow.
		local ahead, behind = Config.Jam.AheadWindow, Config.Jam.BehindWindow
		local function add(r, from: number, to: number)
			if r == road then
				table.insert(windows, { math.max(0, from), math.min(road.length, to) })
			elseif twins[r] == road then
				table.insert(windows, { math.max(0, road.length - to), math.min(road.length, road.length - from) })
			end
		end
		for _, track in tracks do
			local on = track.road
			if on and on.kind ~= "highway" and (CityFlow.wide(on) or straightNext[on]) then
				local s = sOf(track)
				add(on, s - behind, s + ahead)
				local reach, nextRoad, steps = ahead - (on.length - s), straightNext[on], 0
				while nextRoad and reach > 0 and steps < 4 do
					add(nextRoad, 0, reach)
					reach -= nextRoad.length
					nextRoad, steps = straightNext[nextRoad], steps + 1
				end
			end
		end
	end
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

-- Cars kept this manage pass only because a driver can see them (keep), per budget (district).
local kept = {} -- [group] = { { car = car, distance = nearest driver } }
local keptSorted = {} -- [group] = true once sorted, farthest last

-- Is this car, out of every window, where a driver would see it go? A city car (ramp or street)
-- within City.KeepRadius of any driver stays: the windows are measured along each road, and a ramp
-- leading away from a driver in the jam ran out of window ~500 studs up, so every car going up it
-- vanished at the same spot (Landon 2026-12-07). A loop car stays within City.LoopKeepRadius (the loop
-- beside a join churned in view, header point 6). It goes once it's that far from all of them. Kept
-- cars only use spare budget: a district (or the jam, group "highway") at its cap takes them back,
-- farthest first (takeKept), for the stretches round drivers and for cars turning off the loop. Call
-- clearKept() before each pass.
function CityFlow.keep(car, tracks): boolean
	local road = car.lane.road
	-- (A highway only where it meets a city: a map without one, or a road without junctions, keeps
	-- Traffic.DespawnMargin as it always had.)
	local radius = if road.kind == "highway" then (if junctions[road] then CITY.LoopKeepRadius or 0 else 0) else CITY.KeepRadius or 0
	if radius <= 0 then
		return false
	end
	local position = car.root.Position
	local nearest = math.huge
	for _, track in tracks do
		if track.position then
			nearest = math.min(nearest, (track.position - position).Magnitude)
		end
	end
	if nearest >= radius then
		return false
	end
	local list = kept[car.group]
	if not list then
		list = {}
		kept[car.group] = list
	end
	table.insert(list, { car = car, distance = nearest })
	keptSorted[car.group] = nil
	return true
end

function CityFlow.clearKept()
	table.clear(kept)
	table.clear(keptSorted)
end

function CityFlow.hasKept(group: string): boolean
	local list = kept[group]
	return list ~= nil and #list > 0
end

-- The kept car of this budget farthest from every driver, taken off the list (nil if none). Never a
-- car that has since become a wall car, been pinned, crashed, changed budget, or is mid-way through a
-- lane change or onto its next road; never one nearer a driver than `minDistance` (straight line, as
-- of the last manage pass) when that's given. group nil = the farthest of every budget's (the
-- server's total is full: TrafficService/JamBudget); allow(car), when given, must agree too (a car it
-- turns down stays on the list). farthestKept finds that car's place in one budget's list.
local function farthestKept(group: string, minDistance: number?, allow: ((any) -> boolean)?): number?
	local list = kept[group]
	if not list then
		return nil
	end
	if not keptSorted[group] then
		table.sort(list, function(a, b)
			return a.distance < b.distance
		end)
		keptSorted[group] = true
	end
	local i = #list
	while i > 0 do
		local entry = list[i]
		if minDistance and entry.distance < minDistance then
			return nil -- (sorted: every car left is nearer still)
		end
		local car = entry.car
		if car.dead or car.flung or car.escort or car.pinned or car.toLane or car.link or car.group ~= group then
			table.remove(list, i) -- (no longer a kept car at all)
		elseif allow == nil or allow(car) then
			return i
		end
		i -= 1
	end
	return nil
end

function CityFlow.takeKept(group: string?, minDistance: number?, allow: ((any) -> boolean)?)
	local bestGroup, bestIndex, bestDistance = nil, nil, -math.huge
	for name in kept do
		if group == nil or name == group then
			local i = farthestKept(name, minDistance, allow)
			if i and kept[name][i].distance > bestDistance then
				bestGroup, bestIndex, bestDistance = name, i, kept[name][i].distance
			end
		end
	end
	if not bestGroup then
		return nil
	end
	return table.remove(kept[bestGroup], bestIndex).car
end

-- Would a car appearing at s on this lane pop up in front of a driver (header point 6)? True when a
-- driver is within City.HiddenSpawnRadius of the spot, except inside the jam round drivers on this same
-- highway (`behind` / `ahead` studs round each, sOf(track) = where they are now): the jam round a
-- driver refills as it always has (Jam.MinSpawnGapToPlayer along the lane), and so does the stretch
-- between two drivers bunched on it. A driver on the same highway who is near in a straight line but
-- far along the road (the far side of a bend, a crossover) still counts. Streets never count: their
-- blocks hide them, and the stretch round a driver there is the whole of their window. A highway only
-- counts where it meets a city (its junctions), so other maps spawn as they always did. `strict` is a
-- junction's own stretch: it never adds a car inside the jam round a driver at all (that driver's own
-- window fills it), because a junction stretch reaching into it used to put cars right beside the
-- driver (Studio 2026-12-10: a driver 220 studs before an exit saw ~68 cars appear in 30 s).
function CityFlow.inSight(lane, s: number, tracks, sOf: (any) -> number, behind: number, ahead: number, strict: boolean?): boolean
	local radius = CITY.HiddenSpawnRadius or 0
	local road = lane.road
	local highway = road.kind == "highway"
	if radius <= 0 or road.kind == "street" or (highway and not junctions[road]) then
		return false
	end
	-- Is s in the jam round any driver on this highway?
	local inJam = false
	if highway then
		for _, track in tracks do
			if track.road == road then
				local d = LaneMath.delta(lane.path, sOf(track), s)
				if d >= -behind and d <= ahead then
					inJam = true
					break
				end
			end
		end
		if inJam and strict then
			return true
		end
	end
	local position = (LaneMath.sample(lane.path, s))
	for _, track in tracks do
		local driver = track.position
		if driver and (driver - position).Magnitude < radius then
			if not (inJam and track.road == road and math.abs(LaneMath.delta(lane.path, sOf(track), s)) <= math.max(radius, ahead)) then
				return true
			end
		end
	end
	return false
end

-- A highway's extra windows round its junctions with ramps near a driver (see the header): `ahead`
-- studs of loop on the side the cars come from or go to, and `behind` on the other. A merge reaches
-- at least City.JunctionUpstream back up the loop, so its cars drive in from out of sight.
function CityFlow.junctionWindows(road, tracks, ahead: number, behind: number): { { number } }
	local list = junctions[road]
	if not list then
		return {}
	end
	local windows = {}
	-- (As far out as ramp cars are kept: a driver who can see them can see where they merge, and a
	-- car merging there with no loop window round it would vanish on the spot.)
	local radius = math.max(CITY.TrafficRadius, CITY.RampRadius or 0, CITY.KeepRadius or 0)
	for _, junction in list do
		for _, track in tracks do
			local position = track.position
			if position and (position - junction.point).Magnitude < radius then
				-- A merge: the cars it joins behind it, and the stretch they drive off into. An exit:
				-- the approach the cars taking it come down, and a little past it.
				local from = if junction.merge then junction.s - math.max(behind, CITY.JunctionUpstream or 0) else junction.s - ahead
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
