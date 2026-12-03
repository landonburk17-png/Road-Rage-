--!strict
--[[
	LaneMath: polyline maths for lanes (shared by server and client).

	A Path is an ordered list of points plus cumulative distances, so we can ask
	"where is the point s studs along this lane?"  -> sample / cframeAt
	"how far along the lane is this position?"     -> project

	Stations: by default s is the lane's own length. A road can instead give every lane the same
	`stations` (distances measured along the road's centreline, see RoadNetwork), so s means the
	same spot across the road in every lane, even on curves where the inner lane is shorter.
	The traffic sim compares s between lanes (gaps, lane changes, "alongside"), so this matters.

	Height: project() counts height difference, so a car on a road that passes under another
	road (or through a tunnel under a hill) never snaps to the road above it.

	Loops: a path built with loop = true is a ring (its last point is its first). The rules:
	  - A STORED s is canonical, in [0, length): s = 0 is the seam. project() returns it that way;
	    anything else goes through wrap() before it is kept.
	  - Unwrapped on purpose, so never stored as a position and never compared raw with a canonical
	    s: the output of near(), a stretch's far end (from + width) and anything built from them.
	  - Never subtract or compare two lane distances raw on a road that may be a loop:
	      delta   signed, short-range comparisons ("is it within 40 studs, and on which side?")
	      ahead   the forward distance, when the range may be more than half a lap
	      near    bring a value into an anchor's frame and keep an ordinary comparison
	      inSpan  is s inside the stretch that runs forward from `from` to `to`
	    delta and near pick the shorter way round, so every range used with them must stay far
	    below length / 2.
	  - On a path that isn't a loop every helper is plain arithmetic (wrap returns s untouched), so
	    open roads behave exactly as they did before loops existed.
]]

export type Path = {
	points: { Vector3 },
	cum: { number }, -- cum[i] = distance from points[1] to points[i]
	length: number,
	loop: boolean?, -- a ring: points[#points] == points[1]; stored s is canonical in [0, length)
}
-- Anything with a length that may be a ring: a Path, or a RoadNetwork road (road.loop, road.length).
export type Ring = { length: number, loop: boolean? }

local LaneMath = {}

local CORNER_BLEND = 12 -- studs over which the facing direction blends around a corner
-- project(): a car's root sits a few studs above the road surface, so height differences inside
-- this band are free. Beyond it they count HEIGHT_WEIGHT times as much as horizontal distance.
-- Roads stacked on top of each other are 25+ studs apart, so (25 - 8) x 4 = 68 studs: the far lane of
-- your own road (42 studs over) still beats the road above or below you.
local HEIGHT_BAND = 8
local HEIGHT_WEIGHT = 4

-- `stations` (optional): cumulative distance for each point, shared by all lanes of a road.
-- Must start at 0, be the same length as `points`, and never decrease.
-- `loop` (optional): the path is a ring. Its last point must repeat its first, so the closing
-- stretch is an ordinary segment and length is one whole lap.
function LaneMath.build(points: { Vector3 }, stations: { number }?, loop: boolean?): Path
	assert(#points >= 2, "LaneMath.build needs at least 2 points")
	local cum = { 0 }
	if stations then
		assert(#stations == #points, "LaneMath.build: stations and points differ in length")
		for i = 2, #points do
			cum[i] = math.max(stations[i] - stations[1], cum[i - 1])
		end
	else
		for i = 2, #points do
			cum[i] = cum[i - 1] + (points[i] - points[i - 1]).Magnitude
		end
	end
	if loop then
		assert((points[#points] - points[1]).Magnitude < 1e-3, "LaneMath.build: a loop's last point must be its first")
	end
	return { points = points, cum = cum, length = cum[#points], loop = if loop then true else nil }
end

--------------------------------------------------------------------------------------------------
-- Ring helpers. On a path / road that isn't a loop every one of them is plain arithmetic.
-- They take ANY real numbers (an s plus an offset, a predicted s), not only canonical ones.
-- (Declared above sample / project, which use wrap.)
--------------------------------------------------------------------------------------------------

-- s taken round the ring into [0, L). Not a loop: s unchanged (no clamping).
function LaneMath.wrap(ring: Ring, s: number): number
	if not ring.loop then
		return s
	end
	local w = s % ring.length
	return if w >= ring.length then 0 else w -- (-1e-13) % L can round to L itself
end

-- Forward distance from -> to: [0, L) on a loop, plain (to - from) otherwise (may be negative).
function LaneMath.ahead(ring: Ring, from: number, to: number): number
	return LaneMath.wrap(ring, to - from)
end

-- Signed shortest (to - from): (-L/2, L/2] on a loop, plain (to - from) otherwise.
function LaneMath.delta(ring: Ring, from: number, to: number): number
	local d = to - from
	if not ring.loop then
		return d
	end
	d = LaneMath.wrap(ring, d)
	return if d > ring.length / 2 then d - ring.length else d
end

-- s in the anchor's frame (can be < 0 or >= L: wrap before storing it). Not a loop: s itself.
function LaneMath.near(ring: Ring, anchor: number, s: number): number
	if not ring.loop then
		return s
	end
	return anchor + LaneMath.delta(ring, anchor, s)
end

-- Is s inside the stretch that runs forward from `from` to `to` (to >= from, either may be outside [0, L))?
function LaneMath.inSpan(ring: Ring, s: number, from: number, to: number): boolean
	if not ring.loop then
		return s >= from and s <= to
	end
	return to - from >= ring.length or LaneMath.ahead(ring, from, s) <= to - from
end

--------------------------------------------------------------------------------------------------
-- Sampling and projecting
--------------------------------------------------------------------------------------------------

-- Index i of the segment points[i] -> points[i + 1] that contains distance s.
local function segmentAt(path: Path, s: number): number
	local cum = path.cum
	local lo, hi = 1, #cum - 1
	while lo < hi do
		local mid = (lo + hi + 1) // 2
		if cum[mid] <= s then
			lo = mid
		else
			hi = mid - 1
		end
	end
	return lo
end

local function direction(from: Vector3, to: Vector3): Vector3?
	local d = to - from
	if d.Magnitude < 1e-6 then
		return nil
	end
	return d.Unit
end

-- Position and unit forward direction s studs along the path (clamped to its ends; on a loop any
-- s is taken round the ring).
function LaneMath.sample(path: Path, s: number): (Vector3, Vector3)
	s = if path.loop then LaneMath.wrap(path, s) else math.clamp(s, 0, path.length)
	local i = segmentAt(path, s)
	local points, cum = path.points, path.cum
	local a, b = points[i], points[i + 1]
	local segLen = cum[i + 1] - cum[i]
	local segDir = direction(a, b)
	if segLen < 1e-6 or segDir == nil then
		return a, segDir or -Vector3.zAxis
	end
	local segForward: Vector3 = segDir
	local forward: Vector3 = segForward
	local position = a:Lerp(b, (s - cum[i]) / segLen)

	-- Blend the direction near corners so cars turn smoothly instead of snapping.
	-- On a loop the last segment blends into the first one and the other way round (the last
	-- point IS the first, so the neighbours are points[2] and points[n - 1]).
	local n = #points
	local toEnd = cum[i + 1] - s
	local nextIndex = if i + 2 <= n then i + 2 elseif path.loop then 2 else nil
	if toEnd < CORNER_BLEND and nextIndex then
		local nextDir = direction(b, points[nextIndex])
		if nextDir then
			forward = forward:Lerp(nextDir, 0.5 * (1 - toEnd / CORNER_BLEND))
		end
	end
	local fromStart = s - cum[i]
	local prevIndex = if i > 1 then i - 1 elseif path.loop then n - 1 else nil
	if fromStart < CORNER_BLEND and prevIndex then
		local prevDir = direction(points[prevIndex], a)
		if prevDir then
			forward = forward:Lerp(prevDir, 0.5 * (1 - fromStart / CORNER_BLEND))
		end
	end
	if forward.Magnitude < 1e-3 then
		forward = segForward
	end
	return position, forward.Unit
end

-- CFrame s studs along the path, facing along it, moved `lateral` studs to the right
-- and `height` studs up. s is clamped to the path's ends; on a loop any s is taken round the ring.
function LaneMath.cframeAt(path: Path, s: number, lateral: number?, height: number?): CFrame
	local position, forward = LaneMath.sample(path, s)
	local right = forward:Cross(Vector3.yAxis)
	right = if right.Magnitude > 1e-3 then right.Unit else Vector3.xAxis
	local up = right:Cross(forward).Unit
	return CFrame.fromMatrix(position + right * (lateral or 0) + up * (height or 0), right, up, -forward)
end

-- Closest point on the path to `position`. Matches horizontally, then adds any height difference
-- beyond HEIGHT_BAND, so the road you're actually on wins over a road above or below you.
-- Returns s (distance along the path; on a loop always in [0, length)) and that distance away
-- from it.
function LaneMath.project(path: Path, position: Vector3): (number, number)
	local bestS, bestDistSq = 0, math.huge
	local points, cum = path.points, path.cum
	for i = 1, #points - 1 do
		local a, b = points[i], points[i + 1]
		local abX, abZ = b.X - a.X, b.Z - a.Z
		local apX, apZ = position.X - a.X, position.Z - a.Z
		local lenSq = abX * abX + abZ * abZ
		local t = if lenSq > 0 then math.clamp((apX * abX + apZ * abZ) / lenSq, 0, 1) else 0
		local dx, dz = apX - abX * t, apZ - abZ * t
		local dy = math.max(0, math.abs(position.Y - (a.Y + (b.Y - a.Y) * t)) - HEIGHT_BAND) * HEIGHT_WEIGHT
		local distSq = dx * dx + dz * dz + dy * dy
		if distSq < bestDistSq then
			bestDistSq = distSq
			bestS = cum[i] + (cum[i + 1] - cum[i]) * t
		end
	end
	-- A loop's seam is both s = 0 and s = length: keep the stored form canonical. (A tie at the
	-- seam already resolves to 0, because the test above is a strict < and segment 1 comes first.)
	if path.loop and bestS >= path.length then
		bestS -= path.length
	end
	return bestS, math.sqrt(bestDistSq)
end

return LaneMath
