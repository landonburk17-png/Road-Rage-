--!strict
--[[
	RoadLayout: the shape of the demo road, as a list of pieces (content, like the catalogs).

	DemoMapBuilder turns a layout into asphalt, barriers, bridges, tunnels and lane waypoints.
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
-- `origin` is where the road starts; `headingDegrees` 0 = the road starts toward -Z.
function RoadLayout.sample(pieces: { Piece }, origin: Vector3, headingDegrees: number?, step: number?): { Sample }
	local stepLength = step or 12
	local heading = 0 -- built facing -Z, then rotated by headingDegrees below
	local x, z, height, s = 0, 0, 0, 0
	local raw = { { x = x, z = z, height = height, s = s, feature = nil :: string? } }

	for _, piece in pieces do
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
	for i, sample in samples do
		local a = samples[math.max(1, i - 1)].position
		local b = samples[math.min(#samples, i + 1)].position
		local forward = b - a
		if forward.Magnitude > 1e-3 then
			sample.forward = forward.Unit
		end
		local right = sample.forward:Cross(Vector3.yAxis)
		if right.Magnitude > 1e-3 then
			sample.right = right.Unit
		end
	end
	return samples
end

return RoadLayout
