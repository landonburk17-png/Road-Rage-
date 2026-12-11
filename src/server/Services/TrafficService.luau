--[[
	TrafficService: server-side NPC traffic.

	Map setup (see README): Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN, each lane a folder
	of waypoint parts named 1, 2, 3 ... sitting on the road surface. Lane1 = leftmost lane.
	RoadNetwork loads them; roads may curve, climb, cross over themselves and run through tunnels.

	How it works
	  - Every NPC car is a 1-D simulation (lane, distance s, speed v) driven by the Intelligent
	    Driver Model, so jams, phantom slowdowns and brake-check shockwaves emerge on their own.
	  - That simulation steers a physical, server-owned car through AlignPosition/AlignOrientation,
	    so clients see smooth motion and players can physically ram NPCs (rams cause "crashes").
	  - Player cars are obstacles inside the simulation: NPCs follow, tailgate, brake-check and
	    cut off real players.
	  - Cars only exist in a "traffic bubble" around drivers, so the server stays cheap.
	  - Jam mode (Config.Jam.Enabled): traffic is packed bumper to bumper and every NPC's speed is
	    capped by a stop-and-go wave that rolls backwards up the road, out of phase per lane.
	    openEscape() makes the cars ahead of a player pull aside, so they can DRIVE AWAY.
	  - Courtesy (Config.Jam.Yield*): drift toward the next lane and the NPC beside you there slides
	    over and holds back, so the jam always leaves you room to move around.
	  - Traffic wall (Config.Wall): on the main road every player is boxed in. The car in front
	    rolls with the jam, one car sits behind, and a solid column holds each lane beside them. The
	    wall opens only for a match being brought together (openWall), DRIVE AWAY / Rage Mode
	    (openEscape), a Siren or a Nitro. Players side by side share a pocket: a few lanes of open
	    road around them, walled in the same way. It replaces courtesy yielding for boxed players.
	  - partLane() / paceAhead() / crawlSpeedAt() are the tools MatchService uses to bring two
	    "looking to chat" players together. Everything works in lane distance (s, one axis shared by
	    every lane of a road: see RoadNetwork), never world axes, so it follows whatever shape the
	    road takes.
	  - Loop roads (road.loop, lane.path.loop: the main road is a ring). The frames, see LaneMath:
	      * STORED s is canonical, in [0, L): car.s, track.s, lastJamSpots.s, blocker.s, a bubble
	        window's `from`, box.refS. Writers are LaneMath.project / wrap, and spawnCar / fillSlot /
	        pickSpawn (which wrap).
	      * Unwrapped on purpose, never stored as a position and never compared raw with a canonical
	        s: blocker.sEnd (= s + length), a window's `to`, every box-frame value inside buildBox /
	        updateWalls, clearUpTo / partLane ranges, the output of LaneMath.near, alias entries' .s.
	      * car.toOffset is a small signed delta.
	      * Never subtract or compare two lane distances raw: use LaneMath.delta / ahead / near /
	        inSpan, or predS / ghostS / spanNear / inWindow below. The one exception: a car and its
	        own leader / leaderB / follower entry, before it advances (buildOccupancy lists what is
	        near the seam again one lap on and one lap back, so those are already in the car's frame).
	      * Occupancy lists hold alias entries (entry.alias): read them, never act on them.
	    On a road that isn't a loop every helper is plain arithmetic, so open roads are untouched.
	  - Downtown (roads with Kind Ramp or Street): lighter traffic with its own budget
	    (Config.City), only while a driver is near, and never part of the jam (no stop-and-go cap, no
	    fender bender). At the end of a lane a car carries on along lane.links: it turns round the
	    corner onto the crossing street, runs off a ramp into a street, or merges from an on-ramp into
	    the highway, waiting for a gap (the car behind the gap holds back to let it in). Downtown has
	    its own car budget, so it never takes cars from the jam (or the jam from it).
	    Districts: every ramp and street belongs to a city (road.district, Config.City.Districts:
	    Downtown, Uptown). Each district is a budget of its own (its MaxCars) and switches on only
	    while a driver is within City.TrafficRadius of one of its roads, so a second city costs
	    nothing while nobody is near it. Without Districts (an old Config) or a District attribute,
	    every ramp and street is one "Downtown" budget of City.MaxCars, exactly as before.
	    Gated exits get cars only past their gate (gateS + City.GateSpawnMargin on), so they're seen
	    driving into the city but never queue at the gate or beside the jam.
	    setSignal() holds NPCs at a stop line: CityService uses it for traffic lights and exit gates.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local NpcCarBody = require(script.Parent:WaitForChild("NpcCarBody"))
local CityFlow = require(script.Parent:WaitForChild("CityFlow"))
local WorldBuilder = require(script.Parent:WaitForChild("WorldBuilder"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local CarRig = require(script.Parent:WaitForChild("CarRig"))
local TrafficRooms = require(script.Parent:WaitForChild("TrafficRooms")) -- sealed rooms for matched players (Config.Rooms)

local TC = Config.Traffic
local JC = Config.Jam
local SSC = Config.Standstill
local WC = Config.Wall
local CITY = Config.City

-- Jam mode swaps in tighter spacing and a smaller, denser bubble.
local JAM = JC.Enabled == true
local SPACING = if JAM then JC.SpacingAverage else TC.SpacingAverage
local AHEAD_WINDOW = if JAM then JC.AheadWindow else TC.AheadWindow
local BEHIND_WINDOW = if JAM then JC.BehindWindow else TC.BehindWindow
local MIN_SPAWN_GAP = if JAM then JC.MinSpawnGapToPlayer else TC.MinSpawnGapToPlayer
local SPAWN_RADIUS = if JAM then JC.SpawnClearRadius else 30
local MAX_CARS = if JAM then JC.MaxCars else TC.MaxCars -- the jam's budget: grows with its drivers each pass (JamBudget, manage)
local MAX_CARS_HARD = math.max(TC.MaxCarsHard, MAX_CARS + 10)
local LINK_LOOKAHEAD = 60 -- studs before a road end where a car picks its way on and starts checking it
local QUEUE_SPEED = 5 -- studs/s: slower than this, a car past a junction counts as the start of a queue
local ACROSS_RANGE = 120 -- studs: how far over a junction a car going straight across looks for the car ahead
local TWO_PI = math.pi * 2
local NPC_TAG = "RoadRageNPC"
local NPC_GROUP = "RoadRageNPC"
local WALL = JAM and WC.Enabled == true
-- Players close enough to be neighbours (Config.Jam.ChatRadius) share a pocket, so no wall stands
-- between two people talking, as long as the whole group fits in one pocket (TOGETHER_RANGE end to
-- end when it forms: see updateWalls). A pocket only splits once its members are further apart than
-- its own walls allow (someone pushing forward meets the front wall first), so it never splits while
-- they're still inside it.
local TOGETHER_RANGE = math.max(WC.TogetherRange, JC.ChatRadius)
local TOGETHER_LANES = math.max(WC.TogetherLanes, math.floor(JC.ChatRadius / Config.Map.LaneWidth))
local APART_RANGE = math.max(WC.ApartRange, TOGETHER_RANGE + 10, WC.PocketLength + 2 * WC.PocketGap + 6)
-- A wall fill is spawned this far inside CaptureRange, so the next pass can still claim it after it
-- has rolled on a little.
local FILL_INSIDE = 10
-- A car pulling aside (Drive Away, a match corridor, a siren) also keeps clear of roadwork in the next
-- lane this far ahead of it: it keeps rolling while it's aside, and mustn't roll into the cones.
local SIDE_LOOKAHEAD = 40
-- Half the width of the widest host car (7 studs): roadwork's fence never lands on a car riding the
-- line beside the closed lane.
local PLAYER_HALF_WIDTH = 3.5
-- A player more than this far off their lane's centre (or out on the shoulder) is driving along that
-- side of it: cars making room for them never pull that way (lineOf, partSideFor).
local EDGE_LINE = 3.5
-- Loop lanes: occupancy entries this near the seam are also listed one lap on / back (buildOccupancy).
local SEAM_ALIAS = math.max(300, AHEAD_WINDOW)

-- Where a player is now (track.s is as old as the last updateTracks), canonical.
local function predS(track, now: number): number
	return LaneMath.wrap(track.lane.path, track.s + track.v * (now - track.at))
end

-- Where a lane-changing car is in the lane it's moving to, canonical (the s its ghost is sorted by).
local function ghostS(car): number
	return LaneMath.wrap(car.toLane.path, car.s + car.toOffset)
end

-- A blocker's stretch in the anchor's frame. blocker.s is canonical, blocker.sEnd = s + length (may pass L).
local function spanNear(ring, anchor: number, blocker): (number, number)
	if not ring.loop then
		return blocker.s, blocker.sEnd
	end
	local bs = LaneMath.near(ring, anchor, blocker.s)
	return bs, bs + (blocker.sEnd - blocker.s)
end

-- Is s inside bubble window w ({from, to}, to may pass L on a loop), widened by margin?
local function inWindow(ring, w, s: number, margin: number): boolean
	return LaneMath.inSpan(ring, s, w[1] - margin, w[2] + margin)
end

local function waveLengthOf(road): number
	local length = road.waveLength
	if not length then
		-- A ring must hold a whole number of waves, or the stop-and-go pattern tears at the seam.
		length = if road.loop then road.length / math.max(1, math.round(road.length / JC.WaveLength)) else JC.WaveLength
		road.waveLength = length
	end
	return length
end

local TrafficService = {}

-- Fires with (player) when an NPC brake-checks a player who is right behind it.
TrafficService.BrakeChecked = Instance.new("BindableEvent")

local rng = Random.new()
local roads = {} -- { { name, lanes = { lane }, length, loop (true on a ring: s is canonical in [0, length)) } }
local mainRoad = nil
local cars = {} -- see spawnCar for the fields of a car
local tracks = {} -- [Player] = { player, model, road, lane, s, v, length, at } (s canonical; "now" is predS)
-- { { id, road, laneIndex (nil = all lanes), s, sEnd, untilTime, kind, parts } }
-- On a loop s is canonical and sEnd = s + length, so sEnd may pass L: read a stretch through spanNear.
local blockers = {}
local sirens = {} -- [Player] = os.clock() time the siren ends
local drifting = {} -- [Player] = { road, line, since, centredSince }: how long they've been heading for one lane line
local densityMultiplier, densityUntil = 1, 0
local standstillFrom, standstillUntil = 0, 0 -- JamService's fender bender: the whole jam stops
local surgeUntil, surgeSpeed = 0, 0 -- ...then flows for a moment
local wallOpenUntil = {} -- [Player] = os.clock() until which their wall is open (Drive Away, match...)
local walled = {} -- [Player] = the box (or pocket) they're in right now
local pocketKey = {} -- [Player] = id of the group they were in last wall pass (pocket hysteresis)
local wallPass = 0
local liveBoxKeys = {} -- [box key] = true for every box built this pass (cars stay with their box)
local idleSince = {} -- [Player] = os.clock() since they've sat still (an idle box frees the next lanes)
local fillsThisPass = 0 -- wall-slot spawns this pass, server-wide (Config.Wall.FillPerPass)
local recycleFailed = {} -- [group] = the wall pass in which recycleFarCar last found nothing of that budget to retire
local pocketFilters = { TrafficRooms.allowedTogether } -- (a, b) -> boolean: may these two share a pocket? (addPocketFilter; a recent room LEAVE keeps two apart)
local nextId = 0
local rootFolder: Instance = workspace
local carsFolder: Instance = workspace
local templates = {} -- optional custom NPC car models: ServerStorage.RoadRage.NpcCars
local jamRoads = {} -- [road] = true: highways while the jam is on (stop-and-go cap, fender benders)
local lastJamSpots = setmetatable({}, { __mode = "k" }) -- [Player] = { road, lane, s, at }: last spot on a jam road
local hardCap = MAX_CARS_HARD -- forced spawns (paid convoys) only stop here; raised when the map has a downtown
-- Live NPCs per budget: the jam (highways) and each district (its ramps and streets: "Downtown",
-- "Uptown"...) have their own cap, so a busy city never thins the jam out, nor one city the other.
-- A car moves between them when it changes road. loadRoads adds a budget for every district on the map.
local DOWNTOWN = "Downtown" -- the district of a ramp or street that names none (and the garages')
local gateSpawnMargin: number? = nil -- Config.City.GateSpawnMargin, raised for long cars (see gateMargin)
local groupCount = { highway = 0, [DOWNTOWN] = 0 }
-- Each district's ramps and streets, and a flat box round them grown by City.TrafficRadius (from
-- loadRoads): activeDistricts only projects a driver onto a district's lanes when they're inside its
-- box, so a driver out on the loop, near no city, costs one box test per district.
local districtRoads = {} -- [group] = { road }
local districtBoxes = {} -- [group] = { minX, maxX, minZ, maxZ }
local GROUP_CAP = { highway = MAX_CARS, [DOWNTOWN] = CITY.MaxCars }
local signalBlockers = {} -- ["<road>@<s>"] = blocker: red lights and closed gates (setSignal)
-- Garage doors (the "Garage doors" section near the end of this file; numbers in Config.City.Garages).
local GARAGES = CITY.Garages
local garageDoors = {} -- [id] = { lane, s, door, start, p0, p1, p2, length }: a garage's OUT door and the street lane it feeds
local garageDoorCount = 0
local downtownReserve = 0 -- downtown slots the random top-up leaves free for garage cars (setDowntownReserve)
local nextMergeRecycle = 0 -- os.clock() before which no on-ramp merge looks for a far jam car to retire again

local function newId(): number
	nextId += 1
	return nextId
end

-- A district's car budget: Config.City.Districts[name].MaxCars, or City.MaxCars for Downtown on a
-- config without Districts.
local function districtCap(name: string): number
	local districts = CITY.Districts
	local entry = if typeof(districts) == "table" then districts[name] else nil
	if typeof(entry) == "table" and typeof(entry.MaxCars) == "number" then
		return math.max(0, entry.MaxCars)
	end
	return CITY.MaxCars
end

-- The budget a road's cars count toward: "highway", or its district. A district the Config doesn't
-- list (or no Districts at all) is Downtown, so a map can never invent an unbudgeted city.
local function groupOf(road): string
	if road.kind == "highway" then
		return "highway"
	end
	local name = road.district
	local districts = CITY.Districts
	if typeof(name) == "string" and name ~= "highway" and typeof(districts) == "table" and districts[name] ~= nil then
		return name
	end
	return DOWNTOWN
end

-- Every live NPC, whatever its budget (the forced-spawn ceiling counts them all).
local function totalCars(): number
	local total = 0
	for _, count in groupCount do
		total += count
	end
	return total
end

--------------------------------------------------------------------------------------------------
-- Map loading
--------------------------------------------------------------------------------------------------

-- Roads come from RoadNetwork (it reads the waypoints and gives all lanes of a road one
-- distance axis, so s lines up across lanes on curves).
local function loadRoads()
	RoadNetwork.load()
	roads = RoadNetwork.getRoads()
	mainRoad = RoadNetwork.getMainRoad()
	local hasCity = false
	local cityCaps = 0 -- the sum of the caps of every district on the map
	GROUP_CAP[DOWNTOWN] = districtCap(DOWNTOWN) -- (always there: garages and setDowntownReserve use it)
	local seen = {}
	local wide = {} -- districts whose streets have more than one lane each way (City.WideStreetBudget)
	districtRoads, districtBoxes = {}, {}
	for _, road in roads do
		if road.kind == "highway" then
			jamRoads[road] = if JAM then true else nil
		else
			hasCity = true
			local group = groupOf(road)
			if not seen[group] then
				seen[group] = true
				groupCount[group] = groupCount[group] or 0
				GROUP_CAP[group] = districtCap(group)
				cityCaps += GROUP_CAP[group]
				districtRoads[group] = {}
				districtBoxes[group] = { math.huge, -math.huge, math.huge, -math.huge }
			end
			table.insert(districtRoads[group], road)
			if road.kind == "street" and #road.lanes > 1 then
				wide[group] = true
			end
			local box = districtBoxes[group]
			for _, lane in road.lanes do
				for _, point in lane.path.points do
					box[1] = math.min(box[1], point.X - CITY.TrafficRadius)
					box[2] = math.max(box[2], point.X + CITY.TrafficRadius)
					box[3] = math.min(box[3], point.Z - CITY.TrafficRadius)
					box[4] = math.max(box[4], point.Z + CITY.TrafficRadius)
				end
			end
		end
	end
	for group in wide do
		local extra = math.floor(GROUP_CAP[group] * math.max(1, CITY.WideStreetBudget or 1)) - GROUP_CAP[group]
		GROUP_CAP[group] += extra
		cityCaps += extra
	end
	-- Exits NPCs take off the loop, and the junctions where the loop keeps traffic for city drivers.
	CityFlow.build(roads, function(road)
		return jamRoads[road] == true
	end)
	-- (Garage cars may take downtown a few over its cap, so the forced-spawn ceiling rises with them.)
	local garageExtra = if hasCity and GARAGES.Enabled then GARAGES.ExtraCars else 0
	hardCap = math.max(TC.MaxCarsHard, MAX_CARS + cityCaps + garageExtra + (CITY.JunctionCars or 0) + 10) -- (junction cars count too: with every budget full, paid convoys were refused)
end

local function loadTemplates()
	local folder = ServerStorage:FindFirstChild("RoadRage")
	folder = folder and folder:FindFirstChild("NpcCars")
	if not folder then
		return
	end
	for _, model in folder:GetChildren() do
		if model:IsA("Model") and model.PrimaryPart then
			table.insert(templates, model)
		else
			warn("[RoadRage] NPC car template " .. model.Name .. " needs to be a Model with a PrimaryPart")
		end
	end
end

--------------------------------------------------------------------------------------------------
-- NPC car models
--------------------------------------------------------------------------------------------------

local BODY = {
	Compact = { length = 12, width = 6, height = 2.6, cabinHeight = 2.4, cabinLength = 0.55, wheel = 1.2 },
	Sedan = { length = 15, width = 6.6, height = 2.6, cabinHeight = 2.4, cabinLength = 0.5, wheel = 1.3 },
	Sports = { length = 15, width = 6.8, height = 2.2, cabinHeight = 1.8, cabinLength = 0.42, wheel = 1.3 },
	Truck = { length = 34, width = 8, height = 3, cabinHeight = 8, cabinLength = 0, wheel = 1.8, trailer = true },
	Bus = { length = 36, width = 8, height = 3, cabinHeight = 6.5, cabinLength = 0.96, wheel = 1.8 },
}
local PAINT = {
	Color3.fromRGB(196, 40, 28),
	Color3.fromRGB(13, 105, 172),
	Color3.fromRGB(242, 243, 243),
	Color3.fromRGB(27, 42, 53),
	Color3.fromRGB(75, 151, 75),
	Color3.fromRGB(245, 205, 48),
	Color3.fromRGB(99, 95, 98),
	Color3.fromRGB(218, 133, 65),
}
local GLASS = Color3.fromRGB(35, 45, 60)
local AMBER_DIM = Color3.fromRGB(120, 70, 0)
local RED_DIM = Color3.fromRGB(110, 15, 15)

local function addPart(model: Model, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.CanCollide = solid == true
	part.CanQuery = solid == true
	part.CanTouch = false
	part.Massless = true
	part.Parent = model
	return part
end

-- Floating name tag, e.g. "👵 Sunday Driver". Makes every annoying driver instantly readable.
local function addLabel(body: BasePart, personality, height: number)
	local gui = Instance.new("BillboardGui")
	gui.Name = "DriverLabel"
	-- Sized in studs, so tags shrink with distance instead of piling up into unreadable text far
	-- down the jam (playtest 2026-12-10), capped in pixels so the car beside you doesn't get a huge one.
	gui.Size = UDim2.new(TC.LabelStudsWide or 7, 0, (TC.LabelStudsWide or 7) * 28 / 180, 0)
	gui.StudsOffset = Vector3.new(0, height, 0)
	gui.MaxDistance = TC.LabelMaxDistance or 140
	gui.LightInfluence = 0
	local text = Instance.new("TextLabel")
	text.AnchorPoint = Vector2.new(0.5, 0.5)
	text.Position = UDim2.fromScale(0.5, 0.5)
	text.Size = UDim2.fromScale(1, 1)
	local cap = Instance.new("UISizeConstraint")
	cap.MaxSize = Vector2.new(180, 28)
	cap.Parent = text
	text.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
	text.BackgroundTransparency = 0.35
	text.TextColor3 = Color3.new(1, 1, 1)
	text.Font = Enum.Font.FredokaOne
	text.TextScaled = true
	text.Text = personality.emoji .. " " .. (personality.label or personality.displayName)
	text.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = text
	gui.Parent = body
end

-- A simple blocky car facing -Z. Returns (model, body, length, heightAboveRoad).
local function buildProceduralCar(personality)
	local spec = BODY[personality.body] or BODY.Sedan
	local paint = personality.color or PAINT[rng:NextInteger(1, #PAINT)]
	local L, W, H, r = spec.length, spec.width, spec.height, spec.wheel
	local top = H / 2
	local model = Instance.new("Model")
	model.Name = "NPC_" .. personality.id

	local body = addPart(model, "Body", Vector3.new(W, H, L), CFrame.new(), paint, nil, true)
	body.Massless = false
	body.CustomPhysicalProperties = PhysicalProperties.new(1.2, 0.3, 0.2)

	if spec.trailer then
		addPart(model, "Cab", Vector3.new(W, 5.5, 7), CFrame.new(0, top + 2.75, -L / 2 + 3.5), paint, nil, true)
		addPart(model, "Windshield", Vector3.new(W - 0.6, 2.2, 0.3), CFrame.new(0, top + 3.6, -L / 2 - 0.05), GLASS, Enum.Material.Glass)
		addPart(model, "Trailer", Vector3.new(W, spec.cabinHeight, L - 8.5), CFrame.new(0, top + spec.cabinHeight / 2, 4.25), Color3.fromRGB(230, 230, 230), nil, true)
	else
		local isBus = personality.body == "Bus"
		addPart(
			model,
			"Cabin",
			Vector3.new(W * 0.92, spec.cabinHeight, L * spec.cabinLength),
			CFrame.new(0, top + spec.cabinHeight / 2, L * 0.04),
			if isBus then paint else GLASS,
			if isBus then Enum.Material.SmoothPlastic else Enum.Material.Glass,
			true
		)
		if isBus then
			addPart(model, "Windows", Vector3.new(W * 0.94, 1.8, L * 0.86), CFrame.new(0, top + 4.2, 0), GLASS, Enum.Material.Glass)
		end
	end

	for _, zSign in { -1, 1 } do
		for _, xSign in { -1, 1 } do
			local wheel = addPart(model, "Wheel", Vector3.new(1.2, r * 2, r * 2), CFrame.new(xSign * (W / 2 - 0.45), -H / 2, zSign * (L / 2 - r - 0.8)), Color3.fromRGB(25, 25, 25))
			wheel.Shape = Enum.PartType.Cylinder
		end
	end

	-- Lights. Brake lights and blinkers are animated on clients (TrafficVisualsController).
	local front, back, lightY = -L / 2 - 0.1, L / 2 + 0.1, 0.2
	for _, side in { -1, 1 } do
		local blinkerName = if side < 0 then "BlinkerL" else "BlinkerR"
		addPart(model, "Headlight", Vector3.new(1.2, 0.6, 0.2), CFrame.new(side * (W / 2 - 1.1), lightY, front), Color3.fromRGB(255, 248, 220), Enum.Material.Neon)
		addPart(model, "BrakeLight", Vector3.new(1.2, 0.6, 0.2), CFrame.new(side * (W / 2 - 1.1), lightY, back), RED_DIM)
		addPart(model, blinkerName, Vector3.new(0.5, 0.6, 0.2), CFrame.new(side * (W / 2 - 0.25), lightY, front), AMBER_DIM)
		addPart(model, blinkerName, Vector3.new(0.5, 0.6, 0.2), CFrame.new(side * (W / 2 - 0.25), lightY, back), AMBER_DIM)
	end

	for _, part in model:GetChildren() do
		if part:IsA("BasePart") and part ~= body then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = part
			weld.Parent = part
		end
	end

	if TC.ShowDriverLabels and personality.id ~= "Commuter" then
		addLabel(body, personality, top + spec.cabinHeight + 3)
	end
	return model, body, L, top + r
end

-- Uses a designer-made car from ServerStorage.RoadRage.NpcCars if any exist.
-- Templates: a Model with a PrimaryPart whose front face points forward; optional attribute
-- Body = "Sedan"/"Truck"/... to match personalities.
local function buildFromTemplate(personality)
	if #templates == 0 then
		return nil
	end
	local pool = {}
	for _, template in templates do
		if template:GetAttribute("Body") == personality.body then
			table.insert(pool, template)
		end
	end
	if #pool == 0 then
		pool = templates
	end
	local model = pool[rng:NextInteger(1, #pool)]:Clone()
	local body = model.PrimaryPart
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = false
			if part ~= body then
				part.Massless = true
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = body
				weld.Part1 = part
				weld.Parent = part
			end
		end
	end
	local boxCFrame, boxSize = model:GetBoundingBox()
	local height = body.Position.Y - (boxCFrame.Position.Y - boxSize.Y / 2)
	if TC.ShowDriverLabels and personality.id ~= "Commuter" then
		addLabel(body, personality, boxSize.Y + 2)
	end
	return model, body, math.max(boxSize.X, boxSize.Z), height
end

local function rigCar(model: Model, body: BasePart, personality)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.CollisionGroup = NPC_GROUP
		end
	end
	local attachment = Instance.new("Attachment")
	attachment.Name = "TrafficAttachment"
	attachment.Parent = body
	local mass = body:GetMass()

	local alignPosition = Instance.new("AlignPosition")
	alignPosition.Mode = Enum.PositionAlignmentMode.OneAttachment
	alignPosition.Attachment0 = attachment
	alignPosition.MaxForce = mass * workspace.Gravity * TC.PhysicsForceFactor
	alignPosition.Responsiveness = TC.PhysicsResponsiveness
	alignPosition.ApplyAtCenterOfMass = true
	alignPosition.Parent = body

	local alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOrientation.Attachment0 = attachment
	alignOrientation.MaxTorque = mass * TC.PhysicsTorquePerMass
	alignOrientation.Responsiveness = TC.PhysicsResponsiveness
	alignOrientation.Parent = body

	model.PrimaryPart = body
	model.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	model:SetAttribute("Personality", personality.id)
	model:SetAttribute("Braking", false)
	model:SetAttribute("Blinker", 0)
	model:SetAttribute("Hazard", false)
	CollectionService:AddTag(model, NPC_TAG)
	return alignPosition, alignOrientation
end

--------------------------------------------------------------------------------------------------
-- Spawning
--------------------------------------------------------------------------------------------------

-- opts (optional, garage doors only): extraCap = how far over its group's cap this spawn may go;
-- start = where the car appears instead of on the lane (a CFrame on the surface it stands on).
local function spawnCar(lane, s: number, personality, force: boolean?, opts)
	s = LaneMath.wrap(lane.path, s) -- every spawner comes through here: car.s is stored canonical
	local group = groupOf(lane.road)
	if force then
		if totalCars() >= hardCap then
			return nil
		end
	elseif
		groupCount[group] >= GROUP_CAP[group] + (if opts and opts.extraCap then opts.extraCap else 0)
		-- The server's total (JamBudget): only paid convoys go over it, and a swap (opts.overTotal: a car
		-- was just retired for this one, so the total doesn't grow).
		or (not (opts and opts.overTotal) and totalCars() >= TrafficService.jamBudget.limit())
	then
		return nil
	end
	personality = personality or DriverPersonalities.pick(rng)
	local model, body, length, height = buildFromTemplate(personality)
	if not model and TC.Bodies.Enabled then
		-- One of the collection's real bodies (NpcCarBody); the box below is only the fallback.
		local top
		model, body, length, height, top = NpcCarBody.build(personality, personality.color or PAINT[rng:NextInteger(1, #PAINT)], rng)
		if model and TC.ShowDriverLabels and personality.id ~= "Commuter" then
			addLabel(body, personality, top + 2.5)
		end
	end
	if not model then
		model, body, length, height = buildProceduralCar(personality)
	end
	local alignPosition, alignOrientation = rigCar(model, body, personality)
	local _, extents = model:GetBoundingBox() -- aligned with the body (rigCar set the PrimaryPart)
	local width = math.min(extents.X, extents.Z)
	local cframe = if opts and opts.start then opts.start * CFrame.new(0, height, 0) else LaneMath.cframeAt(lane.path, s, 0, height)
	model:PivotTo(cframe)
	alignPosition.Position = cframe.Position
	alignOrientation.CFrame = cframe
	model.Parent = carsFolder
	pcall(function()
		body:SetNetworkOwner(nil) -- the server simulates NPCs
	end)

	local now = os.clock()
	local desired = lane.speedLimit * rng:NextNumber(personality.speedFactor[1], personality.speedFactor[2])
	local car = {
		id = newId(),
		model = model,
		root = body,
		alignPos = alignPosition,
		alignOri = alignOrientation,
		personality = personality,
		length = length,
		width = width,
		height = height,
		lane = lane,
		group = group, -- which budget it counts toward (groupCount)
		s = s,
		v = desired * 0.6,
		desired = desired,
		lateral = 0,
		-- lane change
		toLane = nil,
		toOffset = 0,
		changeT = 0,
		changeDuration = TC.LaneChangeDuration,
		nextDecision = now + rng:NextNumber(TC.DecisionIntervalMin, TC.DecisionIntervalMax),
		-- behaviour timers (os.clock times)
		brakeFrom = 0,
		brakeUntil = 0,
		stallUntil = 0,
		distractedUntil = 0,
		spiteUntil = 0,
		wantsOutUntil = 0,
		zipperUntil = 0,
		noLaneChangeUntil = 0,
		crashedUntil = 0,
		sirenSlowUntil = 0,
		sirenSide = 1, -- which way it pulls over for a siren (right, unless a player or roadwork is there; 0 = stays in lane)
		rubberUntil = 0, -- Rubbernecker staring at a player alongside...
		rubberSpeed = 0, -- ...at that player's speed
		partedUntil = 0, -- pulled aside for a player's DRIVE AWAY (openEscape)
		partSide = 0, -- -1 = left, 1 = right, 0 = in lane
		partedBy = nil,
		partedAlso = nil, -- [Player] = true: took this car over while it was aside for partedBy; it waits for them too
		squeezeUntil = 0, -- leaning to one side of its lane for someone else's opening (squeezeIn)...
		squeezeFor = nil, -- ...until these players ([Player] = true) are past it
		squeezeDir = 0, -- ...toward this side (-1 / 1): a side column's box, and the opening's cars around it
		paceUntil = 0, -- held to paceSpeed (MatchService: keeps two matched players level)
		paceSpeed = 0,
		yieldUntil = 0, -- making room for a player drifting into this lane (applyCourtesy)
		yieldSide = 0, -- -1 / 1 = slide that way while yielding, 0 = stay in lane
		yieldBrake = false,
		holdUntil = 0, -- prefilled cars survive the bubble check until the player is tracked
		escort = nil, -- { box, offset, steer, lean, squeeze, front }: part of a traffic wall (see "Traffic wall")
		escortKey = nil, -- the key of the box it walls, and its place there ("front", "rear", "left", "right")
		escortRole = nil,
		escortPass = 0, -- the wall pass that last claimed it
		baseForce = nil, -- AlignPosition.MaxForce before a wall made it stronger
		flushUntil = 0, -- moving up to make room for a pocket opening behind it
		flushSpeed = 0,
		-- road ends (approachLink / handOff)
		link = nil, -- where this car goes at the end of its lane (one of lane.links)
		waitSince = nil, -- os.clock() it started waiting for its way on to clear
		turn = nil, -- rounding a corner: { p0, p1, p2, length, endS } (a curve on the new lane)
		linkBlink = false, -- blinking for a turn or a merge
		passSignal = nil, -- the amber light it was too close to stop for: it carries on through
		wobblePhase = rng:NextNumber(0, math.pi * 2),
		wobbleScale = 1, -- a Texting Driver's weave fades out while it's part of a traffic wall
		-- bookkeeping
		pinned = false, -- sabotage cars ignore the traffic bubble until expiresAt
		expiresAt = nil,
		flung = false,
		dead = false,
		braking = false,
		blinker = 0,
		hazard = false,
		leader = nil,
		leaderB = nil,
		follower = nil,
	}
	if JAM then
		car.v = math.min(car.v, JC.CrawlMax)
	end
	if personality.ghostBlinker then
		car.blinker = if rng:NextNumber() < 0.5 then -1 else 1
		model:SetAttribute("Blinker", car.blinker)
	end
	table.insert(cars, car)
	groupCount[group] += 1
	return car
end

local function despawn(car)
	if car.dead then
		return
	end
	car.dead = true
	groupCount[car.group] -= 1
	car.model:Destroy()
end

local function compact()
	local count = 0
	for i = 1, #cars do
		local car = cars[i]
		if not car.dead then
			count += 1
			cars[count] = car
		end
	end
	for i = #cars, count + 1, -1 do
		cars[i] = nil
	end
end

local function setHazard(car, on: boolean)
	if car.hazard ~= on then
		car.hazard = on
		car.model:SetAttribute("Hazard", on)
	end
end

local function setBlinker(car, value: number)
	if car.blinker ~= value then
		car.blinker = value
		car.model:SetAttribute("Blinker", value)
	end
end

--------------------------------------------------------------------------------------------------
-- Simulation
--------------------------------------------------------------------------------------------------

-- Everything in each lane (NPCs, lane-changing NPCs, players, roadblocks), sorted by distance.
-- Also links every NPC to its leader and follower.
local function buildOccupancy(now: number)
	local occupancy = {}
	for _, road in roads do
		for _, lane in road.lanes do
			occupancy[lane] = {}
		end
	end
	for _, car in cars do
		if not car.dead and not car.flung then
			car.leader, car.leaderB, car.follower = nil, nil, nil
			table.insert(occupancy[car.lane], { s = car.s, v = car.v, length = car.length, car = car })
			if car.toLane then
				table.insert(occupancy[car.toLane], { s = ghostS(car), v = car.v, length = car.length, car = car, ghost = true })
			end
			-- Just turned off the loop onto an exit (simStep): its body is still easing out of the jam
			-- lane, so the car behind there keeps it as its leader until it's half a lane over.
			local trail = car.exitTrail
			if trail then
				if math.abs(car.lateral) < Config.Map.LaneWidth * 0.5 or car.s - trail.toS > 150 then
					car.exitTrail = nil
				else
					table.insert(occupancy[trail.lane], { s = LaneMath.wrap(trail.lane.path, car.s + trail.offset), v = car.v, length = car.length, car = car, ghost = true })
				end
			end
		end
	end
	for player, track in tracks do
		-- A player out on the hard shoulder (updateTracks) isn't in the lane. They only count as a car
		-- in it while they're walled in there (their front and rear cars are out on the shoulder round
		-- them, and must keep their distance); with their wall open, nothing brakes, queues or
		-- brake-checks for a car that's beside the lane.
		if not track.shoulder or walled[player] then
			table.insert(occupancy[track.lane], {
				s = predS(track, now),
				v = track.v,
				length = track.length,
				player = player,
			})
		end
	end
	-- A roadblock is one entry as long as the stretch it closes, so no NPC merges into a coned-off
	-- lane halfway along it (it would end up stuck between the cones).
	for _, blocker in blockers do
		local length = math.max(2, blocker.sEnd - blocker.s)
		for _, lane in blocker.road.lanes do
			if blocker.laneIndex == nil or blocker.laneIndex == lane.index then
				table.insert(occupancy[lane], { s = LaneMath.wrap(lane.path, blocker.s + length / 2), v = 0, length = length, blocker = blocker })
			end
		end
	end
	for lane, sorted in occupancy do
		local list = sorted
		table.sort(list, function(a, b)
			return a.s < b.s
		end)
		if lane.path.loop and #list > 0 then
			-- A ring: list what's near the seam again one lap back (front of the list) and one lap on
			-- (end of it), so leader = list[i + 1], follower = list[i - 1] and neighbours() see across
			-- the seam with plain subtraction. Still sorted: tails < 0 <= real < L <= heads.
			local L = lane.path.length
			local R = math.min(SEAM_ALIAS, L / 2)
			local out = {}
			for _, e in list do
				if e.s + e.length / 2 > L - R then
					table.insert(out, { s = e.s - L, v = e.v, length = e.length, car = e.car, player = e.player, blocker = e.blocker, ghost = e.ghost, alias = true })
				end
			end
			table.move(list, 1, #list, #out + 1, out)
			for _, e in list do
				if e.s - e.length / 2 < R then
					table.insert(out, { s = e.s + L, v = e.v, length = e.length, car = e.car, player = e.player, blocker = e.blocker, ghost = e.ghost, alias = true })
				end
			end
			list = out
			occupancy[lane] = out -- (an existing key: legal during traversal)
		end
		-- A closed stretch is one entry sorted by its middle, so anything inside its first half (a train
		-- crossing, a convoy truck, a player dropped in) sorts before it. The cars queued at its barrier
		-- must still stop for the barrier: a closure that starts before the next entry does leads them.
		local closures = nil
		for _, entry in list do
			if entry.blocker and entry.length > 2 then
				closures = closures or {}
				table.insert(closures, entry)
			end
		end
		for i, entry in list do
			local car = entry.car
			-- (An alias is a copy for others to read: the car is linked from its real entry only.)
			if car and not entry.alias then
				local ahead = list[i + 1]
				if ahead and ahead.blocker and ahead.blocker == car.passSignal then
					-- Too close to stop when the light turned amber: it carries on through. Unless it
					-- has since stopped short of the line anyway (held for its way on, stalled) or
					-- slowed enough to stop easily: then the red holds it like everyone else.
					local room = ahead.s - ahead.length / 2 - (entry.s + car.length / 2) -- to where the entry starts
					if room > 0 and (car.v < 0.5 or room >= car.v * car.v / (2 * car.personality.decel) + 6) then
						car.passSignal = nil
					else
						ahead = list[i + 2]
					end
				end
				if ahead and ahead.alias and ahead.car == car then
					ahead = nil -- alone on the ring: the next thing ahead is itself, a lap on
				end
				if closures then
					for _, closure in closures do
						local start = closure.s - closure.length / 2
						if closure ~= ahead and start > entry.s and (ahead == nil or start < ahead.s - ahead.length / 2) then
							ahead = closure
						end
					end
				end
				if entry.ghost then
					car.leaderB = ahead
				else
					car.leader = ahead
					local behind = list[i - 1]
					if behind and behind.alias and behind.car == car then
						behind = nil
					end
					car.follower = behind
				end
			end
		end
	end
	return occupancy
end

-- Nearest entries ahead of / behind distance s in a lane list (excluding `self`).
local function neighbours(list, s: number, self)
	local ahead, behind = nil, nil
	for _, entry in list do
		if entry.car ~= self then
			if entry.s < s then
				behind = entry
			else
				ahead = entry
				break
			end
		end
	end
	return ahead, behind
end

-- Intelligent Driver Model: acceleration given speed, wish speed, bumper gap and closing speed.
local function idm(p, v: number, desired: number, gap: number, closing: number): number
	local free = 1 - (v / math.max(desired, 0.5)) ^ 4
	if gap == math.huge then
		return p.accel * free
	end
	local wanted = p.minGap + math.max(0, v * p.headway + v * closing / (2 * math.sqrt(p.accel * p.decel)))
	return p.accel * (free - (wanted / math.max(gap, 0.5)) ^ 2)
end

local function accelBehind(car, entry, desired: number, sSelf: number): number
	if not entry then
		return idm(car.personality, car.v, desired, math.huge, 0)
	end
	local gap = entry.s - sSelf - (entry.length + car.length) / 2
	return idm(car.personality, car.v, desired, gap, car.v - entry.v)
end

local function resolveKeepLane(keep: number, laneCount: number): number
	if keep < 0 then
		return math.max(1, laneCount + 1 + keep)
	end
	return math.min(keep, laneCount)
end

local function startLaneChange(car, target, now: number)
	local sTarget = LaneMath.project(target.path, car.alignPos.Position)
	car.toLane = target
	car.toOffset = LaneMath.delta(target.path, car.s, sTarget) -- a small signed step, also across the seam
	car.changeT = 0
	car.changeDuration = TC.LaneChangeDuration * (if car.personality.politeness < 0.2 then 0.6 else 1)
	setBlinker(car, if target.index < car.lane.index then -1 else 1)
	-- Merge Monsters sometimes cut in and then tap the brakes. Classic.
	if car.personality.cutsOffPlayers and rng:NextNumber() < 0.35 then
		car.brakeFrom = now + car.changeDuration
		car.brakeUntil = car.brakeFrom + 0.6
	end
end

-- lap: simStep calls this after the car has advanced. car.leader was listed in the frame the car had
-- before that, so in the step it crosses a loop's seam its s is one lap (`lap`) behind that frame.
-- How far before the end of a multi-lane ramp cars start working over to its exit lane.
local EXIT_LANE_REACH = 450

-- A lane of a multi-lane ramp that isn't its exit lane ends with no way on (RoadNetwork drops its
-- links). Its end is a stop line, not a place to vanish: on Uptown's links it lies on the loop's
-- shoulder, in full view of the jam.
local function deadEndLane(lane): boolean
	local exitLane = lane.road.exitLane
	return exitLane ~= nil and lane.index ~= exitLane and #lane.links == 0 and not lane.path.loop
end

local function considerLaneChange(car, occupancy, now: number, lap: number)
	if car.escort or car.toLane or now < car.noLaneChangeUntil or now < car.crashedUntil or now < car.stallUntil or now < car.partedUntil or now < car.squeezeUntil
		or (car.spinUntil and now < car.spinUntil) or car.spinSolid ~= nil then
		return
	end
	-- Near a road end the car has picked (or is about to pick) its way on: changing lane there
	-- would only make it start over, mid-junction.
	if car.link or (#car.lane.links > 0 and car.s > car.lane.linkFrom - LINK_LOOKAHEAD - 120) then
		return
	end
	local p = car.personality
	local lanes = car.lane.road.lanes
	if #lanes < 2 then
		return
	end
	local index = car.lane.index
	local leader = car.leader
	local sFrame = car.s + lap -- the frame its leader was listed in (car.s itself except on the seam step)
	local blocked = leader ~= nil and leader.blocker ~= nil and (leader.s - leader.length / 2 - sFrame) < 150
	local forced = blocked or now < car.wantsOutUntil
	local currentAccel = accelBehind(car, leader, car.desired, sFrame)
	local safeDecel = 4 + (1 - p.politeness) * 26 -- rude drivers accept making you slam the brakes
	local keep = if p.keepLane then resolveKeepLane(p.keepLane, #lanes) else nil
	-- A multi-lane ramp whose end only one lane can leave by (road.exitLane, see RoadNetwork):
	-- over its last stretch every car must work over to that lane, and a car in it stays put.
	local exitLane = car.lane.road.exitLane
	local toward = 0
	if exitLane and car.s > car.lane.path.length - EXIT_LANE_REACH then
		if index == exitLane then
			return
		end
		toward = if exitLane > index then 1 else -1
		forced = true
		keep = nil
	end

	local best, bestGain = nil, -math.huge
	for _, offset in { -1, 1 } do
		local target = lanes[index + offset]
		if target and (toward == 0 or offset == toward) then
			local ahead, behind = neighbours(occupancy[target], car.s, car)
			local ok = true
			local gain = 0
			-- Stopped at a dead end long enough (see approachLink), it takes a tight gap.
			local tight = car.deadEndSince ~= nil and now - car.deadEndSince >= CITY.MergeWaitSeconds
			local gapNeeded = p.minGap * (if tight then 0.3 else 0.6)
			if ahead then
				local gapAhead = ahead.s - car.s - (ahead.length + car.length) / 2
				if gapAhead < gapNeeded or (ahead.blocker and ahead.s - ahead.length / 2 - car.s < 150) then
					ok = false
				end
			end
			if ok and behind then
				local gapBehind = car.s - behind.s - (behind.length + car.length) / 2
				if gapBehind < gapNeeded then
					ok = false
				elseif not behind.blocker and not tight then
					local closing = behind.v - car.v
					local brakingNeeded = if closing > 0 then (closing * closing) / (2 * math.max(gapBehind, 0.5)) else 0
					if brakingNeeded > safeDecel then
						ok = false
					elseif p.cutsOffPlayers and behind.player and gapBehind < 45 then
						gain += 4 -- a real player right there? perfect spot to cut in
					end
				end
			end
			if ok then
				gain += accelBehind(car, ahead, car.desired, car.s) - currentAccel
				if keep then
					gain += (math.abs(index - keep) - math.abs(target.index - keep)) * 3
				end
				if forced then
					gain += 10
				end
				if gain > bestGain then
					best, bestGain = target, gain
				end
			end
		end
	end
	if best and bestGain > 1.6 - p.laneChange * 1.4 then
		startLaneChange(car, best, now)
	end
end

-- The player driving right beside this car (one lane over, roughly level), or nil.
local function trackAlongside(car, now: number)
	for _, track in tracks do
		if track.road == car.lane.road and math.abs(track.lane.index - car.lane.index) == 1 then
			local ds = LaneMath.delta(car.lane.path, car.s, predS(track, now))
			if ds > -car.length and ds < 25 then
				return track
			end
		end
	end
	return nil
end

local function playerAlongside(car, now: number): boolean
	return trackAlongside(car, now) ~= nil
end

-- behaviours: the personality quirks that make traffic infuriating.
local function behaviours(car, p, dt: number, now: number)
	if p.stallChance and now > car.stallUntil + 4 and rng:NextNumber() < p.stallChance * dt then
		car.stallUntil = now + rng:NextNumber(2, 4)
	end
	if p.distractedChance and now > car.distractedUntil + 3 and rng:NextNumber() < p.distractedChance * dt then
		car.distractedUntil = now + rng:NextNumber(2.5, 5)
	end
	local follower = car.follower
	if p.brakeCheckChance and follower and follower.player and now > car.brakeUntil + 3 then
		local gap = car.s - follower.s - (car.length + follower.length) / 2
		if gap < TC.BrakeCheckRange and follower.v > 8 and rng:NextNumber() < p.brakeCheckChance * dt then
			car.brakeFrom, car.brakeUntil = now, now + 0.9
			TrafficService.BrakeChecked:Fire(follower.player)
		end
	end
	if p.zipperJerk and now > car.zipperUntil and playerAlongside(car, now) then
		car.zipperUntil = now + 2.5
	end
	if p.rubberneck then
		-- Keeps pace beside you and stares (see simStep), for as long as you're there plus a beat.
		local track = trackAlongside(car, now)
		if track then
			car.rubberUntil = now + 1
			car.rubberSpeed = math.max(0, track.v)
		end
	end
end

-- Is this car somebody else's wall right in front of or behind them (a front or rear car in a lane
-- where that box has a player)? Another player's Drive Away, match corridor or siren never takes it:
-- whoever it boxes in would lose their wall to an opening that isn't theirs. (ownBox: the opener's own
-- box or pocket. Its cars make way.)
local function otherWall(car, ownBox, now: number): boolean
	local escort = car.escort
	if escort == nil or escort.box == ownBox or now >= escort.box.aliveUntil then
		return false
	end
	if escort.box.room ~= nil and (car.escortRole == "front" or car.escortRole == "rear") then
		return true -- a room's front and rear walls hold in its empty lanes too: nobody's opening drives into it
	end
	local lanes = escort.box.lanes
	return lanes[car.lane] == true or (car.toLane ~= nil and lanes[car.toLane] == true)
end

-- Someone else's wall car that isn't right in front of or behind its player: a side column, or a
-- pocket's empty-lane wall. It makes way for an opening without leaving its wall (otherwise every box
-- one lane over would stop everyone's opening): it leans toward its box (escortLateral, ColumnSqueeze)
-- until the opener is past, so they get by on the far side and nobody in that box gets an open lane
-- out of it. Never pulled aside: that would open its box's side.
local function squeezable(car, ownBox, now: number): boolean
	local escort = car.escort
	return escort ~= nil
		and escort.box ~= ownBox
		and now < escort.box.aliveUntil
		and escort.squeeze ~= 0
		and not otherWall(car, ownBox, now)
end

-- Makes a car lean toward `dir` for an opening until untilTime, or until `player` is past it
-- (squeezing). A car already leaning keeps its side: swinging it across would put it in someone's way.
local function squeezeIn(car, player: Player?, untilTime: number, dir: number)
	if car.squeezeDir == 0 or os.clock() >= car.squeezeUntil then
		car.squeezeDir = dir
		car.squeezeFor = nil
	end
	car.squeezeUntil = math.max(car.squeezeUntil, untilTime)
	if player then
		car.squeezeFor = car.squeezeFor or {}
		car.squeezeFor[player] = true
	end
end

-- How far a leaning car sits off its lane's centre: ColumnSqueeze, less for a wide car (a truck or a
-- bus), so it stays inside its lane and never shoves the boxed player beside it.
local function squeezeOffset(car): number
	return math.max(0, math.min(WC.ColumnSqueeze, Config.Map.LaneWidth / 2 + 0.5 - car.width / 2))
end

-- Which way a car in an opening leans instead of pulling aside: another box's side column toward its
-- box (squeezable), or a car still leaning for someone else's opening its own way. 0 = it doesn't.
local function leanOf(car, ownBox, now: number): number
	if car.squeezeDir ~= 0 and now < car.squeezeUntil then
		return car.squeezeDir -- already leaning (simStep keeps it there): it can't lean the other way now
	end
	if squeezable(car, ownBox, now) then
		return car.escort.squeeze
	end
	return 0
end

-- Where an opened stretch of `lane` (a Drive Away, a match corridor, a siren) has to end: just short
-- of the first other player ahead of fromS in that lane, or of that player's rear car (otherWall).
-- Whoever opened it can't get past them, and their wall isn't theirs to open. When the opener is in
-- that lane, "ahead" means in front of their nose: a player level with them (two narrow cars side by
-- side in one lane) isn't in their way.
-- fromS and toS are one frame (toS = fromS + a length), so on a loop toS may pass L. The returned toS is
-- in fromS's frame too: compare it with other distances only after bringing them there (LaneMath.near).
local function clearUpTo(lane, fromS: number, toS: number, owner: Player?, now: number): number
	local own = if owner then tracks[owner] else nil
	local inLane = own ~= nil and own.lane == lane
	local nose = if own then fromS + (own.length or 15) / 2 - WC.LevelSlack else fromS
	for player, track in tracks do
		-- (A player out on the shoulder is only in the lane while they're walled in there: buildOccupancy.)
		if player ~= owner and track.lane == lane and (not track.shoulder or walled[player]) then
			local s = LaneMath.near(lane.path, fromS, predS(track, now))
			local rear = s - (track.length or 15) / 2
			if (if inLane then rear > nose else s > fromS) then
				toS = math.min(toS, rear - 2)
			end
		end
	end
	local ownBox = if owner then walled[owner] else nil
	for _, car in cars do
		if not car.dead and not car.flung and otherWall(car, ownBox, now) then
			local raw = if car.lane == lane then car.s elseif car.toLane == lane then ghostS(car) else nil
			local s = raw and LaneMath.near(lane.path, fromS, raw)
			if s then
				local rear = s - car.length / 2
				if (if inLane then rear > nose else s > fromS) then
					toS = math.min(toS, rear - 2)
				end
			end
		end
	end
	return toS
end

-- Is there something on that side of this car (-1 left, 1 right) that it mustn't be pushed into as it
-- pulls aside: another player level with it in the next lane, or roadwork's cones closing that lane
-- beside it or a little way ahead (SIDE_LOOKAHEAD: it keeps rolling while it's aside)?
local function sideBusy(car, side: number, owner: Player?, now: number): boolean
	local lane = car.lane.road.lanes[car.lane.index + side]
	if not lane then
		-- The shoulder: busy while a player is out on it level with this car. That counts the player the
		-- room is being made for too: pulling over into them would shove them into the barrier.
		for _, track in tracks do
			if track.shoulder and track.lane == car.lane and track.lateral * side > 0 then
				local ds = LaneMath.delta(car.lane.path, car.s, predS(track, now))
				if math.abs(ds) < (car.length + (track.length or 15)) / 2 + 4 then
					return true
				end
			end
		end
		return false
	end
	for player, track in tracks do
		-- (Not a player out on that lane's far shoulder: they're nowhere near this car.)
		if player ~= owner and track.lane == lane and not track.shoulder then
			local ds = LaneMath.delta(car.lane.path, car.s, predS(track, now))
			if math.abs(ds) < (car.length + (track.length or 15)) / 2 + 4 then
				return true
			end
		end
	end
	for _, blocker in blockers do
		if blocker.road == lane.road and blocker.laneIndex == lane.index then
			local cs = LaneMath.near(lane.path, blocker.s, car.s) -- the car in the roadwork's frame
			if cs > blocker.s - car.length - SIDE_LOOKAHEAD and cs < blocker.sEnd + car.length then
				return true
			end
		end
	end
	return false
end

-- Which way a car pulls aside to make room (Drive Away, a match corridor): onto the shoulder in an edge
-- lane (unless a player is out there beside it), otherwise away from a player or roadwork beside it,
-- otherwise `default`.
local function asideSide(car, default: number, owner: Player?, now: number): number
	local laneCount = #car.lane.road.lanes
	local shoulder = if laneCount == 1 or car.lane.index == laneCount then 1 elseif car.lane.index == 1 then -1 else 0
	if shoulder ~= 0 then
		if sideBusy(car, shoulder, owner, now) and not sideBusy(car, -shoulder, owner, now) then
			return -shoulder
		end
		return shoulder
	end
	local left, right = sideBusy(car, -1, owner, now), sideBusy(car, 1, owner, now)
	if left ~= right then
		return if left then 1 else -1
	end
	return default
end

-- Which side of `lane` a player is driving along: 1 / -1 out on the shoulder or riding that edge of the
-- lane (more than EDGE_LINE off its centre), 0 down the middle or not in that lane.
local function lineOf(track, lane): number
	if not track or track.lane ~= lane then
		return 0
	end
	local lateral = track.lateral or 0
	if track.shoulder or math.abs(lateral) > EDGE_LINE then
		return if lateral > 0 then 1 else -1
	end
	return 0
end

-- The side a car pulls to for an opening: `preferred` (asideSide's pick, or the side asked for), or the
-- other side if that one is the line the opener drives along (lineOf: it would pull into their way) or
-- has a player or roadwork beside it (sideBusy). 0 when neither side will do: it stays in lane.
local function partSideFor(car, preferred: number, line: number, owner: Player?, now: number): number
	local pick = preferred
	if pick == line or sideBusy(car, pick, owner, now) then
		pick = -pick
		if pick == line or sideBusy(car, pick, owner, now) then
			return 0
		end
	end
	return pick
end

-- An opening's cars, nearest first, around a side column that leans in (leanOf). The column can't pull
-- aside (that would open its box), so the rest lean the same way rather than pulling over to the far
-- side, which leaves one straight way past along the far side of the lane, and they keep rolling, so
-- the column keeps up with its box. Returns that side (0: nothing leans, the cars pull aside as usual)
-- and how many of the cars the opening may take: it ends at the first leaning car when the cars can't
-- all go one way (columns leaning both ways, the opener driving along that side, a car already aside
-- on the far side, or a player or roadwork beside one).
local function openingLean(list, ownBox, line: number, owner: Player?, now: number): (number, number)
	local lean, first = 0, nil
	local count = #list
	for i, car in list do
		local dir = leanOf(car, ownBox, now)
		if dir ~= 0 then
			if lean == 0 then
				lean, first = dir, i
			elseif dir ~= lean then
				count = i - 1
				break
			end
		end
	end
	if lean == 0 then
		return 0, count
	end
	local ok = line ~= lean
	for i = 1, count do
		if not ok then
			break
		end
		local car = list[i]
		if leanOf(car, ownBox, now) == 0 then
			if car.partSide ~= 0 then
				ok = car.partSide == lean
			elseif now < car.sirenSlowUntil and car.sirenSide ~= 0 then
				ok = car.sirenSide == lean -- pulled over for a siren: it would cross the lane to lean
			elseif now < car.yieldUntil and car.yieldSide ~= 0 then
				ok = car.yieldSide == lean
			else
				ok = not sideBusy(car, lean, owner, now)
			end
		end
	end
	if ok then
		return lean, count
	end
	return 0, first - 1
end

local function applySirens(now: number)
	for player, untilTime in sirens do
		local track = tracks[player]
		if track and now < untilTime then
			local trackS = predS(track, now)
			-- Up to the next player in the lane, never the cars right in front of or behind another player,
			-- and another box's side column leans in instead of pulling over (squeezable).
			local reach = clearUpTo(track.lane, trackS, trackS + TC.SirenRange, player, now) - trackS
			local ownBox = walled[player]
			local line = lineOf(track, track.lane)
			local reached = {}
			local sOf = {} -- [car] = its s in the siren's frame (past the seam on a loop: more than L)
			for _, car in cars do
				if
					not car.dead
					and not car.flung
					and car.lane.road == track.road
					and (car.lane == track.lane or car.toLane == track.lane)
					and not otherWall(car, ownBox, now)
				then
					local cs = LaneMath.near(track.lane.path, trackS, car.s)
					local ds = cs - trackS
					if ds > 0 and ds < reach then
						table.insert(reached, car)
						sOf[car] = cs
					end
				end
			end
			table.sort(reached, function(a, b)
				return sOf[a] < sOf[b] -- nearest first, also when the reach runs through the seam
			end)
			-- A side column in the way leans toward its box: the rest pull over that same way, so the
			-- siren gets one straight way past on the far side, or the siren's reach ends at the column
			-- (openingLean).
			local lean, take = openingLean(reached, ownBox, line, player, now)
			local pullSide = if lean ~= 0 then lean else 1
			for i = 1, take do
				local car = reached[i]
				local dir = leanOf(car, ownBox, now)
				if dir ~= 0 then
					squeezeIn(car, player, now + 0.5, dir) -- a side column leans in instead of pulling over
					continue
				end
				if now >= car.sirenSlowUntil then
					-- Just reached by the siren: pulls over to the right (or the side a column leans to),
					-- unless a player or roadwork is there or the siren is coming up that side; then the
					-- other side, or it stays in lane. It keeps that side: swinging across the lane would
					-- put it in front of the siren.
					car.sirenSide = partSideFor(car, pullSide, line, player, now)
				end
				car.wantsOutUntil = now + 0.5
				car.sirenSlowUntil = now + 0.5
				if car.nextDecision > now + 0.3 then
					car.nextDecision = now + rng:NextNumber(0, 0.3)
				end
			end
		end
	end
end

-- "The traffic makes space for you": a player who drifts toward the next lane gets let in. The NPC
-- level with them in that lane slides away from them, and it and the one behind hold back, so a
-- gap opens where the player is heading. Paid sabotage convoys (pinned) never yield, wall cars
-- (Config.Wall) hold their slots.
local function applyCourtesy(now: number)
	if not (JAM and JC.YieldEnabled) then
		return
	end
	local threshold = Config.Map.LaneWidth * JC.YieldLateral
	for player, track in tracks do
		local lateral = track.lateral
		local drift = drifting[player]
		if walled[player] then
			-- Boxed in by the traffic wall: nobody makes room (that's the point of the wall).
			drifting[player] = nil
			continue
		end
		if math.abs(lateral) < threshold then
			-- One centred moment must not start a fresh YieldMaxSeconds window (wobbling on the line
			-- would hold the next lane up for good): the drift is only forgotten after a real spell
			-- back in the middle of the lane.
			if drift then
				drift.centredSince = drift.centredSince or now
				if now - drift.centredSince >= JC.YieldRearmSeconds then
					drifting[player] = nil
				end
			end
			continue
		end
		local side = if lateral > 0 then 1 else -1
		-- Room is made for a lane change, not for parking on the line: after YieldMaxSeconds off-centre
		-- the lane beside you carries on, until you've been back in the middle of yours. The drift is
		-- keyed on the lane LINE you're heading for (2.5 = between lanes 2 and 3), not on the side:
		-- riding that line flips track.lane, and so the side, every time your centre crosses it, and
		-- each flip must not start a fresh window. Heading for a different line is a new drift.
		local line = track.lane.index + side * 0.5
		if not drift or drift.road ~= track.road or drift.line ~= line then
			drift = { road = track.road, line = line, since = now, centredSince = nil }
			drifting[player] = drift
		end
		drift.centredSince = nil
		if now - drift.since > JC.YieldMaxSeconds then
			continue
		end
		local target = track.road.lanes[track.lane.index + side]
		if not target then
			continue
		end
		local s = predS(track, now) -- every lane of a road shares one distance axis
		for _, car in cars do
			if not car.dead and not car.flung and not car.pinned and not car.escort and car.lane == target and not car.toLane and now >= car.partedUntil then
				local ds = LaneMath.delta(car.lane.path, s, car.s)
				local level = (car.length + track.length) / 2 + 2
				if ds > -(level + JC.YieldBehind) and ds < level then
					local expires = now + JC.YieldSeconds
					local slide = if ds > -level then side else 0
					local brake = ds <= 0 -- a car that's mostly ahead just keeps rolling out of the way
					if car.yieldUntil == expires then
						-- A second player asked this car for room in the same pass. Never slide toward
						-- either of them (one on each side): stay in lane and hold back instead.
						if slide ~= 0 and car.yieldSide ~= 0 and slide ~= car.yieldSide then
							slide = 0
							brake = true
						elseif slide == 0 then
							slide = car.yieldSide
						end
						brake = brake or car.yieldBrake
					end
					car.yieldUntil = expires
					car.yieldSide = slide
					car.yieldBrake = brake
				end
			end
		end
	end
end

-- A point on the curve a turning car follows (quadratic Bezier), and the direction it faces there.
local function curvePoint(p0: Vector3, p1: Vector3, p2: Vector3, t: number): (Vector3, Vector3)
	local a = p0:Lerp(p1, t)
	local b = p1:Lerp(p2, t)
	return a:Lerp(b, t), b - a
end

local function curveLength(p0: Vector3, p1: Vector3, p2: Vector3): number
	local length, previous = 0, p0
	for i = 1, 8 do
		local point = curvePoint(p0, p1, p2, i / 8)
		length += (point - previous).Magnitude
		previous = point
	end
	return length
end

local function targetCFrame(car, now: number): CFrame
	local cframe
	local turn = car.turn
	-- (How far the corner still has to run, by the short way: a turn may end just past a loop's seam.)
	local turnLeft = if turn then LaneMath.delta(car.lane.path, car.s, turn.endS) else 0
	if turn and turnLeft > 0 then
		-- Rounding a corner (handOff): follow the curve onto the new lane, facing along it.
		local t = math.clamp(1 - turnLeft / turn.length, 0, 1)
		local point, tangent = curvePoint(turn.p0, turn.p1, turn.p2, t)
		if tangent.Magnitude < 1e-3 then
			tangent = turn.p2 - turn.p0
		end
		local position = point + Vector3.yAxis * car.height
		cframe = CFrame.lookAt(position, position + tangent)
	else
		cframe = LaneMath.cframeAt(car.lane.path, car.s, car.lateral, car.height)
		if car.toLane then
			local other = LaneMath.cframeAt(car.toLane.path, ghostS(car), car.lateral, car.height)
			local t = math.clamp(car.changeT / car.changeDuration, 0, 1)
			local smooth = t * t * (3 - 2 * t)
			cframe = cframe:Lerp(other, smooth) * CFrame.Angles(0, math.sin(t * math.pi) * 0.12 * -car.blinker, 0)
		end
	end
	local wobble = car.personality.wobble
	if wobble then
		cframe *= CFrame.new(math.sin(now * 0.9 + car.wobblePhase) * wobble * car.wobbleScale, 0, 0)
	end
	-- 🛢️ Wiping out on oil (TrafficService.spinOut): whole spins, fast at first and ending straight,
	-- while it zigzags across its lane, bounces and rocks from side to side, all dying away.
	if car.spinUntil and now < car.spinUntil then
		local t = math.clamp((now - car.spinFrom) / math.max(0.1, car.spinUntil - car.spinFrom), 0, 1)
		local w = car.spinWild
		local fade = 1 - t
		cframe *= CFrame.new(math.sin(t * math.pi * 3) * fade * w.slide * car.spinDir, math.abs(math.sin(t * math.pi * 4)) * fade * w.hop, 0)
			* CFrame.Angles(0, car.spinDir * (1 - fade * fade) * math.pi * 2 * w.turns, 0)
			* CFrame.Angles(0, 0, math.sin(t * math.pi * 5) * fade * w.roll)
	end
	return cframe
end

-- Jam mode: the speed cap at this car's spot. A sine wave in (distance, time) whose crests roll
-- backwards up the road, so traffic bunches, stops, then creeps forward. Squaring it makes the
-- slow part of each cycle last longer than the fast part, which is how real jams feel.
local function waveCap(car, now: number): number
	-- (waveLengthOf: Config.Jam.WaveLength, rounded on a loop so a whole number of waves fits the lap.)
	local phase = car.s / waveLengthOf(car.lane.road) + now / JC.WavePeriod + car.lane.index * JC.LanePhaseOffset
	local k = 0.5 + 0.5 * math.sin(phase * TWO_PI)
	return JC.CrawlMin + (JC.CrawlMax - JC.CrawlMin) * k * k
end

-- 1 = moving as usual, 0 = stopped dead. Eases down over StopRamp seconds when a fender bender
-- starts, so brake lights ripple through the jam instead of every car hitting a wall at once.
local function standstillFactor(now: number): number
	if now >= standstillUntil then
		return 1
	end
	return 1 - math.clamp((now - standstillFrom) / math.max(SSC.StopRamp, 0.01), 0, 1)
end

-- Jam mode speed cap, plus the fender bender's stop and the surge after it. The surge eases back
-- into the wave over its last SurgeBlend seconds, so surging cars don't all slam on at the end.
local function jamCap(car, now: number): number
	local cap = waveCap(car, now)
	if now < standstillUntil then
		return cap * standstillFactor(now)
	elseif now < surgeUntil then
		local left = surgeUntil - now
		if left >= SSC.SurgeBlend then
			return math.max(cap, surgeSpeed)
		end
		local t = left / math.max(SSC.SurgeBlend, 0.01)
		return cap + (math.max(cap, surgeSpeed) - cap) * t
	end
	return cap
end

-- Traffic wall: how a wall car moves. Each one has a slot, an offset (in lane distance) from its
-- box's reference point, which moves with the boxed player(s).
--   * The car in front drives like traffic, not like a car tied to your bumper: it rolls with the
--     jam (its personality's stalls, brake checks and spite included) and eases off to wait for you
--     as it gets ahead of its slot (stopped FrontLead past it, if you are). It never goes faster than
--     the jam, so pushing on it can't drag the jam along, and its own leader holds the whole box to
--     the jam's pace. If another car gets between it and you, it doesn't wait at all.
--   * A pocket's front wall that hasn't reached its slot yet may beat the jam by up to FlushSpeed
--     while the cars ahead of it move up, so the pocket opens.
--   * The rear wall and the side columns hold the players' speed, closing up or dropping back to
--     their slots (with the standstill's ramp, so they stop with everyone else).
-- No wall car ever drives into the car (or player) in front of it. Behind a player it keeps a
-- speed-dependent gap, because a player car can brake far harder than an NPC.
local function escortAccel(car, escort, now: number, natural: number): number
	local box = escort.box
	local refV = math.max(0, box.refV)
	local refS = box.refS + box.refV * (now - box.at)
	-- (box.refS is canonical and the offset may carry the slot over the seam: the short way round.)
	local err = LaneMath.delta(car.lane.path, car.s, refS + escort.offset) -- + = behind its slot
	local band = WC.Band
	local e = if err > band then err - band elseif err < -band then err + band else 0
	local target
	if escort.front then
		-- natural: what it would do as plain traffic (simStep's wish speed: the jam's wave and the
		-- fender bender, its stalls and spite, a match's pacing).
		local follower = car.follower
		local strangerBehind = follower ~= nil and follower.car ~= nil and follower.car.escortKey ~= box.key
		if box.pocket and e > 0 and natural > 0 and now >= standstillUntil then
			target = math.max(natural, math.min(refV + math.min(e * WC.Gain, WC.CatchUpSpeed), natural + WC.FlushSpeed))
		elseif strangerBehind then
			target = natural -- never waits for a box it isn't in front of (a car cut in, or got left behind)
		else
			-- One smooth law (no switch at the FrontLead edge), so its brake lights don't flicker while
			-- you trail the jam: as fast as the jam near its slot, easing to your speed FrontLead past it.
			target = math.min(natural, math.max(0, refV + math.max(-WC.FallBackSpeed, WC.Gain * (err + WC.FrontLead))))
		end
	else
		target = math.clamp(refV + math.clamp(e * WC.Gain, -WC.FallBackSpeed, WC.CatchUpSpeed), 0, car.lane.speedLimit)
		if now < standstillUntil then
			target *= standstillFactor(now)
		end
	end
	local leader = car.leader
	if leader then
		local gap = leader.s - car.s - (leader.length + car.length) / 2
		local room = gap - WC.GuardGap
		if leader.player then
			room -= car.v * WC.GuardHeadway
		end
		target = math.min(target, math.max(0, leader.v) + math.max(0, room) * WC.GuardGain)
	end
	if escort.front and now >= car.brakeFrom and now < car.brakeUntil then
		return -TC.HardBrakeDecel * 0.6 -- a brake check, like any other car of that personality
	end
	return math.clamp((target - car.v) * WC.SpeedTracking, -TC.HardBrakeDecel, WC.Accel)
end

-- Is this wall car leaning toward its box for someone else's opening right now (squeezeIn)? Only until
-- every player it leans for is past it: then it's straight back in line, so nobody in its box follows
-- them out through the room it made.
local function squeezing(car, now: number): boolean
	if now >= car.squeezeUntil then
		car.squeezeFor = nil
		return false
	end
	local waitingFor = car.squeezeFor
	if waitingFor then
		for player in waitingFor do
			local track = tracks[player]
			if
				track
				and track.road == car.lane.road
				and LaneMath.near(car.lane.path, car.s, predS(track, now)) - (track.length or 15) / 2 > car.s + car.length / 2
			then
				waitingFor[player] = nil
			end
		end
		if next(waitingFor) == nil then
			car.squeezeUntil = 0
			car.squeezeFor = nil
			return false
		end
	end
	return true
end

-- Where a wall car sits across its lane. Side columns lean toward the box, so nobody splits lanes
-- between them, and further while someone else's opening comes past (squeezing). The cars in front
-- and behind follow the boxed player's sideways position: toward a neighbouring lane they stay inside
-- their own lane (the column there covers the rest), toward the road edge they follow the player out
-- onto the shoulder. Nose to tail still counts as in front or
-- behind (LevelSlack: car lengths are bounding boxes, and a car you push on lags its line). Only a
-- player who is really level with it (alongside it in its lane) stops it: it holds where it is, so it
-- never steers into them and never moves out of their way either.
local function escortLateral(car, escort, now: number): number
	if car.squeezeDir ~= 0 and squeezing(car, now) then
		if escort.squeeze == car.squeezeDir then
			return car.squeezeDir * squeezeOffset(car)
		end
		-- Its box gave it another job (a front car now, or the column on the other side): that job
		-- wins, or it would lean out of a player's way or into the opener's.
		car.squeezeUntil = 0
		car.squeezeDir = 0
		car.squeezeFor = nil
	end
	local steer = escort.steer
	if steer then
		local track = tracks[steer]
		if track and track.lateral and track.lane == car.lane then
			local ds = LaneMath.delta(car.lane.path, predS(track, now), car.s)
			if math.abs(ds) < (car.length + track.length) / 2 - WC.LevelSlack then
				return car.lateral
			end
			local half = car.width / 2
			local laneReach = math.max(0, math.min(WC.BlockMaxShift, Config.Map.LaneWidth / 2 - half))
			local edgeReach = math.max(laneReach, Config.Map.LaneWidth / 2 + WC.ShoulderReach - half - WC.ShoulderMargin)
			local lowest = if car.lane.index == 1 then -edgeReach else -laneReach
			local highest = if car.lane.index == #car.lane.road.lanes then edgeReach else laneReach
			return math.clamp(track.lateral, lowest, highest)
		end
	end
	return escort.lean or 0
end

--------------------------------------------------------------------------------------------------
-- Road ends: turning at corners, running off ramps, merging from on-ramps (lane.links, see RoadNetwork)
--------------------------------------------------------------------------------------------------

-- Where a car goes at the end of its lane: mostly right turns, some straight on, a few lefts.
local function chooseLink(links, road)
	if #links == 1 then
		return links[1]
	end
	-- (Wide streets drive like the loop: most cars go straight on, so the queue in front of you stays.)
	local odds = if CityFlow.wide(road) and CITY.WideStreetTurnOdds then CITY.WideStreetTurnOdds else CITY.TurnOdds
	local function weight(link): number
		return if link.turn > 0 then odds.Right elseif link.turn < 0 then odds.Left else odds.Straight
	end
	local total = 0
	for _, link in links do
		total += weight(link)
	end
	local pick = rng:NextNumber() * total
	for _, link in links do
		pick -= weight(link)
		if pick <= 0 then
			return link
		end
	end
	return links[#links]
end

-- Is the stretch a car would land on clear? NPCs get a margin unless the car has waited long enough
-- to take a tight gap (never one that overlaps a car). Players always get room, and more in front of
-- them, so an NPC never cuts in just ahead of someone. Roadwork or a train crossing there counts as
-- taken. `reach` (optional, going straight across a junction) is how far past toS the car needs room
-- to stop. There only a queue counts: a car driving away will be gone by the time it gets there,
-- unless it's rolling up to a stopped car (or a red light) close enough to end up stopped in that room.
local function landingClear(car, link, now: number, tight: boolean, reach: number?): boolean
	local lane = link.lane
	-- Everything below is in link.toS's frame: an on-ramp may land a car just short of a loop's seam,
	-- with the cars it must wait for just past it.
	local path = lane.path
	local back = if link.corner then Config.Map.TurnRadius * 2 else 0 -- a turning car lands behind toS
	local from, to = link.toS - back - car.length / 2, link.toS + car.length / 2
	local roomTo = link.toS + (reach or car.length / 2) -- the far end of the room it needs
	local margin = if tight then 0 else 6
	local queueAt = math.huge -- with reach: where the nearest stopped thing past toS starts
	-- With reach: the soonest this car could get to the hand-over (flat out from its speed now). A car
	-- past toS that's driving off and will be clear of the landing stretch before then doesn't hold it
	-- back; it only counts if it's rolling into a queue (below). The hand-over's own tight check still
	-- stops anyone landing on top of a car that braked after all.
	local arrive = math.huge
	if reach then
		local d = math.max(0, link.fromS - car.s)
		local a = math.max(car.personality.accel, 0.5)
		arrive = (math.sqrt(car.v * car.v + 2 * a * d) - car.v) / a
	end
	for _, blocker in blockers do
		if blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			local bs, be = spanNear(path, link.toS, blocker)
			if blocker.kind ~= "Signal" and bs - car.length < roomTo and be + car.length > from then
				return false
			end
			if reach and bs > link.toS then
				queueAt = math.min(queueAt, bs)
			end
		end
	end
	for _, other in cars do
		if other ~= car and not other.dead and not other.flung then
			local raw = if other.lane == lane then other.s elseif other.toLane == lane then ghostS(other) else nil
			local s = raw and LaneMath.near(path, link.toS, raw)
			if s then
				if s + other.length / 2 + margin > from and s - other.length / 2 - margin < to then
					local leaving = reach ~= nil
						and s > link.toS
						and other.v >= QUEUE_SPEED
						and (to + margin - (s - other.length / 2)) / other.v < arrive
					if not leaving then
						return false
					end
				end
				if reach and s > link.toS and other.v < QUEUE_SPEED then
					queueAt = math.min(queueAt, s - other.length / 2)
				end
			end
		end
	end
	for _, track in tracks do
		if track.lane == lane then
			local s = LaneMath.near(path, link.toS, predS(track, now))
			local front, rear = s + track.length / 2, s - track.length / 2
			if front + 30 > from and rear - 6 < roomTo then
				return false
			end
			if reach and s > link.toS and math.abs(track.v) < QUEUE_SPEED then
				queueAt = math.min(queueAt, rear)
			end
		end
	end
	if queueAt == math.huge then
		return true -- nothing stopped ahead: whoever is still rolling there will be gone
	end
	-- Everyone still rolling toward that queue stops behind it, a car length and a gap each. (Counting
	-- them all, wherever they are now, can only make the queue look longer than it will be.)
	local tail = queueAt
	for _, other in cars do
		if other ~= car and not other.dead and not other.flung and other.v >= QUEUE_SPEED then
			local raw = if other.lane == lane then other.s elseif other.toLane == lane then ghostS(other) else nil
			local s = raw and LaneMath.near(path, link.toS, raw)
			if s and s > link.toS and s - other.length / 2 < queueAt then
				tail -= other.length + other.personality.minGap
			end
		end
	end
	for _, track in tracks do
		if track.lane == lane and math.abs(track.v) >= QUEUE_SPEED then
			local s = LaneMath.near(path, link.toS, predS(track, now))
			if s > link.toS and s - track.length / 2 < queueAt then
				tail -= track.length + 6
			end
		end
	end
	return tail - margin >= roomTo
end

-- Zipper merge: while a car waits to get onto a lane, the NPC about to roll into the stretch it would
-- land on holds back for a moment (the same brake courtesy gives players), so a gap opens for it.
-- Never a car already in that stretch (braking it would only keep the way blocked), nor one still
-- rounding a corner onto the lane.
local function letIn(car, link, now: number)
	local back = if link.corner then Config.Map.TurnRadius * 2 else 0 -- as in landingClear
	local zoneFrom = link.toS - back - car.length / 2
	local best, bestFront = nil, -math.huge
	for _, other in cars do
		if
			other ~= car
			and not other.dead
			and not other.flung
			and not other.pinned
			and other.lane == link.lane
			and not other.toLane
			and not other.turn
		then
			local front = LaneMath.near(link.lane.path, link.toS, other.s) + other.length / 2
			if front + 6 <= zoneFrom and front > zoneFrom - 60 and front > bestFront then
				best, bestFront = other, front
			end
		end
	end
	if best then
		if now >= best.yieldUntil then
			best.yieldSide = 0
		end
		best.yieldUntil = math.max(best.yieldUntil, now + 0.5)
		best.yieldBrake = true
	end
end

-- The first thing (car, player or roadblock) on the far lane of a junction at or past where a car
-- going straight across lands on it: the car ahead of it once it's over. `list` is that lane's
-- occupancy (sorted by distance).
local function aheadAcross(list, link)
	for _, entry in list do
		if entry.s >= link.toS then
			return entry
		end
	end
	return nil
end

-- Every step: near the end of a lane that leads on, the car picks where it's going (blinking for a
-- turn or a merge), slows for a corner, and waits while its way on is taken.
-- Returns (studs to brake for, or nil), (speed cap, or nil), (speed of what it brakes for: 0 for an
-- invisible stop line, or the speed of the car ahead over a junction it's following).
local function approachLink(car, now: number, occupancy): (number?, number?, number)
	local cap = if car.turn and LaneMath.delta(car.lane.path, car.s, car.turn.endS) > 0 then CITY.TurnSpeed else nil
	local links = car.lane.links
	if not car.toLane and deadEndLane(car.lane) and car.s > car.lane.path.length - EXIT_LANE_REACH then
		-- Stop short of the end and wait to move over; the car about to pass it in the lane it
		-- needs holds back (as letIn does at a merge), so a gap opens.
		local stopAt = car.lane.path.length - 4
		local front = car.s + car.length / 2
		local leader = car.leader
		if (leader == nil or leader.s - leader.length / 2 > stopAt - 1) and stopAt - front < 12 then
			car.deadEndSince = car.deadEndSince or now
			local exitLane = car.lane.road.exitLane
			local target = car.lane.road.lanes[car.lane.index + (if exitLane > car.lane.index then 1 else -1)]
			if target then
				letIn(car, { lane = target, toS = car.s }, now)
			end
		end
		return stopAt - front, cap, 0
	end
	car.deadEndSince = nil
	if not links or #links == 0 or car.toLane then
		return nil, cap, 0
	end
	local link = car.link
	if not link then
		if car.s < car.lane.linkFrom - LINK_LOOKAHEAD then
			return nil, cap, 0
		end
		link = chooseLink(links, car.lane.road)
		car.link = link
		car.waitSince = nil
		if link.side ~= 0 and not car.personality.ghostBlinker then
			setBlinker(car, link.side)
			car.linkBlink = true
		end
	end
	if link.turn ~= 0 and car.s > link.fromS - 40 then
		cap = math.min(cap or math.huge, CITY.TurnSpeed)
	end
	local tight = car.waitSince ~= nil and now - car.waitSince >= CITY.MergeWaitSeconds
	-- Going straight across a junction, it only sets off when there's room to stop past the crossing
	-- street on the far side: a queue there must never leave it parked across the junction.
	local reach = if link.corner == nil and link.side == 0 then Config.Map.LaneWidth + car.length + car.personality.minGap else nil
	-- ...and it follows the car ahead over there like any leader (measured from where it will be after
	-- the hand-over), so it never speeds into the junction and then brakes hard behind a slower car
	-- that has just crossed.
	local ahead, aheadGap = nil, 0
	if reach then
		ahead = aheadAcross(occupancy[link.lane], link)
		if ahead then
			aheadGap = ahead.s - ahead.length / 2 - (link.toS + car.s - link.fromS + car.length / 2)
			if aheadGap > ACROSS_RANGE then
				ahead = nil
			end
		end
	end
	if landingClear(car, link, now, tight, reach) then
		car.waitSince = nil
		if ahead then
			return aheadGap, cap, ahead.v
		end
		return nil, cap, 0
	end
	local front = car.s + car.length / 2
	local waitS = link.waitS or link.fromS
	if ahead and front >= waitS + 1 then
		-- Already over the stop line: stopping now would leave it across the junction anyway, so it
		-- keeps following the car ahead over (the hand-over still waits if that car stops in the way).
		return aheadGap, cap, ahead.v
	end
	-- Wait at the lights' stop line (or, once past it, where the hand-over starts). Only the first
	-- car in the queue, with nothing between it and that line (a red light counts), asks for a gap
	-- and starts the clock on taking a tight one.
	local waitAt = if front < waitS + 1 then waitS else link.fromS
	local leader = car.leader
	local first = leader == nil or leader.s - leader.length / 2 > waitAt + 1
	if first and waitAt - front < 12 then
		car.waitSince = car.waitSince or now
		letIn(car, link, now)
	end
	return waitAt - front, cap, 0
end

-- Moves a car from the end of its lane onto the next one without moving it in the world: a turning
-- car follows a curve round the corner, a merging car keeps its sideways offset and eases over.
local function handOff(car)
	local link = car.link
	car.link = nil
	car.waitSince = nil
	car.passSignal = nil
	local group = groupOf(link.lane.road)
	if group ~= car.group then
		groupCount[car.group] -= 1
		groupCount[group] += 1
		car.group = group
	end
	local here = LaneMath.cframeAt(car.lane.path, car.s, car.lateral, 0).Position
	local overshoot = math.max(0, car.s - link.fromS)
	car.lane = link.lane
	if link.corner then
		local p2 = (LaneMath.sample(link.lane.path, link.toS))
		local length = curveLength(here, link.corner, p2)
		car.turn = { p0 = here, p1 = link.corner, p2 = p2, length = length, endS = link.toS }
		car.s = LaneMath.wrap(link.lane.path, link.toS - length + overshoot) -- (a corner landing just past a loop's seam starts before it)
		car.lateral = 0
	else
		car.turn = nil
		car.s = LaneMath.wrap(link.lane.path, link.toS + overshoot)
		local centre, forward = LaneMath.sample(link.lane.path, car.s)
		local right = forward:Cross(Vector3.yAxis)
		car.lateral = if right.Magnitude > 1e-3 then (here - centre):Dot(right.Unit) else 0
	end
	if not car.pinned then
		local f = car.personality.speedFactor
		car.desired = link.lane.speedLimit * rng:NextNumber(f[1], f[2])
	end
end

-- Retires the ambient car of a budget that is farthest from every player, if it is far enough away
-- that nobody sees it go (Config.Wall.RecycleMinDistance), and returns it (nil: none). No compact():
-- safe inside simStep's loop. group nil = from any budget (the server's total is full: JamBudget);
-- allow(car), when given, must agree too (manage only gives up a car from a stretch over its share).
local function retireFarCar(now: number, group: string?, allow: ((any) -> boolean)?): any
	-- A car kept only because a driver can see it (CityFlow.keep) goes first, if it's far enough off:
	-- it's out of every window, so it's the one the road needs least.
	local keptCar = CityFlow.takeKept(group, WC.RecycleMinDistance, allow)
	if keptCar then
		despawn(keptCar)
		return keptCar
	end
	local victim, victimDistance = nil, WC.RecycleMinDistance
	for _, car in cars do
		if
			(group == nil or car.group == group)
			and not car.dead
			and not car.flung
			and not car.pinned
			and not car.escort
			and now >= car.holdUntil
			and (allow == nil or allow(car))
		then
			local nearest = math.huge
			for _, track in tracks do
				if track.road == car.lane.road then
					nearest = math.min(nearest, math.abs(LaneMath.delta(car.lane.path, car.s, predS(track, now))))
					if track.position then
						-- (Far along the road can still be right in view: the far side of a bend, or the
						-- loop's other stretch past a city join. Measured in Studio retiring cars ~160
						-- studs from a driver at Exit 1.)
						nearest = math.min(nearest, (car.root.Position - track.position).Magnitude)
					end
				elseif track.position then
					-- A driver on a ramp or in a city can see the loop too: never retire a car right
					-- in front of them because they're not on its road.
					nearest = math.min(nearest, (car.root.Position - track.position).Magnitude)
				end
			end
			if nearest > victimDistance then
				victim, victimDistance = car, nearest
			end
		end
	end
	if not victim then
		return nil
	end
	despawn(victim)
	return victim
end

-- Garages put more cars on the on-ramps, and every merge takes the jam one over its budget, which
-- leaves wall slots unfilled (fillSlot gives up over the cap). So with garages feeding, a car about
-- to merge into a full jam first retires a far jam car (Garages.RecycleOnMerge). True = wait here.
-- It never waits for ever: if nothing far can go (every jam car is near a player), it merges after
-- three merge waits, as it always did, rather than backing the ramp up into downtown.
local function mergeMustWait(car, link, now: number): boolean
	if garageDoorCount == 0 or not (GARAGES.Enabled and GARAGES.RecycleOnMerge) then
		return false
	end
	if car.group == "highway" or groupOf(link.lane.road) ~= "highway" then
		return false
	end
	if groupCount.highway < GROUP_CAP.highway then
		car.capWaitSince = nil
		return false
	end
	car.capWaitSince = car.capWaitSince or now
	if now >= nextMergeRecycle then
		nextMergeRecycle = now + 1 -- the search walks every car: once a second is plenty
		if retireFarCar(now, "highway") then
			car.capWaitSince = nil
			return false
		end
	end
	if now - car.capWaitSince >= CITY.MergeWaitSeconds * 3 then
		car.capWaitSince = nil
		return false
	end
	return true
end

local function spotClear(lane, s: number, radius: number, now: number): boolean
	for _, car in cars do
		if not car.dead and not car.flung then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then ghostS(car) else nil
			if carS and math.abs(LaneMath.delta(lane.path, s, carS)) < radius then
				return false
			end
		end
	end
	for _, track in tracks do
		if track.lane == lane and math.abs(LaneMath.delta(lane.path, s, predS(track, now))) < radius then
			return false
		end
	end
	for _, blocker in blockers do
		if blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			local sb = LaneMath.near(lane.path, blocker.s, s) -- the spot in the closure's frame
			if sb > blocker.s - 40 and sb < blocker.sEnd + 20 then
				return false
			end
		end
	end
	return true
end

-- Is this player in the car's lane, within one car length of it? A parted car waits for them.
local function besideInLane(car, player: Player?, now: number): boolean
	local escaper = if player then tracks[player] else nil
	if not escaper or escaper.lane ~= car.lane then
		return false
	end
	return math.abs(LaneMath.delta(car.lane.path, car.s, predS(escaper, now))) < car.length
end

local function simStep(dt: number, now: number)
	applySirens(now)
	applyCourtesy(now)
	local occupancy = buildOccupancy(now)
	for _, car in cars do
		if car.dead or car.flung then
			continue
		end
		local p = car.personality

		-- Crash check: has a player shoved the physical car off its line?
		local deviation = (car.root.Position - car.alignPos.Position).Magnitude
		if deviation > TC.CrashDeviation * 3 then
			despawn(car)
			continue
		elseif deviation > TC.CrashDeviation and now > car.crashedUntil and not car.escort then
			-- (Wall cars don't "crash": a ram mustn't open a hole in the wall. They push back harder instead.)
			car.crashedUntil = now + TC.CrashDuration
			car.v = 0
		end

		-- Part of a traffic wall? Then it holds its slot instead of driving like a normal NPC. A car
		-- pulled aside (Drive Away, a match corridor) leaves the wall at once; the next wall pass
		-- releases it properly. The car in front keeps its personality (stalls, brake checks, a
		-- Rubbernecker's stare): it's still traffic, just traffic you can't get round.
		local escort = car.escort
		if
			escort
			and (
				now >= escort.box.aliveUntil
				or now < car.partedUntil
				-- In a city (or on any road that ends) a wall car lets go before the lane's end: it
				-- obeys the lights and picks its way on like any car, and a car that has turned onto
				-- another road is no longer beside its box (Config.Wall.CityEndRelease).
				or car.lane.road ~= escort.box.road
				or CityFlow.wallLetsGo(car)
			)
		then
			escort = nil
		end
		if not escort or escort.front then
			behaviours(car, p, dt, now)
		end

		-- Pulled aside for someone's DRIVE AWAY: stay out of the way until they're past (all of them,
		-- when others took the car over while it was aside: partedAlso).
		local parted = now < car.partedUntil
		if parted then
			local waiting = besideInLane(car, car.partedBy, now)
			if not waiting and car.partedAlso then
				for who in car.partedAlso do
					if besideInLane(car, who, now) then
						waiting = true
						break
					end
				end
			end
			if waiting then
				car.partedUntil = math.max(car.partedUntil, now + 0.4)
			end
		end

		local desired = car.desired
		if now < car.distractedUntil then
			desired *= 0.45
		end
		if now < car.spiteUntil then
			desired *= 0.55
		end
		if now < car.zipperUntil then
			desired *= 1.35
		end
		if now < car.sirenSlowUntil then
			desired *= 0.8
		end
		local jamRoad = jamRoads[car.lane.road] == true
		if jamRoad and not car.pinned then
			desired = math.min(desired, jamCap(car, now))
		elseif JAM and CITY.JamTraffic and not car.pinned and car.lane.road.kind ~= "highway" then
			-- The cities crawl with the same stop-and-go wave as the loop (Config.City.JamTraffic), so
			-- the way in and the streets are a jam too. No fender-bender stop: downtown keeps moving.
			desired = math.min(desired, waveCap(car, now))
		end
		-- After the jam cap, so it still bites in the jam: holds the lane behind it to your speed.
		if now < car.rubberUntil then
			desired = math.min(desired, car.rubberSpeed)
		end
		if now < car.paceUntil then
			desired = math.min(desired, car.paceSpeed)
		end
		-- A pocket is opening behind this car: it moves up to make room (ignores the wave and pacing,
		-- but never a fender bender: then nobody moves).
		if now < car.flushUntil and now >= standstillUntil then
			desired = math.max(desired, car.flushSpeed)
		end
		local yielding = now < car.yieldUntil
		if yielding and car.yieldBrake then
			desired = math.min(desired, JC.YieldSpeed)
		end
		-- Road ends: slow for the corner, and stop short if the way on is taken.
		local hold, turnCap, holdV = approachLink(car, now, occupancy)
		if turnCap then
			desired = math.min(desired, turnCap)
		end
		local stopped = now < car.crashedUntil or now < car.stallUntil or parted
		if stopped then
			desired = 0
		end
		-- Fender bender standstill: everyone in the jam stops, hazards on. Paid convoys too: nobody's
		-- going anywhere. Downtown keeps moving.
		local standstill = jamRoad and now < standstillUntil
		if standstill and car.pinned then
			desired *= standstillFactor(now)
		end

		local accel = accelBehind(car, car.leader, desired, car.s)
		if car.toLane then
			-- (ghostS: the very s its ghost was sorted by, so leaderB is in that frame.)
			accel = math.min(accel, accelBehind(car, car.leaderB, desired, ghostS(car)))
		end
		if hold then
			accel = math.min(accel, idm(p, car.v, desired, hold, car.v - holdV))
		end
		if now >= car.brakeFrom and now < car.brakeUntil then
			accel = -TC.HardBrakeDecel * 0.6
		end
		-- The IDM never quite stops a car whose wish speed is 0 (it creeps to close the gap). In a
		-- fender bender "nobody moves" must mean nobody moves.
		if standstill and desired <= 0 then
			accel = math.min(accel, -car.v / dt)
		end
		if escort then
			accel = escortAccel(car, escort, now, desired)
			if hold and CityFlow.wide(car.lane.road) then
				-- A wall car on a wide street holds its box right up to the stop line (CityFlow.wallLetsGo),
				-- so it must still stop there for a red light or a junction that isn't clear.
				accel = math.min(accel, idm(p, car.v, desired, hold, car.v - holdV))
			end
		else
			accel = math.clamp(accel, -TC.HardBrakeDecel, p.accel)
		end
		if car.spinUntil and now < car.spinUntil then
			if not car.spinCoast then
				accel = -TC.HardBrakeDecel -- sliding on oil: it scrubs off its speed, even as a wall car
			end
		elseif car.spinSolid then
			-- The spin is over: solid again (spinOut), but never while a player's car stands in it
			-- (a sliding player may have stopped inside the ghost): turning solid there would throw
			-- them. It waits, and a car still blocked after 3 s is taken away instead.
			local rageCars = workspace:FindFirstChild("RageCars")
			local blocked = false
			if rageCars then
				local overlap = OverlapParams.new()
				overlap.FilterType = Enum.RaycastFilterType.Include
				overlap.FilterDescendantsInstances = { rageCars }
				overlap.MaxParts = 1
				blocked = #workspace:GetPartsInPart(car.root, overlap) > 0
			end
			if not blocked then
				for _, part in car.spinSolid do
					part.CanCollide = true
				end
				car.spinSolid = nil
			elseif now > car.spinUntil + 3 then
				despawn(car)
				continue
			end
		end
		car.v = math.max(0, car.v + accel * dt)
		local moved = car.s + car.v * dt
		car.s = LaneMath.wrap(car.lane.path, moved)
		local lap = moved - car.s -- 0, or one lap in the step it crosses a loop's seam (considerLaneChange)

		if car.toLane then
			car.changeT += dt
			if car.changeT >= car.changeDuration then
				local landed = car.s + car.toOffset
				car.lane = car.toLane
				car.s = LaneMath.wrap(car.lane.path, landed)
				lap += landed - car.s
				car.toLane = nil
				car.toOffset = 0
				car.link = nil -- picked for the old lane's end
				if not p.ghostBlinker then
					setBlinker(car, 0)
				end
			end
		end

		setHazard(car, (stopped and (not escort or escort.front)) or standstill)
		local braking = accel < -3 or car.v < 0.5
		if braking ~= car.braking then
			car.braking = braking
			car.model:SetAttribute("Braking", braking)
		end

		-- Taking an exit off the loop (CityFlow): at the spot where the exit lane runs beside its jam
		-- lane, it eases over onto it like a merge. A car that became a wall car, or changed lane,
		-- or found the spot taken, gives up and stays in the jam.
		local exit = car.exitPlan
		if exit and not car.link and not car.toLane then
			local ahead = LaneMath.delta(car.lane.path, car.s, exit.fromS)
			if car.lane ~= exit.jamLane or escort or car.pinned or parted or ahead < -30 then
				car.exitPlan = nil
				if car.linkBlink then
					car.linkBlink = false
					setBlinker(car, 0)
				end
			elseif ahead <= 0 then
				local landS = exit.toS - ahead
				if landS < exit.rampLane.path.length - 40 and spotClear(exit.rampLane, landS, car.length + 2, now) then
					local jamS = car.s
					car.exitPlan = nil
					car.link = { lane = exit.rampLane, fromS = car.s + ahead, toS = exit.toS, side = exit.side, turn = 0 }
					handOff(car)
					car.exitTrail = { lane = exit.jamLane, offset = jamS - car.s, toS = car.s }
					jamRoad = false
				end
			end
		end

		if car.link and not car.toLane then
			local link = car.link
			if car.s >= link.fromS then
				local merging = link.corner == nil and link.side ~= 0
				if merging and car.leader and not car.leader.blocker then
					-- An on-ramp queue merges in order: never past the car ahead of it.
				elseif landingClear(car, link, now, true) then
					if mergeMustWait(car, link, now) then
						car.v = 0 -- the jam is full: wait for a far car to be retired (mergeMustWait)
					else
						handOff(car) -- on to the next road
					end
				else
					car.v = 0 -- the way on filled up at the last moment: wait for it here
				end
			end
		elseif not car.lane.path.loop and car.s >= car.lane.path.length - 3 then
			if #car.lane.links > 0 or deadEndLane(car.lane) then
				-- Not the end of the road: a lane that leads on (it picks its way on next step), or a
				-- multi-lane ramp's dead-end lane (it waits there to move over). A car that got here
				-- mid lane change, or by braking too late, waits at the end instead of vanishing.
				car.s = car.lane.path.length - 3
				car.v = 0
			else
				despawn(car) -- the road ends here (a loop has no end: the car wrapped at the seam above)
				continue
			end
		end
		if car.turn and LaneMath.delta(car.lane.path, car.s, car.turn.endS) <= 0 then
			car.turn = nil
		end

		if now >= car.nextDecision then
			car.nextDecision = now + rng:NextNumber(TC.DecisionIntervalMin, TC.DecisionIntervalMax)
			if jamRoad and not car.exitPlan and not escort and not car.pinned and not car.toLane and CityFlow.hasExits(car.lane) then
				car.exitPlan, car.exitRolled = CityFlow.pickExit(car.lane, car.s, car.exitRolled, rng:NextNumber())
				local district = car.exitPlan and groupOf(car.exitPlan.rampLane.road)
				if district and (groupCount[district] or 0) >= (GROUP_CAP[district] or 0) then
					-- That city is full. A car kept there only because a driver can see it (CityFlow.keep)
					-- makes way, so the exits keep flowing; if there's none, it stays in the jam this time.
					local victim = CityFlow.takeKept(district)
					if victim then
						despawn(victim)
					else
						car.exitPlan = nil
					end
				end
				if car.exitPlan and not p.ghostBlinker then
					setBlinker(car, car.exitPlan.side)
					car.linkBlink = true
				end
			end
			if not car.exitPlan then
				considerLaneChange(car, occupancy, now, lap)
			end
		end

		-- Pull over to the right when a siren is behind and there's no lane to escape into.
		-- Parted cars move fast and far enough that a player can drive between them.
		local targetLateral = 0
		if parted then
			targetLateral = car.partSide * JC.EscapeSideOffset
		elseif escort then
			targetLateral = escortLateral(car, escort, now)
		elseif car.squeezeDir ~= 0 and squeezing(car, now) then
			-- Leaning for someone else's opening (openingLean), or a side column its box let go of before
			-- the opener was past: it stays on that side rather than sliding back into their way.
			targetLateral = car.squeezeDir * squeezeOffset(car)
		elseif now < car.sirenSlowUntil and not car.toLane then
			targetLateral = 5 * car.sirenSide
		elseif yielding and not car.toLane then
			targetLateral = car.yieldSide * JC.YieldSideOffset
		end
		local lateralRate = if car.partSide ~= 0 then JC.EscapePartSpeed elseif escort then WC.BlockSteerSpeed else 6
		car.lateral += math.clamp(targetLateral - car.lateral, -lateralRate * dt, lateralRate * dt)
		if not parted and car.partSide ~= 0 and math.abs(car.lateral) < 0.3 then
			car.partSide = 0
			car.partedBy = nil
			car.partedAlso = nil
			if not p.ghostBlinker then
				setBlinker(car, 0)
			end
		end
		-- Turned the corner, or finished merging: blinker off.
		if car.linkBlink and not car.link and not car.turn and math.abs(car.lateral) < 0.3 then
			car.linkBlink = false
			if not p.ghostBlinker then
				setBlinker(car, 0)
			end
		end

		if p.wobble then
			-- A Texting Driver stops weaving while it's a wall car: a 2-stud swing opens a gap a Mini
			-- fits through. Eased in and out, so it never jumps sideways.
			car.wobbleScale = math.clamp(car.wobbleScale + (if escort then -2 else 2) * dt, 0, 1)
		end
		local cframe = targetCFrame(car, now)
		car.alignPos.Position = cframe.Position
		car.alignOri.CFrame = cframe
	end
end

--------------------------------------------------------------------------------------------------
-- Players on the road
--------------------------------------------------------------------------------------------------

local function updateTracks(now: number)
	local fresh = {}
	for _, player in Players:GetPlayers() do
		local model, root = VehicleService.getVehicle(player)
		if model and root then
			-- Height counts, so a car under the overpass stays on the lower road.
			local best = RoadNetwork.project(root.Position)
			local last = tracks[player]
			if
				not best
				and WALL
				and last
				and (not WC.MainRoadOnly or last.road == mainRoad)
				and now - last.at <= WC.ShoulderTrackSeconds
			then
				-- Out on the hard shoulder, past where RoadNetwork counts you as in a lane: still on the
				-- edge lane you left, so the traffic wall boxes you there and nobody drives round a box
				-- on the shoulder, or waits out an opening (or 6 s parked) there and then drives off
				-- unboxed. The chain lasts as long as you stay on the shoulder, whatever your wall is
				-- doing. A shoulder track only counts as a car in the lane while it's walled in there
				-- (buildOccupancy), and cars pulling over never pull onto it (sideBusy).
				local path = last.lane.path
				local s, distance = LaneMath.project(path, root.Position)
				-- (Not past the ends of an open road. A loop has none: s = 0 is just the seam.)
				if distance <= Config.Map.LaneWidth / 2 + WC.ShoulderReach and (path.loop or (s > 0.5 and s < path.length - 0.5)) then
					best = { road = last.road, lane = last.lane, s = s, distance = distance, shoulder = true }
				end
			end
			if not best and WALL and last and now - last.at <= WC.ShoulderTrackSeconds and (WC.GapReach or 0) > 0 then
				-- Between two roads (an exit's gore, a fork, the gap past a ramp's end): farther than
				-- 0.75 lane widths from every lane, and not beside the lane you left either. Still in
				-- traffic, in the nearest lane of any road, so the wall keeps you boxed (playtest
				-- 2026-12-11: a spot on every ramp showed JOIN THE JAM with no cars around). Only as a
				-- chain from a track a moment ago, like the shoulder: nobody is tracked off in a field.
				local near = RoadNetwork.nearest(root.Position, WC.GapReach)
				if near and (not WC.MainRoadOnly or near.road == mainRoad) then
					near.shoulder = true -- counted in the lane only while walled in there (buildOccupancy)
					best = near
				end
			end
			if best then
				local centre, forward = LaneMath.sample(best.lane.path, best.s)
				best.v = root.AssemblyLinearVelocity:Dot(forward)
				-- How far off the lane centre they are (+ = toward the next lane to the right).
				local right = forward:Cross(Vector3.yAxis)
				best.lateral = if right.Magnitude > 1e-3 then (root.Position - centre):Dot(right.Unit) else 0
				best.length = VehicleService.getLength(model)
				best.position = root.Position -- other roads nearby keep traffic for this driver (windowsFor)
				best.at = now
				best.player = player
				best.model = model
				fresh[player] = best
				if jamRoads[best.road] then
					lastJamSpots[player] = { road = best.road, lane = best.lane, s = best.s, at = now }
				elseif best.road.kind == "ramp" then
					-- On a ramp lane right beside the jam (they share its asphalt): still in the jam, level
					-- with where they are, so parking there never lets the memory run out. In the jam lane
					-- nearest them: the right one beside a right-hand ramp, lane 1 beside a left-hand one.
					local jamRoad, jamS, jamLane = TrafficService.jamSpot(best)
					if jamRoad then
						lastJamSpots[player] = { road = jamRoad, lane = jamLane or jamRoad.lanes[#jamRoad.lanes], s = jamS, at = now }
					end
				end
			end
		end
	end
	tracks = fresh
end

--------------------------------------------------------------------------------------------------
-- Traffic bubble: spawn and despawn around drivers
--------------------------------------------------------------------------------------------------

-- How far past a gate (road.gateS) NPCs may spawn: Config.City.GateSpawnMargin, but never less than
-- half the longest car that could spawn plus 4 studs, so a car centred there never overlaps the
-- gate's Block (1 stud thick at gateS) whatever bodies or templates the game has. Worked out once,
-- on first use (templates are loaded by then).
local function gateMargin(): number
	if gateSpawnMargin then
		return gateSpawnMargin
	end
	local longest = 0
	for _, body in BODY do
		longest = math.max(longest, body.length)
	end
	for _, template in templates do
		local size = template:GetExtentsSize()
		longest = math.max(longest, size.X, size.Z)
	end
	local margin = math.max(CITY.GateSpawnMargin or 25, longest / 2 + 4)
	gateSpawnMargin = margin
	return margin
end

-- Which districts have a driver in them, or close enough to see them: { [group] = true }. Every road
-- of an active district has traffic at once (they're short and all linked), so cars never vanish as
-- they turn onto a street that's switched off. Each district is asked on its own: a driver near
-- downtown doesn't fill the other city, and nobody near either leaves both empty.
local function activeDistricts()
	local active = {}
	for _, track in tracks do
		if track.road.kind ~= "highway" then
			active[groupOf(track.road)] = true
		end
		local position = track.position
		if position then
			for group, box in districtBoxes do
				if not active[group] and position.X > box[1] and position.X < box[2] and position.Z > box[3] and position.Z < box[4] then
					for _, road in districtRoads[group] do
						for _, lane in road.lanes do
							local _, distance = LaneMath.project(lane.path, position)
							if distance < CITY.TrafficRadius then
								active[group] = true
								break
							end
						end
						if active[group] then
							break
						end
					end
				end
			end
		end
	end
	return active
end

-- Which stretches of a road need traffic right now ({ from, to } each; on a loop `from` is canonical
-- and `to` = from + width may pass L: read them through inWindow / LaneMath.inSpan). A highway keeps the jam around each driver on it
-- (and beside drivers on a ramp or downtown street nearby, so it doesn't vanish next to them), and
-- round its junctions with the city ramps near a driver (CityFlow.junctionWindows), so cars merging
-- off an on-ramp or heading for an exit never vanish there. A ramp or street has traffic on the
-- stretch within City.TrafficRadius of a driver (CityFlow.cityWindows): the district's whole budget
-- goes where someone can see it, instead of being spread over every street of the city.
local function windowsFor(road, now: number)
	local windows, playerS = {}, {}
	local highway = road.kind == "highway"
	-- (The junctions' stretches of a highway are kept apart, `extra`: they have their own few cars,
	-- City.JunctionCars, so they never thin out the jam round the drivers in it.)
	local extra = if highway then CityFlow.junctionWindows(road, tracks, CITY.JunctionReach or 260, 60) else {}
	if not highway then
		windows = CityFlow.cityWindows(road, tracks, function(track)
			return predS(track, now)
		end)
	end
	for _, track in tracks do
		if track.road == road then
			local s = predS(track, now)
			if highway then
				local from, to = s - BEHIND_WINDOW, s + AHEAD_WINDOW
				if road.loop then
					-- A ring's window is { from canonical, to = from + width }: `to` may pass L.
					from = LaneMath.wrap(road, from)
					to = from + BEHIND_WINDOW + AHEAD_WINDOW
				end
				table.insert(windows, { from, to })
			end
			table.insert(playerS, s)
		elseif track.position then
			local s, distance = 0, math.huge
			for _, lane in road.lanes do
				local laneS, laneDistance = LaneMath.project(lane.path, track.position)
				if laneDistance < distance then
					s, distance = laneS, laneDistance
				end
			end
			-- A highway keeps traffic beside drivers on a ramp or downtown street nearby (a driver on
			-- another highway, crossing over or under, has their own jam). Right beside it, on a ramp
			-- sharing its asphalt, they see as far ahead as from inside the jam.
			if highway and track.road.kind ~= "highway" and distance < CITY.HighwayViewRadius then
				local ahead = if distance < Config.Map.LaneWidth * 2.5 then AHEAD_WINDOW else BEHIND_WINDOW
				-- (Reaching back past City.HiddenSpawnRadius: no car may appear right beside this driver
				-- (CityFlow.inSight), so the jam beside them refills from behind, out of sight, and crawls
				-- up past them.)
				local back = math.max(BEHIND_WINDOW, (CITY.HiddenSpawnRadius or 0) + 40)
				local from, to = s - back, s + ahead
				if road.loop then
					from = LaneMath.wrap(road, from)
					to = from + back + ahead
				end
				table.insert(windows, { from, to })
			end
			if distance < MIN_SPAWN_GAP then
				table.insert(playerS, s) -- right beside this road: no cars pop into existence next to them
			end
		end
	end
	-- (Only while nobody is driving anywhere: cars go where players are, so a server whose drivers are
	-- all in the cities doesn't keep a stretch of loop full for no one.)
	if #windows == 0 and road == mainRoad and next(tracks) == nil then
		table.insert(windows, { 0, TC.AmbientWindow })
	end
	-- Merge overlapping windows. Players bunched together (the whole point of the jam) would
	-- otherwise each ask for the same cars, inflate the total and thin the traffic out.
	table.sort(windows, function(a, b)
		return a[1] < b[1]
	end)
	local merged = {}
	for _, w in windows do
		local last = merged[#merged]
		if last and w[1] <= last[2] then
			last[2] = math.max(last[2], w[2])
		else
			table.insert(merged, { w[1], w[2] })
		end
	end
	if road.loop then
		local L = road.length
		-- Only the last window can run round the seam into the first (an earlier one that passed L
		-- would have merged everything after it).
		while #merged > 1 and merged[#merged][2] >= merged[1][1] + L do
			local first = table.remove(merged, 1)
			merged[#merged][2] = math.max(merged[#merged][2], first[2] + L)
		end
		-- Windows that cover the whole lap: one request for the ring, with no far edge to spawn at.
		for _, w in merged do
			if w[2] - w[1] >= L then
				merged = { { 0, L, whole = true } }
				break
			end
		end
	end
	return { windows = merged, extra = extra, playerS = playerS }
end

local function countIn(lane, from: number, to: number): number
	local count = 0
	for _, car in cars do
		if not car.dead and not car.flung and car.lane == lane and LaneMath.inSpan(lane.path, car.s, from, to) then
			count += 1
		end
	end
	return count
end

local function pickSpawn(request, now: number): number?
	local function sOf(track): number
		return predS(track, now)
	end
	for attempt = 1, 6 do
		-- First tries: the far edge of the bubble, so cars appear out of sight. (Not when the windows
		-- cover a whole ring, request.ring: there is no far edge.) A junction's stretch of loop
		-- (request.upstream) refills from its upstream end instead: its cars drive in, past the join
		-- and off, so they come from where nobody at the join is looking (CityFlow header point 6).
		local from, to = request.from, request.to
		if request.upstream then
			to = if attempt <= 3 then math.min(to, from + 150) else to
		elseif attempt <= 3 and not request.ring then
			from = math.max(from, to - 150)
		end
		local s = LaneMath.wrap(request.lane.path, rng:NextNumber(from, to))
		local farFromPlayers = true
		for _, playerS in request.playerS do
			if math.abs(LaneMath.delta(request.lane.path, s, playerS)) < MIN_SPAWN_GAP then
				farFromPlayers = false
				break
			end
		end
		-- (And never where a driver beside it would watch it appear: CityFlow.inSight. A junction's
		-- stretch never adds cars inside a driver's jam window either: that window fills itself.)
		if
			farFromPlayers
			and not CityFlow.inSight(request.lane, s, tracks, sOf, BEHIND_WINDOW, AHEAD_WINDOW, request.upstream)
			and spotClear(request.lane, s, SPAWN_RADIUS, now)
		then
			return s
		end
	end
	return nil
end

--------------------------------------------------------------------------------------------------
-- Traffic wall: the jam boxes every player in, and opens only when something earns it
--------------------------------------------------------------------------------------------------

local function releaseEscort(car)
	car.escort = nil
	car.escortKey = nil
	car.escortRole = nil
	if car.baseForce and not car.dead then
		car.alignPos.MaxForce = car.baseForce
	end
end

-- Can this NPC be (or stay) part of the wall of box `key` right now? Paid convoys (pinned) are never
-- borrowed: a bought sabotage keeps doing its own job. Cars that are aside, crashed, flung or pulling
-- over for a siren are busy. A car another box held last pass stays with that box while it exists,
-- so two neighbours' walls never play tug of war over the same cars.
local function wallCandidate(car, now: number, used, key: number): boolean
	if
		car.dead
		or car.flung
		or car.pinned
		or car.toLane
		or used[car]
		or car.partSide ~= 0
		or now < car.partedUntil
		or now < car.crashedUntil
		or (car.spinUntil ~= nil and now < car.spinUntil) -- wiping out on oil (spinOut): non-solid
		or car.spinSolid ~= nil -- still non-solid after it (a player's car is inside it)
		or now < car.sirenSlowUntil
		or (now < car.squeezeUntil and car.escortKey ~= key) -- leaning for an opening, not for this box
		or CityFlow.wallLetsGo(car) -- about to turn or merge onto the next road, or near a city lane's end
	then
		return false
	end
	local owner = car.escortKey
	return owner == nil or owner == key or car.escortPass ~= wallPass - 1 or not liveBoxKeys[owner]
end

local function assignEscort(car, box, offset: number, steer: Player?, lean: number, squeeze: number, used, role: string)
	used[car] = true
	if not car.escort then
		car.baseForce = car.baseForce or car.alignPos.MaxForce
	end
	-- (Every pass: a car can go from a box's wall to a room's, which pushes back much harder.)
	car.alignPos.MaxForce = car.baseForce * (if box.room then Config.Rooms.ForceFactor else WC.ForceFactor)
	-- squeeze: which way it leans to let someone else's opening by (squeezable), 0 = never. A lean
	-- the new job doesn't allow ends here (escortLateral).
	if car.squeezeDir ~= 0 and car.squeezeDir ~= squeeze then
		car.squeezeUntil = 0
		car.squeezeDir = 0
		car.squeezeFor = nil
	end
	car.escort = { box = box, offset = offset, steer = steer, lean = lean, squeeze = squeeze, front = role == "front" }
	car.escortKey = box.key
	car.escortRole = role
	car.escortPass = wallPass
	car.yieldUntil = 0
	car.flushUntil = 0
	car.holdUntil = math.max(car.holdUntil, box.at + 1) -- never despawned by the bubble while it's a wall
	box.claimed += 1
end

-- How far from refS (dir 1 = ahead, -1 = behind) the first thing in `lane` is that a wall car can't
-- be taken from or driven through: another player, a paid convoy car, a crashed car, roadwork or a
-- train. WC.CaptureRange if there's nothing that close. (refS may be a box-frame value: on a loop
-- everything is measured from it the short way round.)
local function obstacleDistance(lane, refS: number, dir: number, now: number, inBox, skipClosures: boolean?): number
	local best = WC.CaptureRange
	for _, track in tracks do
		if track.lane == lane and not inBox[track.player] then
			local d = LaneMath.delta(lane.path, refS, predS(track, now)) * dir
			if d >= 0 and d < best then
				best = d
			end
		end
	end
	for _, car in cars do
		if not car.dead and not car.flung and (car.pinned or now < car.crashedUntil) then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then ghostS(car) else nil
			if carS then
				local d = LaneMath.delta(lane.path, refS, carS) * dir
				if d >= 0 and d < best then
					best = d
				end
			end
		end
	end
	for _, blocker in blockers do
		if not skipClosures and blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			local bs, be = spanNear(lane.path, refS, blocker)
			local d = if refS >= bs and refS <= be then 0 elseif dir > 0 then bs - refS else refS - be
			if d >= 0 and d < best then
				best = d
			end
		end
	end
	return best
end

-- At the car cap: retire the ambient car farthest from every player, if it's far enough away that
-- nobody sees it go. Walls are the game; empty road at the far end of a bubble isn't. Only a car from
-- the same budget (groupCount) makes room: retiring a downtown car never frees a place in the jam.
-- group nil = from any budget, for a server whose total is full (JamBudget).
local function recycleFarCar(now: number, group: string?): boolean
	if not retireFarCar(now, group) then
		recycleFailed[group or "*"] = wallPass
		return false
	end
	compact()
	return true
end

-- No car around for a slot: one is spawned out of sight (FillDistance away, never near a player)
-- and drives up into it on a later pass. Never with `force`: the headroom above MaxCars belongs to
-- paid convoys. At most FillPerPass spawns per pass for the whole server. `need` (default 1) is how
-- many cars the slot is short (a side column can be several): a slot a car could be spawned for
-- counts toward the room the ambient top-ups leave free (JamBudget.reserve), so walls come first.
local function fillSlot(lane, s: number, now: number, need: number?)
	s = LaneMath.wrap(lane.path, s) -- callers pass box-frame values (a slot just over a loop's seam)
	if not WC.FillEmptySlots then
		return
	end
	if not lane.path.loop and (s < 10 or s > lane.path.length - 40 or CityFlow.nearEnd(lane, s, WC.CityFillMargin or 40)) then
		-- Too near the end of an open road (a loop has no ends). On a short city block a slot between
		-- CityFillMargin and CityEndRelease still gets a car: it can't be a wall car (it lets go for the
		-- light), but it queues there as plain traffic, so the lane in front of the player is never empty.
		return
	end
	for _, track in tracks do
		if track.road == lane.road and math.abs(LaneMath.delta(lane.path, s, predS(track, now))) < MIN_SPAWN_GAP then
			return
		end
	end
	if not spotClear(lane, s, SPAWN_RADIUS, now) then
		return
	end
	-- The slot's own budget (the jam, or the city it's in: groupCount).
	local group = groupOf(lane.road)
	local short = TrafficService.wallShortNow -- (updateWalls hands it to JamBudget at the end of the pass)
	if short then
		short[group] = (short[group] or 0) + (need or 1)
	end
	if fillsThisPass >= WC.FillPerPass then
		return
	end
	-- At the cap, a fill needs a far car of that budget to retire, and once a pass has found none it
	-- won't find one later in that pass (nothing moves during it): every other fill from that budget
	-- then costs nothing. (Per budget, since walls stand in the cities too: a full city never stops
	-- the jam's fills.) Retiring a far car only helps if that brings us under the cap (paid convoys,
	-- or cars just in from an on-ramp, may be over it).
	local cap = GROUP_CAP[group]
	local swapped = false -- a far car went for this one, so the server's total doesn't grow
	if groupCount[group] >= cap then
		if groupCount[group] > cap or recycleFailed[group] == wallPass or not recycleFarCar(now, group) then
			return
		end
		swapped = true
	end
	-- At (or over: the physics valve stepped it down) the server's total, any budget's far car makes
	-- room the same way, so the walls never wait for the road to thin out by itself. (The ambient
	-- top-ups leave room for the walls, so this is rare.)
	if not swapped and totalCars() >= TrafficService.jamBudget.limit() then
		if recycleFailed["*"] == wallPass or not recycleFarCar(now, nil) then
			return
		end
		swapped = true
	end
	local car = spawnCar(lane, s, nil, nil, if swapped then { overTotal = true } else nil)
	if car then
		car.holdUntil = now + 3
		fillsThisPass += 1
		if short then
			short[group] -= 1 -- (it's in the count now: the room kept for it isn't needed twice)
		end
	end
end

-- The NPC in `lane` nearest to refS, ahead of it (dir = 1) or behind it (dir = -1), that can join box
-- `key`. Never one beyond an obstacle (it would have to drive through it to reach its slot), and never
-- one level with the player at refS (it's beside them in the same lane). A car nose to tail with them
-- isn't level (LevelSlack), and last pass's front (rear) car stays the front (rear) for as long as
-- it's still ahead of (behind) them, so leaning on the car in front never hands it back to plain
-- traffic. In a lane with no player in it (refLength 0) every car is simply ahead or behind.
-- Second result: true when an obstacle closes that direction, so nothing should be spawned there.
local function nearestInLane(lane, refS: number, dir: number, now: number, used, key: number, refLength: number, inBox)
	local limit = obstacleDistance(lane, refS, dir, now, inBox)
	local role = if dir > 0 then "front" else "rear"
	local best, bestDistance = nil, limit
	for _, car in cars do
		if car.lane == lane and wallCandidate(car, now, used, key) then
			local d = LaneMath.delta(lane.path, refS, car.s) * dir
			local kept = car.escortKey == key and car.escortRole == role and car.escortPass == wallPass - 1
			local minD = if kept or refLength <= 0 then 0 else (car.length + refLength) / 2 - WC.LevelSlack
			if d > minD and d < bestDistance then
				best, bestDistance = car, d
			end
		end
	end
	return best, limit < WC.CaptureRange
end

-- Is this lane closed a little way ahead of s by something a player is meant to merge around
-- (single-lane roadwork, or a paid convoy that isn't in every lane)? startsAhead: only a closure that
-- still begins ahead of s counts (for the player's own lane: being beside or inside a closed stretch
-- never opens anyone's wall). Without it, any closure over that stretch does (is a lane to merge
-- into still open?).
local function laneClosedAhead(lane, s: number, startsAhead: boolean): boolean
	local range = WC.BlockedLookahead
	for _, blocker in blockers do
		if blocker.road == lane.road and blocker.laneIndex == lane.index then
			local bs, be = spanNear(lane.path, s, blocker)
			if be > s and bs - s < range and (bs > s or not startsAhead) then
				return true
			end
		end
	end
	for _, car in cars do
		if car.pinned and not car.dead and not car.flung and car.lane == lane then
			local d = LaneMath.delta(lane.path, s, car.s)
			if d > 0 and d < range then
				return true
			end
		end
	end
	return false
end

-- A member whose lane is closed ahead gets their wall opened for this pass (courtesy then lets them
-- merge, like the NPCs do), as long as a neighbouring lane is open. If every lane is closed (a Truck
-- Wall, a train), everyone waits, boxed.
local function mustMerge(track, s: number): boolean
	if not laneClosedAhead(track.lane, s, true) then
		return false
	end
	local lanes = track.road.lanes
	for _, offset in { -1, 1 } do
		local other = lanes[track.lane.index + offset]
		if other and not laneClosedAhead(other, s, false) then
			return true
		end
	end
	return false
end

-- Builds one box (a lone player) or pocket (players side by side) and claims its wall cars.
-- idle = every member has sat still for IdleSeconds: then only their own lanes stay walled (front
-- and rear), so a parked or AFK player never holds up the lanes beside them.
local function buildBox(group, now: number, used, idle: boolean)
	local road = group[1].track.road
	-- A loop: bring the whole group into one frame (the first member's), so a pocket over the seam is
	-- one stretch. From here on every distance in this function (c, the refs, top / bottom, fills) is
	-- in that box frame: it may be < 0 or >= L, and meets cars, tracks and blockers only through
	-- LaneMath.delta / near / spanNear. Only box.refS is stored, wrapped.
	local path = road.lanes[1].path
	local anchor = group[1].s
	for _, member in group do
		member.s = LaneMath.near(path, anchor, member.s)
	end
	local laneCount = #road.lanes
	local lo, hi, maxLength = math.huge, -math.huge, 0
	local first, last = group[1], group[1] -- the members furthest back and furthest ahead
	local key = math.huge
	for _, member in group do
		if member.s < first.s then
			first = member
		end
		if member.s > last.s then
			last = member
		end
		lo = math.min(lo, member.track.lane.index)
		hi = math.max(hi, member.track.lane.index)
		maxLength = math.max(maxLength, member.track.length or 15)
		key = math.min(key, member.player.UserId)
	end
	-- The middle of the group's stretch of road (not the average: with three in a row the one at the
	-- end must sit as deep inside the pocket as the other end does). updateWalls keeps that stretch
	-- short enough for one pocket.
	local minS, maxS = first.s, last.s
	local c = (minS + maxS) / 2
	local pocket = #group > 1
	-- A traffic room (TrafficRooms): updateWalls only ever groups room-mates with each other.
	local room = if pocket then TrafficRooms.roomOf(group[1].player) else nil
	local inBox = {} -- [Player] = true for the members (they're never an obstacle to their own walls)
	for _, member in group do
		inBox[member.player] = true
	end
	local box = {
		key = key,
		road = road,
		refS = LaneMath.wrap(path, c), -- stored, so canonical (escortAccel takes the short way to each slot)
		refV = (first.v + last.v) / 2, -- how fast c moves, so slots stay put between passes
		at = now,
		aliveUntil = now + WC.Interval * 3, -- wall cars let go by themselves if passes stop
		pocket = pocket,
		room = room, -- sealed: nothing opens it, its cars push back harder, powers can't take them
		idle = idle,
		claimed = 0,
	}

	-- A lone player's box is exactly their car. A pocket is PocketLength of road centred on the group,
	-- NOT stretched to whoever is in front: someone pushing forward moves the centre half as fast as
	-- they move, so they catch up with the front wall. (ApartRange is kept above the spread that
	-- allows, so a pocket doesn't split before that.)
	local half, frontGap, rearGap
	if pocket then
		half, frontGap, rearGap = WC.PocketLength / 2, WC.PocketGap, WC.PocketGap
		if room then
			-- Stretched only to take a newcomer in, never by a member pushing on the front wall.
			half = TrafficRooms.halfFor(room, maxS - minS, half, now)
		end
		if not idle then
			-- "The lanes open up a bit": widen to PocketMinLanes, on the side with more road left.
			while hi - lo + 1 < math.min(WC.PocketMinLanes, laneCount) do
				if lo > 1 and (hi >= laneCount or lo - 1 >= laneCount - hi) then
					lo -= 1
				else
					hi += 1
				end
			end
		end
		for _, member in group do
			pocketKey[member.player] = key
		end
	else
		half, frontGap, rearGap = maxLength / 2, WC.FrontGap, WC.RearGap
	end
	if room then
		TrafficRooms.noteBox(room, road, box.refS, half, lo, hi, now) -- where a lone player catches up with it
	end
	box.lanes = {} -- [lane] = true: the lanes its players are in (otherWall)
	for _, member in group do
		walled[member.player] = box
		box.lanes[member.track.lane] = true
	end

	-- Inside lanes: the first car ahead holds the front wall, the first car behind holds the rear.
	-- In a pocket's empty lanes, the cars inside it leave by the nearer end (PocketSplit): most move
	-- up to the front wall, the ones near the back drop back to the rear wall.
	local split = c - half * WC.PocketSplit
	for laneIndex = lo, hi do
		local lane = road.lanes[laneIndex]
		local frontRef, rearRef, frontPlayer, rearPlayer = split, split, nil, nil
		local frontLength, rearLength = 0, 0
		for _, member in group do
			if member.track.lane == lane then
				if not frontPlayer or member.s > frontRef then
					frontRef, frontPlayer, frontLength = member.s, member.player, member.track.length or 15
				end
				if not rearPlayer or member.s < rearRef then
					rearRef, rearPlayer, rearLength = member.s, member.player, member.track.length or 15
				end
			end
		end
		if idle and not frontPlayer then
			continue -- parked: the empty lanes keep flowing
		end
		-- A pocket's empty lane: its walls lean toward the nearest player's lane to let someone else's
		-- opening by on the far side (squeezable). A lane with a player in it never moves for one.
		local toward = 0
		if not frontPlayer then
			local nearest = math.huge
			for _, member in group do
				local d = member.track.lane.index - laneIndex
				if math.abs(d) < nearest then
					nearest, toward = math.abs(d), if d > 0 then 1 else -1
				end
			end
		end

		local front, frontBlocked = nearestInLane(lane, frontRef, 1, now, used, key, frontLength, inBox)
		if front then
			local offset = half + frontGap + front.length / 2
			assignEscort(front, box, offset, if WC.SteerBlock then frontPlayer else nil, 0, toward, used, "front")
			-- A pocket still opening: the cars ahead of its front wall move up to make room. Never in a
			-- fender bender (nobody moves), never for a lone box (pushing the car in front mustn't
			-- clear the lane ahead).
			if
				pocket
				and not idle
				and now >= standstillUntil
				and LaneMath.delta(lane.path, front.s, c + offset) > WC.Band * 2
			then
				local flushSpeed = math.max(0, box.refV) + WC.FlushSpeed
				for _, car in cars do
					if car.lane == lane and not car.dead and not car.flung and not car.pinned and not car.escort then
						local ds = LaneMath.delta(lane.path, front.s, car.s)
						if ds > 0 and ds < WC.FlushRange then
							car.flushUntil = now + WC.Interval * 2.5
							car.flushSpeed = flushSpeed
						end
					end
				end
			end
		elseif not frontBlocked then
			-- Spawned beyond the whole group (never in sight of another member), but inside the stretch
			-- that was checked for obstacles, where the next pass can claim it.
			fillSlot(lane, math.min(maxS + WC.FillDistance, frontRef + WC.CaptureRange - FILL_INSIDE), now)
		end

		local rear, rearBlocked = nearestInLane(lane, rearRef, -1, now, used, key, rearLength, inBox)
		if rear then
			local offset = -(half + rearGap + rear.length / 2 + math.max(0, box.refV) * WC.RearHeadway)
			assignEscort(rear, box, offset, if WC.SteerBlock then rearPlayer else nil, 0, toward, used, "rear")
		elseif not rearBlocked then
			fillSlot(lane, math.max(minS - WC.FillDistance, rearRef - WC.CaptureRange + FILL_INSIDE), now)
		end
	end

	-- Side lanes: a solid column of cars, bumper to bumper, from past the front wall to past the rear.
	if idle then
		return
	end
	for _, side in { -1, 1 } do
		local lane = road.lanes[if side < 0 then lo - 1 else hi + 1]
		if not lane then
			continue
		end
		local overhang = WC.ColumnOverhang + (if room then Config.Rooms.ExtraOverhang else 0) -- a room's corners are shut tight
		local top = c + half + frontGap + overhang
		local bottom = c - half - rearGap - overhang
		-- Roadwork (or a train crossing) in that lane that ends behind the middle of the box, or starts
		-- ahead of it: its fence walls the stretch it closes, so the column covers the open road from
		-- the closure on, instead of giving up on the whole side (the box could slip into the open bit
		-- beside it). A closure over the middle of the box walls that side by itself.
		local clippedBottom, clippedTop = false, false
		for _, blocker in blockers do
			if blocker.kind ~= "Signal" and blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
				local bs, be = spanNear(lane.path, c, blocker) -- the closure in the box's frame
				if be <= c and be > bottom - WC.ColumnClearance then
					bottom = math.max(bottom, be + WC.ColumnGap)
					clippedBottom = true
				elseif bs >= c and bs < top + WC.ColumnClearance then
					top = math.min(top, bs - WC.ColumnGap)
					clippedTop = true
				end
			end
		end
		local centre = (top + bottom) / 2
		local above = centre + obstacleDistance(lane, centre, 1, now, inBox, clippedTop)
		local below = centre - obstacleDistance(lane, centre, -1, now, inBox, clippedBottom)
		-- Something already walls that side (another player's car, a convoy truck, roadwork): no
		-- column this pass.
		if top <= bottom or above <= top + WC.ColumnClearance or below >= bottom - WC.ColumnClearance then
			continue
		end
		-- Never a car from the far side of a closure: it would have to drive through the cones.
		if clippedTop then
			above = math.min(above, top + WC.ColumnGap)
		end
		if clippedBottom then
			below = math.max(below, bottom - WC.ColumnGap)
		end
		local role = if side < 0 then "left" else "right"
		local list = {}
		for _, car in cars do
			if car.lane == lane then
				local s = LaneMath.near(lane.path, centre, car.s) -- the car in the box's frame
				if s > below and s < above and math.abs(s - centre) < WC.CaptureRange and wallCandidate(car, now, used, key) then
					-- The cars already in this column keep their places unless a much closer one turns up,
					-- so a truck at the tail doesn't get swapped out and shift every slot back a car.
					local keep = car.escortKey == key and car.escortRole == role and car.escortPass == wallPass - 1
					table.insert(list, { car = car, s = s, rank = math.abs(s - centre) - (if keep then WC.ColumnKeepBonus else 0) })
				end
			end
		end
		table.sort(list, function(a, b)
			return a.rank < b.rank
		end)
		-- Enough cars, by their real lengths, to cover the whole side. (Between two closures there's no
		-- spare road at either end: only cars that fit.)
		local picked, covered = {}, -WC.ColumnGap
		for _, entry in list do
			if covered >= top - bottom then
				break
			end
			if not (clippedTop and clippedBottom and covered + WC.ColumnGap + entry.car.length > top - bottom) then
				table.insert(picked, entry) -- (the entry, not the car: its s is in the box's frame)
				covered += entry.car.length + WC.ColumnGap
			end
		end
		if clippedBottom and not clippedTop then
			-- Back to front from the closure's end, in the order they already are, so any spare length
			-- sticks out ahead and never into the cones.
			table.sort(picked, function(a, b)
				return a.s < b.s
			end)
			local edge = bottom
			for _, entry in picked do
				local car = entry.car
				local slotS = edge + car.length / 2
				assignEscort(car, box, slotS - c, nil, -side * WC.ColumnLean, -side, used, role)
				edge = slotS + car.length / 2 + WC.ColumnGap
			end
		else
			-- Front to back, in the order they already are: nobody has to overtake to reach their slot.
			table.sort(picked, function(a, b)
				return a.s > b.s
			end)
			local edge = top
			for _, entry in picked do
				local car = entry.car
				local slotS = edge - car.length / 2
				assignEscort(car, box, slotS - c, nil, -side * WC.ColumnLean, -side, used, role)
				edge = slotS - car.length / 2 - WC.ColumnGap
			end
		end
		if covered < top - bottom then
			local need = math.ceil((top - bottom - covered) / SPACING) -- (cars this side is short, roughly)
			if clippedBottom then
				-- Nothing can come up from behind the closure: a car spawned ahead waits for the box.
				local fillS = maxS + WC.FillDistance
				if not clippedTop and above > fillS then
					fillSlot(lane, fillS, now, need)
				end
			else
				local fillS = minS - WC.FillDistance -- behind the whole group, short of anything in the way
				if below < fillS then
					fillSlot(lane, fillS, now, need)
				end
			end
		end
	end
end

-- May these two share a pocket? Every filter has a say (addPocketFilter). A filter that errors is
-- ignored rather than stopping the wall pass.
local function pocketAllowed(a: Player, b: Player): boolean
	for _, filter in pocketFilters do
		local ok, allowed = pcall(filter, a, b)
		if ok and allowed == false then
			return false
		end
	end
	return true
end
TrafficRooms.setAllowed(pocketAllowed) -- nobody enters a room beside someone a pocket filter keeps them from

-- Does a pocket filter keep any member of one group apart from any member of the other? (Groups
-- are lists of indices into updateWalls' members.)
local function keptApart(members, groupA, groupB): boolean
	for _, x in groupA do
		for _, y in groupB do
			if not pocketAllowed(members[x].player, members[y].player) then
				return true
			end
		end
	end
	return false
end

-- One wall pass: group the players who can be boxed, build each box / pocket, and release every
-- car that's no longer part of one.
local function updateWalls(now: number)
	wallPass += 1
	fillsThisPass = 0
	TrafficService.wallShortNow = {} -- [budget] = wall slots with no car this pass (fillSlot counts them)
	compact() -- despawned cars leave `cars` only when compacted (the budgets themselves are groupCount)
	table.clear(walled)
	table.clear(liveBoxKeys)
	local used = {}
	if WALL then
		local standstill = now < standstillUntil
		local members = {}
		for player, track in tracks do
			local s = predS(track, now)
			-- Idle time (a fender bender doesn't count: everyone is stopped then, and nor does waiting in a
			-- wide street's queue or at its lights: CityFlow.waiting).
			local waiting = standstill or CityFlow.waiting(track, s, cars)
			if math.abs(track.v) < WC.IdleSpeed and not waiting then
				idleSince[player] = idleSince[player] or now
			elseif not waiting then
				idleSince[player] = nil
			end
			-- (A room's members are never let out by an opening: only LEAVE takes them out, and it leaves
			-- the room first. openWall / openEscape refuse them anyway.)
			if
				(now >= (wallOpenUntil[player] or 0) or TrafficRooms.roomOf(player) ~= nil)
				and (not WC.MainRoadOnly or track.road == mainRoad)
				and (TrafficRooms.roomOf(player) ~= nil or not mustMerge(track, s)) -- (a room is 3+ lanes: merge inside it)
			then
				local since = idleSince[player]
				local idle = since ~= nil and now - since >= WC.IdleSeconds
				-- (Parked on the hard shoulder too: their front and rear cars stay out there round them,
				-- so a hard start never gets past a car still steering out.)
				table.insert(members, { player = player, track = track, s = s, v = track.v, idle = idle })
			end
		end
		for player in idleSince do
			if not tracks[player] then
				idleSince[player] = nil -- off the road, respawning or gone: starts afresh when back
			end
		end
		-- Rooms first: members who've gone leave, lone players who've caught up with a room join it.
		TrafficRooms.update(members, now, pocketAllowed)
		-- Players close together (in lane distance: every lane of a road shares one s axis) share a
		-- pocket. A parked or AFK player never shares one with active players (the pocket would hold
		-- everyone beside them in place), and nor do two players kept apart by a pocket filter (a
		-- mute or a block: see addPocketFilter).
		local candidates = {}
		for i = 1, #members do
			for j = i + 1, #members do
				local a, b = members[i], members[j]
				local roomA, roomB = TrafficRooms.roomOf(a.player), TrafficRooms.roomOf(b.player)
				if roomA or roomB then
					-- A room holds together however its members are spread (its walls stretch only to let
					-- someone in), and nobody outside it is ever boxed in with it: a full room, or someone
					-- kept apart, gets their own box beside it.
					-- (Not a member who's been dropped somewhere else on the road, a respawn: grouping them would
					-- put the room's walls midway between, far from everyone. They get a box of their own.)
					local gap = math.abs(LaneMath.delta(a.track.lane.path, a.s, b.s))
					if roomA == roomB and a.track.road == b.track.road and gap <= TrafficRooms.reach(roomA) then
						local idA, idB = a.player.UserId, b.player.UserId
						table.insert(candidates, { i = i, j = j, gap = gap, shared = true, lowId = math.min(idA, idB), highId = math.max(idA, idB) })
					end
				elseif
					a.idle == b.idle
					and a.track.road == b.track.road
					and math.abs(a.track.lane.index - b.track.lane.index) <= TOGETHER_LANES
				then
					local keyA = pocketKey[a.player]
					local shared = keyA ~= nil and keyA == pocketKey[b.player]
					local gap = math.abs(LaneMath.delta(a.track.lane.path, a.s, b.s))
					if gap <= (if shared then APART_RANGE else TOGETHER_RANGE) and pocketAllowed(a.player, b.player) then
						local idA, idB = a.player.UserId, b.player.UserId
						table.insert(candidates, { i = i, j = j, gap = gap, shared = shared, lowId = math.min(idA, idB), highId = math.max(idA, idB) })
					end
				end
			end
		end
		-- Joined pair by pair: pairs already sharing a pocket first (so it holds together), then the
		-- closest. A group never grows longer, end to end, than one pocket can hold: TOGETHER_RANGE when
		-- it forms, APART_RANGE once everyone in it already shares the pocket, and when it takes someone
		-- new in, no longer than it already was (give or take JoinSlack). Anyone further along gets
		-- their own box right beside it. (One long chain of players would otherwise become one pocket
		-- with its ends outside its walls.) The order is fixed by position and UserId, so the same
		-- players make the same groups pass after pass.
		table.sort(candidates, function(x, y)
			if x.shared ~= y.shared then
				return x.shared
			elseif x.gap ~= y.gap then
				return x.gap < y.gap
			elseif x.lowId ~= y.lowId then
				return x.lowId < y.lowId
			end
			return x.highId < y.highId
		end)
		local parentOf, lowS, highS, keyOf, inGroup = {}, {}, {}, {}, {}
		for i, member in members do
			parentOf[i] = i
			lowS[i], highS[i] = member.s, member.s
			keyOf[i] = pocketKey[member.player] or false -- the pocket every member of this group was in last pass
			inGroup[i] = { i } -- (per group root) its members' indices
		end
		local function find(i: number): number
			while parentOf[i] ~= i do
				parentOf[i] = parentOf[parentOf[i]]
				i = parentOf[i]
			end
			return i
		end
		for _, pair in candidates do
			local ra, rb = find(pair.i), find(pair.j)
			if ra ~= rb then
				-- On a loop a group is unwrapped into one frame: every member of a root, and that root's
				-- lowS / highS, share it. Two groups meeting over the seam are a whole number of laps
				-- apart (an exact count: no floating-point residue on the ordinary merges).
				local path = members[pair.i].track.lane.path
				local shift = 0 -- laps to add to ra's group so it sits in rb's frame
				if path.loop then
					shift = math.round((members[pair.j].s - members[pair.i].s) / path.length) * path.length
				end
				local low, high = math.min(lowS[ra] + shift, lowS[rb]), math.max(highS[ra] + shift, highS[rb])
				local same = keyOf[ra] ~= false and keyOf[ra] == keyOf[rb]
				local limit = if same then APART_RANGE else TOGETHER_RANGE
				local key = if same then keyOf[ra] else false
				if not same then
					-- Someone new beside a pocket that already holds together (dropped in next to a member,
					-- or back from a moment with their wall open) joins it if it ends up no longer than it
					-- already is, give or take JoinSlack. It keeps its key, so a second newcomer gets in
					-- this same pass.
					for _, root in { ra, rb } do
						local stretch = math.min(highS[root] - lowS[root] + WC.JoinSlack, APART_RANGE)
						if keyOf[root] ~= false and stretch > limit then
							limit, key = stretch, keyOf[root]
						end
					end
				end
				if TrafficRooms.sameRoom(members[pair.i].player, members[pair.j].player) then
					limit = math.huge -- (only room-mates pair with room-mates: see the candidates above)
				end
				local ok = high - low <= limit
				-- Nor through a third player: two people kept apart never end up in one group.
				if ok and #pocketFilters > 0 and (#inGroup[ra] > 1 or #inGroup[rb] > 1) then
					ok = not keptApart(members, inGroup[ra], inGroup[rb])
				end
				if ok then
					if shift ~= 0 then
						for _, x in inGroup[ra] do
							members[x].s += shift
						end
					end
					parentOf[ra] = rb
					lowS[rb], highS[rb] = low, high
					keyOf[rb] = key
					for _, x in inGroup[ra] do
						table.insert(inGroup[rb], x)
					end
					inGroup[ra] = nil
				end
			end
		end
		local byRoot = {}
		local groups = {} -- { { key = lowest member UserId, members = { member } } }
		for i, member in members do
			local root = find(i)
			local group = byRoot[root]
			if not group then
				group = { key = math.huge, members = {} }
				byRoot[root] = group
				table.insert(groups, group)
			end
			table.insert(group.members, member)
			group.key = math.min(group.key, member.player.UserId)
		end
		for _, group in groups do
			liveBoxKeys[group.key] = true
		end
		-- A stable order, so the same box always gets first pick of contested cars.
		table.sort(groups, function(a, b)
			return a.key < b.key
		end)
		table.clear(pocketKey)
		for _, group in groups do
			-- A group is all idle or all active, except a room, which never goes idle: an idle box frees the
			-- lanes beside it, and a room that did would open its sides to anyone who sat still for a moment.
			local idle = group.members[1].idle
			if #group.members > 1 and TrafficRooms.roomOf(group.members[1].player) then
				idle = false
			end
			buildBox(group.members, now, used, idle)
		end
	end
	for _, car in cars do
		if car.escort and car.escortPass ~= wallPass then
			releaseEscort(car)
		end
	end
	-- Only what each budget still has room for: a slot its own full budget can't take a car for is
	-- filled by swapping a far car of that budget (fillSlot), so it needs no room in the total.
	local short = TrafficService.wallShortNow
	for group, count in short do
		short[group] = math.min(count, math.max(0, (GROUP_CAP[group] or 0) - (groupCount[group] or 0)))
	end
	TrafficService.jamBudget.setWallShort(short)
end

local function cleanup(now: number)
	for i = #blockers, 1, -1 do
		local blocker = blockers[i]
		if now >= blocker.untilTime then
			for _, inst in blocker.parts do
				inst:Destroy()
			end
			table.remove(blockers, i)
		end
	end
	for _, car in cars do
		if car.pinned and car.expiresAt and now >= car.expiresAt then
			local f = car.personality.speedFactor
			car.pinned = false
			car.noLaneChangeUntil = 0
			car.desired = car.lane.speedLimit * rng:NextNumber(f[1], f[2])
		end
	end
	for player, untilTime in sirens do
		if now >= untilTime or not player.Parent then
			sirens[player] = nil
		end
	end
	for player in drifting do
		if not player.Parent then
			drifting[player] = nil
		end
	end
	for player, untilTime in wallOpenUntil do
		if now >= untilTime or not player.Parent then
			wallOpenUntil[player] = nil
		end
	end
end

local function manage(now: number)
	cleanup(now)
	-- The jam's own cap follows its drivers (JamBudget): every traffic wall borrows about a dozen cars,
	-- so a full server needs more than a quiet one. The server's total over every budget (and the
	-- physics-rate valve) is step 3's. Forced spawns (paid convoys) keep the same headroom over it.
	do
		local drivers = 0
		for _, track in tracks do
			if track.road and jamRoads[track.road] then
				drivers += 1
			end
		end
		local budget = TrafficService.jamBudget.cap(drivers, if JAM then JC.MaxCars else TC.MaxCars)
		if budget ~= MAX_CARS then
			hardCap += budget - MAX_CARS
			if budget < MAX_CARS then
				-- Stepping down: the cap follows the live count down (never under it, so walls still swap in
				-- a far car instead of stalling) until the jam is back under the new budget.
				GROUP_CAP.highway = math.max(budget, math.min(GROUP_CAP.highway, groupCount.highway))
			end
			MAX_CARS = budget
		end
	end
	local multiplier = if now < densityUntil then densityMultiplier else 1

	local bubbles = {}
	for _, road in roads do
		bubbles[road] = windowsFor(road, now)
	end

	-- 1) Despawn cars that left every bubble. Well past its edge (Traffic.DespawnMargin on the loop,
	-- City.DespawnMargin in a city), so the line where cars go is far enough off not to be seen.
	CityFlow.clearKept()
	for _, car in cars do
		if not car.dead and not car.flung and not car.pinned and now >= car.holdUntil then
			local inside = false
			local margin = if car.lane.road.kind == "highway" then TC.DespawnMargin or 60 else CITY.DespawnMargin or 60
			local bubble = bubbles[car.lane.road]
			for _, list in { bubble.windows, bubble.extra } do
				for _, w in list do
					if inWindow(car.lane.road, w, car.s, margin) then
						inside = true
						break
					end
				end
			end
			-- (A city car a driver can see stays, but only on spare budget: CityFlow.keep.)
			if not inside and not CityFlow.keep(car, tracks) then
				despawn(car)
			end
		end
	end

	-- 2) How many cars does each stretch of lane want? Highways (the jam) and each district scale to
	-- their own budget, and the jam is topped up first, so a city never thins the jam out.
	local highways = { budget = MAX_CARS, wanted = 0, requests = {} }
	-- The loop round a city junction near a driver (bubble.extra): its own few cars on top of the
	-- jam's, topped up only after the jam round the drivers in it.
	local junctionCars = CITY.JunctionCars or 0
	local junctionGroup = { budget = junctionCars, wanted = 0, requests = {} }
	-- The jam's cap is raised by JunctionCars while a junction has a window, and stays raised until
	-- the cars over it have gone (out of every window), so the wall never finds the jam "over budget".
	if groupCount.highway <= MAX_CARS then
		GROUP_CAP.highway = MAX_CARS
	else
		-- Over budget (convoys, merges, a budget that stepped down): never under MAX_CARS, never over
		-- the live count, so it settles as cars leave.
		GROUP_CAP.highway = math.max(MAX_CARS, math.min(GROUP_CAP.highway, groupCount.highway))
	end
	local cities = {} -- [group] = { budget, wanted, requests, name }
	local cityOrder = {}
	for _, road in roads do
		-- An exit gate: nothing ever appears before it (a car there would queue at the shut gate,
		-- beside the jam on its asphalt, and the exit lane must stay free for a player sent through).
		-- Past it the exit is an ordinary city road, so cars are seen driving into the city: they
		-- spawn gateMargin() beyond the Block (never touching it) and only ever drive away from it.
		-- An open exit (no gate) still gets cars only past where it leaves the jam's shoulder.
		local floorS = if road.gateS then road.gateS + gateMargin() elseif road.spawnFromS then road.spawnFromS else 5
		local group = highways
		if road.kind ~= "highway" then
			local name = groupOf(road)
			group = cities[name]
			if not group then
				-- (Less, downtown, the slots kept for garage cars, so they replace mid-street pop-ins
				-- instead of adding to them.)
				local reserve = if name == DOWNTOWN then downtownReserve else 0
				local budget = math.max(0, (GROUP_CAP[name] or 0) - reserve)
				-- (cap: the budget before the server's total shares it out, JamBudget.share)
				group = { budget = budget, cap = budget, wanted = 0, requests = {}, name = name }
				cities[name] = group
				table.insert(cityOrder, name)
			end
		end
		local spacing = if CityFlow.wide(road)
			then CITY.WideStreetSpacing or CITY.StreetSpacing
			elseif road.kind == "street" then CITY.StreetSpacing
			elseif road.kind == "ramp" then CITY.RampSpacing
			else SPACING
		local bubble = bubbles[road]
		local sources = {} -- { window, the group it asks for cars from, refill from its upstream end }
		for _, w in bubble.windows do
			table.insert(sources, { w, group, false })
		end
		if junctionCars > 0 then
			for _, w in bubble.extra do
				table.insert(sources, { w, junctionGroup, true })
				GROUP_CAP.highway = MAX_CARS + junctionCars
			end
		end
		for _, lane in road.lanes do
			for _, source in sources do
				local w, target = source[1], source[2]
				-- (A loop lane has no ends and no links: its window is used as it is, and `to` may pass L.
				-- Only highways can be loops, and they have no gates.)
				local loop = lane.path.loop
				local from = if loop then w[1] else math.max(floorS, w[1])
				local to = if loop then w[2] else math.min(lane.linkFrom - 30, w[2]) -- never inside a turn or a merge
				if deadEndLane(lane) then
					to = math.min(to, lane.path.length - EXIT_LANE_REACH) -- room to move over to the exit lane
				end
				if to > from then
					local wanted = (to - from) / spacing * multiplier
					target.wanted += wanted
					-- A city window that runs to the lane's end counts the cars queued at the lights
					-- past `to` too, or the queue keeps growing.
					local toEnd = target ~= highways and w[2] >= lane.linkFrom - 30
					table.insert(target.requests, {
						lane = lane,
						from = from,
						to = to,
						countFrom = from,
						countTo = if toEnd then lane.path.length else to,
						wanted = wanted,
						playerS = bubble.playerS,
						ring = w.whole, -- the windows cover a whole loop (windowsFor): pickSpawn has no far edge
						upstream = source[3], -- a junction's stretch: refill from where its cars drive in
					})
				end
			end
		end
	end

	-- 3) Top up the emptiest stretches, a few cars per pass: the jam first, then each district (in name
	-- order, the same on every server).
	local spawned = 0
	-- Swaps (a kept car out, a car where it's wanted in) are capped apart from real top-ups, so a full
	-- jam swapping cars never uses up the pass before the junctions and the cities get theirs.
	local swaps, maxSwaps = 0, math.max(1, math.floor(TC.SpawnPerTick / 2))
	table.sort(cityOrder)
	local order = { highways, junctionGroup }
	for _, name in cityOrder do
		table.insert(order, cities[name])
	end
	-- The server's total (JamBudget: every budget together). While what every stretch wants adds up to
	-- more, each budget gets the same share of its wants (stretched thin), and the walls' empty slots
	-- (reserveTotal, from the last wall pass) are left free for the walls.
	local budget = TrafficService.jamBudget
	local total = budget.total(totalCars())
	budget.share(order, total)
	local reserveAll = budget.reserveTotal()
	for _, group in order do
		group.scale = if group.wanted > group.budget then group.budget / group.wanted else 1
	end
	-- Over the total (it stepped down for the server's physics rate): the farthest ambient cars go, out
	-- of sight, a couple a pass, so the walls never wait for the jam to thin out by itself.
	while totalCars() > total and swaps < maxSwaps and retireFarCar(now, nil) do
		swaps += 1
	end
	-- At the total, a stretch under its share takes a car from stretches over theirs (never one a
	-- driver can see: retireFarCar), so a newcomer's road fills without waiting for old cars to drive
	-- off. Every request's share and count, by lane, worked out once per pass on first need.
	local byLane = nil
	local function shares()
		if byLane then
			return
		end
		byLane = {}
		for _, group in order do
			for _, request in group.requests do
				request.share = math.floor(request.wanted * group.scale)
				request.count = 0
				local list = byLane[request.lane]
				if not list then
					list = {}
					byLane[request.lane] = list
				end
				table.insert(list, request)
			end
		end
		for _, other in cars do
			local list = not other.dead and not other.flung and byLane[other.lane]
			if list then
				for _, request in list do
					if LaneMath.inSpan(other.lane.path, other.s, request.countFrom, request.countTo) then
						request.count += 1
					end
				end
			end
		end
	end
	-- A car may go only if every stretch it's in holds more than its share (where a junction's stretch
	-- overlaps a driver's, both must), so a stretch never gives up a car it then asks for again. A car
	-- in none (kept only because a driver can see it) may always go.
	local function overShare(car): boolean
		for _, request in byLane[car.lane] or {} do
			if request.count <= request.share and LaneMath.inSpan(car.lane.path, car.s, request.countFrom, request.countTo) then
				return false
			end
		end
		return true
	end
	local function recount(car, delta: number)
		for _, request in byLane[car.lane] or {} do
			if LaneMath.inSpan(car.lane.path, car.s, request.countFrom, request.countTo) then
				request.count += delta
			end
		end
	end
	local noSpare = false -- the server's total is full and no car anywhere can be given up this pass
	for _, group in order do
		local scale = group.scale
		local groupSwapped = false -- one total-swap per budget per pass, so the cities aren't starved by the jam
		for _, request in group.requests do
			if spawned >= TC.SpawnPerTick then
				return
			end
			if group.name == DOWNTOWN and downtownReserve > 0 and groupCount[DOWNTOWN] >= group.cap then
				break -- the rest of downtown's budget is the garages'
			end
			-- A district (or the jam: the highway group and the junctions' cars share its cap) at its cap:
			-- the stretches round drivers come first, so a car kept only because someone can see it
			-- (CityFlow.keep, the farthest first) makes way. None left: stop asking.
			-- (Over the cap, one car out wouldn't make room, so nothing is swapped: the count settles as
			-- cars leave their windows.) The walls' empty slots in this budget count as taken.
			local capName = group.name or "highway"
			local cap = GROUP_CAP[capName] or 0
			local full = groupCount[capName] + budget.reserve(capName) >= cap
			if full and (groupCount[capName] > cap or swaps >= maxSwaps or not CityFlow.hasKept(capName)) then
				if group.name then
					break
				end
				continue -- (the jam: spawnCar refuses at the cap anyway; a wall may still free a car)
			end
			-- The server's total full (the walls' empty slots count as taken): only a swap.
			local serverFull = not full and totalCars() + reserveAll >= total
			if serverFull and (noSpare or groupSwapped) then
				continue
			end
			if countIn(request.lane, request.countFrom, request.countTo) < math.floor(request.wanted * scale) then
				local s = pickSpawn(request, now)
				if s then
					-- (A kept loop car only from out of a driver's close view, like the wall's recycling.)
					local victim = if full then CityFlow.takeKept(capName, if group.name then nil else WC.RecycleMinDistance) else nil
					if full and not victim then
						continue -- (every kept car turned out to be busy or close: nothing to swap)
					end
					if victim then
						despawn(victim)
						swaps += 1
					elseif serverFull then
						-- Any budget's kept car, or an ambient car from stretches over their share, out of sight.
						shares()
						victim = retireFarCar(now, nil, overShare)
						if not victim then
							noSpare = true
							continue
						end
						recount(victim, -1)
						groupSwapped = true
					end
					-- (A swap is net zero, so it may land at, or over, the server's total.)
					local car = spawnCar(request.lane, s, nil, nil, if victim then { overTotal = true } else nil)
					if car and byLane then
						recount(car, 1)
					end
					if car and not victim then
						spawned += 1
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Public API (used by RageService, SabotageService, JamService, MatchService and others)
--------------------------------------------------------------------------------------------------

function TrafficService.getMainRoad()
	return mainRoad
end

-- Is this road part of the jam (a highway while jam mode is on)? Downtown ramps and streets never
-- are: jam-only things (fender benders, joining, neighbours) check this, or track.road == mainRoad.
function TrafficService.isJamRoad(road): boolean
	return road ~= nil and jamRoads[road] == true
end

-- Where a driver is along the jam: (road, s) on the jam road they're on, or, on a ramp lane running
-- right beside one where the two share asphalt (an exit's lane before its gate, an on-ramp's last
-- stretch), the spot level with them on that jam road. nil anywhere else. So stepping onto a ramp lane
-- isn't a way round anything that's measured along the jam (paid obstacles, buddy progress).
-- Third result: the jam lane they're in, or the one nearest them (lane 1 beside a left-hand ramp, the
-- right lane beside a right-hand one): the lane a ramp driver is level with.
function TrafficService.jamSpot(track): (any, number?, any)
	if not track then
		return nil, nil, nil
	end
	if jamRoads[track.road] then
		return track.road, track.s, track.lane
	end
	if track.road.kind ~= "ramp" then
		return nil, nil, nil
	end
	local road, s, lane = TrafficService.jamSpotAt(track.position or (LaneMath.sample(track.lane.path, track.s)))
	if road or #track.road.lanes < 2 then
		return road, s, lane
	end
	-- A multi-lane ramp (Uptown's four-lane links) is beside the jam wherever its lane nearest the
	-- jam is, so its outer lanes on that stretch aren't a way out of the side-run rules: check the
	-- level spot on its edge lanes too (the one nearest the jam is an edge lane).
	local lanes = track.road.lanes
	for _, other in { lanes[1], lanes[#lanes] } do
		if other ~= track.lane then
			local at = math.clamp(track.s, 0, other.path.length)
			road, s, lane = TrafficService.jamSpotAt((LaneMath.sample(other.path, at)))
			if road then
				return road, s, lane
			end
		end
	end
	return nil, nil, nil
end

-- The spot (road, s) on the nearest jam-road lane within 2.5 lane widths of a world position (height
-- counted, so a road above or below doesn't match), or nil. For a car off the lanes right beside the
-- jam (a ramp lane, the shoulder, the verge). Third result: that nearest lane (the edge lane on the
-- side they're on, whichever side of the road that is).
function TrafficService.jamSpotAt(position: Vector3): (any, number?, any)
	local bestRoad, bestS, bestLane, bestDistance = nil, nil, nil, Config.Map.LaneWidth * 2.5
	for road in jamRoads do
		for _, lane in road.lanes do
			local s, distance = LaneMath.project(lane.path, position)
			if distance < bestDistance then
				bestRoad, bestS, bestLane, bestDistance = road, s, lane, distance
			end
		end
	end
	return bestRoad, bestS, bestLane
end

-- Where a player last was on a jam road (road, s, lane), if it was within maxAge seconds; nil
-- otherwise. For someone off the lanes just now (a RESET, the verge, round an on-ramp's bend), so
-- leaving the jam for a moment is never a way past a paid obstacle that was ahead of them.
function TrafficService.recentJamSpot(player: Player, maxAge: number): (any, number?, any)
	local spot = lastJamSpots[player]
	if spot and os.clock() - spot.at <= maxAge then
		return spot.road, spot.s, spot.lane
	end
	return nil, nil, nil
end

-- Is this driver on a ramp lane right beside a jam road (see jamSpot)? For the jam's purposes
-- they're still in it.
function TrafficService.isBesideJam(track): boolean
	return track ~= nil and not jamRoads[track.road] and TrafficService.jamSpot(track) ~= nil
end

-- How fast a lane's traffic is really moving around distance s: the NPCs' average speed within
-- `radius`, never more than the jam's own cap there (crawlSpeedAt), which is also the answer when
-- there are none. A queue behind roadwork counts as stopped, whatever the wave says.
function TrafficService.trafficSpeedAt(lane, s: number, radius: number): number
	local cap = TrafficService.crawlSpeedAt(lane, s)
	local total, count = 0, 0
	for _, car in cars do
		if not car.dead and not car.flung and car.lane == lane and math.abs(LaneMath.delta(lane.path, s, car.s)) <= radius then
			total += car.v
			count += 1
		end
	end
	return if count > 0 then math.min(cap, total / count) else cap
end

function TrafficService.getRoads()
	return roads
end

-- Where a player's car is on the road network, or nil if they're not driving on a lane.
-- { road, lane, s, v (speed along the lane), length, model, player, at }
function TrafficService.getTrack(player: Player)
	return tracks[player]
end

function TrafficService.isSpotClear(lane, s: number, radius: number): boolean
	return spotClear(lane, s, radius, os.clock())
end

-- Removes NPC cars near distance s in a lane (e.g. before teleporting a player there). On a loop s
-- may be unwrapped (a spot plus an offset): cars are measured from it the short way round.
function TrafficService.clearSpot(lane, s: number, radius: number)
	for _, car in cars do
		if not car.dead and not car.flung then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then ghostS(car) else nil
			if carS and math.abs(LaneMath.delta(lane.path, s, carS)) < radius then
				despawn(car)
			end
		end
	end
end

-- Spawns `count` cars of a personality just ahead of the target, in their lane or every lane.
-- opts: { allLanes, distance, duration, speedFactor, noLaneChange }
function TrafficService.spawnConvoy(target: Player, personalityId: string, count: number, opts): boolean
	opts = opts or {}
	local track = tracks[target]
	if not track then
		return false
	end
	local now = os.clock()
	local personality = DriverPersonalities.ById[personalityId] or DriverPersonalities.List[1]
	local _, targetRoot = VehicleService.getVehicle(target)
	local position = if targetRoot then targetRoot.Position else LaneMath.sample(track.lane.path, track.s)
	local lanes = if opts.allLanes then track.road.lanes else { track.lane }
	local spacing = if personality.body == "Truck" or personality.body == "Bus" then 42 else 24
	local any = false
	for _, lane in lanes do
		-- Lanes share one distance axis, so the target's s works in every lane (projecting the
		-- position onto a far lane could land on the road above or below at a crossing).
		local base = track.s + (opts.distance or 70)
		TrafficService.clearSpot(lane, base + (count - 1) * spacing / 2, count * spacing / 2 + 20)
		for i = 1, count do
			local s = LaneMath.wrap(lane.path, base + (i - 1) * spacing)
			-- (Not off the end of an open road. A loop has none: the convoy carries on past the seam.)
			if lane.path.loop or s < lane.path.length - 40 then
				local car = spawnCar(lane, s, personality, true)
				if car then
					any = true
					car.pinned = true
					car.expiresAt = now + (opts.duration or 30)
					if opts.speedFactor then
						car.desired = lane.speedLimit * opts.speedFactor
					end
					car.v = math.min(car.desired, math.max(0, track.v * 0.5))
					if opts.noLaneChange then
						car.noLaneChangeUntil = car.expiresAt
					end
				end
			end
		end
	end
	return any
end

local function anchoredPart(name: string, size: Vector3, cframe: CFrame, color: Color3): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	return part
end

local function addCone(folder: Instance, name: string, lane, s: number, lateral: number)
	local cone = anchoredPart(name, Vector3.new(3, 1.6, 1.6), LaneMath.cframeAt(lane.path, s, lateral, 1.5) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(255, 120, 0))
	cone.Shape = Enum.PartType.Cylinder
	cone.Parent = folder
end

-- Closes the target's lane with cones a little way ahead of them. Returns false (a purchase is then
-- refunded as a token) if it can't: too near the end of the road, or another player is already in
-- that stretch of the lane (they'd be fenced in).
function TrafficService.addConstruction(target: Player, length: number, duration: number): boolean
	local track = tracks[target]
	if not track then
		return false
	end
	local lane = track.lane
	-- The blocker is { s = s0 (canonical), sEnd = s0 + length }: on a loop the cones run on through the
	-- seam (sEnd may pass L; cframeAt takes any s round the ring), so it is never refused for the seam.
	local s0 = LaneMath.wrap(lane.path, track.s + 90)
	if not lane.path.loop and s0 + length > lane.path.length - 20 then
		return false
	end
	local laneWidth = Config.Map.LaneWidth
	-- A tight row of cones down both edges of the lane (gaps narrower than any car), so nobody slips
	-- into the closed lane from beside it and drives past the jam inside it. Set in from the lane
	-- edges, so the cars beside it clear them even while they make room for someone.
	local edge = laneWidth / 2 - WC.RoadworkFenceInset
	for _, other in tracks do
		local otherS = LaneMath.near(lane.path, s0, other.s) -- the other player in the roadwork's frame
		if other.road == track.road and otherS > s0 - 15 and otherS < s0 + length + 5 then
			if other.lane == lane then
				return false -- they'd be fenced in (a player on the shoulder beside it counts too)
			end
			-- Riding the line in the next lane: the fence would land on their car.
			local toward = lane.index - other.lane.index -- 1: the closed lane is on their right
			if math.abs(toward) == 1 and toward * other.lateral > laneWidth - edge - 0.8 - PLAYER_HALF_WIDTH then
				return false
			end
		end
	end
	TrafficService.clearSpot(lane, s0 + length / 2, length / 2 + 10)
	local folder = Instance.new("Folder")
	folder.Name = "SurpriseRoadwork"
	-- In a highway's edge lane the barrier runs on across the hard shoulder into the side barrier, so
	-- the closed stretch can't be driven round on the shoulder (along it, the side barrier and the
	-- fence keep everyone out). Not where a ramp runs along the shoulder there: the barrier stays in
	-- the lane, so it never closes the ramp. (Downtown streets and ramps have no such shoulder.)
	local laneCount = #lane.road.lanes
	local shoulder = if lane.road.kind ~= "highway" or laneCount < 2
		then 0
		elseif lane.index == laneCount then 1
		elseif lane.index == 1 then -1
		else 0
	if shoulder ~= 0 then
		for _, offset in { laneWidth / 2 + 2, laneWidth / 2 + WC.ShoulderReach / 2, laneWidth / 2 + WC.ShoulderReach + 1 } do
			local hit = RoadNetwork.project(LaneMath.cframeAt(lane.path, s0, shoulder * offset, 1.5).Position)
			if hit and hit.lane ~= lane then
				shoulder = 0
				break
			end
		end
	end
	local near, far = -(laneWidth / 2 - 1), laneWidth / 2 - 1
	if shoulder > 0 then
		far = laneWidth / 2 + WC.ShoulderReach + 1 -- a stud into the side barrier, so a curve leaves no gap
	elseif shoulder < 0 then
		near = -(laneWidth / 2 + WC.ShoulderReach + 1)
	end
	local barrier = anchoredPart("Barrier", Vector3.new(far - near, 3, 1), LaneMath.cframeAt(lane.path, s0, (near + far) / 2, 1.5), Color3.fromRGB(255, 140, 0))
	barrier.Parent = folder
	for d = 12, length, 12 do
		addCone(folder, "Cone", lane, s0 + d, 0)
	end
	for d = 0, length, WC.RoadworkFenceSpacing do
		addCone(folder, "Fence", lane, s0 + d, -edge)
		addCone(folder, "Fence", lane, s0 + d, edge)
	end
	folder.Parent = rootFolder
	table.insert(blockers, {
		id = newId(),
		road = track.road,
		laneIndex = lane.index,
		s = s0,
		sEnd = s0 + length,
		untilTime = os.clock() + duration,
		kind = "Construction",
		parts = { folder },
	})
	return true
end

local TRAIN_LENGTH = 520 -- studs, when the ground either side of the road is clear that far
local TRAIN_MIN_LENGTH = 60 -- shorter than this and there's no train: the crossing is refused
local TRAIN_PROBE_STEP = 5 -- studs between the lane points trainClearance checks

-- How far from the road's centre the ground on each side (along `across`, then `-across`) stays
-- clear of every other road, and of this road further along round a bend, at train height, up to
-- `reach`. The train sweeps through whatever is in that band, cars included, so it must never cross
-- downtown or a ramp. It walks every lane in short steps, ends included, so a junction corner where
-- two streets stop counts too.
local function trainClearance(road, s: number, centre: Vector3, across: Vector3, reach: number): (number, number)
	local flatAcross = Vector3.new(across.X, 0, across.Z)
	flatAcross = if flatAcross.Magnitude > 1e-3 then flatAcross.Unit else Vector3.xAxis
	local plus, minus = reach, reach
	for _, other in roads do
		for _, lane in other.lanes do
			local points, cum = lane.path.points, lane.path.cum
			for i = 1, #points - 1 do
				local a, b = points[i], points[i + 1]
				local pieces = math.max(1, math.ceil((b - a).Magnitude / TRAIN_PROBE_STEP))
				for k = 0, pieces do
					local t = k / pieces
					local laneS = cum[i] + (cum[i + 1] - cum[i]) * t
					if other ~= road or math.abs(LaneMath.delta(lane.path, s, laneS)) > 40 then
						local offset = a:Lerp(b, t) - centre
						if offset.Y > -8 and offset.Y < 16 then -- a car there would meet the train's body
							local flat = Vector3.new(offset.X, 0, offset.Z)
							local along = flat:Dot(flatAcross)
							if (flat - flatAcross * along).Magnitude < Config.Map.LaneWidth then
								if along >= 0 then
									plus = math.min(plus, along)
								else
									minus = math.min(minus, -along)
								end
							end
						end
					end
				end
			end
		end
	end
	return plus, minus
end

-- A freight train crosses the whole road at distance s. Everyone waits. Everyone rages.
function TrafficService.addTrainCrossing(road, s: number, duration: number): boolean
	if not road then
		return false
	end
	-- The train runs across open ground beside the jam only: never downtown, on a bridge, raised
	-- road, overpass or in a tunnel. Returning false refunds a purchased Freight Train as a token.
	-- (Not within 30 studs of an open road's ends. A loop has none, and callers may pass a spot plus an
	-- offset there, so s is taken round the ring first.)
	s = LaneMath.wrap(road, s)
	if road.kind ~= "highway" or RoadNetwork.featureAt(road, s) ~= nil or (not road.loop and (s < 30 or s > road.length - 30)) then
		return false
	end
	local firstLane, lastLane = road.lanes[1], road.lanes[#road.lanes]
	local a = LaneMath.cframeAt(firstLane.path, s)
	local b = LaneMath.cframeAt(lastLane.path, (LaneMath.project(lastLane.path, a.Position)))
	local acrossVector = b.Position - a.Position
	local across = if acrossVector.Magnitude > 1 then acrossVector.Unit else a.RightVector
	local centre = a.Position:Lerp(b.Position, 0.5)
	local roadWidth = acrossVector.Magnitude + Config.Map.LaneWidth + 24
	-- It runs from fully off the road on one side to fully off it on the other, so it needs clear
	-- ground its own length past the road edge both ways; a shorter train fits a tighter spot.
	local reach = roadWidth / 2 + TRAIN_LENGTH
	local clearOneSide, clearOtherSide = trainClearance(road, s, centre, across, reach)
	local trainLength = math.min(TRAIN_LENGTH, math.min(clearOneSide, clearOtherSide) - roadWidth / 2 - 10)
	if trainLength < TRAIN_MIN_LENGTH then
		return false
	end
	for _, lane in road.lanes do
		TrafficService.clearSpot(lane, s, 30)
	end
	local facing = CFrame.lookAt(centre, centre + across)

	local folder = Instance.new("Folder")
	folder.Name = "FreightTrain"
	local train = anchoredPart("Train", Vector3.new(10, 12, trainLength), facing * CFrame.new(0, 7, trainLength / 2 + roadWidth / 2), Color3.fromRGB(125, 45, 35))
	train.Material = Enum.Material.Metal
	train.Parent = folder

	local sign = anchoredPart("CrossingSign", Vector3.new(1, 1, 1), CFrame.new(centre + Vector3.new(0, 18, 0)), Color3.new(1, 1, 1))
	sign.Transparency = 1
	sign.CanCollide = false
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(260, 50)
	gui.MaxDistance = 400
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.fromRGB(200, 30, 30)
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = "🚂 TRAIN CROSSING"
	label.Parent = gui
	gui.Parent = sign
	sign.Parent = folder

	folder.Parent = rootFolder
	-- (required here, not at the top: this module is close to Luau's 200-locals limit)
	require(Shared:WaitForChild("Sfx")).play("TrainHorn", train, { range = 600, lifetime = duration + 1 })
	-- The living world's props stand on the land the train sweeps across: hide the ones in its path
	-- while it runs (WorldBuilder), so it doesn't plough through houses.
	local sweep = roadWidth + trainLength * 2 + 20
	WorldBuilder.hideInBox(facing * CFrame.new(0, 25, 0), Vector3.new(16, 60, sweep), duration + 0.5)
	TweenService:Create(train, TweenInfo.new(duration, Enum.EasingStyle.Linear), {
		CFrame = facing * CFrame.new(0, 7, -(trainLength / 2 + roadWidth / 2)),
	}):Play()
	local from = LaneMath.wrap(road, s - 10) -- a blocker's s is stored canonical; its sEnd is s + length
	table.insert(blockers, {
		id = newId(),
		road = road,
		laneIndex = nil,
		s = from,
		sEnd = if road.loop then from + 20 else s + 10,
		untilTime = os.clock() + duration,
		kind = "Train",
		parts = { folder },
	})
	return true
end

-- NPCs in the player's lane ahead of them pull over for `duration` seconds (up to the next player in
-- the lane: applySirens).
function TrafficService.addSiren(player: Player, duration: number)
	if TrafficRooms.roomOf(player) then
		return -- a room opens for nothing (Config.Rooms). (Sabotage items are off: Config.Sabotage.ItemsEnabled)
	end
	sirens[player] = os.clock() + duration
	TrafficService.openWall(player, duration + WC.OpenGrace) -- a paid Siren must not be boxed in
end

function TrafficService.setDensityMultiplier(multiplier: number, duration: number)
	densityMultiplier = multiplier
	densityUntil = os.clock() + duration
end

local function fling(car, from: Vector3)
	if car.flung or car.dead then
		return
	end
	car.flung = true
	car.pinned = false
	car.alignPos.Enabled = false
	car.alignOri.Enabled = false
	if car.spinSolid then -- mid-wipeout (spinOut): solid again, so it tumbles instead of sinking
		for _, part in car.spinSolid do
			part.CanCollide = true
		end
		car.spinSolid = nil
	end
	local away = car.root.Position - from
	away = Vector3.new(away.X, 0, away.Z)
	away = if away.Magnitude > 0.1 then away.Unit else car.root.CFrame.RightVector
	local mass = car.root.AssemblyMass
	car.root:ApplyImpulse((away * 80 + Vector3.new(0, 75, 0)) * mass)
	car.root:ApplyAngularImpulse(Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * mass * 120)
	task.delay(TC.FlingDespawnAfter, despawn, car)
end

-- Rage Mode: launches every NPC car within `radius` of the player. Returns how many.
function TrafficService.flingNear(player: Player, radius: number): number
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return 0
	end
	local origin = root.Position
	local count = 0
	for _, car in cars do
		local offset = car.root.Position - origin
		-- A car on the road above or below you where roads cross isn't "around" you (same rule as the
		-- neighbours card).
		if
			not car.dead
			and not car.flung
			and offset.Magnitude < radius
			and math.abs(offset.Y) <= JC.NeighborMaxHeightGap
			and not TrafficRooms.holds(car, os.clock()) -- Rage Mode never knocks a room's walls down
		then
			fling(car, origin)
			count += 1
		end
	end
	return count
end

-- 🤬 Rage Mode's rampage (RampageService): the models of the live NPC cars within `radius` of a
-- point, nearest first, each with its distance. Same height rule as flingNear; what may be done to
-- each (walls, rooms) is decided by blowUp / spinOut when RampageService asks for it.
function TrafficService.carsNear(origin: Vector3, radius: number): { { model: Instance, distance: number } }
	local found = {}
	for _, car in cars do
		if not car.dead and not car.flung then
			local offset = car.root.Position - origin
			if offset.Magnitude < radius and math.abs(offset.Y) <= JC.NeighborMaxHeightGap then
				table.insert(found, { model = car.model, distance = offset.Magnitude })
			end
		end
	end
	table.sort(found, function(a, b)
		return a.distance < b.distance
	end)
	return found
end

-- 🔫 The Laser Blaster (LaserService): blows up one NPC car. It is thrown up and tumbles like a
-- Rage Mode fling (a cartoon blast that pushes nothing around it), then is cleared after
-- `clearAfter` seconds and the traffic refills as for any car that leaves. The wreck stops colliding
-- at once, so it can never land on a player's car (the host's impact damage would skip every laser
-- rule). Never another player's wall right in front of or behind them (otherWall): the shooter's own
-- box and side columns are fair game. `strict` (Rage Mode's rampage, which blows up many cars a
-- second): no car of another player's live wall at all, side columns included, as spinOut.
-- Returns (true) or (false, "wall" | nil).
function TrafficService.blowUp(model: Instance, from: Vector3, clearAfter: number, shooter: Player?, strict: boolean?): (boolean, string?)
	local now = os.clock()
	local ownBox = if shooter then walled[shooter] else nil
	for _, car in cars do
		if car.model == model and not car.dead and not car.flung then
			local escort = car.escort
			if otherWall(car, ownBox, now) or TrafficRooms.holds(car, now)
				or (strict and escort ~= nil and escort.box ~= ownBox and now < escort.box.aliveUntil) then
				return false, "wall" -- (a room's walls, its own members' shots included: Config.Rooms)
			end
			car.flung = true
			car.pinned = false
			car.alignPos.Enabled = false
			car.alignOri.Enabled = false
			for _, part in car.model:GetDescendants() do
				if part:IsA("BasePart") then
					part.CanCollide = false
					part.CanTouch = false
				end
			end
			local mass = car.root.AssemblyMass
			local away = car.root.Position - from
			away = Vector3.new(away.X, 0, away.Z)
			away = if away.Magnitude > 0.1 then away.Unit else Vector3.zero
			car.root:ApplyImpulse((away * 30 + Vector3.new(0, 95, 0)) * mass)
			car.root:ApplyAngularImpulse(Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * mass * 160)
			local blast = Instance.new("Explosion")
			blast.Position = car.root.Position
			blast.BlastPressure = 0 -- looks only: never pushes or breaks anything
			blast.DestroyJointRadiusPercent = 0
			blast.ExplosionType = Enum.ExplosionType.NoCraters
			blast.Parent = workspace
			task.delay(math.max(0.2, clearAfter), despawn, car)
			return true
		end
	end
	return false
end

-- 🛢️ An NPC car hit an oil slick dead on (OilService): it is let go of its lane and FLUNG across the
-- road as a loose, tumbling wreck (Landon 2026-12-10: "fling them across the road uncontrollably as
-- well as spinning them"). `velocity` and `spin` are what it leaves with; it never comes back to the
-- traffic: the caller ends it with TrafficService.detonate, and it is cleared after `life` seconds
-- whatever happens. The wreck is made feather-light and moved to the WreckGroup collision group:
-- it bounces off the road, the walls, NPC cars and player cars, but is far too light to shove a
-- player's car anywhere. Same wall rule as spinOut. Returns (flung, why).
function TrafficService.skid(model: Instance, shooter: Player?, velocity: Vector3, spin: Vector3, life: number): (boolean, string?)
	local now = os.clock()
	local ownBox = if shooter then walled[shooter] else nil
	for _, car in cars do
		if car.model == model and not car.dead and not car.flung then
			local escort = car.escort
			if otherWall(car, ownBox, now) or (escort ~= nil and escort.box ~= ownBox and now < escort.box.aliveUntil) or TrafficRooms.holds(car, now) then
				return false, "wall"
			end
			if escort then
				releaseEscort(car)
			end
			car.flung = true
			car.pinned = false
			car.spinSolid = nil
			car.alignPos.Enabled = false
			car.alignOri.Enabled = false
			local light = PhysicalProperties.new(0.05, 0.25, 0.55, 1, 1)
			for _, part in car.model:GetDescendants() do
				if part:IsA("BasePart") then
					part.CollisionGroup = TrafficService.WreckGroup
					part.CustomPhysicalProperties = light
					if part == car.root or part.Name == "Cabin" then
						part.CanCollide = true
					end
				end
			end
			if velocity ~= velocity or spin ~= spin then
				velocity, spin = Vector3.zero, Vector3.zero
			end
			car.root.AssemblyLinearVelocity = if velocity.Magnitude > 200 then velocity.Unit * 200 else velocity
			car.root.AssemblyAngularVelocity = spin
			pcall(function()
				car.root:SetNetworkOwner(nil) -- the server throws it: nobody's device gets to steer the wreck
			end)
			setHazard(car, true)
			task.delay(math.clamp(life, 1, 15), despawn, car)
			return true
		end
	end
	return false
end

-- 💥 The end of a wreck TrafficService.skid threw: a bang that hurts nothing, a last hop, gone.
function TrafficService.detonate(model: Instance): boolean
	for _, car in cars do
		if car.model == model and car.flung and not car.dead and not car.detonated then
			car.detonated = true
			for _, part in car.model:GetDescendants() do
				if part:IsA("BasePart") then
					part.CanCollide = false
					part.CanTouch = false
				end
			end
			local mass = car.root.AssemblyMass
			car.root:ApplyImpulse(Vector3.new(0, 70, 0) * mass)
			car.root:ApplyAngularImpulse(Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * mass * 120)
			local blast = Instance.new("Explosion")
			blast.Position = car.root.Position
			blast.BlastPressure = 0 -- looks only: never pushes or breaks anything
			blast.DestroyJointRadiusPercent = 0
			blast.ExplosionType = Enum.ExplosionType.NoCraters
			blast.Parent = workspace
			task.delay(Config.Powers.Laser.NpcRespawnDelay or 0.95, despawn, car)
			return true
		end
	end
	return false
end

-- 🛢️ An NPC car is knocked by such a wreck (OilService): it wipes out for `duration` seconds and slows to a
-- stop. `wild` (optional) = { turns, slide (studs), hop (studs), roll (degrees), wreck (seconds
-- stopped with hazards afterwards) }; without it, one flat spin. It is scripted along the car's
-- own lane (targetCFrame), not loose physics, and the car is non-solid meanwhile, so a wipeout
-- never shoves a player's car. Like blowUp, never a car boxing in another player (otherWall); the
-- shooter's own wall cars are fair game.
-- Returns (spun, why): why "wall" when it is another player's wall car.
function TrafficService.spinOut(model: Instance, duration: number, shooter: Player?, wild): (boolean, string?)
	local now = os.clock()
	local ownBox = if shooter then walled[shooter] else nil
	for _, car in cars do
		if car.model == model and not car.dead and not car.flung then
			if car.spinUntil and now < car.spinUntil then
				return false, "spinning"
			end
			-- Stricter than blowUp: no car of another player's live wall at all, side columns
			-- included. A wipeout leaves the car in its slot as a ghost for seconds, which would
			-- let that player drive out through it.
			local escort = car.escort
			if otherWall(car, ownBox, now) or (escort ~= nil and escort.box ~= ownBox and now < escort.box.aliveUntil) or TrafficRooms.holds(car, now) then
				return false, "wall"
			end
			if escort then
				releaseEscort(car) -- the shooter's own wall car: the next wall pass replaces it
			end
			car.spinFrom, car.spinUntil = now, now + math.max(0.3, duration)
			car.spinDir = if rng:NextNumber() < 0.5 then -1 else 1
			wild = if type(wild) == "table" then wild else {}
			car.spinWild = {
				turns = math.clamp(math.floor(tonumber(wild.turns) or 1), 1, 6), -- whole turns: it ends straight
				slide = math.clamp(tonumber(wild.slide) or 0, 0, 12),
				hop = math.clamp(tonumber(wild.hop) or 0, 0, 6),
				roll = math.rad(math.clamp(tonumber(wild.roll) or 0, 0, 60)),
			}
			-- `coast` (the slick edge of a puddle): it keeps driving through the spin and carries on
			-- afterwards. Otherwise it is crashed for the whole spin and then `wreck` seconds more
			-- (hazards on, traffic piles up behind it). Either way a spinning car is never picked for
			-- a wall (wallCandidate) and never changes lanes, so a ghost can't join someone's box.
			car.spinCoast = wild.coast == true
			if not car.spinCoast then
				local wreck = math.max(0, tonumber(wild.wreck) or 0)
				car.crashedUntil = math.max(car.crashedUntil, car.spinUntil + wreck)
			end
			-- While it turns, its corners swing out past its lane (a semi's reach the next lane's
			-- centre): it goes non-solid so it never shoves a player's car (shielded or not) around.
			-- AlignPosition holds its height meanwhile; the step loop makes it solid again after.
			if not car.spinSolid then
				local solid = {}
				for _, part in car.model:GetDescendants() do
					if part:IsA("BasePart") and part.CanCollide then
						part.CanCollide = false
						table.insert(solid, part)
					end
				end
				car.spinSolid = solid
			end
			return true
		end
	end
	return false
end

-- NPCs react to being honked at, depending on their personality.
function TrafficService.onHonk(player: Player)
	local track = tracks[player]
	if not track then
		return
	end
	local now = os.clock()
	for _, car in cars do
		-- Wall cars other than a front wall hold their slots, so they can't yield, spite or brake check.
		local holding = car.escort and not car.escort.front
		if not car.dead and not car.flung and not holding and (car.lane == track.lane or car.toLane == track.lane) then
			local gap = LaneMath.delta(track.lane.path, track.s, car.s)
			if gap > 0 and gap < TC.HonkReactionRange then
				local reaction = car.personality.honkReaction
				if reaction == "yield" then
					car.wantsOutUntil = now + 2
					car.nextDecision = math.min(car.nextDecision, now + 0.2)
				elseif reaction == "spite" then
					car.spiteUntil = now + 4 -- slows down. On purpose.
				elseif reaction == "brakeCheck" and now > car.brakeUntil + 2 then
					car.brakeFrom, car.brakeUntil = now, now + 0.8
					TrafficService.BrakeChecked:Fire(player)
				end
			end
		end
	end
end

-- Fender bender: every NPC in the jam stops dead (hazards on) for `duration` seconds.
-- Players can still Drive Away (parted cars pull aside) but most will just sit there. Together.
function TrafficService.startStandstill(duration: number)
	local now = os.clock()
	standstillFrom, standstillUntil = now, now + duration
	surgeUntil = 0
end

-- Ends the standstill now and lets the jam flow at `speed` for `duration` seconds.
function TrafficService.endStandstill(surgeDuration: number, speed: number)
	local now = os.clock()
	standstillUntil = 0
	surgeUntil = now + surgeDuration
	surgeSpeed = speed
end

function TrafficService.isStandstill(): boolean
	return os.clock() < standstillUntil
end

-- Is the bumper-to-bumper jam on? (Config.Jam.Enabled)
function TrafficService.isJam(): boolean
	return JAM
end

-- DRIVE AWAY: every NPC up to Config.Jam.EscapeRange ahead of the player in their lane pulls
-- aside (alternating left/right, or toward the road edge in an edge lane, never into the side the
-- player drives along) and waits, hazards on, until the player is past. The 10-second clip: the jam
-- parts and you squeeze out between two rows of blinking cars while your ex-neighbour sits there.
-- The opening ends short of the next player in the lane (and the car right behind them), and at a car
-- with nowhere to pull over. Another box's side column in the way leans toward its box instead
-- (squeezable), so you get by on the far side and they stay boxed in. Paid sabotage convoys (pinned
-- cars) don't move: Drive Away isn't a free counter to a bought item.
-- Returns how many cars make way; how many are already aside for SOMEONE ELSE (dryRun only, see
-- below); how far ahead the opening reaches; and what ended it short of EscapeRange: "player"
-- (another player, or the car right behind them) or "stuck" (a car with nowhere to go), else nil.
-- dryRun = true only counts (so a paid Drive Away into an empty lane is free). takeOver = true makes
-- the cars already aside for someone else wait for this player too, without opening their wall: the
-- lane is someone else's opening, not a way out of the box (JamService's free take-over).
function TrafficService.openEscape(player: Player, duration: number, dryRun: boolean?, takeOver: boolean?): (number, number, number, string?)
	local track = tracks[player]
	if not track then
		return 0, 0, 0, nil
	end
	if TrafficRooms.roomOf(player) then
		return 0, 0, 0, "room" -- a room opens for nothing (Rage Mode included): only 🚪 LEAVE, which leaves it first
	end
	local now = os.clock()
	local path = track.lane.path
	local trackS = predS(track, now)
	local sOf = {} -- [car] = its s in the player's frame (past the seam on a loop: more than L)
	-- Up to the next player in the lane (you can't get past them anyway), and never the cars right in
	-- front of or behind another player: their wall doesn't open because you're leaving.
	local reach = clearUpTo(track.lane, trackS, trackS + JC.EscapeRange, player, now) - trackS
	local why = if reach < JC.EscapeRange - 0.01 then "player" else nil
	local ownBox = walled[player]
	local line = lineOf(track, track.lane)
	local ahead = {}
	for _, car in cars do
		if not car.dead and not car.flung and not car.pinned and car.lane == track.lane and not car.toLane and not otherWall(car, ownBox, now) then
			local cs = LaneMath.near(path, trackS, car.s)
			local ds = cs - trackS
			if ds > 0 and ds < reach then
				table.insert(ahead, car)
				sOf[car] = cs
			end
		end
	end
	table.sort(ahead, function(a, b)
		return sOf[a] < sOf[b] -- nearest first, also when the opening runs through the seam
	end)
	-- How each car makes way, nearest first: edge lanes onto the shoulder, middle lanes alternately left
	-- and right, away from a player or roadwork beside it and from the side the player drives along
	-- (partSideFor). A car that's already aside (a match corridor, another Drive Away) stays on its
	-- side: swinging it across the lane would put it in front of whoever is driving through. A car with
	-- nowhere to go ends the opening there (it stays in lane, so the dry run and the shove see it).
	-- Past another box's side column they all lean toward that box instead, and the player gets by on
	-- the far side (openingLean); when they can't, the opening ends at the column.
	local lean, count = openingLean(ahead, ownBox, line, player, now)
	if count < #ahead then
		local car = ahead[count + 1]
		reach = sOf[car] - car.length / 2 - 2 - trackS
		why = "player"
	end
	local moves = {}
	for i = 1, count do
		local car = ahead[i]
		local dir = leanOf(car, ownBox, now)
		if dir ~= 0 then
			table.insert(moves, { car = car, squeeze = dir })
		elseif car.partSide ~= 0 then
			table.insert(moves, { car = car, side = car.partSide })
		elseif lean ~= 0 and not car.escort then
			table.insert(moves, { car = car, squeeze = lean })
		else
			-- (Past a column, a car of the player's own wall pulls aside to the column's side: it has to stop
			-- being their wall, and leaning would leave it their front car, steering back into their way.)
			local preferred = if lean ~= 0 then lean else asideSide(car, if i % 2 == 1 then 1 else -1, player, now)
			local side = partSideFor(car, preferred, line, player, now)
			if lean ~= 0 and side ~= lean then
				side = 0
			end
			if side == 0 then
				reach = sOf[car] - car.length / 2 - 2 - trackS
				why = "stuck"
				break
			end
			table.insert(moves, { car = car, side = side })
		end
	end
	if dryRun then
		-- Cars that are already aside (someone else's Drive Away, or a match corridor) don't count:
		-- nobody is charged for a lane that's already open. But they only wait for the player they
		-- were parted for (simStep's hold), so they'd pull back in on top of this one: the second
		-- count tells the caller to take them over. (A car leaning for someone else, the same; one
		-- already leaning for this player costs nothing again.)
		local moving, othersAside = 0, 0
		for _, move in moves do
			local car = move.car
			if move.squeeze then
				if now >= car.squeezeUntil then
					moving += 1
				elseif not (car.squeezeFor and car.squeezeFor[player]) then
					othersAside += 1
				end
			elseif now >= car.partedUntil then
				moving += 1
			elseif car.partedBy ~= player and not (car.partedAlso and car.partedAlso[player]) then
				othersAside += 1
			end
		end
		return moving, othersAside, reach, why
	end
	if not takeOver then
		-- The wall lets them go too: Drive Away, skip and Rage Mode are the earned ways out of the box.
		wallOpenUntil[player] = math.max(wallOpenUntil[player] or 0, now + duration + WC.OpenGrace)
	end
	for _, move in moves do
		local car = move.car
		if move.squeeze then
			squeezeIn(car, player, now + duration, move.squeeze)
			continue
		end
		if car.partSide == 0 then
			car.partSide = move.side
			setBlinker(car, move.side)
		end
		if now < car.partedUntil and car.partedBy ~= nil and car.partedBy ~= player then
			-- Still aside for someone else (their Drive Away, Rage Mode, a match corridor): it waits for
			-- both of them, so nobody's parted lane closes on them.
			car.partedAlso = car.partedAlso or {}
			car.partedAlso[player] = true
		else
			if now >= car.partedUntil then
				car.partedAlso = nil -- a new parting: whoever it waited for before is long gone
			end
			car.partedBy = player
		end
		car.partedUntil = math.max(car.partedUntil, now + duration)
	end
	return #moves, 0, reach, why
end

-- Can a player's car be dropped at distance s in this lane? Not inside a roadwork zone or train
-- crossing (anchored cones and gates), and not where a paid sabotage convoy car would have to be
-- deleted to make room. Ordinary NPCs don't count: the caller clears those (clearSpot). On a loop s
-- may be unwrapped (a spot plus an offset).
function TrafficService.canPlaceAt(lane, s: number, radius: number): boolean
	for _, blocker in blockers do
		if blocker.kind ~= "Signal" and blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			local r = LaneMath.near(lane.path, blocker.s, s) -- the spot in the closure's frame
			if r > blocker.s - 40 and r < blocker.sEnd + 20 then
				return false
			end
		end
	end
	for _, car in cars do
		if not car.dead and not car.flung and car.pinned then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then ghostS(car) else nil
			if carS and math.abs(LaneMath.delta(lane.path, s, carS)) < radius then
				return false
			end
		end
	end
	return true
end

-- Is there a paid obstacle (roadwork, a train crossing, or a pinned sabotage convoy) on this road
-- between two distances? MatchService won't shuffle a player past one. On a loop that is the shorter
-- way round from s1 to s2 (s2 may be unwrapped, e.g. a spot plus an offset).
function TrafficService.paidObstacleBetween(road, s1: number, s2: number): boolean
	if not road then
		return false -- (as before: nothing is on a road that isn't there)
	end
	local a, b = s1, LaneMath.near(road, s1, s2) -- on a loop: the shorter way from s1 to s2
	local from, to = math.min(a, b), math.max(a, b)
	for _, blocker in blockers do
		if blocker.kind ~= "Signal" and blocker.road == road then
			local bs, be = spanNear(road, from, blocker)
			if be > from and bs < to then
				return true
			end
		end
	end
	for _, car in cars do
		if not car.dead and not car.flung and car.pinned and car.lane.road == road then
			local cs = LaneMath.near(road, from, car.s)
			if cs > from and cs < to then
				return true
			end
		end
	end
	return false
end

-- Makes the NPCs between fromS and toS in a lane pull aside and wait (the same move as DRIVE AWAY),
-- for `duration` seconds or until `owner` is past them. MatchService calls it every tick to keep a
-- corridor open between two matched players. side: -1 / 1 forces which way they pull over, nil uses
-- the Drive Away rule (edge lanes onto the shoulder, middle lanes split both ways, away from a player
-- or roadwork beside them, never into the side the owner drives along). A car that's already aside
-- keeps its side, so repeated calls never make it swing back and forth. The stretch ends at the next
-- player in the lane (and the car right behind them), and another box's side column leans toward its
-- box instead of pulling aside (squeezable). Returns how many cars make way. Paid sabotage convoys
-- (pinned) don't move.
-- fromS and toS are one frame: on a loop the stretch may leave [0, L) (toS past L, or fromS below 0),
-- so callers must NOT wrap toS. Cars are brought into fromS's frame here.
function TrafficService.partLane(lane, fromS: number, toS: number, duration: number, owner: Player?, side: number?): number
	local now = os.clock()
	local count = 0
	-- Only up to the next player in the lane (the owner can't get past them, and the cars beyond are
	-- their wall), and never the cars right in front of or behind another player.
	toS = clearUpTo(lane, fromS, toS, owner, now)
	local ownBox = if owner then walled[owner] else nil
	local line = if owner then lineOf(tracks[owner], lane) else 0
	if toS <= fromS then
		return 0
	end
	local stretch = {}
	local sOf = {} -- [car] = its s in fromS's frame
	for _, car in cars do
		if not car.dead and not car.flung and not car.pinned and car.lane == lane and not car.toLane then
			local cs = LaneMath.near(lane.path, fromS, car.s)
			if cs > fromS and cs < toS and not otherWall(car, ownBox, now) then
				table.insert(stretch, car)
				sOf[car] = cs
			end
		end
	end
	table.sort(stretch, function(a, b)
		return sOf[a] < sOf[b]
	end)
	-- Past another box's side column the cars lean toward that box instead of pulling aside, so the
	-- owner gets one straight way past on the far side; when they can't, the stretch ends at the column.
	local lean, take = openingLean(stretch, ownBox, line, owner, now)
	for i = 1, take do
		local car = stretch[i]
		local dir = leanOf(car, ownBox, now)
		if dir == 0 and car.partSide == 0 and lean ~= 0 and not car.escort then
			dir = lean -- (a car of the owner's own wall pulls aside to that side instead, below)
		end
		if dir ~= 0 then
			squeezeIn(car, owner, now + duration, dir)
			count += 1
			continue
		end
		if car.partSide == 0 then
			-- The side asked for (away from the player being met), unless a player or roadwork is
			-- there or the owner is driving along that side; then the other side. Neither: it stays
			-- in lane rather than being pushed into someone or the cones.
			local preferred = if lean ~= 0 then lean else side or asideSide(car, if car.id % 2 == 1 then 1 else -1, owner, now)
			local pick = partSideFor(car, preferred, line, owner, now)
			if lean ~= 0 and pick ~= lean then
				pick = 0
			end
			if pick == 0 then
				continue
			end
			car.partSide = pick
			setBlinker(car, pick)
		end
		-- Someone else's Drive Away still has these cars: they keep waiting for that player, and for
		-- this owner too.
		if car.partedBy == nil or car.partedBy == owner or now >= car.partedUntil then
			if now >= car.partedUntil then
				car.partedAlso = nil
			end
			car.partedBy = owner
		elseif owner then
			car.partedAlso = car.partedAlso or {}
			car.partedAlso[owner] = true
		end
		car.partedUntil = math.max(car.partedUntil, now + duration)
		count += 1
	end
	return count
end

-- Holds the NPCs up to `range` studs ahead of a player (in their lane) to `speed` for `duration`
-- seconds. Call it again to keep it going. Returns how many cars it reached.
function TrafficService.paceAhead(player: Player, range: number, speed: number, duration: number): number
	local track = tracks[player]
	if not track then
		return 0
	end
	local now = os.clock()
	local trackS = predS(track, now)
	local count = 0
	for _, car in cars do
		if not car.dead and not car.flung and not car.pinned and car.lane == track.lane then
			local ds = LaneMath.delta(track.lane.path, trackS, car.s)
			if ds > 0 and ds < range then
				car.paceUntil = now + duration
				car.paceSpeed = speed
				count += 1
			end
		end
	end
	return count
end

-- The speed NPC traffic is allowed at distance s in a lane right now (the jam's stop-and-go wave,
-- fender bender and surge included). Outside jam mode, and downtown, it's just the lane's speed limit.
function TrafficService.crawlSpeedAt(lane, s: number): number
	if not jamRoads[lane.road] then
		return lane.speedLimit
	end
	return jamCap({ s = s, lane = lane }, os.clock())
end

-- A stop line across every lane of `road` at distance s. state: true or "red" (NPCs stop before it),
-- "amber" (NPCs that can stop comfortably stop; the ones already too close carry on through), or
-- false / nil (go). CityService uses it for traffic lights and closed exit gates. Players aren't
-- held: a closed gate's invisible Block stops them, and running a red light is their call.
function TrafficService.setSignal(road, s: number, state: (boolean | string)?)
	if not road then
		return
	end
	if road.loop then
		s = LaneMath.wrap(road, s) -- one key (and one stop line) per spot, whichever lap the caller counted
	end
	local key = road.name .. "@" .. string.format("%.1f", s)
	local blocker = signalBlockers[key]
	local stop = state == true or state == "red" or state == "amber"
	if stop and not blocker then
		blocker = { id = newId(), road = road, laneIndex = nil, s = s, sEnd = s, untilTime = math.huge, kind = "Signal", parts = {} }
		signalBlockers[key] = blocker
		table.insert(blockers, blocker)
		if state == "amber" then
			for _, car in cars do
				-- (Whoever's rear is still short of the line: a long bus already half over it carries on
				-- too, instead of stopping dead across the junction.)
				if not car.dead and not car.flung and car.lane.road == road then
					local cs = LaneMath.near(car.lane.path, s, car.s) -- the car in the stop line's frame
					if cs - car.length / 2 < s then
						local room = s - (cs + car.length / 2)
						if room < car.v * car.v / (2 * car.personality.decel) + 2 then
							car.passSignal = blocker
						end
					end
				end
			end
		end
		-- Red after amber keeps the same stop line, so the cars carrying on still do.
	elseif not stop and blocker then
		signalBlockers[key] = nil
		local index = table.find(blockers, blocker)
		if index then
			table.remove(blockers, index)
		end
	end
end

-- Packs NPC cars around distance s on a road (every lane), leaving a pocket at (keepLane, keepS).
-- Used right before dropping a player into the jam, so they land in full traffic instead of the
-- empty patch the spawn rules would otherwise leave around them. Returns how many cars it added.
function TrafficService.prefillAround(road, s: number, radius: number, keepLane, keepS: number, joiner: Player?): number
	local now = os.clock()
	local count = 0
	-- Never pop a car right in front of another player who's already driving here.
	local others = {}
	for player, track in tracks do
		if player ~= joiner and track.road == road then
			table.insert(others, { lane = track.lane, s = predS(track, now) })
		end
	end
	local function inFrontOfSomeone(lane, at: number): boolean
		for _, other in others do
			if other.lane == lane then
				local d = LaneMath.delta(lane.path, other.s, at)
				if d > 0 and d < MIN_SPAWN_GAP then
					return true
				end
			end
		end
		return false
	end
	-- At a car cap (the road's own budget, or the server's total: JamBudget) the cars right round a
	-- joiner are the ones that become their traffic wall, and walls come first: for spots within two car
	-- spacings of the join, up to Jam.PrefillSwaps ambient cars far from everyone (retireFarCar: out of
	-- sight) make way. Further spots are skipped at the cap.
	local swaps = JC.PrefillSwaps or 0
	local function awayFromJoin(car): boolean -- (the joiner has no track yet, so retireFarCar can't see them)
		return car.lane.road ~= road or math.abs(LaneMath.delta(car.lane.path, car.s, s)) > radius + MIN_SPAWN_GAP
	end
	for _, lane in road.lanes do
		-- `at` walks one frame from s - radius to s + radius. An open road stops it short of its ends; on
		-- a loop it runs on through the seam and each spot is wrapped as it is used (`spot`).
		local loop = lane.path.loop
		local to = if loop then s + radius else math.min(lane.path.length - 40, s + radius)
		local at = (if loop then s - radius else math.max(10, s - radius)) + rng:NextNumber(0, SPACING * 0.5)
		while at < to do
			local spot = LaneMath.wrap(lane.path, at)
			local pocket = lane == keepLane and math.abs(LaneMath.delta(lane.path, keepS, at)) < JC.JoinPocket
			if not pocket and not inFrontOfSomeone(lane, spot) and spotClear(lane, spot, SPAWN_RADIUS, now) then
				local car = spawnCar(lane, spot)
				if not car and swaps > 0 and math.abs(LaneMath.delta(lane.path, s, spot)) < SPACING * 2 then
					local group = groupOf(road)
					-- (Over its own cap one car out wouldn't make room: the cap settles as cars leave.)
					if groupCount[group] <= GROUP_CAP[group] and retireFarCar(now, if groupCount[group] >= GROUP_CAP[group] then group else nil, awayFromJoin) then
						swaps -= 1
						car = spawnCar(lane, spot, nil, nil, { overTotal = true }) -- (a swap: the total doesn't grow)
					else
						swaps = 0 -- nothing far enough to give up: no use asking again
					end
				end
				if car then
					car.holdUntil = now + 3
					count += 1
				end
			end
			at += SPACING * rng:NextNumber(1, 1.3)
		end
	end
	return count
end

-- A free spot roughly `distance` studs ahead of the player (for Airlift). Clears one if needed.
-- Only on a jam road (the main loop, or a city's own ring on Maps.CityRing): lifting someone
-- along an exit ramp would drop them past its gate.
function TrafficService.findClearSpotAhead(player: Player, distance: number): CFrame?
	local track = tracks[player]
	if not track or (track.road ~= mainRoad and not jamRoads[track.road]) then
		return nil
	end
	local now = os.clock()
	local _, root = VehicleService.getVehicle(player)
	local position = if root then root.Position else LaneMath.sample(track.lane.path, track.s)
	local lanes = { track.lane }
	for _, lane in track.road.lanes do
		if lane ~= track.lane then
			table.insert(lanes, lane)
		end
	end
	for step = 0, 8 do
		for _, lane in lanes do
			local s = LaneMath.wrap(lane.path, track.s + distance + step * 20) -- shared distance axis (see spawnConvoy)
			if (lane.path.loop or s < lane.path.length - 60) and spotClear(lane, s, 28, now) then
				return LaneMath.cframeAt(lane.path, s)
			end
		end
	end
	-- (An open road: never past its end, and nowhere at all once the player is that near it. A loop
	-- has no end, so an Airlift is never shortened or refused for the seam.)
	local path = track.lane.path
	local s = if path.loop then LaneMath.wrap(path, track.s + distance) else math.min(track.s + distance, path.length - 60)
	if not path.loop and s <= track.s then
		return nil
	end
	TrafficService.clearSpot(track.lane, s, 30)
	return LaneMath.cframeAt(track.lane.path, s)
end

-- Opens this player's traffic wall for `seconds` (MatchService while it brings a pair together,
-- SabotageService for a Nitro). Calling it again extends it. The wall closes again on its own.
function TrafficService.openWall(player: Player, seconds: number)
	if typeof(seconds) ~= "number" or seconds ~= seconds or TrafficRooms.roomOf(player) then
		return -- (a room member's wall never opens: see Config.Rooms)
	end
	local untilTime = os.clock() + math.clamp(seconds, 0, WC.MaxOpenSeconds)
	wallOpenUntil[player] = math.max(wallOpenUntil[player] or 0, untilTime)
end

-- "box" (boxed in alone), "pocket" (sharing an opened-up pocket with other players) or nil (free:
-- the wall is off, open for them, they're racing, they're not on the main road, or no car is
-- walling them in right now).
function TrafficService.getWall(player: Player): string?
	local box = walled[player]
	if not box or box.claimed == 0 then
		return nil
	end
	return if box.room then "room" elseif box.pocket then "pocket" else "box"
end

-- Is this player meant to be free of the traffic wall right now: with their wall open (a match being brought together, DRIVE AWAY, Rage Mode, a Siren, a Nitro)?
-- CityService lets them use a ramp lane's asphalt beside the jam then, like the shoulder.
function TrafficService.isWallOpen(player: Player): boolean
	return os.clock() < (wallOpenUntil[player] or 0)
end

-- Has this player sat still for Config.Wall.IdleSeconds (parked or AFK)? Only tracked while the wall
-- is on. JamService never drops a joining player beside them.
function TrafficService.isIdle(player: Player): boolean
	local since = idleSince[player]
	return since ~= nil and os.clock() - since >= WC.IdleSeconds
end

-- Are these two players sharing a pocket right now? (JamService: muting or blocking someone you're
-- walled in with gives you a free Drive Away, so nobody is ever stuck beside a person they blocked.)
function TrafficService.sharesPocket(a: Player, b: Player): boolean
	local box = walled[a]
	return box ~= nil and box.pocket == true and walled[b] == box
end

-- Adds a rule for who may share a pocket: filter(a, b) returning false keeps them in boxes of their
-- own (nothing then holds them side by side, so the jam's waves soon carry them apart). JamService:
-- nobody shares one with someone either of them tuned out. MatchService: nor with someone either of
-- them blocked. Called once, at start-up.
function TrafficService.addPocketFilter(filter: (Player, Player) -> boolean)
	table.insert(pocketFilters, filter)
end

--------------------------------------------------------------------------------------------------
-- Garage doors: NPC cars that drive out of a parking garage onto a downtown street
-- (ParkadeService registers the doors and keeps the rhythm; numbers in Config.City.Garages)
--------------------------------------------------------------------------------------------------
-- A door is a CFrame at a garage's OUT opening, LookVector out at the street. A car appears
-- DoorDepth inside it (behind the garage's curtain), drives a curve out over the apron and the kerb,
-- and joins the street lane as a right turn, on the same corner path a car turning at a junction
-- follows (car.turn), so from its first step it is an ordinary lane car that others queue behind.
-- Street lanes only: never the highway, a ramp, a gated road or any loop lane. Street lanes are open
-- paths, so the lane distances below are plain numbers (no seam to mind).

local DOOR_PROBE = 26 -- studs out from the door where the street's near lane is looked for
local DOOR_LANDING = 22 -- studs along the lane, past the door's axis, where the turn ends
local DOOR_KERB = 0.6 -- the car starts this far above lane height (sidewalk level) and comes down in the turn
local DOOR_CAR_LENGTH = 16 -- room kept for the car before its body is picked (garages send no trucks or buses)

-- A personality whose body fits through the door.
local function garagePersonality()
	for _ = 1, 8 do
		local personality = DriverPersonalities.pick(rng)
		if personality.body ~= "Truck" and personality.body ~= "Bus" then
			return personality
		end
	end
	return nil
end

-- Registers a garage's OUT door. False (with one warning) if no street lane fits: the lane must be
-- within LaneReach, run to the door's right (a right turn out, so it never crosses oncoming
-- traffic), and leave room for the turn before the lane's own junction.
function TrafficService.addDoor(id: string, door: CFrame): boolean
	if typeof(id) ~= "string" or typeof(door) ~= "CFrame" then
		return false
	end
	local out = door.LookVector * Vector3.new(1, 0, 1)
	if out.Magnitude < 1e-3 then
		warn("[RoadRage] Garage door " .. id .. " doesn't face a street")
		return false
	end
	out = out.Unit
	local probe = door.Position + out * DOOR_PROBE
	local bestLane, bestS, bestDistance = nil, 0, GARAGES.LaneReach
	for _, road in roads do
		-- Never a gated road, a jam road or a loop, whatever its kind says.
		if road.kind == "street" and not road.gateS and not jamRoads[road] and not road.loop then
			for _, lane in road.lanes do
				local s, distance = LaneMath.project(lane.path, probe)
				if distance < bestDistance then
					local _, forward = LaneMath.sample(lane.path, s)
					if forward:Dot(door.RightVector) > 0.9 then
						bestLane, bestS, bestDistance = lane, s, distance
					end
				end
			end
		end
	end
	if not bestLane then
		warn("[RoadRage] Garage door " .. id .. " has no street lane to turn right onto within reach")
		return false
	end
	-- On a street of more than one lane each way (Maps.CityRing) a car leaving turns into the kerb-side
	-- lane, never across it.
	local kerb = bestLane.road.lanes[#bestLane.road.lanes]
	if kerb ~= bestLane then
		local s, distance = LaneMath.project(kerb.path, probe)
		if distance < GARAGES.LaneReach then
			bestLane, bestS = kerb, s
		end
	end
	local landS = bestS + DOOR_LANDING
	if landS <= 20 or landS >= bestLane.linkFrom - 40 then
		warn("[RoadRage] Garage door " .. id .. " is too close to the end of " .. bestLane.road.name)
		return false
	end
	local centre = (LaneMath.sample(bestLane.path, bestS))
	local p2 = (LaneMath.sample(bestLane.path, landS))
	-- The curve: from inside the garage, toward where the door's axis meets the lane centre, onto the
	-- lane. The first two points are at sidewalk height, so the car comes down off the kerb as it turns.
	local y = centre.Y + DOOR_KERB
	local reach = math.max(4, (centre - door.Position):Dot(out))
	local p0 = door.Position - out * GARAGES.DoorDepth
	p0 = Vector3.new(p0.X, y, p0.Z)
	local p1 = door.Position + out * reach
	p1 = Vector3.new(p1.X, y, p1.Z)
	if not garageDoors[id] then
		garageDoorCount += 1
	end
	garageDoors[id] = {
		lane = bestLane,
		s = landS,
		door = door,
		start = CFrame.lookAt(p0, p0 + out),
		p0 = p0,
		p1 = p1,
		p2 = p2,
		length = curveLength(p0, p1, p2),
	}
	return true
end

-- Sends one car out of a registered door, if it can leave without anyone seeing a pop or having to
-- brake for it. Returns false and why not. Never forced: a refused car simply leaves later.
function TrafficService.spawnFromDoor(id: string): (boolean, string?)
	local entry = garageDoors[id]
	if not entry then
		return false, "no such door"
	end
	if not GARAGES.Enabled then
		return false, "garages are off"
	end
	-- (The door's street is in a district, Downtown on today's map: that district's budget and activity.)
	local district = groupOf(entry.lane.road)
	if (groupCount[district] or 0) >= (GROUP_CAP[district] or 0) + GARAGES.ExtraCars then
		return false, "downtown is full"
	end
	if groupCount.highway >= GROUP_CAP.highway + GARAGES.HighwaySlack then
		return false, "the jam is over its budget"
	end
	-- (The server's total, less the room kept for the traffic walls' empty slots: walls come first.)
	if totalCars() + TrafficService.jamBudget.reserveTotal() >= TrafficService.jamBudget.limit() then
		return false, "the server's car total is full"
	end
	if not activeDistricts()[district] then
		return false, "nobody is near downtown"
	end
	local now = os.clock()
	local lane, s = entry.lane, entry.s
	if s <= 20 or s >= lane.linkFrom - 40 then
		return false, "no room on the lane"
	end
	-- The stretch of lane the car takes: its curve is laid along the lane behind the landing (that is
	-- where its car.s runs while it turns), plus a car and a margin at each end.
	local from = s - entry.length - DOOR_CAR_LENGTH - GARAGES.LandingMargin
	local to = s + DOOR_CAR_LENGTH + GARAGES.LandingMargin
	for _, other in cars do
		if not other.dead and not other.flung then
			local at = if other.lane == lane then other.s elseif other.toLane == lane then ghostS(other) else nil
			if at then
				local front, rear = at + other.length / 2, at - other.length / 2
				if front > from and rear < to then
					return false, "a car is passing"
				end
				-- Nor into a queue (a red light ahead, a jammed ramp): it would sit half out of the door.
				if other.v < QUEUE_SPEED and front > from - GARAGES.QueueClear and rear < to + GARAGES.QueueClear then
					return false, "the street is queued"
				end
			end
		end
	end
	for _, blocker in blockers do
		if blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			if blocker.s < to and blocker.sEnd > from then
				return false, "the lane is closed"
			end
		end
	end
	-- Players: the same room landingClear gives them in the lane (more in front of them), and nobody
	-- within PlayerClear of the door itself, on a lane or off one (a car parked on the apron).
	for _, track in tracks do
		if track.lane == lane then
			local at = predS(track, now)
			if at + track.length / 2 + 30 > from and at - track.length / 2 - 6 < to then
				return false, "a player is in the lane"
			end
		end
	end
	for _, player in Players:GetPlayers() do
		local _, root = VehicleService.getVehicle(player)
		if root and (root.Position - entry.door.Position).Magnitude < GARAGES.PlayerClear then
			return false, "a player is at the door"
		end
	end
	local personality = garagePersonality()
	if not personality then
		return false, "no car fits the door"
	end
	local car = spawnCar(lane, s, personality, false, { extraCap = GARAGES.ExtraCars, start = entry.start })
	if not car then
		return false, "downtown is full"
	end
	-- From here it is a car rounding a corner onto the lane (targetCFrame, approachLink's TurnSpeed cap).
	car.turn = { p0 = entry.p0, p1 = entry.p1, p2 = entry.p2, length = entry.length, endS = s }
	car.s = s - entry.length
	car.v = math.min(4, car.desired)
	car.holdUntil = now + 3
	car.noLaneChangeUntil = now + 6 -- it finishes leaving before it thinks about anything else
	if not personality.ghostBlinker then
		setBlinker(car, 1) -- right; cleared like any turn's once it is on the lane (linkBlink)
		car.linkBlink = true
	end
	return true, nil
end

-- How many of downtown's slots the random top-up leaves free (manage), so garage cars take the place
-- of cars popping in mid-street. 0 = as before. ParkadeService sets it once a door is registered.
function TrafficService.setDowntownReserve(slots: number)
	if typeof(slots) ~= "number" or slots ~= slots then
		return
	end
	downtownReserve = math.clamp(math.floor(slots), 0, GROUP_CAP[DOWNTOWN])
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

-- Counts for the playtest monitor (PlaytestService): NPC cars by budget against their caps, how many
-- are holding a traffic wall, and the jam budget's own numbers. Cheap enough for every 30 s.
function TrafficService.stats()
	local groups = {}
	for group, count in groupCount do
		groups[group] = { count, GROUP_CAP[group] or 0 }
	end
	local walls, drivers = 0, 0
	for _, car in cars do
		if car.escort and not car.dead then
			walls += 1
		end
	end
	for _ in tracks do
		drivers += 1
	end
	local budget = if TrafficService.jamBudget then TrafficService.jamBudget.state() else nil
	return {
		total = totalCars(),
		hardCap = hardCap,
		-- The jam's real cap right now: its own budget (MAX_CARS, grows with its drivers) plus
		-- City.JunctionCars while a city join near a driver keeps loop traffic round it. (The playtest
		-- log used to show only MAX_CARS, so a jam of 150 looked over a cap of 100.)
		jamCap = GROUP_CAP.highway,
		jamBudget = MAX_CARS,
		serverCap = if budget and budget.total > 0 then budget.total else nil, -- every budget together (JamBudget)
		share = if budget then budget.share else nil, -- of what the road round drivers wanted (1 = all of it)
		wallShort = if budget then budget.short else nil, -- wall slots with no car, last wall pass
		walls = walls,
		drivers = drivers,
		groups = groups,
		budget = budget,
	}
end

TrafficService.WreckGroup = "RoadRageWreck"

function TrafficService.init()
	-- (Kept on the module table, not in a local: this file is near Luau's 200-local limit.)
	TrafficService.jamBudget = require(script.Parent:WaitForChild("JamBudget"))
	if not PhysicsService:IsCollisionGroupRegistered(NPC_GROUP) then
		PhysicsService:RegisterCollisionGroup(NPC_GROUP)
	end
	PhysicsService:CollisionGroupSetCollidable(NPC_GROUP, NPC_GROUP, false) -- NPCs never tangle with each other
	-- A wreck thrown off an oil slick (TrafficService.skid) hits everything, other NPC cars included.
	if not PhysicsService:IsCollisionGroupRegistered(TrafficService.WreckGroup) then
		PhysicsService:RegisterCollisionGroup(TrafficService.WreckGroup)
	end
	loadRoads()
	loadTemplates()
	rootFolder = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	local folder = Instance.new("Folder")
	folder.Name = "TrafficCars"
	folder.Parent = rootFolder
	carsFolder = folder
end

-- CarRig found a player's car beached (on an NPC's roof, or hung up off the ground and stopped): put
-- it back on its lane where it is, with the NPCs on that spot cleared. Never onto roadwork, a train
-- crossing or a paid convoy car (canPlaceAt): then it tries a little further back. Off the lanes
-- (no track) nothing happens and RESET is still there.
local function unstick(model: Model)
	local driverId = model:GetAttribute("DriverId")
	local player = if typeof(driverId) == "number" then Players:GetPlayerByUserId(driverId) else nil
	local track = player and tracks[player]
	if not track or VehicleService.getVehicle(player) ~= model then
		return
	end
	local lane = track.lane
	local pocket = Config.CarRig.UnstickPocket
	for _, back in { 0, pocket, pocket * 2 } do
		local s = LaneMath.wrap(lane.path, track.s - back)
		if (lane.path.loop or s > 10) and TrafficService.canPlaceAt(lane, s, pocket) then
			TrafficService.clearSpot(lane, s, pocket)
			VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s), back == 0)
			return
		end
	end
end

-- Config.DebugSeamChecks: once a second, warn about anything a loop's seam got wrong: a car whose
-- stored s left [0, L), a car that is its own leader or follower, or a wall car a lap away from its slot.
local function seamChecks(now: number)
	for _, car in cars do
		if car.dead or car.flung or not car.lane.path.loop then
			continue
		end
		local L = car.lane.path.length
		if car.s < 0 or car.s >= L then
			warn(string.format("[RoadRage] seam check: car %d has s = %.2f outside [0, %.2f)", car.id, car.s, L))
		end
		if (car.leader and car.leader.car == car) or (car.follower and car.follower.car == car) then
			warn(string.format("[RoadRage] seam check: car %d (s = %.1f) is its own leader or follower", car.id, car.s))
		end
		local escort = car.escort
		if escort and now < escort.box.aliveUntil and car.lane.road == escort.box.road then
			local box = escort.box
			local err = LaneMath.delta(car.lane.path, car.s, box.refS + box.refV * (now - box.at) + escort.offset)
			if math.abs(err) > 2 * WC.CaptureRange then
				warn(string.format("[RoadRage] seam check: wall car %d is %.1f studs from its slot", car.id, err))
			end
		end
	end
end

function TrafficService.start()
	if #roads == 0 then
		return
	end
	CarRig.setStuckHandler(unstick)
	local step = 1 / TC.SimHz
	local simAcc, trackAcc, manageAcc, wallAcc, debugAcc, seamAcc = 0, 0, 0, 0, 0, 0
	RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		trackAcc += dt
		if trackAcc >= TC.TrackInterval then
			trackAcc = 0
			updateTracks(now)
		end
		manageAcc += dt
		if manageAcc >= TC.ManageInterval then
			manageAcc = 0
			manage(now)
		end
		wallAcc += dt
		if wallAcc >= WC.Interval then
			wallAcc = 0
			updateWalls(now)
		end
		simAcc = math.min(simAcc + dt, step * 3)
		while simAcc >= step do
			simAcc -= step
			simStep(step, now)
		end
		compact()
		if Config.DebugSeamChecks then
			seamAcc += dt
			if seamAcc >= 1 then
				seamAcc = 0
				seamChecks(now)
			end
		end
		if Config.Debug then
			debugAcc += dt
			if debugAcc >= 5 then
				debugAcc = 0
				print(string.format("[Traffic] %d cars, %d blockers", #cars, #blockers))
			end
		end
	end)
end

return TrafficService
