# Add-on code: shared modules

Every script in `src\shared` (it becomes `ReplicatedStorage.RoadRage` in Studio). The repo copy is the source of truth.

## src/shared/Config.luau

````lua
--!strict
--[[
	Config: every tunable number in one place.
	Rebalance here, not inside service logic.
	Units: distances in studs, speeds in studs/second, times in seconds.
]]

local Config = {}

Config.Debug = false -- prints traffic counts and purchase diagnostics to the Output window

Config.Map = {
	RootFolderName = "RoadRage", -- Workspace.RoadRage
	RoadsFolderName = "Roads", -- Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN.<waypoint parts 1..N>
	MainRoadName = "", -- road used for commutes ("" = first road found)
	DefaultSpeedLimit = 60, -- used when a lane/road has no SpeedLimit attribute
	LaneWidth = 14, -- distance between lane centres; a car within 0.75x this of a lane is "in" it
}

Config.Demo = {
	BuildIfMissing = true, -- builds a 4-lane test highway if Workspace.RoadRage.Roads doesn't exist yet
	Origin = Vector3.new(2500, 1, 0), -- start of the demo road (it runs toward -Z). Move it if it overlaps your map.
	Lanes = 4,
	Length = 3000,
}

Config.Vehicle = {
	-- Drivers sit in VehicleSeats. If your cars use a plain Seat for the driver,
	-- set this to true and give that Seat the attribute RoadRageDriverSeat = true.
	AcceptPlainSeats = false,
}

Config.Traffic = {
	SimHz = 30, -- traffic simulation steps per second
	MaxCars = 80, -- cap for ambient traffic
	MaxCarsHard = 110, -- sabotage convoys may go over MaxCars up to this
	AheadWindow = 450, -- keep traffic alive this far ahead of every driver
	BehindWindow = 120, -- ...and this far behind
	AmbientWindow = 600, -- with nobody on the road, keep traffic on this stretch after the on-ramp
	MinSpawnGapToPlayer = 140, -- never pop a car into existence closer than this to a player
	SpacingAverage = 60, -- average studs between NPC cars in a lane (LOWER = heavier traffic)
	SpawnPerTick = 4,
	ManageInterval = 0.4, -- spawn/despawn pass
	TrackInterval = 0.1, -- how often player cars are projected onto lanes
	DecisionIntervalMin = 1.2, -- NPCs reconsider lane changes every 1.2-2.6 s
	DecisionIntervalMax = 2.6,
	LaneChangeDuration = 1.8,
	HardBrakeDecel = 70,
	CrashDeviation = 14, -- shove an NPC this far off its line and it "crashes" (hazards on, traffic piles up)
	CrashDuration = 6,
	FlingDespawnAfter = 2.5, -- Rage Mode launches NPC cars; they vanish after this
	HonkReactionRange = 70,
	BrakeCheckRange = 40,
	SirenRange = 220,
	PhysicsForceFactor = 6, -- AlignPosition force = car weight x this. Raise to make NPCs harder to shove.
	PhysicsTorquePerMass = 2000,
	PhysicsResponsiveness = 45,
	ShowDriverLabels = true, -- floating "Sunday Driver" style tags over the annoying NPCs
}

Config.Rage = {
	Max = 100,
	DecayPerSecond = 1.5,
	FromHonk = 2,
	FromVoicePerReport = 3, -- x loudness (0..1); clients report at most ~4 times per second
	FromSabotaged = 25,
	FromBrakeChecked = 12,
	FromStuckPerSecond = 2, -- crawling below StuckSpeed on the road
	StuckSpeed = 6,
	RageModeDuration = 5,
	RageModeFlingRadius = 35,
	RageModeBoost = 60, -- extra studs/s pushed into your car during Rage Mode
	VoiceThreshold = 0.12, -- AudioAnalyzer.RmsLevel that counts as yelling (tune in playtests!)
	VoiceLoud = 0.5, -- RmsLevel that counts as full-volume screaming
}

Config.Commute = {
	StartOffset = 60, -- where the timer starts if there's no Workspace.RoadRage.StartLine part
	FinishOffset = 60, -- distance before the road's end if there's no FinishLine part
	ParTime = 180, -- seconds; beat it to clock in "on time"
	ClockStartMinutes = 8 * 60 + 45, -- the in-game clock starts at 8:45 AM...
	ClockSecondsPerRealSecond = 5, -- ...so 180 real seconds lands exactly on 9:00 AM
	BaseReward = 100,
	OnTimeBonusPerSecond = 2,
	SabotageHitBonus = 15,
	AbandonAfterNoVehicle = 15,
	StandingsInterval = 1,
}

Config.Sabotage = {
	TargetGraceSeconds = 10, -- after a sabotage lands, that player is immune for this long
	TargetMaxPerMinute = 4, -- anti-bullying cap per target
	NewPlayerProtection = 45, -- seconds after joining before anyone can target you
	RevengeWindow = 60, -- a free revenge on your attacker expires after this
	IntentTimeout = 120, -- how long a Robux purchase remembers who you picked
	StartingCash = 300,
	StartingShields = 1,
	StartingTokens = { MudSplat = 1, Nitro = 1 } :: { [string]: number },
	DailyShields = 1,
	DailyTokens = { GrandmaConvoy = 1 } :: { [string]: number },
}

Config.Monetization = {
	-- MarketplaceService.ProcessReceipt can only have ONE handler per game.
	-- Road_Rage_V2 already sets it (ServerScriptService.RoadRage), so this is false. When you add
	-- Developer Products for sabotage items, forward their receipts from that handler to
	-- SabotageService.processReceipt(receiptInfo).
	OwnProcessReceipt = false,
}

Config.Integration = {
	-- The host game's horn. Honks sent through this RemoteEvent with this action also count as
	-- Road Rage honks (NPC reactions + rage). Set HornRemoteName = "" to turn it off.
	HornRemoteName = "RoadRageEvent",
	HornAction = "horn",
}

Config.Controls = {
	Honk = Enum.KeyCode.H,
	Rage = Enum.KeyCode.R,
	Shop = Enum.KeyCode.B,
	GamepadHonk = Enum.KeyCode.ButtonX,
	GamepadRage = Enum.KeyCode.ButtonY,
	GamepadShop = Enum.KeyCode.DPadUp,
}

Config.Sounds = {
	-- Use audio you own or Roblox-made library sounds (Creator Store -> Audio).
	-- "" = silent. The game still shows visual feedback for every sound.
	Horn = "",
	ClownHorn = "",
	Siren = "",
	TrainHorn = "",
}

return Config
````

## src/shared/DriverPersonalities.luau

````lua
--!strict
--[[
	DriverPersonalities: the cast of annoying NPC drivers.

	Each entry tunes the Intelligent Driver Model (speed, gaps, braking) plus optional
	behaviours implemented in TrafficService (search for "behaviours").
	Add a new driver with the /add-npc-driver skill.

	Lane 1 is the leftmost (fast) lane. keepLane = -1 means the rightmost lane.
]]

export type Personality = {
	id: string,
	displayName: string,
	emoji: string,
	weight: number, -- relative spawn chance
	body: string, -- "Compact" | "Sedan" | "Sports" | "Truck" | "Bus"
	color: Color3?, -- nil = random paint
	speedFactor: { number }, -- {min, max} x lane speed limit
	headway: number, -- seconds of gap they keep to the car ahead (IDM T)
	minGap: number, -- studs bumper-to-bumper when stopped (IDM s0)
	accel: number, -- studs/s^2
	decel: number, -- comfortable braking, studs/s^2
	laneChange: number, -- 0..1 eagerness to change lanes for speed
	politeness: number, -- 0 = cuts anyone off, 1 = only merges into big gaps
	honkReaction: string, -- "yield" | "spite" | "brakeCheck" | "ignore"
	keepLane: number?, -- lane they drift back to
	label: string?, -- overrides the floating name tag
	brakeCheckChance: number?, -- per second while a player tailgates them
	wobble: number?, -- lateral drift in studs (texting)
	stallChance: number?, -- per second: stop dead for 2-4 s
	distractedChance: number?, -- per second: crawl at half speed for a few seconds
	ghostBlinker: boolean?, -- blinker on forever, never turns
	zipperJerk: boolean?, -- speeds up to stop players merging in front of them
	cutsOffPlayers: boolean?, -- loves merging right in front of players... then braking
}

local List: { Personality } = {
	{
		id = "Commuter",
		displayName = "Commuter",
		emoji = "🚗",
		weight = 10,
		body = "Sedan",
		speedFactor = { 0.8, 1.0 },
		headway = 1.2,
		minGap = 6,
		accel = 14,
		decel = 20,
		laneChange = 0.5,
		politeness = 0.6,
		honkReaction = "yield",
	},
	{
		id = "SundayDriver",
		displayName = "Sunday Driver",
		emoji = "👵",
		weight = 4,
		body = "Sedan",
		color = Color3.fromRGB(214, 197, 160),
		speedFactor = { 0.4, 0.55 },
		headway = 2.2,
		minGap = 10,
		accel = 6,
		decel = 14,
		laneChange = 0.05,
		politeness = 1,
		honkReaction = "spite",
		keepLane = 1, -- camps in the fast lane
		ghostBlinker = true,
	},
	{
		id = "BrakeChecker",
		displayName = "Brake Checker",
		emoji = "😈",
		weight = 3,
		body = "Sports",
		color = Color3.fromRGB(30, 30, 30),
		speedFactor = { 0.85, 1.05 },
		headway = 0.9,
		minGap = 5,
		accel = 18,
		decel = 24,
		laneChange = 0.4,
		politeness = 0.3,
		honkReaction = "brakeCheck",
		brakeCheckChance = 0.35,
	},
	{
		id = "Texter",
		displayName = "Texting Driver",
		emoji = "📱",
		weight = 3,
		body = "Compact",
		speedFactor = { 0.6, 0.9 },
		headway = 1.6,
		minGap = 7,
		accel = 10,
		decel = 18,
		laneChange = 0.15,
		politeness = 0.5,
		honkReaction = "ignore",
		wobble = 2.2,
		distractedChance = 0.08,
	},
	{
		id = "MergeMonster",
		displayName = "Merge Monster",
		emoji = "🦈",
		weight = 3,
		body = "Sports",
		color = Color3.fromRGB(200, 30, 30),
		speedFactor = { 0.95, 1.2 },
		headway = 0.7,
		minGap = 4,
		accel = 22,
		decel = 26,
		laneChange = 1,
		politeness = 0,
		honkReaction = "spite",
		cutsOffPlayers = true,
	},
	{
		id = "ZipperJerk",
		displayName = "Won't Let You Merge",
		emoji = "🙅",
		weight = 2,
		body = "Sedan",
		color = Color3.fromRGB(240, 240, 240),
		speedFactor = { 0.8, 1.0 },
		headway = 0.8,
		minGap = 4,
		accel = 20,
		decel = 22,
		laneChange = 0.2,
		politeness = 0.4,
		honkReaction = "spite",
		zipperJerk = true,
	},
	{
		id = "Truck",
		displayName = "Semi Truck",
		emoji = "🚛",
		weight = 3,
		body = "Truck",
		speedFactor = { 0.55, 0.7 },
		headway = 1.8,
		minGap = 9,
		accel = 5,
		decel = 12,
		laneChange = 0.1,
		politeness = 0.8,
		honkReaction = "ignore",
	},
	{
		id = "StudentDriver",
		displayName = "Student Driver",
		emoji = "🔰",
		weight = 2,
		body = "Compact",
		color = Color3.fromRGB(255, 220, 60),
		speedFactor = { 0.5, 0.7 },
		headway = 2.5,
		minGap = 9,
		accel = 7,
		decel = 30,
		laneChange = 0.1,
		politeness = 1,
		honkReaction = "brakeCheck", -- panics and slams the brakes
		stallChance = 0.06,
		label = "STUDENT DRIVER",
	},
	{
		id = "Bus",
		displayName = "City Bus",
		emoji = "🚌",
		weight = 1,
		body = "Bus",
		color = Color3.fromRGB(245, 180, 30),
		speedFactor = { 0.5, 0.65 },
		headway = 2,
		minGap = 9,
		accel = 5,
		decel = 12,
		laneChange = 0.05,
		politeness = 0.9,
		honkReaction = "ignore",
		keepLane = -1,
		stallChance = 0.05, -- "bus stop"
	},
}

local ById: { [string]: Personality } = {}
local totalWeight = 0
for _, personality in List do
	assert(not ById[personality.id], "Duplicate personality id " .. personality.id)
	ById[personality.id] = personality
	totalWeight += personality.weight
end

local DriverPersonalities = {
	List = List,
	ById = ById,
}

function DriverPersonalities.pick(rng: Random): Personality
	local roll = rng:NextNumber() * totalWeight
	for _, personality in List do
		roll -= personality.weight
		if roll <= 0 then
			return personality
		end
	end
	return List[1]
end

return DriverPersonalities
````

## src/shared/LaneMath.luau

````lua
--!strict
--[[
	LaneMath: polyline maths for lanes (shared by server and client).

	A Path is an ordered list of points plus cumulative distances, so we can ask
	"where is the point s studs along this lane?"  -> sample / cframeAt
	"how far along the lane is this position?"     -> project
]]

export type Path = {
	points: { Vector3 },
	cum: { number }, -- cum[i] = distance from points[1] to points[i]
	length: number,
}

local LaneMath = {}

local CORNER_BLEND = 12 -- studs over which the facing direction blends around a corner

function LaneMath.build(points: { Vector3 }): Path
	assert(#points >= 2, "LaneMath.build needs at least 2 points")
	local cum = { 0 }
	for i = 2, #points do
		cum[i] = cum[i - 1] + (points[i] - points[i - 1]).Magnitude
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
	if segLen < 1e-6 then
		return a, -Vector3.zAxis
	end
	local forward = (b - a) / segLen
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
		forward = (b - a) / segLen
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

-- Closest point on the path to `position` (ignoring height).
-- Returns s (distance along the path) and the horizontal distance away from it.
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
		local distSq = dx * dx + dz * dz
		if distSq < bestDistSq then
			bestDistSq = distSq
			bestS = cum[i] + (cum[i + 1] - cum[i]) * t
		end
	end
	return bestS, math.sqrt(bestDistSq)
end

return LaneMath
````

## src/shared/Remotes.luau

````lua
--!strict
--[[
	Remotes: every network message, named in one place.
	The server creates them when this module is first required; clients wait for them.

	Server -> client:  State, Standings, Announce, Effect
	Client -> server:  Honk, VoiceRage, ActivateRage, StartCommute, BuyItem (RemoteFunction)

	Every client -> server message is type-checked and rate-limited on the server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "RoadRageRemotes"
local EVENTS = { "State", "Standings", "Announce", "Effect", "Honk", "VoiceRage", "ActivateRage", "StartCommute" }
local FUNCTIONS = { "BuyItem" }

local folder: Instance
if RunService:IsServer() then
	folder = ReplicatedStorage:FindFirstChild(FOLDER_NAME) or Instance.new("Folder")
	folder.Name = FOLDER_NAME
	for _, name in EVENTS do
		if not folder:FindFirstChild(name) then
			local remote = Instance.new("RemoteEvent")
			remote.Name = name
			remote.Parent = folder
		end
	end
	for _, name in FUNCTIONS do
		if not folder:FindFirstChild(name) then
			local remote = Instance.new("RemoteFunction")
			remote.Name = name
			remote.Parent = folder
		end
	end
	folder.Parent = ReplicatedStorage
else
	folder = ReplicatedStorage:WaitForChild(FOLDER_NAME)
end

local Remotes = {}

function Remotes.event(name: string): RemoteEvent
	return folder:WaitForChild(name) :: RemoteEvent
end

function Remotes.func(name: string): RemoteFunction
	return folder:WaitForChild(name) :: RemoteFunction
end

return Remotes
````

## src/shared/SabotageCatalog.luau

````lua
--[[
	SabotageCatalog: everything players can buy or earn.

	Fields
	  id            unique key (also used for tokens and cooldowns)
	  kind          "Sabotage" | "Boost" | "Defense" | "Chaos" (shop grouping)
	  target        "Player" (pick someone) | "Self" | "Server"
	  effect        handler name in SabotageService.Effects ("client" = a visual/physics effect
	                played by EffectsController on the victim's machine, named by params.clientEffect)
	  params.physics  "spin" | "speedCap" | "push". For cars the SERVER simulates (like Road_Rage_V2's)
	                the physics part runs on the server through VehicleService.applyServerPhysics
	  productId     Developer Product id from Creator Hub. 0 = not created yet (Robux button hidden)
	  robuxPrice    shown until the live price loads; the purchase prompt always shows the real price
	  cashPrice     the free, earnable path. Keep everything earnable (nil = Robux only)
	  cooldown      seconds before the same buyer can use it again
	  blockable     Insurance blocks it and bounces it back (default: true for Player targets)
	  revengeAllowed  can be used as a free revenge on whoever just sabotaged you
	  announce      shows in everyone's kill feed (default true)

	Add items with the /add-sabotage skill so the anti-grief guardrails stay intact.
]]

local Items = {}

local function define(item)
	item.params = item.params or {}
	item.productId = item.productId or 0
	item.cooldown = item.cooldown or 20
	if item.blockable == nil then
		item.blockable = item.target == "Player"
	end
	if item.revengeAllowed == nil then
		item.revengeAllowed = false
	end
	if item.announce == nil then
		item.announce = true
	end
	table.insert(Items, item)
	return item
end

-- SABOTAGE: hits another player ---------------------------------------------------------

define({
	id = "MudSplat",
	name = "Mud Splat",
	emoji = "🟤",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Mud", duration = 6 },
	robuxPrice = 15,
	cashPrice = 150,
	cooldown = 15,
	revengeAllowed = true,
	description = "Splatters your target's windshield with mud for 6 seconds.",
})

define({
	id = "HighBeams",
	name = "High Beams",
	emoji = "🔦",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Brights", duration = 5 },
	robuxPrice = 15,
	cashPrice = 150,
	cooldown = 15,
	revengeAllowed = true,
	description = "Blinds your target with flickering high beams for 5 seconds.",
})

define({
	id = "FlipOut",
	name = "Flip Out",
	emoji = "🙃",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "FlipCam", duration = 5 },
	robuxPrice = 25,
	cashPrice = 300,
	cooldown = 30,
	revengeAllowed = true,
	description = "Turns your target's camera upside-down for 5 seconds.",
})

define({
	id = "ClownHorn",
	name = "Clown Horn",
	emoji = "🤡",
	kind = "Sabotage",
	target = "Player",
	effect = "clownHorn",
	params = { duration = 120 },
	robuxPrice = 10,
	cashPrice = 100,
	cooldown = 20,
	revengeAllowed = true,
	description = "Your target's horn honks like a clown for 2 minutes. Harmless. Humiliating.",
})

define({
	id = "GrandmaConvoy",
	name = "Grandma Convoy",
	emoji = "👵",
	kind = "Sabotage",
	target = "Player",
	effect = "convoy",
	params = { personality = "SundayDriver", count = 5, distance = 70, duration = 30 },
	robuxPrice = 35,
	cashPrice = 400,
	cooldown = 25,
	revengeAllowed = true,
	description = "Five Sunday Drivers pull out right in front of your target.",
})

define({
	id = "OilSlick",
	name = "Oil Slick",
	emoji = "🛢️",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "Spinout", physics = "spin" },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 30,
	description = "Your target hits an oil slick and spins out.",
})

define({
	id = "FlatTire",
	name = "Flat Tire",
	emoji = "🛞",
	kind = "Sabotage",
	target = "Player",
	effect = "client",
	params = { clientEffect = "FlatTire", physics = "speedCap", duration = 8, maxSpeed = 30 },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 30,
	description = "Your target limps along at low speed for 8 seconds.",
})

define({
	id = "SurpriseRoadwork",
	name = "Surprise Roadwork",
	emoji = "🚧",
	kind = "Sabotage",
	target = "Player",
	effect = "construction",
	params = { length = 180, duration = 25 },
	robuxPrice = 49,
	cashPrice = 500,
	cooldown = 40,
	description = "Closes your target's lane with cones just ahead of them.",
})

define({
	id = "TruckWall",
	name = "Truck Wall",
	emoji = "🚛",
	kind = "Sabotage",
	target = "Player",
	effect = "convoy",
	params = {
		personality = "Truck",
		count = 1,
		allLanes = true,
		distance = 90,
		duration = 25,
		speedFactor = 0.3,
		noLaneChange = true,
	},
	robuxPrice = 99,
	cashPrice = 1200,
	cooldown = 60,
	description = "Semi trucks crawl side-by-side across every lane in front of your target.",
})

define({
	id = "CarSwap",
	name = "Car Swap",
	emoji = "🔀",
	kind = "Sabotage",
	target = "Player",
	effect = "swap",
	robuxPrice = 149,
	cashPrice = 2000,
	cooldown = 120,
	description = "Instantly swap places with a player who is ahead of you.",
})

-- BOOST: helps yourself -------------------------------------------------------------------

define({
	id = "Nitro",
	name = "Nitro",
	emoji = "🔥",
	kind = "Boost",
	target = "Self",
	effect = "client",
	params = { clientEffect = "Nitro", physics = "push", boost = 90, duration = 1.6 },
	robuxPrice = 25,
	cashPrice = 250,
	cooldown = 10,
	announce = false,
	description = "A big burst of speed.",
})

define({
	id = "Siren",
	name = "Siren",
	emoji = "🚨",
	kind = "Boost",
	target = "Self",
	effect = "siren",
	params = { duration = 10 },
	robuxPrice = 49,
	cashPrice = 600,
	cooldown = 45,
	description = "Traffic in your lane pulls over for 10 seconds.",
})

define({
	id = "Airlift",
	name = "Airlift",
	emoji = "🚁",
	kind = "Boost",
	target = "Self",
	effect = "helicopter",
	params = { distance = 300 },
	robuxPrice = 99,
	cashPrice = 1500,
	cooldown = 90,
	description = "A helicopter drops you 300 studs further up the road.",
})

-- DEFENSE ----------------------------------------------------------------------------------

define({
	id = "Insurance",
	name = "Insurance",
	emoji = "🛡️",
	kind = "Defense",
	target = "Self",
	effect = "insurance",
	robuxPrice = 25,
	cashPrice = 250,
	cooldown = 2,
	announce = false,
	description = "Blocks the next sabotage AND bounces it back at the attacker. Stacks.",
})

-- CHAOS: affects the whole server ------------------------------------------------------------

define({
	id = "RushHour",
	name = "Rush Hour",
	emoji = "🚗",
	kind = "Chaos",
	target = "Server",
	effect = "rushHour",
	params = { multiplier = 1.8, duration = 60 },
	robuxPrice = 199,
	cashPrice = 5000,
	cooldown = 180,
	description = "Floods the whole highway with extra traffic for 60 seconds. Everyone sees who did it.",
})

define({
	id = "FreightTrain",
	name = "Freight Train",
	emoji = "🚂",
	kind = "Chaos",
	target = "Server",
	effect = "train",
	params = { duration = 20, ahead = 160 },
	robuxPrice = 149,
	cashPrice = 2500,
	cooldown = 120,
	description = "A freight train blocks the road in front of the leader for 20 seconds. If YOU lead, it blocks everyone behind you.",
})

-- Indexes ---------------------------------------------------------------------------------

local ById = {}
local ByProductId = {}
for order, item in Items do
	item.order = order
	assert(not ById[item.id], "Duplicate catalog id " .. item.id)
	ById[item.id] = item
	if item.productId ~= 0 then
		assert(not ByProductId[item.productId], "Duplicate productId on " .. item.id)
		ByProductId[item.productId] = item
	end
end

return {
	Items = Items,
	ById = ById,
	ByProductId = ByProductId,
	Kinds = { "Sabotage", "Boost", "Defense", "Chaos" },
}
````
