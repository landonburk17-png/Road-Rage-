--!strict
--[[
	PhoneSnap: the 📷 Camera app's shared half (brief: docs/PHONE_AND_FIRST_PERSON.md, "Camera").

	A snap is a HonkGram post of kind "snap" whose picture is the moment YOU framed: the server
	writes down where the cars around you are (measured from your car, server side), and every phone
	rebuilds the still from that, like every other HonkGram picture. Nothing a player's screen shows
	is ever captured or sent (the brief's "Platform rules: Photos").

	What's here
	  - The content PhoneCatalog registers: the Moment (game captions for a snap: the game narrating,
	    never {them}), its Looks (photo only; the filter is the one the player picked), the zoom
	    Shots ("snap_x1"...: the classic shot, from the snap's own camera) and a fallback Stage.
	  - validChoice(m, a, z, f): checks what a phone asked for (mode, aim, zoom, filter ids).
	  - capture(ref, me, carActor, candidates, choice): turns cars in the world into a snap.
	    Pure: the server calls it with what it measured (PhoneService via Services/PhoneCamera) and
	    the Camera app calls it with what the phone sees, for the live viewfinder. Same maths both
	    ways, so the viewfinder shows what will be posted (the server's numbers win).
	  - stageFor(post): the snap as a PhoneCatalog Stage (cars, background traffic, camera), so
	    Phone/Stage draws it with no code of its own. Every number is checked: post.x comes from the
	    server, but a phone never trusts a shape it didn't build.

	post.x.snap = {
	  m = "back" | "selfie",
	  f = { x, y, z }, t = { x, y, z },   the camera's position and target on the stage
	  c = { { role, x, z, yaw }, ... },   fully built cars (role -> post.roles -> post.actors)
	  q = { { x, z }, ... },              cheap background cars
	}
	Stage coordinates: cars face -Z, +X is right, lanes 12 studs apart, the ground at y 0. Your car
	stands at (shift, 0, 0): shift (-12, 0 or 12) slides the drawn 3-lane road under the cars so the
	most of them stand on it. It comes from the cars alone, so the viewfinder and the server agree.

	The words a player adds are not here: they're the HonkGram typed caption (PhoneService,
	Util/TextFilter, one a minute), drawn over a snap's photo by Phone/SnapText.
]]

local Config = require(script.Parent:WaitForChild("Config"))

local CAM = Config.PhoneCamera
local MAP = Config.Map
-- Looked up by ids that arrive as plain strings.
local ZOOMS = CAM.Zooms :: { [string]: { label: string, fov: number, range: number } }
local AIMS = CAM.Aims :: { [string]: number }

export type Choice = { m: string, a: string, z: string, f: string }
export type Candidate = { cf: CFrame, actor: any }

local PhoneSnap = {}

PhoneSnap.KIND = "snap"
PhoneSnap.MODES = { "back", "selfie" }
-- The filters a snap may use, in the Camera app's order (ids in PhoneCatalog.Filters).
PhoneSnap.FILTERS = { "none", "vhs", "polaroid", "retro", "cctv", "nightvision" }

-- The zoom shots: the classic shot (from the stage's own from / to) at each zoom's field of view.
PhoneSnap.Shots = {} :: { [string]: any }
local shotList = {}
for _, id in CAM.ZoomOrder do
	local zoom = ZOOMS[id]
	PhoneSnap.Shots["snap_" .. id] = { base = "classic", fov = zoom.fov, burst = false }
	table.insert(shotList, { "snap_" .. id, 1 })
end

function PhoneSnap.shotFor(zoom: string): string
	return if ZOOMS[zoom] then "snap_" .. zoom else "snap_x1"
end

-- The game's caption on a snap: the game narrating, in the third person, like every HonkGram
-- caption. Never {them}: other players in the picture are tagged (they can untag), not named.
PhoneSnap.Moment = {
	id = "snap",
	emoji = "📷",
	label = "Your snap",
	stage = "snap",
	captions = {
		"📸 {me} snapped the jam. Nobody moved, so nobody blurred.",
		"{me} took a photo at 3 mph. Peak traffic photography. 📷",
		"Fresh from {me}'s camera roll: bumpers. So many bumpers.",
		"{me} has been in this jam long enough to start a photography career. 📸",
		"The jam, as seen by {me}. Hang it in a museum. 🖼️",
		"{me} pulled out the phone. The traffic did not pose. It never does.",
		"Photo evidence that {me} is, in fact, still stuck. 📸",
		"{me}'s camera saw it all. The car ahead moved one inch. 📷",
		"No filter could make this traffic look good. {me} tried anyway.",
		"Traffic report by {me}: everything is red and nothing is moving. 🚦",
		"{me} snapped this between two brake lights. Steady hands. 📸",
		"Somewhere under all these cars is a road. {me} has the photo to prove it. 📷",
	},
	tags = { "#CameraRoll", "#ShotOnHonkPhone", "#JamGram", "#NoFilterNeeded", "#BumperPics" },
}

-- Photo only (the snap is the picture), with every snap filter allowed (the player picks one).
local filterWeights = {}
for _, id in PhoneSnap.FILTERS do
	table.insert(filterWeights, { id, 1 })
end
PhoneSnap.Looks = { f = { { "photo", 1 } }, t = filterWeights }

-- What a snap without usable data draws: your car alone.
PhoneSnap.FallbackStage = {
	cars = { { role = "me", x = 0, y = 0, z = 0 } },
	filler = {},
	stickers = {},
	shots = shotList,
}

-- Game notices for the Camera (never a player's words).
PhoneSnap.Text = {
	noCar = "📷 Get in a car to take a snap",
	wait = "📷 One snap every few seconds",
	lobby = "📷 Snaps work once you're on the road",
	failed = "📷 That snap didn't take. Try again",
}

--------------------------------------------------------------------------------------------------
-- Choices
--------------------------------------------------------------------------------------------------

-- What a phone asked for, checked: (m, a, z, f) or nil. Every id must be one of ours.
function PhoneSnap.validChoice(m: any, a: any, z: any, f: any): Choice?
	if typeof(m) ~= "string" or not table.find(PhoneSnap.MODES, m) then
		return nil
	end
	if typeof(a) ~= "string" or AIMS[a] == nil then
		return nil
	end
	if typeof(z) ~= "string" or ZOOMS[z] == nil then
		return nil
	end
	if typeof(f) ~= "string" or not table.find(PhoneSnap.FILTERS, f) then
		return nil
	end
	return { m = m, a = a, z = z, f = f }
end

--------------------------------------------------------------------------------------------------
-- Capture
--------------------------------------------------------------------------------------------------

local function round(value: number): number
	return math.floor(value * 10 + 0.5) / 10
end

local function vec(v: Vector3): { number }
	return { round(v.X), round(v.Y), round(v.Z) }
end

-- The snap's camera on the stage: (from, to).
function PhoneSnap.camera(choice: Choice, shift: number): (Vector3, Vector3)
	local side = Vector3.new(shift, 0, 0)
	if choice.m == "selfie" then
		return CAM.SelfieFrom + side, CAM.SelfieTo + side
	end
	local yaw = math.rad(AIMS[choice.a] or 0)
	local pitch = math.rad(CAM.Pitch)
	local direction = Vector3.new(-math.sin(yaw) * math.cos(pitch), math.sin(pitch), -math.cos(yaw) * math.cos(pitch))
	local eye = CAM.Eye + side
	return eye, eye + direction * 40
end

--[[
	Builds a snap: { actors, roles, x = { snap = ... } } or nil.
	  ref         your car's CFrame (the car you're in: yours, or the one you ride in)
	  me          your actor (the post's author)
	  carActor    the actor drawn as the car you're in (you, or the friend who's driving)
	  candidates  every other car near enough to matter: { cf, actor }
	  choice      a validChoice
	  maxCars     fully built cars (default Config.PhoneCamera.MaxCars)
]]
function PhoneSnap.capture(ref: CFrame, me: any, carActor: any, candidates: { Candidate }, choice: Choice, maxCars: number?)
	local zoom = ZOOMS[choice.z] or ZOOMS.x1
	local tanV = math.tan(math.rad(zoom.fov) / 2)
	local tanH = tanV * CAM.Aspect
	local scale = CAM.StageLane / math.max(MAP.LaneWidth, 1)

	-- Every car near enough and on this road level, in stage studs before the shift.
	local near: { any } = {}
	for _, candidate in candidates do
		local cf = candidate.cf
		if typeof(cf) == "CFrame" then
			local relative = ref:ToObjectSpace(cf)
			local p = relative.Position
			if math.abs(p.Y) <= CAM.MaxRise and p.Z <= CAM.RoadBehind and p.Z >= CAM.RoadAhead then
				local look = relative.LookVector
				table.insert(near, { x = p.X * scale, z = p.Z, yaw = math.deg(math.atan2(-look.X, -look.Z)), actor = candidate.actor })
			end
		end
	end

	-- The road's shift: the one that puts the most of those cars on the drawn road (0 on a tie).
	local offset, best = 0, -1
	for _, shift in { 0, -CAM.StageLane, CAM.StageLane } do
		local count = 0
		for _, car in near do
			if math.abs(car.x + shift) <= CAM.RoadHalfWidth then
				count += 1
			end
		end
		if count > best then
			offset, best = shift, count
		end
	end

	local from, to = PhoneSnap.camera(choice, offset)
	local view = CFrame.lookAt(from, to)
	local seen: { any } = {}
	for _, car in near do
		local x = car.x + offset
		if math.abs(x) <= CAM.RoadHalfWidth then
			local q = view:PointToObjectSpace(Vector3.new(x, 1.5, car.z))
			local depth = -q.Z
			-- In frame, with a car's half length of slack at the edges (a car half in shot counts).
			if depth > 2 and depth <= zoom.range
				and math.abs(q.X) <= tanH * depth + 5 and math.abs(q.Y) <= tanV * depth + 3 then
				table.insert(seen, { x = x, z = car.z, yaw = car.yaw, depth = depth, actor = car.actor })
			end
		end
	end
	table.sort(seen, function(a, b)
		return a.depth < b.depth
	end)

	local actors: { any } = { me }
	local roles: { [string]: number } = { me = 1 }
	local cars: { { any } } = {}
	local filler: { { number } } = {}
	if choice.m == "selfie" then
		local role = "me"
		if carActor ~= me then
			table.insert(actors, carActor)
			roles.ride = #actors
			role = "ride"
		end
		table.insert(cars, { role, round(offset), 0, 0 })
	end
	local full = math.max(0, maxCars or CAM.MaxCars)
	local players, npcs = 0, 0
	for _, car in seen do
		local actor = car.actor
		if #cars < full + (if choice.m == "selfie" then 1 else 0) and type(actor) == "table" then
			local role
			if actor.k == "p" then
				players += 1
				role = if roles.them == nil then "them" else "p" .. players
			else
				npcs += 1
				role = "n" .. npcs
			end
			table.insert(actors, actor)
			roles[role] = #actors
			table.insert(cars, { role, round(car.x), round(car.z), round(car.yaw) })
		elseif #filler < CAM.MaxFiller then
			table.insert(filler, { round(car.x), round(car.z) })
		end
	end

	return {
		actors = actors,
		roles = roles,
		x = { snap = { m = choice.m, f = vec(from), t = vec(to), c = cars, q = filler } },
	}
end

--------------------------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------------------------

local function finite(value: any, limit: number): number?
	if type(value) ~= "number" or value ~= value or math.abs(value) > limit then
		return nil
	end
	return value
end

local function readVec(list: any): Vector3?
	if type(list) ~= "table" then
		return nil
	end
	local x, y, z = finite(list[1], 400), finite(list[2], 100), finite(list[3], 400)
	if not x or not y or not z then
		return nil
	end
	return Vector3.new(x, y, z)
end

local stageCache = setmetatable({}, { __mode = "k" }) :: { [any]: any }

-- The snap's Stage (PhoneCatalog's Stage shape), or nil if the post carries no usable snap.
function PhoneSnap.stageFor(post: any): any
	local extra = if type(post) == "table" and type(post.x) == "table" then post.x else nil
	local snap = extra and extra.snap
	if type(snap) ~= "table" then
		return nil
	end
	local cached = stageCache[snap]
	if cached then
		return cached
	end
	local from, to = readVec(snap.f), readVec(snap.t)
	if not from or not to or (to - from).Magnitude < 0.5 then
		return nil
	end
	-- Stage skips background cars standing between the camera and its subject spot. On the back
	-- camera that spot sits just in front of the lens, so no car in the jam ahead is ever skipped.
	local ahead = from + (to - from).Unit * 3
	local cars: { any } = {}
	local roleSeen: { [string]: boolean } = {}
	for index, entry in (if type(snap.c) == "table" then snap.c else {}) do
		if index > CAM.MaxCars + 1 then
			break
		end
		if type(entry) == "table" and type(entry[1]) == "string" and #entry[1] <= 8 and not roleSeen[entry[1]] then
			local x, z, yaw = finite(entry[2], 60), finite(entry[3], 620), finite(entry[4], 360)
			if x and z and yaw and z <= CAM.RoadBehind and z >= CAM.RoadAhead then
				roleSeen[entry[1]] = true
				table.insert(cars, { role = entry[1], x = x, y = 0, z = z, yaw = yaw })
			end
		end
	end
	local filler: { Vector3 } = {}
	for index, entry in (if type(snap.q) == "table" then snap.q else {}) do
		if index > CAM.MaxFiller then
			break
		end
		if type(entry) == "table" then
			local x, z = finite(entry[1], 60), finite(entry[2], 620)
			if x and z and z <= CAM.RoadBehind and z >= CAM.RoadAhead then
				table.insert(filler, Vector3.new(x, 0, z))
			end
		end
	end
	local stage = {
		cars = cars,
		filler = filler,
		stickers = {},
		from = from,
		to = to,
		shots = shotList,
		-- What the scenery may not stand in front of: your car on a selfie, else where you aimed.
		subject = if snap.m == "selfie" then (if roleSeen.ride then "ride" else "me") else nil,
		subjectAt = if snap.m == "selfie" then nil else Vector3.new(ahead.X, 0, ahead.Z),
	}
	stageCache[snap] = stage
	return stage
end

return PhoneSnap
