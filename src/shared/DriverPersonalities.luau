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
	rubberneck: boolean?, -- slows to the speed of a player alongside them, to stare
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
	{
		-- Alongside you, it slows to your speed and just... stares. The lane behind it moves at your pace.
		id = "Rubbernecker",
		displayName = "Rubbernecker",
		emoji = "👀",
		weight = 2,
		body = "Sedan",
		color = Color3.fromRGB(120, 160, 200),
		speedFactor = { 0.7, 0.9 },
		headway = 1.6,
		minGap = 7,
		accel = 10,
		decel = 18,
		laneChange = 0.2,
		politeness = 0.7,
		honkReaction = "spite", -- honk at them and they stare even harder
		rubberneck = true,
	},
	{
		-- Has no idea where the exit is. Stops dead with hazards on, then lurches across lanes.
		id = "LostTourist",
		displayName = "Lost Tourist",
		emoji = "🗺️",
		weight = 1,
		body = "Compact",
		color = Color3.fromRGB(255, 255, 255),
		speedFactor = { 0.5, 0.75 },
		headway = 1.8,
		minGap = 8,
		accel = 8,
		decel = 22,
		laneChange = 0.8,
		politeness = 0.15, -- swerves into any gap without looking
		honkReaction = "brakeCheck", -- panics
		wobble = 1,
		stallChance = 0.07, -- "wait, is THIS our exit?" (hazards come on while stopped)
		label = "LOST TOURIST",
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
