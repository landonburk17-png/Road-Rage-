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
]]

export type Path = {
	points: { Vector3 },
	cum: { number }, -- cum[i] = distance from points[1] to points[i]
	length: number,
}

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
function LaneMath.build(points: { Vector3 }, stations: { number }?): Path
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
	return { points = points, cum = cum, length = cum[#points] }
end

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

-- Position and unit forward direction s studs along the path (clamped to its ends).
function LaneMath.sample(path: Path, s: number): (Vector3, Vector3)
	s = math.clamp(s, 0, path.length)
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
	local toEnd = cum[i + 1] - s
	if toEnd < CORNER_BLEND and i + 2 <= #points then
		local nextDir = direction(b, points[i + 2])
		if nextDir then
			forward = forward:Lerp(nextDir, 0.5 * (1 - toEnd / CORNER_BLEND))
		end
	end
	local fromStart = s - cum[i]
	if fromStart < CORNER_BLEND and i > 1 then
		local prevDir = direction(points[i - 1], a)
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
-- and `height` studs up.
function LaneMath.cframeAt(path: Path, s: number, lateral: number?, height: number?): CFrame
	local position, forward = LaneMath.sample(path, s)
	local right = forward:Cross(Vector3.yAxis)
	right = if right.Magnitude > 1e-3 then right.Unit else Vector3.xAxis
	local up = right:Cross(forward).Unit
	return CFrame.fromMatrix(position + right * (lateral or 0) + up * (height or 0), right, up, -forward)
end

-- Closest point on the path to `position`. Matches horizontally, then adds any height difference
-- beyond HEIGHT_BAND, so the road you're actually on wins over a road above or below you.
-- Returns s (distance along the path) and that distance away from it.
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
	return bestS, math.sqrt(bestDistSq)
end

return LaneMath
