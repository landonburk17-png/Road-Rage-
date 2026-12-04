--[[
	WorldVenues: builds the planned world's one-off places: the two parking garages (whose OUT
	doors ParkadeService feeds NPC cars from), the drive-in cinema, the marina and the farmstead.
	A helper for WorldParcels, which places each one from shared/WorldPlan's Specials.

	Why these exist: parking with no reason to be there was the scatter's worst habit. A garage is
	parking with a reason you can watch (cars leave it for the on-ramp you're crawling past), and
	the drive-in is a car park pointed at a screen that shows the jam it is hiding from.

	Kinds[kind] has the same shape as WorldBuildings.Kinds, and builders get the same parcel frame
	(see the header there): base on the ground at the parcel's middle looking at its street, -Z
	toward the street, +X to the right, spec = { w, d, name, variant, zone, options }.
	`build` parents its parts to `model` and returns how many parked cars it placed (Kit.car, so
	WorldParcels can trim them for the part budget). It obeys WorldParcels' hints on the spec:
	`lean` (1 or more: no parked cars) and `carsLeft`.

	spec.options this module reads (all optional):
	  ParkingGarage  outDoorX, inDoorX   where the two 14-wide openings are along the front (x)
	                 apronReach          studs from the front wall out to the street's asphalt
	  DriveIn        entrance            "right" (default) or "left": which side the road is on
	                 marquee             the marquee's second line
	                 driveReach          studs from the parcel edge out to the road's asphalt
	  Marina         water               "right" (default) or "left": which side the river is on
	  Farmstead      driveReach          as the drive-in's

	The parking garage is the only venue with a job beyond being looked at:
	  - The model is tagged RoadRageGarage and carries LastOut (server time a car last left), which
	    ParkadeController reads on each device to lift the "ArmOut" boom arm.
	  - A part named "Door" (tagged RoadRageGarageDoor, invisible, LookVector out at the street)
	    marks the OUT opening's threshold. ParkadeService registers it with TrafficService.
	  - Everything an NPC car drives through or over on its way out (the floor, the front wall, the
	    invisible door blockers, the apron) is in Kit.garageGroup(): solid to players, so a garage
	    is never a way off the street, and nothing to NPC cars, which are steered and would snag.
	  - Nothing may stand in the bay behind the OUT opening (14 wide, 11 high, Garages.DoorDepth
	    deep plus a car length): that is where a car appears, behind the black curtain.

	Heights are above the ground top. Solid parts are structure only (walls, decks, columns,
	bodies); everything else is detail. Night: strips, the stair glass and the "P" cube glow, the
	drive-in screen never does (it is a RoadRageBillboard with Screen = true, like the stadium's,
	so WorldController cycles the live jam lines on it). Nothing is a RoadRageLamp.

	Must not require WorldBuilder, TrafficService or CityService (TrafficService requires
	WorldBuilder, which requires WorldParcels, which requires this).
]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldPlan = require(Shared:WaitForChild("WorldPlan"))
local Kit = require(script.Parent:WaitForChild("WorldKit"))
local WorldBuildings = require(script.Parent:WaitForChild("WorldBuildings"))

local WorldVenues = {}

local PLAN = Config.World.Plan
local GARAGES = Config.City.Garages
local COLORS = WorldPlan.Colors
local PALETTES = WorldPlan.Palettes
local NAMES = WorldPlan.Names
local FENCE = WorldPlan.Fence

local MAT = Enum.Material

local STREET_TOP = PLAN.StreetTop
local PAD_THICKNESS = 0.6
-- A drive that runs out to a street lies a hair under the street's own asphalt, so where the two
-- overlap the street wins instead of flickering.
local DRIVE_TOP = STREET_TOP - 0.05

local SIGN_BOARD = Color3.fromRGB(38, 40, 48) -- dark, so white letters read by day and by night
local DECK = Color3.fromRGB(168, 166, 160)
local SPANDREL = Color3.fromRGB(214, 210, 200)
local WALL = Color3.fromRGB(150, 148, 144)
local CURTAIN = Color3.fromRGB(12, 12, 14)
local SAFETY_YELLOW = COLORS.CentreLine
local BOOTH = Color3.fromRGB(226, 222, 208)
local BARN_RED = Color3.fromRGB(170, 45, 40)
local BARN_ROOF = Color3.fromRGB(70, 60, 55)
local SILO = Color3.fromRGB(200, 200, 195)
local SILO_DOME = Color3.fromRGB(150, 155, 160)
local TRACTOR = Color3.fromRGB(52, 120, 60)
local TYRE = Color3.fromRGB(30, 30, 32)
local TRUNK = Color3.fromRGB(110, 80, 55)
local HULLS = { Color3.fromRGB(236, 236, 232), Color3.fromRGB(60, 110, 170), Color3.fromRGB(190, 60, 50) }

export type ParcelSpec = {
	w: number,
	d: number,
	name: string?,
	variant: string?,
	zone: string?,
	options: { [string]: any }?,
}

--------------------------------------------------------------------------------------------------
-- Small helpers (the same three boxes WorldBuildings is made of)
--------------------------------------------------------------------------------------------------

-- A solid box. `y` is its underside above the frame (so a body standing on the ground is y = 0).
local function solid(model: Instance, frame: CFrame, name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.part(model, name, Vector3.new(sx, sy, sz), frame * CFrame.new(x, y + sy / 2, z), color, material)
end

-- The same box as something you only look at.
local function deco(model: Instance, frame: CFrame, name: string, sx: number, sy: number, sz: number, x: number, y: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.detail(solid(model, frame, name, sx, sy, sz, x, y, z, color, material))
end

-- Flat ground cover whose top is `top` above the frame.
local function ground(model: Instance, frame: CFrame, name: string, sx: number, sz: number, x: number, top: number, z: number, color: Color3, material: Enum.Material?): Part
	return Kit.pad(model, name, Vector3.new(sx, PAD_THICKNESS, sz), frame * CFrame.new(x, top - PAD_THICKNESS / 2, z), color, material)
end

-- Text on a board. TextScaled stops at 100 px, so the pixel density comes from the height of one
-- line: a tall board gets fewer pixels per stud and its letters still fill it.
local function letter(board: BasePart, faces: { Enum.NormalId }, text: string, lineHeight: number, color: Color3?)
	local pixels = math.clamp(math.floor(96 / lineHeight), 4, 16)
	for _, face in faces do
		Kit.sign(board, face, text, color, nil, nil, pixels)
	end
end

local BACK = { Enum.NormalId.Back }
local BOTH = { Enum.NormalId.Front, Enum.NormalId.Back }

local function option(spec: ParcelSpec, key: string): any
	local options = spec.options
	if options then
		return options[key]
	end
	return nil
end

local function tree(model: Instance, frame: CFrame, x: number, z: number, rng: Random)
	local height = rng:NextNumber(7, 10)
	Kit.detail(Kit.cylinder(model, "Trunk", height, 1.4, frame * CFrame.new(x, 0, z), TRUNK, MAT.Wood))
	local crown = rng:NextNumber(10, 13)
	Kit.detail(Kit.ball(model, "Leaves", crown, frame * CFrame.new(x, height + crown * 0.3, z), Kit.pick(PALETTES.Leaves, rng), MAT.Grass))
end

-- How many of `want` parked cars this venue may place. WorldParcels trims afterwards anyway (it
-- counts ParkedCar parts); obeying its hints here saves building cars only to destroy them.
local function carAllowance(spec: ParcelSpec, want: number): number
	if option(spec, "cars") == false or ((spec :: any).lean or 0) >= 1 then
		return 0
	end
	local left = (spec :: any).carsLeft
	if typeof(left) == "number" then
		return math.max(0, math.min(want, left))
	end
	return want
end

-- The first `count` of 1..n in random order.
local function draw(n: number, count: number, rng: Random): { number }
	local list = table.create(n)
	for i = 1, n do
		list[i] = i
	end
	for i = n, 2, -1 do
		local j = rng:NextInteger(1, i)
		list[i], list[j] = list[j], list[i]
	end
	local out = {}
	for i = 1, math.min(count, n) do
		out[i] = list[i]
	end
	return out
end

--------------------------------------------------------------------------------------------------
-- Parking garage
--------------------------------------------------------------------------------------------------

local DECK_HEIGHT = 12 -- floor to floor
local DECKS = 3 -- the top one is the roof deck
local DOOR_WIDTH = 14
local DOOR_HEIGHT = DECK_HEIGHT - 1 -- up to the first deck's underside
local WALL_THICKNESS = 0.8
local TOWER = 12 -- the stair tower's footprint, at the rear left corner
local RAMP_BAY = 16 -- the right end is ramps, not stalls
local CITY_KERB = 0.6 -- DemoMapBuilder's sidewalks stand this far above the street's asphalt

local function buildParkingGarage(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	local w, d = spec.w, spec.d
	local front, back = -d / 2, d / 2
	local left, right = -w / 2, w / 2
	local name = spec.name or NAMES.GarageSouth
	local group = Kit.garageGroup()
	local outX = option(spec, "outDoorX") or -15
	local inX = option(spec, "inDoorX") or 15
	-- The front wall stands a little back from the downtown sidewalk (the lot line); the apron
	-- covers that strip and the sidewalk, out to the asphalt.
	local reach = option(spec, "apronReach") or (6 + Config.City.SidewalkWidth)
	-- The floor is level with the downtown sidewalk, which stands on the street, not on the ground:
	-- the street's surface is at Config.Demo.Origin's height and the base is on the ground.
	local floorTop = math.clamp(Config.Demo.Origin.Y + CITY_KERB - base.Position.Y, PLAN.SidewalkTop, 2)
	local roofTop = DECKS * DECK_HEIGHT

	local function inGroup(p: BasePart): BasePart
		p.CollisionGroup = group
		return p
	end

	-- Floor and decks.
	inGroup(solid(model, base, "Floor", w, floorTop, d, 0, 0, 0, DECK, MAT.Concrete))
	for level = 1, DECKS do
		solid(model, base, "Deck", w, 1, d, 0, level * DECK_HEIGHT - 1, 0, DECK, MAT.Concrete)
	end

	-- Columns: five along each long face. None lands in a door (the openings are between them).
	for _, z in { front + 1, back - 1 } do
		for k = 0, 4 do
			local x = left + 1 + (w - 2) * k / 4
			local inDoor = z < 0 and (math.abs(x - outX) < DOOR_WIDTH / 2 + 1 or math.abs(x - inX) < DOOR_WIDTH / 2 + 1)
			if not inDoor then
				solid(model, base, "Column", 2, roofTop, 2, x, 0, z, WALL, MAT.Concrete)
			end
		end
	end

	-- Spandrels: a 4-stud band round every deck (a parapet from 1 below the deck top to 3 above).
	-- The rear ones face the jam and carry the name; they stop at the stair tower.
	local rearWidth = w - TOWER
	local rearX = TOWER / 2
	for level = 1, DECKS do
		local y = level * DECK_HEIGHT - 1
		local frontBand = solid(model, base, "Spandrel", w, 4, 0.6, 0, y, front + 0.3, SPANDREL, MAT.Concrete)
		local rearBand = solid(model, base, "Spandrel", rearWidth, 4, 0.6, rearX, y, back - 0.3, SPANDREL, MAT.Concrete)
		solid(model, base, "Spandrel", 0.6, 4, d - 1.2, left + 0.3, y, 0, SPANDREL, MAT.Concrete)
		solid(model, base, "Spandrel", 0.6, 4, d - 1.2, right - 0.3, y, 0, SPANDREL, MAT.Concrete)
		Kit.sign(rearBand, Enum.NormalId.Back, name, COLORS.GarageBlade, nil, nil, 6)
		if level == DECKS then
			Kit.sign(frontBand, Enum.NormalId.Front, name, COLORS.GarageBlade, nil, nil, 6)
		end
		-- A strip of light under each deck's rear edge: the garage reads as lit floors at night.
		local strip = deco(model, base, "DeckLight", rearWidth - 10, 0.3, 0.6, rearX, y - 0.3, back - 1.4, COLORS.LampHead)
		Kit.glow(strip, COLORS.DeckStripNight)
	end

	-- Ground floor walls. The front is three pieces round the two openings; NPC cars leaving
	-- swing close to them, so they are in the garage group (players still bounce off).
	solid(model, base, "Wall", w, DOOR_HEIGHT, WALL_THICKNESS, 0, 0, back - WALL_THICKNESS / 2, WALL, MAT.Concrete)
	solid(model, base, "Wall", WALL_THICKNESS, DOOR_HEIGHT, d - 2 * WALL_THICKNESS, left + WALL_THICKNESS / 2, 0, 0, WALL, MAT.Concrete)
	solid(model, base, "Wall", WALL_THICKNESS, DOOR_HEIGHT, d - 2 * WALL_THICKNESS, right - WALL_THICKNESS / 2, 0, 0, WALL, MAT.Concrete)
	local lowDoor, highDoor = math.min(outX, inX), math.max(outX, inX)
	local edges = { left, lowDoor - DOOR_WIDTH / 2, lowDoor + DOOR_WIDTH / 2, highDoor - DOOR_WIDTH / 2, highDoor + DOOR_WIDTH / 2, right }
	for k = 1, 5, 2 do
		local from, to = edges[k], edges[k + 1]
		if to - from > 0.5 then
			inGroup(solid(model, base, "FrontWall", to - from, DOOR_HEIGHT, WALL_THICKNESS, (from + to) / 2, 0, front + WALL_THICKNESS / 2, WALL, MAT.Concrete))
		end
	end

	-- The black curtain hides the bay where a car appears, so it rolls out of the dark instead of
	-- popping in. Detail: the car drives straight through it.
	local curtainWidth = (highDoor - lowDoor) + DOOR_WIDTH + 4
	deco(model, base, "Curtain", curtainWidth, DOOR_HEIGHT, 0.2, (lowDoor + highDoor) / 2, 0, front + 14, CURTAIN)

	-- Door blockers: invisible, solid to players and nothing to NPC cars. Without them an opened
	-- exit gate would make each garage a way to park a car where the patrol can't see the road.
	for _, x in { outX, inX } do
		local blocker = inGroup(solid(model, base, "DoorBlocker", DOOR_WIDTH, DOOR_HEIGHT, 1, x, 0, front + 0.5, WALL))
		blocker.Transparency = 1
		blocker.CanQuery = false
		blocker.CastShadow = false
	end

	-- Ramps between the floors, at the right end. Nobody drives them: they are there to be seen
	-- through the open sides.
	local rampAngle = math.rad(16.7)
	for level = 1, DECKS do
		local tilt = if level % 2 == 1 then rampAngle else -rampAngle
		local cframe = base * CFrame.new(right - RAMP_BAY / 2 - 1, (level - 0.5) * DECK_HEIGHT, 0) * CFrame.Angles(tilt, 0, 0)
		Kit.detail(Kit.part(model, "Ramp", Vector3.new(14, 1, 40), cframe, DECK, MAT.Concrete))
	end

	-- Stair tower at the rear left corner, a hair proud of the walls so their faces don't fight.
	local towerX, towerZ = left + TOWER / 2 - 0.2, back - TOWER / 2 + 0.2
	local towerHeight = roofTop + 8
	solid(model, base, "StairTower", TOWER, towerHeight, TOWER, towerX, 0, towerZ, SPANDREL, MAT.Concrete)
	local glass = deco(model, base, "StairGlass", 3, roofTop, 0.3, towerX, 4, back + 0.35, COLORS.WindowDay, MAT.Glass)
	Kit.glow(glass)

	-- The blue "P" stands on the tower, so it shows from the jam and from the street.
	Kit.detail(Kit.cylinder(model, "BladePole", 6, 1, base * CFrame.new(towerX, towerHeight, towerZ), COLORS.Steel, MAT.Metal))
	local cube = deco(model, base, "Blade", 6, 6, 6, towerX, towerHeight + 6, towerZ, COLORS.GarageBlade)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back, Enum.NormalId.Left, Enum.NormalId.Right } do
		Kit.sign(cube, face, NAMES.GarageBlade, COLORS.White, nil, nil, 16)
	end
	Kit.glow(cube, COLORS.GarageBladeNight)

	-- Roof lights.
	for _, x in { -w / 4, w / 4 } do
		Kit.lightPole(model, base * CFrame.new(x, roofTop, 0), 12)
	end

	-- The apron: the garage floor carried out over the strip and the downtown sidewalk to the
	-- asphalt. It stands on the ground, so there is no gap under it where the sidewalk stops.
	local apronWidth = (highDoor - lowDoor) + DOOR_WIDTH + 4
	local apronX = (lowDoor + highDoor) / 2
	local apron = inGroup(solid(model, base, "Apron", apronWidth, floorTop + 0.02, reach, apronX, 0, front - reach / 2, COLORS.Concrete, MAT.Concrete))
	apron.CastShadow = false

	-- Boom gates on the apron, a post on each opening's outer side. ParkadeController lifts ArmOut
	-- about its pivot (at the post) when a car leaves; LiftSign is the way "up" turns.
	local outward = if outX <= inX then -1 else 1 -- the side of the OUT door away from the IN door
	local armLength = DOOR_WIDTH - 1
	for _, gate in { { name = "ArmOut", x = outX, side = outward }, { name = "ArmIn", x = inX, side = -outward } } do
		local postX = gate.x + gate.side * (DOOR_WIDTH / 2 + 0.5)
		deco(model, base, "GatePost", 1.2, 4.4, 1.2, postX, floorTop, front - 3, SAFETY_YELLOW, MAT.Metal)
		local arm = deco(model, base, gate.name, armLength, 0.4, 0.4, postX - gate.side * (armLength / 2 + 0.6), floorTop + 3.4, front - 3, COLORS.White)
		arm.PivotOffset = CFrame.new(gate.side * armLength / 2, 0, 0)
		arm:SetAttribute("LiftSign", -gate.side)
	end

	-- Parked cars along the rear edge of the upper decks, nose to the parapet, where the jam sees
	-- them: eight on each covered deck and four up on the roof.
	local stalls = math.max(1, math.floor((w - TOWER - RAMP_BAY - 2) / PLAN.StallWidth))
	local firstX = left + TOWER + 1 + ((w - TOWER - RAMP_BAY - 2) - stalls * PLAN.StallWidth) / 2 + PLAN.StallWidth / 2
	local wanted = {}
	for level = 1, DECKS do
		local count = if level == DECKS then 4 else stalls
		for _, stall in draw(stalls, count, rng) do
			table.insert(wanted, { level = level, stall = stall })
		end
	end
	local cars = carAllowance(spec, #wanted)
	for i = 1, cars do
		local spot = wanted[i]
		local x = firstX + (spot.stall - 1) * PLAN.StallWidth
		local yaw = math.pi + math.rad(rng:NextNumber(-3, 3))
		Kit.car(model, base * CFrame.new(x, spot.level * DECK_HEIGHT, back - 9.5) * CFrame.Angles(0, yaw, 0), rng)
	end

	-- The door marker: where the OUT opening meets the street side, looking out at the street.
	local door = Kit.detail(Kit.part(model, "Door", Vector3.new(DOOR_WIDTH, 1, 1), base * CFrame.new(outX, floorTop, front), WALL))
	door.Transparency = 1
	CollectionService:AddTag(door, Kit.Tags.GarageDoor)

	model:SetAttribute("LastOut", 0)
	model:SetAttribute("GarageName", name)
	CollectionService:AddTag(model, Kit.Tags.Garage)
	return cars
end

--------------------------------------------------------------------------------------------------
-- Drive-in cinema
--------------------------------------------------------------------------------------------------

local SCREEN_W, SCREEN_H = 64, 30
local SCREEN_BOTTOM = 12
local ROWS = { 10, 40, 70, 100 } -- studs south of the screen
local ROW_PITCH = 14 -- between cars in a row (each has a speaker post beside it)

local function buildDriveIn(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	local w, d = spec.w, spec.d
	local front, back = -d / 2, d / 2
	local name = spec.name or NAMES.DriveIn
	-- The road is on one side (the parcel looks at its own screen, not at a street).
	local side = if option(spec, "entrance") == "left" then -1 else 1
	local reach = option(spec, "driveReach") or 22

	-- Two gravel pads side by side: one of 230 x 200 would pass for ground (150 or more both ways)
	-- and get trees planted on it.
	local halves = {}
	for _, sx in { -1, 1 } do
		table.insert(halves, ground(model, base, "Gravel", w / 2, d, sx * w / 4, STREET_TOP, 0, COLORS.Gravel, MAT.Sand))
	end

	-- The screen, at the street edge of the parcel and facing back across it (and, past the
	-- fence, at the raised highway). A billboard with Screen = true: each device cycles the same
	-- live lines the stadium screen shows. Never glow-tagged: Neon would wash the text out.
	local screenZ = front + 8
	local board = solid(model, base, "Screen", SCREEN_W, SCREEN_H, 2, 0, SCREEN_BOTTOM, screenZ, COLORS.Screen)
	local label = Kit.sign(board, Enum.NormalId.Back, name, COLORS.ScreenText, nil, 700, 4)
	label.Parent:SetAttribute("Screen", true)
	CollectionService:AddTag(label, Kit.Tags.Billboard)
	for _, x in { -SCREEN_W / 2 + 8, SCREEN_W / 2 - 8 } do
		solid(model, base, "ScreenLeg", 2, SCREEN_BOTTOM, 2, x, 0, screenZ, COLORS.Steel, MAT.Metal)
		-- A brace leaning on the back of the board from the ground behind it.
		local foot = Vector3.new(x, 0, screenZ - 7)
		local top = Vector3.new(x, SCREEN_BOTTOM + SCREEN_H * 0.6, screenZ - 1)
		local middle = (foot + top) / 2
		local cframe = base * CFrame.lookAt(middle, top)
		Kit.detail(Kit.part(model, "ScreenBrace", Vector3.new(1.2, 1.2, (top - foot).Magnitude), cframe, COLORS.Steel, MAT.Metal))
	end
	deco(model, base, "ScreenFrame", SCREEN_W - 4, 1.5, 1, 0, SCREEN_BOTTOM + SCREEN_H / 2, screenZ - 1.5, COLORS.Steel, MAT.Metal)

	-- Projection hut and snack bar, behind the last row and in line with the screen.
	local hutZ = screenZ + ROWS[#ROWS] + 28
	local hutColor = Kit.pick(PALETTES.ShopBody, rng)
	solid(model, base, "SnackBar", 24, 10, 16, 0, 0, hutZ, hutColor, MAT.Brick)
	deco(model, base, "SnackBarRoof", 26, 0.8, 18, 0, 10, hutZ, COLORS.White)
	-- The projection window always shows a light (odds 1): it is the one thing running the film.
	Kit.window(model, base * CFrame.new(0, 6.5, hutZ - 8.1), Vector3.new(6, 2.5, 0.3), rng, 1)
	local snackSign = deco(model, base, "SnackSign", 16, 3, 0.4, 0, 10.8, hutZ + 8.8, SIGN_BOARD)
	letter(snackSign, BACK, NAMES.Snacks, 3)
	local strip = deco(model, base, "SignStrip", 16, 0.3, 0.3, 0, 13.8, hutZ + 8.8, Kit.pick(PALETTES.Shop, rng))
	Kit.glow(strip)

	-- Ticket booth and its arm at the entrance, and a drive out to the road.
	local edge = side * w / 2
	local entryZ = back - 40
	ground(model, base, "Drive", reach + 6, 24, edge + side * (reach / 2 - 3), DRIVE_TOP, entryZ, COLORS.Gravel, MAT.Sand)
	solid(model, base, "TicketBooth", 6, 9, 6, edge - side * 8, 0, entryZ - 14, BOOTH)
	deco(model, base, "BoothRoof", 8, 0.6, 8, edge - side * 8, 9, entryZ - 14, Kit.pick(PALETTES.Shop, rng))
	deco(model, base, "GatePost", 1, 4.2, 1, edge - side * 8, 0, entryZ - 10, SAFETY_YELLOW, MAT.Metal)
	deco(model, base, "GateArm", 0.4, 0.4, 18, edge - side * 8, 3.6, entryZ - 0.5, COLORS.White)

	-- Marquee beside the road, on the far side of the entrance from the screen. Both faces: one
	-- reads from the road, the other from the highway behind.
	local marqueeX, marqueeZ = edge - side * 28, back - 8
	for _, x in { marqueeX - 12, marqueeX + 12 } do
		Kit.detail(Kit.cylinder(model, "MarqueePost", 10, 1.2, base * CFrame.new(x, 0, marqueeZ), COLORS.Steel, MAT.Metal))
	end
	local marquee = deco(model, base, "Marquee", 30, 8, 1, marqueeX, 10, marqueeZ, SIGN_BOARD)
	letter(marquee, BOTH, name .. "\n" .. (option(spec, "marquee") or NAMES.Marquee), 4)
	local marqueeStrip = deco(model, base, "SignStrip", 30, 0.4, 0.4, marqueeX, 18, marqueeZ, COLORS.ScreenText)
	Kit.glow(marqueeStrip)

	-- A fence along the side away from the road and behind the screen. Pieces stay under 150 long.
	for _, z in { front + d / 4, back - d / 4 } do
		deco(model, base, "Fence", FENCE.thickness, FENCE.height, d / 2, -edge + side * FENCE.thickness / 2, 0, z, COLORS.Fence, MAT.WoodPlanks)
	end
	for _, x in { -w / 4, w / 4 } do
		deco(model, base, "Fence", w / 2, FENCE.height, FENCE.thickness, x, 0, front + FENCE.thickness / 2, COLORS.Fence, MAT.WoodPlanks)
	end

	-- Rows: a painted line behind each row and a dot where each speaker post would stand. Cars
	-- face the screen. Every slot is listed, then filled at random.
	local slots = {}
	local paint = { {}, {} } -- rects per gravel half, in that half's own frame
	local perRow = math.floor((w - 30) / ROW_PITCH)
	local firstX = -(perRow - 1) * ROW_PITCH / 2
	for _, south in ROWS do
		local z = screenZ + south
		for half = 1, 2 do
			table.insert(paint[half], { 0, z + 8.5, w / 2 - 12, 0 })
		end
		for k = 0, perRow - 1 do
			local x = firstX + k * ROW_PITCH
			table.insert(slots, { x = x, z = z })
			local half = if x < 0 then 1 else 2
			local centre = if half == 1 then -w / 4 else w / 4
			table.insert(paint[half], { x + ROW_PITCH / 2 - centre, z - 4, 1, 1, SAFETY_YELLOW })
		end
	end
	for half = 1, 2 do
		Kit.paint(halves[half], paint[half])
	end
	-- Busy like the car parks (Plan.CarFill), but never more than one lot's share of the budget.
	local cars = carAllowance(spec, math.min(math.round(#slots * PLAN.CarFill[2]), PLAN.LotCarCap))
	for _, index in draw(#slots, cars, rng) do
		local slot = slots[index]
		Kit.car(model, base * CFrame.new(slot.x, STREET_TOP, slot.z) * CFrame.Angles(0, math.rad(rng:NextNumber(-3, 3)), 0), rng)
	end
	cars = math.min(cars, #slots)

	-- Dim poles at the corners, so the screen stays the brightest thing in the lot.
	for _, corner in { Vector3.new(-1, 0, -1), Vector3.new(1, 0, -1), Vector3.new(-1, 0, 1), Vector3.new(1, 0, 1) } do
		local at = Vector3.new(corner.X * (w / 2 - 5), 0, corner.Z * (d / 2 - 5))
		Kit.lightPole(model, base * CFrame.lookAt(at, Vector3.zero), 18, COLORS.DriveInLampNight)
	end
	return cars
end

--------------------------------------------------------------------------------------------------
-- Marina
--------------------------------------------------------------------------------------------------

local DOCK_LENGTH = 36
local WATER_DROP = 2 -- WorldBuilder's river surface is this far below the banks

local function buildMarina(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	local w, d = spec.w, spec.d
	local front = -d / 2
	local side = if option(spec, "water") == "left" then -1 else 1
	local edge = side * w / 2

	ground(model, base, "Gravel", w, d, 0, STREET_TOP, 0, COLORS.Gravel, MAT.Sand)

	-- Boathouse on the landward side, its door toward the water.
	local houseX, houseZ = -side * (w / 2 - 14), d / 2 - 12
	local color = Kit.pick(PALETTES.House, rng)
	solid(model, base, "Boathouse", 20, 10, 14, houseX, 0, houseZ, color, MAT.WoodPlanks)
	Kit.gable(model, base * CFrame.new(houseX, 10, houseZ), 19.8, 14, Kit.pick(PALETTES.Roof, rng))
	deco(model, base, "BoathouseDoor", 0.3, 7, 8, houseX + side * 10.1, 0, houseZ, COLORS.White, MAT.WoodPlanks)
	Kit.window(model, base * CFrame.new(houseX, 5.5, houseZ - 7.1), Vector3.new(5, 3.5, 0.3), rng)

	-- Two docks out over the water on posts, and a concrete slip between them.
	local dockStart = edge - side * 4
	local dockMid = dockStart + side * DOCK_LENGTH / 2
	local dockZs = { -d / 4, d / 4 }
	for _, z in dockZs do
		deco(model, base, "Dock", DOCK_LENGTH, 0.6, 6, dockMid, STREET_TOP, z, COLORS.Fence, MAT.WoodPlanks)
		for _, along in { 0.45, 0.95 } do
			for _, across in { -2.6, 2.6 } do
				local x = dockStart + side * DOCK_LENGTH * along
				Kit.detail(Kit.cylinder(model, "DockPost", 8, 0.9, base * CFrame.new(x, -6, z + across), TRUNK, MAT.Wood))
			end
		end
	end
	local slip = Kit.part(model, "Slip", Vector3.new(16, 0.6, 12), base * CFrame.new(edge + side * 6, -0.6, 0) * CFrame.Angles(0, 0, -side * math.rad(10)), COLORS.Concrete, MAT.Concrete)
	Kit.detail(slip)

	-- Moored boats: a hull and a little cabin, riding on the water beside the docks.
	local function boat(cframe: CFrame, hull: Color3)
		Kit.detail(Kit.part(model, "Boat", Vector3.new(4.5, 1.8, 11), cframe * CFrame.new(0, 0.9, 0), hull))
		Kit.detail(Kit.part(model, "BoatCabin", Vector3.new(3.4, 1.5, 4), cframe * CFrame.new(0, 2.55, 1), COLORS.White))
	end
	local moorings = {
		{ x = dockStart + side * 22, z = dockZs[1] - 6 },
		{ x = dockStart + side * 30, z = dockZs[1] + 6 },
		{ x = dockStart + side * 26, z = dockZs[2] + 6 },
	}
	for i, spot in moorings do
		boat(base * CFrame.new(spot.x, -WATER_DROP - 0.5, spot.z) * CFrame.Angles(0, math.rad(90 + rng:NextNumber(-6, 6)), 0), HULLS[(i - 1) % #HULLS + 1])
	end

	-- A boat on its trailer, waiting for the slip.
	local trailerAt = base * CFrame.new(-side * 4, STREET_TOP, 4) * CFrame.Angles(0, math.rad(90), 0)
	Kit.detail(Kit.part(model, "Trailer", Vector3.new(4, 0.5, 13), trailerAt * CFrame.new(0, 1.2, 0), COLORS.Steel, MAT.Metal))
	Kit.detail(Kit.part(model, "Boat", Vector3.new(4.5, 1.8, 11), trailerAt * CFrame.new(0, 2.35, 0), Kit.pick(HULLS, rng)))

	-- The sign faces the street, and a light for the slip.
	Kit.detail(Kit.cylinder(model, "SignPost", 7, 0.6, base * CFrame.new(-side * 10, 0, front + 4), COLORS.Steel, MAT.Metal))
	local board = deco(model, base, "Sign", 14, 3.5, 0.5, -side * 10, 7, front + 4, COLORS.NameBlade)
	letter(board, BOTH, spec.name or NAMES.BoatRamp, 3.5)
	Kit.lightPole(model, base * CFrame.new(edge - side * 8, 0, 0) * CFrame.Angles(0, -side * math.rad(90), 0), 16)
	return 0
end

--------------------------------------------------------------------------------------------------
-- Farmstead
--------------------------------------------------------------------------------------------------

local HOUSE_LOT_W = PLAN.HouseLot
local HOUSE_LOT_D = PLAN.HouseDepth

local function buildFarmstead(model: Model, base: CFrame, spec: ParcelSpec, rng: Random): number
	local w, d = spec.w, spec.d
	local front, back = -d / 2, d / 2
	local reach = option(spec, "driveReach") or 16
	local cars = 0

	-- The farmhouse is a cottage from the same builder as the suburb's, on the left of the yard.
	-- No back fence (the paddock is behind it), and its car is the pickup below.
	local house = WorldBuildings.Kinds.House
	if house then
		local houseBase = base * CFrame.new(-w / 2 + HOUSE_LOT_W / 2, 0, front + HOUSE_LOT_D / 2)
		local houseSpec = {
			w = HOUSE_LOT_W,
			d = HOUSE_LOT_D,
			variant = "Cottage",
			zone = spec.zone,
			options = { backFence = false, drivewayCars = false, apronReach = reach },
		}
		;(houseSpec :: any).lean = (spec :: any).lean
		house.build(model, houseBase, houseSpec, rng)
	end

	-- Barn and silo on the right (the scatter's barn: the body is 22 along X and 16 along Z).
	local barnX, barnZ = w / 2 - 22, back - 20
	local barnW, barnD, barnH = 22, 16, 12
	solid(model, base, "Barn", barnW, barnH, barnD, barnX, 0, barnZ, BARN_RED, MAT.WoodPlanks)
	Kit.gable(model, base * CFrame.new(barnX, barnH, barnZ), barnW - 0.1, barnD + 1.2, BARN_ROOF)
	deco(model, base, "BarnDoor", 7, 8, 0.3, barnX, 0, barnZ - barnD / 2 - 0.1, COLORS.White, MAT.WoodPlanks)
	local siloX, siloZ = w / 2 - 6, back - 10
	local siloHeight = rng:NextNumber(20, 28)
	Kit.cylinder(model, "Silo", siloHeight, 8, base * CFrame.new(siloX, 0, siloZ), SILO, MAT.Metal)
	Kit.detail(Kit.ball(model, "Dome", 8, base * CFrame.new(siloX, siloHeight, siloZ), SILO_DOME, MAT.Metal))

	-- A gravel drive from the road to the barn door.
	local driveFrom, driveTo = front - reach - 1, barnZ - barnD / 2
	ground(model, base, "Drive", 10, driveTo - driveFrom, barnX, DRIVE_TOP, (driveFrom + driveTo) / 2, COLORS.Gravel, MAT.Sand)

	-- Paddock behind the house: four rails.
	local px, pz, pw, pd = -w / 2 + 24, back - 14, 40, 22
	for _, z in { pz - pd / 2, pz + pd / 2 } do
		deco(model, base, "PaddockFence", pw, 3.5, 0.4, px, 0, z, COLORS.White, MAT.WoodPlanks)
	end
	for _, x in { px - pw / 2, px + pw / 2 } do
		deco(model, base, "PaddockFence", 0.4, 3.5, pd, x, 0, pz, COLORS.White, MAT.WoodPlanks)
	end

	-- A tractor by the barn (body, cab, and one fat cylinder for the rear wheels).
	local tractor = base * CFrame.new(barnX - 16, 0, barnZ - 4) * CFrame.Angles(0, math.rad(rng:NextNumber(-25, 25)), 0)
	deco(model, tractor, "Tractor", 3, 2.4, 7, 0, 1.6, -1, TRACTOR, MAT.Metal)
	deco(model, tractor, "TractorCab", 3, 3.2, 3, 0, 4, 1.6, TRACTOR, MAT.Metal)
	Kit.detail(Kit.part(model, "TractorWheels", Vector3.new(5, 4.6, 4.6), tractor * CFrame.new(0, 2.3, 1.8), TYRE, nil, Enum.PartType.Cylinder))

	-- The pickup on the drive, nose to the barn.
	if carAllowance(spec, 1) > 0 then
		Kit.car(model, base * CFrame.new(barnX, DRIVE_TOP, front + 14) * CFrame.Angles(0, math.pi + math.rad(rng:NextNumber(-3, 3)), 0), rng)
		cars = 1
	end

	if ((spec :: any).lean or 0) < 2 then
		tree(model, base, w / 2 - 8, front + 10, rng)
		tree(model, base, -w / 2 + 6, back - 30, rng)
	end
	return cars
end

--------------------------------------------------------------------------------------------------
-- Kinds
--------------------------------------------------------------------------------------------------

-- `width` and `depth` are the sizes each venue was designed for (WorldPlan's Specials give the
-- real ones in spec.w / spec.d, and the builders follow those).
WorldVenues.Kinds = {
	ParkingGarage = { width = { 110, 110 }, depth = 56, build = buildParkingGarage },
	DriveIn = { width = { 230, 230 }, depth = 200, build = buildDriveIn },
	Marina = { width = { 70, 70 }, depth = 60, build = buildMarina },
	Farmstead = { width = { 90, 90 }, depth = 80, build = buildFarmstead },
}

-- The depth of the empty bay a garage keeps behind its OUT door, for anything that checks it.
WorldVenues.GarageDoorDepth = GARAGES.DoorDepth

return WorldVenues
