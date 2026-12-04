--[[
	StreetTrafficController: local cars on the planned town's side streets. Landon (2026-12-04):
	"every road having cars and connecting to the main loop". He chose visual traffic with gated
	joins: the side streets stay scenery, never RoadNetwork roads, and each one that points at the
	loop ends at a closed gate in front of the jam's barrier (WorldParcels "Gated joins").

	Where the streets are comes from the server once, as one attribute on
	ReplicatedStorage.RoadRageWorld: SideStreets, written by WorldParcels.fill (format and end codes
	are in WorldParcels "SideStreets"). Each piece becomes a closed circuit on this device: the
	right-hand lane out (a quarter of the width right of the centreline), a turn at the far end, the
	other lane back, a turn at the near end. A bulb's turn circles the bulb; a dead end's is a tight
	U-turn short of the end; at a gate the car stops, waits a moment, then turns back; at an open
	end (off the ground's edge, far from any player) the car fades out through its turn.

	Cars only exist on streets within Config.World.StreetTraffic.Radius of the camera, fade out
	toward that radius, keep their distance from the car ahead and slow for turns. They are local
	copies (anchored, no collision, no queries, no touches) moved with one BulkMoveTo a frame, so
	nothing goes over the network and nothing can hit a player. The near streets are looked for
	every CheckSeconds; the Heartbeat runs only while some street has cars.
]]

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))

local StreetTraffic = {}

local W = Config.World
local CFG = W.StreetTraffic
local PLAN = W.Plan

-- End codes, as WorldParcels writes them.
local END_TURN, END_BULB, END_GATE, END_OPEN = 0, 1, 2, 3

local CAR_LENGTH = 13 -- WorldKit.car's body, so a moving car is the same car as a parked one
local CAR_HALF = CAR_LENGTH / 2
local GATE_CLEAR = 2 -- studs between a waiting car's nose and the gate's arm
local BULB_INSET = 8 -- a car circles a bulb this far inside its asphalt edge
local ARC_POINTS = 10 -- points on each turn's half circle
local OPEN_FADE = 14 -- studs a car takes to fade out before an open end's turn (and back in after)
local SPAWN_FADE = 1.5 -- seconds a new car takes to fade in
local LEAVE_FADE = 1 -- seconds a car takes to fade out when its street is given up
local LOOK = 3 -- studs behind and ahead of a car that its heading is taken from
local NO_ONE_AHEAD = 1e9

local BODY_SIZE, BODY_UP = Vector3.new(6.5, 2, 13), 1.6 -- WorldKit.car
local CABIN_SIZE, CABIN_OFFSET = Vector3.new(6, 1.7, 7), Vector3.new(0, 3.45, 0.8)
local LIGHT_SIZE = Vector3.new(5.2, 0.45, 0.15)
local HEAD_OFFSET = Vector3.new(0, 1.8, -CAR_LENGTH / 2 - 0.05)
local TAIL_OFFSET = Vector3.new(0, 1.9, CAR_LENGTH / 2 + 0.05)
local HEAD_DAY, HEAD_NIGHT = Color3.fromRGB(205, 205, 195), Color3.fromRGB(255, 244, 214)
local TAIL_DAY, TAIL_NIGHT = Color3.fromRGB(110, 25, 25), Color3.fromRGB(255, 40, 40)
local GLASS = WorldPlan.Colors.DarkGlass

type Span = { from: number, to: number }
type Car = {
	parts: { BasePart },
	base: { number }, -- each part's own transparency at full view
	offsets: { CFrame },
	d: number, -- distance round its circuit
	v: number,
	cruise: number,
	fade: number, -- 0..1: fading in when new, out when leaving
	alpha: number, -- last transparency share written
	shown: boolean,
	served: number?, -- the stop it last waited at (cleared once it is well past)
	waitUntil: number?,
	waitStop: number?,
	facing: Vector3,
}
type Circuit = {
	line: { Vector3 }, -- the centreline, for "is it near the camera"
	points: { Vector3 }, -- the circuit, closed (the last point is the first again)
	dist: { number },
	length: number,
	lane: number, -- one way's length
	turns: { Span },
	stops: { number },
	fades: { Span },
	cars: { Car },
	leaving: boolean,
	want: number,
}

local circuits: { Circuit } = {}
local pool: { Car } = {}
local folder: Folder? = nil
local heartbeat: RBXScriptConnection? = nil
local rng = Random.new()
local isNight = false
local share = 1

--------------------------------------------------------------------------------------------------
-- Geometry
--------------------------------------------------------------------------------------------------

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function rightOf(dir: Vector3): Vector3
	return dir:Cross(Vector3.yAxis) -- the same as WorldParcels: driving north (-Z), right is east (+X)
end

-- A centreline with its running distances (flat), so points along it can be found by distance.
local function measure(points: { Vector3 }): { number }
	local dist = { 0 }
	for i = 2, #points do
		dist[i] = dist[i - 1] + flat(points[i] - points[i - 1]).Magnitude
	end
	return dist
end

-- The segment a distance falls in (binary search), and how far along it.
local function locate(dist: { number }, s: number): (number, number)
	local lo, hi = 1, #dist - 1
	while lo < hi do
		local mid = (lo + hi + 1) // 2
		if dist[mid] <= s then
			lo = mid
		else
			hi = mid - 1
		end
	end
	local span = dist[lo + 1] - dist[lo]
	return lo, if span > 1e-6 then math.clamp((s - dist[lo]) / span, 0, 1) else 0
end

local function pointAt(points: { Vector3 }, dist: { number }, s: number): (Vector3, Vector3)
	local i, t = locate(dist, s)
	local a, b = points[i], points[i + 1]
	local dir = flat(b - a)
	return a:Lerp(b, t), if dir.Magnitude > 1e-6 then dir.Unit else Vector3.zAxis
end

-- The lane `offset` studs right of the centreline from distance s0 to s1 (s1 < s0 runs backward,
-- and then "right" is the right of the way it runs). Corners are mitred.
local function lanePoints(line: { Vector3 }, dist: { number }, s0: number, s1: number, offset: number): { Vector3 }
	local out = {}
	local backward = s1 < s0
	local sign = if backward then -1 else 1
	local function add(s: number)
		local p, dir = pointAt(line, dist, s)
		table.insert(out, p + rightOf(dir) * offset * sign)
	end
	add(s0)
	local first, last, step = 2, #line - 1, 1
	if backward then
		first, last, step = #line - 1, 2, -1
	end
	for i = first, last, step do
		local s = dist[i]
		if (not backward and s > s0 + 0.1 and s < s1 - 0.1) or (backward and s < s0 - 0.1 and s > s1 + 0.1) then
			local inDir = flat(line[i] - line[i - 1])
			local outDir = flat(line[i + 1] - line[i])
			if inDir.Magnitude > 1e-6 and outDir.Magnitude > 1e-6 then
				local n = rightOf(inDir.Unit) + rightOf(outDir.Unit)
				if n.Magnitude > 1e-3 then
					n = n.Unit
					local miter = math.min(offset / math.max(n:Dot(rightOf(inDir.Unit)), 0.5), offset * 2)
					table.insert(out, line[i] + n * miter * sign)
				end
			end
		end
	end
	add(s1)
	return out
end

-- A half circle from the right of `dir` round to its left, ahead of `centre`.
local function arc(centre: Vector3, dir: Vector3, radius: number): { Vector3 }
	local out = {}
	local right = rightOf(dir)
	for k = 0, ARC_POINTS do
		local a = math.pi * k / ARC_POINTS
		table.insert(out, centre + right * (radius * math.cos(a)) + dir * (radius * math.sin(a)))
	end
	return out
end

-- How one end is turned: the lane stops at `trim` from the end, and the turn's centre and radius.
local function endTurn(line: { Vector3 }, dist: { number }, atEnd: boolean, kind: number, offset: number): (number, Vector3, number, Vector3)
	local length = dist[#dist]
	local endPoint = if atEnd then line[#line] else line[1]
	local _, endDir = pointAt(line, dist, if atEnd then length else 0)
	local out = if atEnd then endDir else -endDir
	if kind == END_BULB then
		local radius = math.max(offset, PLAN.BulbRadius - BULB_INSET)
		return radius, endPoint, radius, out
	end
	local back = CAR_HALF + (if kind == END_GATE then GATE_CLEAR else 0)
	local trim = back + offset
	local centre = pointAt(line, dist, if atEnd then length - trim else trim)
	return trim, centre, offset, out
end

local function append(list: { Vector3 }, points: { Vector3 })
	for _, p in points do
		local last = list[#list]
		if not last or (p - last).Magnitude > 0.05 then
			table.insert(list, p)
		end
	end
end

local function buildCircuit(width: number, kind0: number, kind1: number, raw: { Vector3 }): Circuit?
	local line = {}
	append(line, raw)
	for i = #line, 2, -1 do
		if flat(line[i] - line[i - 1]).Magnitude < 0.2 then
			table.remove(line, i)
		end
	end
	if #line < 2 then
		return nil
	end
	local dist = measure(line)
	local length = dist[#dist]
	local offset = width / 4
	local trim0, centre0, radius0, out0 = endTurn(line, dist, false, kind0, offset)
	local trim1, centre1, radius1, out1 = endTurn(line, dist, true, kind1, offset)
	local s0, s1 = trim0, length - trim1
	if s1 - s0 < CAR_LENGTH then
		return nil -- too short to drive
	end
	local points = {}
	local turns, stops, fades = {}, {}, {}
	append(points, lanePoints(line, dist, s0, s1, offset))
	local laneEnd = #points
	local arc1 = arc(centre1, out1, radius1)
	append(points, arc1)
	local arc1End = #points
	append(points, lanePoints(line, dist, s1, s0, offset))
	local backEnd = #points
	append(points, arc(centre0, out0, radius0))
	append(points, { points[1] }) -- closed
	local d = measure(points)
	local total = d[#d]
	-- Turns (and a bulb's run-in) are slow; a gate's stop is where its turn starts.
	local turn1: Span = { from = d[laneEnd], to = d[math.min(arc1End + 1, #d)] }
	local turn0: Span = { from = d[backEnd], to = total }
	table.insert(turns, turn1)
	table.insert(turns, turn0)
	if kind1 == END_GATE then
		table.insert(stops, d[laneEnd])
	end
	if kind0 == END_GATE then
		table.insert(stops, d[backEnd])
	end
	if kind1 == END_OPEN then
		table.insert(fades, turn1)
	end
	if kind0 == END_OPEN then
		table.insert(fades, turn0)
	end
	return {
		line = line,
		points = points,
		dist = d,
		length = total,
		lane = s1 - s0,
		turns = turns,
		stops = stops,
		fades = fades,
		cars = {},
		leaving = false,
		want = 0,
	}
end

--------------------------------------------------------------------------------------------------
-- Cars
--------------------------------------------------------------------------------------------------

local function newPart(name: string, size: Vector3, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.Size = size
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Transparency = 1
	p.Parent = folder
	return p
end

local function paintLights(car: Car)
	if not CFG.Lights then
		return
	end
	local head, tail = car.parts[3], car.parts[4]
	head.Material = if isNight then Enum.Material.Neon else Enum.Material.SmoothPlastic
	head.Color = if isNight then HEAD_NIGHT else HEAD_DAY
	tail.Material = if isNight then Enum.Material.Neon else Enum.Material.SmoothPlastic
	tail.Color = if isNight then TAIL_NIGHT else TAIL_DAY
end

local function acquire(): Car
	local car = table.remove(pool)
	if not car then
		local palette = WorldPlan.Palettes.ParkedCar
		local parts = {
			newPart("StreetCar", BODY_SIZE, palette[rng:NextInteger(1, #palette)]),
			newPart("StreetCarCabin", CABIN_SIZE, GLASS, Enum.Material.Glass),
		}
		local offsets = { CFrame.new(0, BODY_UP, 0), CFrame.new(CABIN_OFFSET) }
		if CFG.Lights then
			table.insert(parts, newPart("StreetCarHead", LIGHT_SIZE, HEAD_DAY))
			table.insert(parts, newPart("StreetCarTail", LIGHT_SIZE, TAIL_DAY))
			table.insert(offsets, CFrame.new(HEAD_OFFSET))
			table.insert(offsets, CFrame.new(TAIL_OFFSET))
		end
		local base = table.create(#parts, 0)
		car = {
			parts = parts,
			base = base,
			offsets = offsets,
			d = 0,
			v = 0,
			cruise = 0,
			fade = 0,
			alpha = 0,
			shown = false,
			served = nil,
			waitUntil = nil,
			waitStop = nil,
			facing = Vector3.zAxis,
		}
	end
	local c = car :: Car
	c.served, c.waitUntil, c.waitStop = nil, nil, nil
	c.fade, c.alpha, c.shown = 0, 0, false
	c.cruise = rng:NextNumber(CFG.Speed[1], CFG.Speed[2])
	c.v = c.cruise * 0.5
	paintLights(c)
	return c
end

local function hide(car: Car)
	for _, p in car.parts do
		p.Transparency = 1
	end
	car.shown = false
	car.alpha = 0
end

local function release(car: Car)
	hide(car)
	table.insert(pool, car)
end

local function maxCars(): number
	return math.max(1, math.floor(CFG.MaxCars * share))
end

--------------------------------------------------------------------------------------------------
-- Driving
--------------------------------------------------------------------------------------------------

local function inSpan(span: Span, d: number): boolean
	return d >= span.from and d <= span.to
end

local function wrapAhead(from: number, to: number, length: number): number
	return (to - from) % length
end

local function drive(circuit: Circuit, dt: number, now: number)
	local cars = circuit.cars
	local n = #cars
	local length = circuit.length
	for i, car in cars do
		local gap = NO_ONE_AHEAD
		if n > 1 then
			local ahead = cars[i % n + 1]
			gap = wrapAhead(car.d, ahead.d, length) - CAR_LENGTH
		end
		local target = car.cruise
		-- The car ahead: stop Gap behind its bumper, braking at Brake.
		target = math.min(target, math.sqrt(2 * CFG.Brake * math.max(0, gap - CFG.Gap)))
		-- Turns: slow to TurnSpeed on them, and brake in time for the next one.
		for _, span in circuit.turns do
			if inSpan(span, car.d) then
				target = math.min(target, CFG.TurnSpeed)
			else
				local toTurn = wrapAhead(car.d, span.from, length)
				target = math.min(target, math.sqrt(CFG.TurnSpeed * CFG.TurnSpeed + 2 * CFG.Brake * toTurn))
			end
		end
		-- Gates: stop at the arm, wait, then go on round the turn.
		local stopAt: number? = nil
		if car.waitUntil then
			if now >= car.waitUntil then
				car.served = car.waitStop
				car.waitUntil, car.waitStop = nil, nil
			else
				target = 0
				car.v = 0
			end
		end
		if not car.waitUntil then
			for index, stop in circuit.stops do
				local toStop = wrapAhead(car.d, stop, length)
				if car.served == index then
					if toStop > 5 and toStop < length / 2 then
						car.served = nil -- well past it: the next time round it stops again
					end
				elseif toStop < length / 2 then
					target = math.min(target, math.sqrt(2 * CFG.Brake * math.max(0, toStop - 0.3)))
					if car.v * dt >= toStop - 0.05 or (toStop < 0.5 and car.v < 1) then
						stopAt = stop
						car.waitStop = index
					end
				end
			end
		end
		if stopAt then
			car.d = stopAt
			car.v = 0
			car.waitUntil = now + rng:NextNumber(CFG.GatePause[1], CFG.GatePause[2])
		else
			if target > car.v then
				car.v = math.min(target, car.v + CFG.Accel * dt)
			else
				-- Hard braking is allowed (three times Brake), so a car never runs into the one ahead.
				car.v = math.max(target, car.v - CFG.Brake * 3 * dt)
			end
			local step = math.min(car.v * dt, math.max(0, gap - 0.5))
			car.d = (car.d + step) % length
		end
		-- Fading in when new, out when its street is given up.
		if circuit.leaving then
			car.fade = math.max(0, car.fade - dt / LEAVE_FADE)
		elseif car.fade < 1 then
			car.fade = math.min(1, car.fade + dt / SPAWN_FADE)
		end
	end
end

local function openFade(circuit: Circuit, d: number): number
	local alpha = 1
	for _, span in circuit.fades do
		if inSpan(span, d) then
			return 0
		end
		local before = wrapAhead(d, span.from, circuit.length)
		local after = wrapAhead(span.to, d, circuit.length)
		alpha = math.min(alpha, math.clamp(math.min(before, after) / OPEN_FADE, 0, 1))
	end
	return alpha
end

local moveParts: { BasePart } = {}
local moveFrames: { CFrame } = {}

local function render(circuit: Circuit, eye: Vector3)
	for _, car in circuit.cars do
		local position = pointAt(circuit.points, circuit.dist, car.d)
		local distance = flat(position - eye).Magnitude
		local alpha = car.fade * math.clamp((CFG.Radius - distance) / CFG.FadeBand, 0, 1) * openFade(circuit, car.d)
		if alpha < 0.02 then
			if car.shown then
				hide(car)
			end
		else
			local behind = pointAt(circuit.points, circuit.dist, (car.d - LOOK) % circuit.length)
			local ahead = pointAt(circuit.points, circuit.dist, (car.d + LOOK) % circuit.length)
			local heading = flat(ahead - behind)
			if heading.Magnitude > 1e-3 then
				car.facing = heading.Unit
			end
			local frame = CFrame.lookAt(position, position + car.facing)
			for k, p in car.parts do
				table.insert(moveParts, p)
				table.insert(moveFrames, frame * car.offsets[k])
			end
			if not car.shown or math.abs(alpha - car.alpha) > 0.04 or (alpha >= 0.999 and car.alpha < 0.999) then
				for k, p in car.parts do
					p.Transparency = 1 - (1 - car.base[k]) * alpha
				end
				car.alpha = alpha
				car.shown = true
			end
		end
	end
end

local function stopHeartbeat()
	if heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

local function step(dt: number)
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local eye = camera.CFrame.Position
	local now = os.clock()
	dt = math.min(dt, 0.1) -- a hitch must not throw cars through each other
	local any = false
	for _, circuit in circuits do
		if #circuit.cars > 0 then
			any = true
			drive(circuit, dt, now)
			render(circuit, eye)
			if circuit.leaving and circuit.cars[1].fade <= 0 then
				for _, car in circuit.cars do
					release(car)
				end
				circuit.cars = {}
				circuit.leaving = false
			end
		end
	end
	if #moveParts > 0 then
		workspace:BulkMoveTo(moveParts, moveFrames, Enum.BulkMoveMode.FireCFrameChanged)
		table.clear(moveParts)
		table.clear(moveFrames)
	end
	if not any then
		stopHeartbeat()
	end
end

local function startHeartbeat()
	if not heartbeat then
		heartbeat = RunService.Heartbeat:Connect(function(dt)
			local ok, err = pcall(step, dt)
			if not ok then
				stopHeartbeat()
				table.clear(moveParts)
				table.clear(moveFrames)
				warn("[RoadRage] Street traffic: " .. tostring(err))
			end
		end)
	end
end

--------------------------------------------------------------------------------------------------
-- Which streets have cars
--------------------------------------------------------------------------------------------------

local function lineDistance(line: { Vector3 }, p: Vector3): number
	local best = math.huge
	for i = 1, #line - 1 do
		local a, b = flat(line[i]), flat(line[i + 1])
		local ab = b - a
		local lengthSq = ab:Dot(ab)
		local t = if lengthSq < 1e-6 then 0 else math.clamp((flat(p) - a):Dot(ab) / lengthSq, 0, 1)
		best = math.min(best, (flat(p) - (a + ab * t)).Magnitude)
	end
	return best
end

local function populate(circuit: Circuit, count: number)
	circuit.leaving = false
	local spacing = circuit.length / count
	for k = 1, count do
		local car = acquire()
		-- Evenly spread with a little jitter, in order round the circuit (cars never overtake, so
		-- the order they start in is the order they keep).
		car.d = ((k - 1) * spacing + rng:NextNumber(0, spacing * 0.4)) % circuit.length
		table.insert(circuit.cars, car)
	end
end

local function check()
	local camera = workspace.CurrentCamera
	if not camera or #circuits == 0 then
		return
	end
	local eye = camera.CFrame.Position
	local near = {}
	local fading = 0 -- cars on streets now out of range, still there while they fade out
	for _, circuit in circuits do
		local distance = lineDistance(circuit.line, eye)
		if distance < CFG.Radius then
			table.insert(near, { circuit = circuit, distance = distance })
		else
			circuit.want = 0
			fading += #circuit.cars
		end
	end
	table.sort(near, function(a, b)
		return a.distance < b.distance
	end)
	-- The nearest streets get their cars first, until MaxCars is spent. MaxCars must be a real cap
	-- (it bounds the per-frame drive / render / BulkMoveTo work, and is halved on phones), so cars
	-- that already exist are charged as they are: those still fading out of range first, then a
	-- populated street at its real count (it keeps the cars it has), or nothing if they no longer
	-- fit, so it fades out through `leaving` and frees its share.
	local budget = math.max(maxCars() - fading, 0)
	for _, entry in near do
		local circuit = entry.circuit
		local want = math.clamp(math.floor(circuit.lane * 2 / 100 * CFG.PerHundred + 0.5), 1, CFG.MaxPerStreet)
		local have = #circuit.cars
		if have > 0 then
			want = if have <= budget then have else 0
		else
			want = math.min(want, budget)
		end
		budget -= want
		circuit.want = want
	end
	local any = false
	for _, circuit in circuits do
		if circuit.want > 0 then
			if #circuit.cars == 0 then
				populate(circuit, circuit.want)
			else
				circuit.leaving = false -- came back into range while fading out: fade back in
			end
		elseif #circuit.cars > 0 then
			circuit.leaving = true
		end
		if #circuit.cars > 0 then
			any = true
		end
	end
	if any then
		startHeartbeat()
	end
end

--------------------------------------------------------------------------------------------------
-- Reading the streets
--------------------------------------------------------------------------------------------------

local function clearAll()
	for _, circuit in circuits do
		for _, car in circuit.cars do
			release(car)
		end
	end
	circuits = {}
end

local function parse(text: string)
	clearAll()
	for chunk in string.gmatch(text, "[^;]+") do
		local n = {}
		for value in string.gmatch(chunk, "[^,]+") do
			table.insert(n, tonumber(value))
		end
		if #n >= 9 and (#n - 3) % 3 == 0 and n[1] and n[2] and n[3] then
			local raw = {}
			local ok = true
			for i = 4, #n, 3 do
				if not (n[i] and n[i + 1] and n[i + 2]) then
					ok = false
					break
				end
				table.insert(raw, Vector3.new(n[i], n[i + 1], n[i + 2]))
			end
			if ok then
				local circuit = buildCircuit(n[1], n[2], n[3], raw)
				if circuit then
					table.insert(circuits, circuit)
				end
			end
		end
	end
end

function StreetTraffic.start(_controllers)
	if not (W.Enabled and CFG and CFG.Enabled) then
		return
	end
	share = if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then 0.5 else 1
	pcall(function()
		local level = UserSettings().GameSettings.SavedQualityLevel
		if level ~= Enum.SavedQualitySetting.Automatic and level.Value <= 3 then
			share = 0.5
		end
	end)
	task.spawn(function()
		local data = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
		if not data or data:GetAttribute("Enabled") == false then
			return
		end
		-- SideStreets is written while the world builds.
		while data:GetAttribute("Built") ~= true do
			task.wait(1)
		end
		local root = Instance.new("Folder")
		root.Name = "RoadRageStreetTraffic" -- made on this device, so nothing in it replicates
		root.Parent = workspace
		folder = root
		isNight = Lighting:GetAttribute("RoadRageNight") == true
		Lighting:GetAttributeChangedSignal("RoadRageNight"):Connect(function()
			isNight = Lighting:GetAttribute("RoadRageNight") == true
			for _, circuit in circuits do
				for _, car in circuit.cars do
					paintLights(car)
				end
			end
			for _, car in pool do
				paintLights(car)
			end
		end)
		local function read()
			local text = data:GetAttribute("SideStreets")
			local ok, err = pcall(parse, if typeof(text) == "string" then text else "")
			if not ok then
				warn("[RoadRage] Street traffic: couldn't read SideStreets: " .. tostring(err))
			end
		end
		read()
		data:GetAttributeChangedSignal("SideStreets"):Connect(read)
		while true do
			task.wait(CFG.CheckSeconds)
			local ok, err = pcall(check)
			if not ok then
				warn("[RoadRage] Street traffic: " .. tostring(err))
			end
		end
	end)
end

return StreetTraffic
