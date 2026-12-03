--!strict
--[[
	WorldClock: turns the server's shared clock into the time of day, so every device shows the same
	sky without the server sending ClockTime every frame. WorldService writes one number, the
	ClockEpoch attribute on ReplicatedStorage.RoadRageWorld (a Workspace:GetServerTimeNow() value);
	each device works the rest out here from Config.World.DayCycle.

	The day is split into phases (morning rush, midday, evening rush, night jam) that each take their
	own number of real minutes, so the busy-looking parts of the day can last longer than the rest.
]]

local Config = require(script.Parent:WaitForChild("Config"))

local WorldClock = {}

local function phases()
	return Config.World.DayCycle
end

-- Seconds in one full day.
function WorldClock.cycleSeconds(): number
	local total = 0
	for _, phase in phases() do
		total += phase.minutes * 60
	end
	return math.max(total, 1)
end

-- Seconds into the day where phase `index` starts.
function WorldClock.phaseStart(index: number): number
	local total = 0
	for i, phase in phases() do
		if i >= index then
			break
		end
		total += phase.minutes * 60
	end
	return total
end

-- Clock hours (0..24), the phase index and how far through that phase (0..1), for a server time.
function WorldClock.at(serverTime: number, epoch: number): (number, number, number)
	local list = phases()
	local t = (serverTime - epoch) % WorldClock.cycleSeconds()
	for i, phase in list do
		local length = phase.minutes * 60
		if t < length or i == #list then
			local f = math.clamp(t / math.max(length, 1), 0, 1)
			local hours = phase.from + (phase.to - phase.from) * f
			return hours % 24, i, f
		end
		t -= length
	end
	return 12, 1, 0
end

-- Which phase a clock hour falls in (for a frozen ClockOverride while testing).
function WorldClock.phaseOfHour(hours: number): number
	for i, phase in phases() do
		local h = hours
		if h < phase.from then
			h += 24
		end
		if h >= phase.from and h < phase.to then
			return i
		end
	end
	return 1
end

-- Streetlights, windows and car lights are on between LightsOn and LightsOff.
function WorldClock.isNight(hours: number): boolean
	return hours >= Config.World.LightsOn or hours < Config.World.LightsOff
end

return WorldClock
