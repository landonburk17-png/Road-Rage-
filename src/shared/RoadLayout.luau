--!strict
--[[
	RoadLayout: the shape of the demo map (content, like the catalogs).

	A map is a list of roads. Each road is a highway, a ramp (exit or on-ramp) or a two-way city
	street, drawn either as pieces (straights and curves, like a turtle) or as corner points that
	get rounded into curves. Maps.City is the default: one long jammed highway that wraps around a
	small downtown on all four sides (so the jam always looks onto it), climbs back over its own
	start, crosses a river bridge, and then, instead of ending, swings back south through a tunnel,
	east over a second bridge and down onto its own start. It is a closed loop (`loop = true`, a
	figure of eight about 7,320 studs round): the jam has no end, and s starts again at the seam in
	the middle of the first straight. Maps.CityDeadEnd is the same map with the old ending (north
	through a tunnel to a dead end, about 6,350 studs), kept as the way back if the loop misbehaves.
	Two exits lead into the downtown grid (traffic lights, sidewalks, buildings) and two on-ramps
	lead back out. Every street is split at each crossing (one road per block side), so NPCs can turn
	at every intersection. Maps.City also has Uptown, a second, bigger grid (3x3 blocks) in the field
	north of the westbound straight, tied to the loop by four ramps: the Uptown Fork at the tunnel
	corner, an exit off the left side of the west straight, and an on-ramp onto each of those two
	stretches (the north one merges into the LEFT lane). Its roads carry `district = "Uptown"` (a road
	or block without one is downtown), so the builder, CityService, traffic and scenery keep the two
	cities apart. CityDeadEnd's road runs through Uptown's site, so it has none. Maps.Winding and Maps.Straight are the older single-highway maps (their
	pieces are in Layouts).

	Maps.CityFreeway is the same loop with the cities built like the loop itself (Landon 2026-12-10:
	"it just feel like a different part of the 4 lane highway loop ... like being stuck in LA traffic"):
	downtown has no streets or ramps, its towers fill the square the loop wraps round, so the loop is
	the downtown freeway; and Uptown is the Uptown Loop, a second four-lane ring (a highway, so it is
	a jam road with the jam's traffic, wall and matching) among its towers, reached by two one-lane
	connectors off the loop and left by one back onto it. Its city blocks have scenery streets between
	them (`sceneryGrids`: asphalt, sidewalks, local cars and walkers on each device, never a
	RoadNetwork road).

	DemoMapBuilder turns a map into asphalt, barriers, bridges, tunnels and lane waypoints.
	Traffic never reads this file: it only reads the lane waypoints the builder writes, so a
	hand-built map works the same way.

	A piece is a straight or a curve. Each piece eases the road to its `height` (studs above
	Config.Demo.Origin) over its length, so ramps are smooth. `feature` tells the builder what to
	put around that stretch:
	  "bridge"    deck on towers and cables over a river
	  "tunnel"    walls, a lit roof and a hill on top
	  "overpass"  raised deck on pillars (where the road crosses over itself)
	  "underpass" ground-level road that something passes over (marks it for RoadNetwork.featureAt)

	Angles are degrees: positive turns right, negative turns left.
	Keep grades gentle (the host's arcade cars climb about 10% comfortably) and keep 25+ studs
	between stacked roads so trucks fit underneath. Check a new layout in Studio: the builder
	prints its length and warns about stretches that come too close to each other.
]]

export type Piece = {
	kind: "straight" | "curve",
	length: number?, -- straight only
	angle: number?, -- curve only, degrees, + = right
	radius: number?, -- curve only, studs (to the road centre)
	height: number?, -- target height at the end of the piece (nil = keep the current height)
	feature: string?,
}

export type Sample = {
	position: Vector3, -- road centre, on the surface
	forward: Vector3, -- unit, includes the slope
	right: Vector3, -- unit, horizontal (the road is never banked)
	s: number, -- distance along the centreline
	height: number, -- above the origin
	feature: string?,
}

local RoadLayout = {}

-- The original straight 4-lane highway.
local Straight: { Piece } = {
	{ kind = "straight", length = 3000 },
}

-- About 5,900 studs: S-bends, a river bridge, a loop that climbs over its own approach
-- (an overpass and an underpass in one), and a curving tunnel through a hill.
local Winding: { Piece } = {
	{ kind = "straight", length = 260 }, -- on-ramp and START line
	{ kind = "curve", angle = 50, radius = 260 },
	{ kind = "straight", length = 120 },
	{ kind = "curve", angle = -80, radius = 240 }, -- S-bend
	{ kind = "straight", length = 380, height = 28 }, -- climb to the bridge
	{ kind = "straight", length = 320, height = 28, feature = "bridge" },
	{ kind = "straight", length = 380, height = 0 },
	{ kind = "curve", angle = 120, radius = 260 },
	{ kind = "straight", length = 440, feature = "underpass" }, -- the loop's exit crosses over this
	{ kind = "curve", angle = 270, radius = 190, height = 28 }, -- the loop, climbing
	{ kind = "straight", length = 420, height = 28, feature = "overpass" },
	{ kind = "straight", length = 380, height = 0 },
	{ kind = "curve", angle = -100, radius = 300, feature = "tunnel" },
	{ kind = "straight", length = 150, feature = "tunnel" },
	{ kind = "curve", angle = 60, radius = 260 },
	{ kind = "straight", length = 260 }, -- EXIT 42 and the FINISH line
}

RoadLayout.Layouts = {
	Straight = Straight,
	Winding = Winding,
} :: { [string]: { Piece } }

--------------------------------------------------------------------------------------------------
-- Maps: several connected roads
--------------------------------------------------------------------------------------------------

-- A corner point for RoadLayout.fromPoints. x/z are studs from the map origin (-z = north),
-- h is the height reached by the straight that ends here, r rounds this corner into a curve, and
-- f is the feature of the straight that STARTS here.
export type Point = { x: number, z: number, h: number?, r: number?, f: string? }

export type RoadSpec = {
	name: string,
	kind: "highway" | "ramp" | "street",
	lanes: number?, -- highways and ramps (a street is always one lane each way)
	main: boolean?, -- the jam road: auto-join, matches, standstills
	speedLimit: number?,
	points: { Point }?,
	pieces: { Piece }?, -- instead of points: start + heading + pieces
	start: Vector3?, -- (x, height, z) from the map origin, with pieces
	heading: number?, -- degrees, with pieces
	radius: number?, -- default corner radius for points
	next: string?, -- NPCs reaching the end continue onto this road
	loop: boolean?, -- a closed ring: the last point repeats the first (x, z, h), in the middle of a straight. Highways only; never with next.
	nextLane: string?, -- "right" (merge into the rightmost lane) or "left"; default keeps the lane
	signalGroup: string?, -- streets: which traffic light phase they follow ("NS" or "EW")
	district: string?, -- ramps and streets: which city they belong to (Config.City.Districts); nil = "Downtown". On a highway (a city's own ring): only which city's box and skyline it is in; its traffic is the jam's
}

-- A city block for buildings: { x1, z1, x2, z2 } from the map origin, plus the district whose
-- building heights it uses (nil = "Downtown"). A plain { x1, z1, x2, z2 } is still a Block.
export type Block = { [number]: number, district: string? }

export type Map = {
	roads: { RoadSpec },
	blocks: { Block }?, -- city blocks for buildings (see Block)
	-- Street ends that lead somewhere specific: "<street>_<N|S|E|W>" (the direction that road
	-- drives) = road name. Every other street end carries on, or turns onto a crossing street or an
	-- on-ramp, by itself (RoadNetwork works it out).
	streetNext: { [string]: string }?,
	-- Scenery streets between city blocks (DemoMapBuilder.sceneryStreets): every inner line of each
	-- grid, block side by block side. Asphalt and sidewalks only, never a road anything drives on.
	sceneryGrids: { SceneryGrid }?,
}

-- The lines of a block grid (x of each avenue, z of each street), for scenery streets.
export type SceneryGrid = { avenues: { number }, streets: { number }, district: string? }

local function wrapAngle(a: number): number
	while a > math.pi do
		a -= 2 * math.pi
	end
	while a <= -math.pi do
		a += 2 * math.pi
	end
	return a
end

-- Turns corner points into pieces. Returns (start, headingDegrees, pieces).
function RoadLayout.fromPoints(points: { Point }, defaultRadius: number?): (Vector3, number, { Piece })
	assert(#points >= 2, "RoadLayout.fromPoints needs at least 2 points")
	local headings, lengths = {}, {}
	for i = 1, #points - 1 do
		local dx, dz = points[i + 1].x - points[i].x, points[i + 1].z - points[i].z
		headings[i] = math.atan2(dx, -dz) -- forward = (sin h, -cos h)
		lengths[i] = math.sqrt(dx * dx + dz * dz)
	end
	-- How far each corner's curve eats into the straights on both sides.
	local turns, tangents = {}, {}
	for i = 2, #points - 1 do
		turns[i] = wrapAngle(headings[i] - headings[i - 1])
		local radius = points[i].r or defaultRadius or 0
		tangents[i] = radius * math.tan(math.abs(turns[i]) / 2)
	end
	local pieces: { Piece } = {}
	local height = points[1].h or 0
	for i = 1, #points - 1 do
		local cut = (tangents[i] or 0) + (tangents[i + 1] or 0)
		if cut > lengths[i] + 0.01 then
			warn(string.format("[RoadRage] RoadLayout: corner radius too big for the %d-stud straight at point %d", math.floor(lengths[i]), i))
		end
		local length = math.max(1, lengths[i] - cut)
		height = points[i + 1].h or height
		table.insert(pieces, { kind = "straight", length = length, height = height, feature = points[i].f })
		local turn = turns[i + 1]
		if turn and math.abs(turn) > 1e-4 then
			table.insert(pieces, {
				kind = "curve",
				angle = math.deg(turn),
				radius = points[i + 1].r or defaultRadius or 0,
				height = height,
			})
		end
	end
	return Vector3.new(points[1].x, points[1].h or 0, points[1].z), math.deg(headings[1]), pieces
end

-- Can these corner points be a loop (RoadSpec.loop)? Returns nil when they can, else the reason.
-- A loop is drawn like any other road: fromPoints is not told about it. It closes because the last
-- point repeats the first and the last straight runs on into the first one, so the seam needs no
-- corner. `defaultRadius` is the road's corner radius (RoadSpec.radius), as fromPoints takes it.
function RoadLayout.checkLoop(points: { Point }, defaultRadius: number?): string?
	local n = #points
	if n < 4 then
		return "a loop needs at least 4 points"
	end
	local first, last = points[1], points[n]
	if last.x ~= first.x or last.z ~= first.z then
		return "the last point isn't the first one"
	end
	-- h is the height the straight ENDING at a point reaches, so the last point's h is the height
	-- the road comes back down to: it must be the height it started at.
	if (last.h or 0) ~= (first.h or 0) then
		return "the last point's height isn't the first one's"
	end
	local headings, lengths = {}, {}
	for i = 1, n - 1 do
		local dx, dz = points[i + 1].x - points[i].x, points[i + 1].z - points[i].z
		headings[i] = math.atan2(dx, -dz)
		lengths[i] = math.sqrt(dx * dx + dz * dz)
	end
	if math.abs(wrapAngle(headings[n - 1] - headings[1])) > 1e-4 then
		return "the last straight doesn't run on into the first one (the seam must be mid-straight)"
	end
	-- fromPoints never makes a straight shorter than 1 stud. On an open road that only bends the
	-- shape a little; on a loop it would stop the ends meeting.
	local tangents = {}
	for i = 2, n - 1 do
		local turn = wrapAngle(headings[i] - headings[i - 1])
		tangents[i] = (points[i].r or defaultRadius or 0) * math.tan(math.abs(turn) / 2)
	end
	for i = 1, n - 1 do
		local left = lengths[i] - (tangents[i] or 0) - (tangents[i + 1] or 0)
		if left < 1 then
			return string.format("the straight at point %d is too short for its corners", i)
		end
	end
	return nil
end

-- Downtown: a compact 2x2-block grid. Avenues run north-south, streets east-west, all two-way.
-- Each is split at every crossing into one segment per block side, named <street>-<n> (A0-1 is
-- avenue A0 from the first street to the second), so every intersection is a road end where NPCs
-- choose to go straight on or turn.
local AVENUES = { 0, 200, 400 } -- x
local STREETS = { -600, -800, -1000 } -- z (south to north)

-- Uptown: a 3x3-block grid in the farm field north of the westbound straight, built the same way.
-- Its names start with "U" (UA1300-1, UE1200-3) so they never collide with downtown's.
local UPTOWN_AVENUES = { -1500, -1300, -1100, -900 } -- x
local UPTOWN_STREETS = { -800, -1000, -1200, -1400 } -- z (south to north)

-- One segment per block side for a grid, appended to `roads`. Each segment becomes two one-lane
-- roads, <name>_N/_S or <name>_E/_W (A0-1_N drives north up the first block of A0).
local function addGrid(roads: { RoadSpec }, avenues: { number }, streets: { number }, prefix: string, district: string?)
	for _, x in avenues do
		for k = 1, #streets - 1 do
			table.insert(roads, {
				-- (math.abs: Uptown's avenues are at negative x, and "UA-1300-1" would break the
				-- "<name>-<block>" pattern; the spec and every Next name say "UA1300-1".)
				name = prefix .. "A" .. math.abs(x) .. "-" .. k,
				kind = "street",
				speedLimit = 35,
				signalGroup = "NS",
				district = district,
				points = { { x = x, z = streets[k] }, { x = x, z = streets[k + 1] } },
			})
		end
	end
	for _, z in streets do
		for k = 1, #avenues - 1 do
			table.insert(roads, {
				name = prefix .. "E" .. -z .. "-" .. k,
				kind = "street",
				speedLimit = 35,
				signalGroup = "EW",
				district = district,
				points = { { x = avenues[k], z = z }, { x = avenues[k + 1], z = z } },
			})
		end
	end
end

local function addBlocks(blocks: { Block }, avenues: { number }, streets: { number }, district: string?)
	for i = 1, #avenues - 1 do
		for j = 1, #streets - 1 do
			table.insert(blocks, { avenues[i], streets[j + 1], avenues[i + 1], streets[j], district = district })
		end
	end
end

-- CityFreeway's downtown: no streets, just towers filling the square the loop wraps round (inner
-- asphalt edges at x -124 / 524, z -1124 / -476), 50 studs from its barriers, so the loop is the
-- downtown freeway. Blocks the loop's rounded corners cut into lose those quadrants by themselves
-- (DemoMapBuilder skips any quadrant near a road).
local FREEWAY_DOWNTOWN_AVENUES = { -100, 100, 300, 500 } -- x
local FREEWAY_DOWNTOWN_STREETS = { -500, -700, -900, -1100 } -- z

-- The Uptown Loop's towers: a 3x3 grid inside the ring (inner asphalt edges x -1414 / -886,
-- z -914 / -286) and a band of blocks outside each side of it, 40 studs from its barriers, so it
-- runs between towers the whole way round. The bands stop short of the connectors (DemoMapBuilder
-- also drops any quadrant that comes near a road).
local UPTOWN_LOOP_GRIDS = {
	-- (Avenues west to east, streets south to north, as addBlocks reads them.)
	{ avenues = { -1400, -1233, -1067, -900 }, streets = { -300, -500, -700, -900 } }, -- inside the ring
	{ avenues = { -1700, -1500 }, streets = { -300, -500, -700, -900 } }, -- west of it
	{ avenues = { -1500, -1300, -1100, -900 }, streets = { -1010, -1200 } }, -- north of it, west of Exit E
	{ avenues = { -800, -620 }, streets = { -300, -500, -700, -900 } }, -- east of it, short of the river
	{ avenues = { -1250, -1100, -950 }, streets = { 150, 0, -150 } }, -- inside the Fork's U-turn, south of it
}

-- The cities of Maps.CityFreeway, added to `roads` (which holds the loop already). Downtown is only
-- towers (FREEWAY_DOWNTOWN_*). Uptown is the Uptown Loop: a four-lane ring, counterclockwise on the
-- map (east along its south side), so its right shoulder is always its outside and every connector
-- joins or leaves it there, the way the loop's own ramps do. It is a highway, so the game treats it
-- like the loop: the jam's traffic round each driver, the traffic wall, matching, Drive Away. Its
-- seam is mid-way down its west side, where no connector is.
--   Uptown Fork      off the loop's westbound right shoulder at the tunnel corner (as on Maps.City),
--                    on along that shoulder, then a U-turn north and east onto the ring's south side.
--   Uptown Exit E    off the LEFT shoulder of the loop's northbound x -160 straight, north, west
--                    across the river's north end (z -1207, as on Maps.City: River Rd's bulb and the
--                    river stop short of it), then down onto the ring's north side.
--   Uptown On-ramp W off the ring's south side, east past its corner, south and onto the loop's
--                    westbound right lane, ending where the Fork starts (Maps.City's On-ramp W tail,
--                    which already clears the loop coming down off bridge 1).
-- All three are one lane, like real freeway connectors (Landon 2026-12-07: the links don't need the
-- loop's four lanes). The Fork ends exactly where On-ramp W starts, on the ring's shoulder, so the
-- builder joins their outer barriers (as it does On-ramp W and the Fork on the loop's shoulder).
local function freewayCities(roads: { RoadSpec }): Map
	table.insert(roads, {
		name = "Uptown Loop",
		kind = "highway",
		lanes = 4,
		radius = 150,
		district = "Uptown",
		loop = true,
		points = {
			{ x = -1450, z = -600, h = 0 }, -- the seam, mid-way down the west side (southbound)
			{ x = -1450, z = -250 },
			{ x = -850, z = -250 }, -- south side, eastbound: the Fork merges and On-ramp W leaves here
			{ x = -850, z = -950 },
			{ x = -1450, z = -950 }, -- north side, westbound: Exit E merges here
			{ x = -1450, z = -600, h = 0 },
		},
	})
	local function ramp(name: string, nextName: string, points: { Point })
		table.insert(roads, {
			name = name,
			kind = "ramp",
			lanes = 1,
			speedLimit = 40,
			district = "Uptown",
			next = nextName,
			nextLane = "right",
			points = points,
		})
	end
	ramp("Uptown Fork", "Uptown Loop", {
		{ x = -1050, z = 211 },
		{ x = -1350, z = 211, r = 150 },
		{ x = -1350, z = -211, r = 150 },
		{ x = -1050, z = -211 }, -- 39 studs off the ring's south side: its shoulder
	})
	ramp("Uptown Exit E", "Uptown Loop", {
		{ x = -199, z = -760 },
		{ x = -199, z = -1207, r = 100 },
		{ x = -650, z = -1207, r = 100 },
		{ x = -850, z = -989, r = 100 },
		{ x = -1150, z = -989 }, -- on the ring's north shoulder from x -1000
	})
	ramp("Uptown On-ramp W", "Highway", {
		{ x = -1050, z = -211, h = 0 },
		{ x = -907, z = -211, h = 0, r = 40 },
		{ x = -907, z = 185, h = 0, r = 40 },
		{ x = -990, z = 185, h = 0, r = 30 },
		{ x = -1015, z = 211, h = 1, r = 30 },
		{ x = -1050, z = 211, h = 0 },
	})
	local blocks: { Block } = {}
	addBlocks(blocks, FREEWAY_DOWNTOWN_AVENUES, FREEWAY_DOWNTOWN_STREETS, nil)
	local grids: { SceneryGrid } = {
		{ avenues = FREEWAY_DOWNTOWN_AVENUES, streets = FREEWAY_DOWNTOWN_STREETS },
	}
	for _, grid in UPTOWN_LOOP_GRIDS do
		addBlocks(blocks, grid.avenues, grid.streets, "Uptown")
		table.insert(grids, { avenues = grid.avenues, streets = grid.streets, district = "Uptown" })
	end
	return { roads = roads, blocks = blocks, sceneryGrids = grids }
end

-- `variant`: "loop" (Maps.City), "deadEnd" (the old road, which ends north of the tunnel:
-- Maps.CityDeadEnd) or "freeway" (Maps.CityFreeway: the loop, with its cities built like it).
local function cityMap(variant: string): Map
	local deadEnd = variant == "deadEnd"
	local freeway = variant == "freeway"
	local roads: { RoadSpec } = {}
	-- The long road wraps around downtown on all four sides (north up the west side, east along
	-- the north, south down the east, west along the south), then climbs back over its own start
	-- and crosses the river bridge. Bumper to bumper the whole way.
	local points: { Point } = {
		{ x = -160, z = 450, h = 0 }, -- the loop's seam (s = 0, the lap line), mid-straight at ground level
		{ x = -160, z = -1160 }, -- west side: Exit 1 into downtown
		{ x = 560, z = -1160 }, -- north side: on-ramp from downtown
		{ x = 560, z = -440 }, -- east side: Exit 2 into downtown
		{ x = -60, z = -440, r = 100 }, -- south side: on-ramp from downtown
		{ x = -60, z = 250, h = 28, r = 120 }, -- climb, then fly over the start of the road
		{ x = -300, z = 250, h = 28, f = "bridge" },
		{ x = -650, z = 250, h = 28 },
		{ x = -1200, z = 250, h = 0 },
	}
	local tail: { Point }
	if deadEnd then
		-- The old ending: north through the tunnel, then the road just stops.
		tail = { { x = -1200, z = -250, f = "tunnel" }, { x = -1200, z = -750 }, { x = -1200, z = -950 } }
	else
		-- The loop: turn south instead, through the tunnel, then east while climbing to a second
		-- bridge over the same river, and down the last straight onto the first point again. That
		-- straight carries on into the road's first one (same x, same heading), so the seam is in
		-- the middle of a straight, at ground level, with no feature across it.
		tail = {
			{ x = -1200, z = 420, f = "tunnel" }, { x = -1200, z = 820 }, { x = -1200, z = 980 },
			{ x = -600, z = 980, h = 28, f = "bridge" }, { x = -350, z = 980, h = 28 },
			{ x = -160, z = 980, h = 28 }, { x = -160, z = 450, h = 0 },
		}
	end
	table.move(tail, 1, #tail, #points + 1, points)
	table.insert(roads, {
		name = "Highway",
		kind = "highway",
		lanes = 4,
		main = true,
		radius = 150,
		points = points,
		loop = if deadEnd then nil else true,
	})
	if freeway then
		return freewayCities(roads)
	end
	-- Exits and on-ramps: one per side, each a short one-lane ramp along the highway's right
	-- shoulder (downtown is always on the right) that curves off to a street corner. Ramps start or
	-- end in the middle of the intersection they join, so traffic flows straight on.
	-- Exit 1 (west side, s ~1,000) and Exit 2 (east side, s ~2,400) lead in; the on-ramps (north
	-- side, s ~2,100, and south side, s ~3,350) lead out. So downtown is a shortcut forward AND a
	-- way back: from Exit 2 you can rejoin the jam about 300 studs behind. The exits are open since
	-- 2026-12-05 (Config.City.ExitsGated = false): CityService.getShortcuts() has the exact distances.
	table.insert(roads, {
		name = "Exit 1",
		kind = "ramp",
		lanes = 1,
		speedLimit = 40,
		radius = 50,
		next = "E800-1_E",
		points = { { x = -121, z = -560 }, { x = -121, z = -793 }, { x = 0, z = -793 } },
	})
	table.insert(roads, {
		name = "On-ramp N",
		kind = "ramp",
		lanes = 1,
		speedLimit = 40,
		radius = 50,
		next = "Highway",
		nextLane = "right",
		points = { { x = 207, z = -1000 }, { x = 207, z = -1121 }, { x = 380, z = -1121 } },
	})
	table.insert(roads, {
		name = "Exit 2",
		kind = "ramp",
		lanes = 1,
		speedLimit = 40,
		radius = 50,
		next = "E800-2_W",
		points = { { x = 521, z = -980 }, { x = 521, z = -807 }, { x = 400, z = -807 } },
	})
	table.insert(roads, {
		name = "On-ramp S",
		kind = "ramp",
		lanes = 1,
		speedLimit = 40,
		radius = 50,
		next = "Highway",
		nextLane = "right",
		points = { { x = 193, z = -600 }, { x = 193, z = -479 }, { x = 80, z = -479 } },
	})
	-- Streets and avenues, one segment per block side.
	addGrid(roads, AVENUES, STREETS, "", nil)
	local blocks: { Block } = {}
	addBlocks(blocks, AVENUES, STREETS, nil)
	-- The middle avenue runs straight into both on-ramps, so downtown traffic drains back into the
	-- jam (cars on E600 and E1000 can also turn onto them).
	local streetNext: { [string]: string } = { ["A200-2_N"] = "On-ramp N", ["A200-1_S"] = "On-ramp S" }
	if not deadEnd then
		-- Uptown (the loop only: the dead-end road runs north through this field). Its ramps sit on
		-- the shoulder with their lane centre 39 studs from the highway's centreline, like Exit 1.
		-- One lane each, like downtown's ramps (Landon 2026-12-07: the links "don't need to have the
		-- same number of lanes as the loop"). They were four-lane roads from 2026-12-04, but a budget
		-- spread over four lanes left every link looking empty; one lane at RampSpacing is a queue.
		local function ramp(name: string, nextName: string, points: { Point }, nextLane: string?)
			table.insert(roads, {
				name = name,
				kind = "ramp",
				lanes = 1,
				speedLimit = 40,
				district = "Uptown",
				next = nextName,
				nextLane = nextLane,
				points = points,
			})
		end
		-- Uptown Fork: where the westbound straight turns left into the tunnel, the fork carries
		-- straight on along the right (north) shoulder, then turns north up avenue x -1300.
		ramp("Uptown Fork", "UA1300-1_N", { { x = -1050, z = 211 }, { x = -1293, z = 211, r = 100 }, { x = -1293, z = -800 } })
		-- Uptown On-ramp W: down the avenue line x -900 and west, merging into the right lane just
		-- before the fork starts. The highway is still coming down off bridge 1 here (h 9 at x -907,
		-- 2.5 at x -990, 0 at x -1050), about 1 stud per 12. A ramp beside it on the shoulder (lane
		-- centre 39 studs out) would have to match that slope within 2 studs over the 26 studs either
		-- way that checkClearance compares, which a flat-cornered ramp can't, and a car merging would
		-- meet a step. So it runs at ground level 65 studs out (asphalt clear of the highway's), and
		-- only angles in onto the shoulder at x -1015, where the highway is down to about 1 stud and
		-- levelling off; the corner there is held at h 1 to meet it.
		ramp("Uptown On-ramp W", "Highway", {
			{ x = -907, z = -800, h = 0 },
			{ x = -907, z = 185, h = 0, r = 40 },
			{ x = -990, z = 185, h = 0, r = 30 },
			{ x = -1015, z = 211, h = 1, r = 30 },
			-- (Ends exactly where the Fork starts: DemoMapBuilder joins their outer barriers only when
			-- the two ends meet, so a gap here would leave a hole in it.)
			{ x = -1050, z = 211, h = 0 },
		}, "right")
		-- Uptown Exit E: off the LEFT (west) shoulder of the northbound x -160 straight, straight on
		-- north while the highway turns east, then west across the river's north end.
		ramp("Uptown Exit E", "UE1200-3_W", { { x = -199, z = -850 }, { x = -199, z = -1207, r = 100 }, { x = -900, z = -1207 } })
		-- Uptown On-ramp N: north out of the grid, east past the river, then down onto the eastbound
		-- north side from its north (left) shoulder, merging into the LEFT lane.
		ramp("Uptown On-ramp N", "Highway", {
			{ x = -893, z = -1400 },
			{ x = -893, z = -1500, r = 60 },
			{ x = -100, z = -1500, r = 100 },
			{ x = 50, z = -1199, r = 100 },
			{ x = 300, z = -1199 },
		}, "left")
		addGrid(roads, UPTOWN_AVENUES, UPTOWN_STREETS, "U", "Uptown")
		-- After downtown's blocks, so downtown's skyline keeps its seed sequence.
		addBlocks(blocks, UPTOWN_AVENUES, UPTOWN_STREETS, "Uptown")
		-- The east avenue drains into both on-ramps.
		streetNext["UA900-1_S"] = "Uptown On-ramp W"
		streetNext["UA900-3_N"] = "Uptown On-ramp N"
	end
	return {
		roads = roads,
		blocks = blocks,
		streetNext = streetNext,
	}
end

RoadLayout.Maps = {
	City = cityMap("loop"),
	CityDeadEnd = cityMap("deadEnd"), -- the road before it was closed into a loop
	CityFreeway = cityMap("freeway"), -- the loop with its cities built like it (Config.Demo.Layout)
	Winding = { roads = { { name = "DemoRoad", kind = "highway", lanes = 4, main = true, pieces = Winding } } },
	Straight = { roads = { { name = "DemoHighway", kind = "highway", lanes = 4, main = true, pieces = Straight } } },
} :: { [string]: Map }

-- Height profile inside one piece: linear in the middle, eased at both ends so the slope never
-- jumps. t is 0..1 along the piece, ease is the eased fraction at each end (0 < ease <= 0.5).
local function ramp(t: number, ease: number): number
	local k = 2 * ease * (1 - ease)
	if t < ease then
		return t * t / k
	elseif t > 1 - ease then
		return 1 - (1 - t) * (1 - t) / k
	end
	return (t - ease / 2) / (1 - ease)
end

-- Samples the centreline every `step` studs (roughly; each piece is split evenly).
-- `origin` is where the road starts, at ground level; `headingDegrees` 0 = the road starts toward
-- -Z; `startHeight` is the road's height above the ground at its start (piece heights are above
-- the ground too).
-- `loop`: the pieces are meant to come back to where they start. If they do (to within the
-- rounding of the arcs), the last piece is nudged so the last sample IS the first one, and the
-- second result is true. If they don't, it warns and the road is sampled as an open one.
function RoadLayout.sample(
	pieces: { Piece },
	origin: Vector3,
	headingDegrees: number?,
	step: number?,
	startHeight: number?,
	loop: boolean?
): ({ Sample }, boolean)
	local stepLength = step or 12
	local heading = 0 -- built facing -Z, then rotated by headingDegrees below
	local x, z, height, s = 0, 0, startHeight or 0, 0
	local raw = { { x = x, z = z, height = height, s = s, feature = nil :: string? } }

	local lastStart = 1 -- index in raw where the last piece starts (for closing a loop)
	for _, piece in pieces do
		lastStart = #raw
		local turn = 0
		local length: number
		if piece.kind == "curve" then
			turn = math.rad(piece.angle or 0)
			length = math.abs(turn) * (piece.radius or 200)
		else
			length = piece.length or 100
		end
		length = math.max(length, 1)
		local count = math.max(1, math.round(length / stepLength))
		local d = length / count
		local fromHeight, toHeight = height, piece.height or height
		local ease = math.min(60, length / 4) / length
		for i = 1, count do
			-- Midpoint rule: turn half a step, move, turn the other half. Keeps arcs exact.
			heading += turn / count / 2
			x += math.sin(heading) * d
			z -= math.cos(heading) * d
			heading += turn / count / 2
			s += d
			height = fromHeight + (toHeight - fromHeight) * ramp(i / count, ease)
			table.insert(raw, { x = x, z = z, height = height, s = s, feature = piece.feature })
		end
		height = toHeight
	end

	local closed = false
	if loop then
		local first, last = raw[1], raw[#raw]
		local ex, ez, eh = last.x - first.x, last.z - first.z, last.height - first.height
		if math.sqrt(ex * ex + ez * ez) > 2 or math.abs(eh) > 0.5 then
			warn(string.format("[RoadRage] RoadLayout: loop doesn't close (%.1f studs apart); built as an open road", math.sqrt(ex * ex + ez * ez)))
		else
			-- Spread the arc-rounding error (0.19 studs on City) over the last piece only, so every
			-- sample before it is exactly what an open road gets.
			local s0 = raw[lastStart].s
			local span = math.max(last.s - s0, 1e-6)
			for i = lastStart + 1, #raw do
				local k = (raw[i].s - s0) / span
				raw[i].x -= ex * k
				raw[i].z -= ez * k
				raw[i].height -= eh * k
			end
			-- Exactly the first sample, not merely close to it: every lane's last waypoint must land
			-- on its first.
			last.x, last.z, last.height = first.x, first.z, first.height
			closed = true
		end
	end

	local samples: { Sample } = {}
	for i, r in raw do
		samples[i] = {
			position = origin + Vector3.new(r.x, r.height, r.z),
			forward = -Vector3.zAxis,
			right = Vector3.xAxis,
			s = r.s,
			height = r.height,
			feature = r.feature,
		}
	end
	-- Rotate the whole road by the start heading, then work out directions from the neighbours.
	if (headingDegrees or 0) ~= 0 then
		local rotation = CFrame.Angles(0, -math.rad(headingDegrees or 0), 0)
		for _, sample in samples do
			sample.position = origin + rotation:VectorToWorldSpace(sample.position - origin)
		end
	end
	-- On a closed loop the first and last samples are one point: both look from the sample before
	-- the seam to the one after it, so they get the same forward and right.
	local n = #samples
	for i, sample in samples do
		local a = samples[if closed and i == 1 then n - 1 else math.max(1, i - 1)].position
		local b = samples[if closed and i == n then 2 else math.min(n, i + 1)].position
		local forward = b - a
		if forward.Magnitude > 1e-3 then
			sample.forward = forward.Unit
		end
		local right = sample.forward:Cross(Vector3.yAxis)
		if right.Magnitude > 1e-3 then
			sample.right = right.Unit
		end
	end
	return samples, closed
end

return RoadLayout
