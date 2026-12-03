--[[
	WorldService: the server side of the living world (Config.World).

	  - The clock: writes one number, ClockEpoch, on ReplicatedStorage.RoadRageWorld. Every device
	    works out the time of day from it with shared/WorldClock, so the sky moves smoothly without
	    the server sending ClockTime every frame.
	  - The weather: picks a spell (Clear, Cloudy, Rain, Storm, Fog) every few minutes and writes it as
	    the Weather attribute (plus WeatherSince). Devices fade into it (WorldController).
	  - The scenery: asks WorldBuilder to build the world around the roads once, in small batches.
	  - Makes sure Lighting has an Atmosphere and Terrain has Clouds, without replacing yours.

	Testing in Studio (during Play, on the server): set the attribute ClockOverride (hours, e.g. 21)
	or WeatherOverride ("Rain", "Storm"...) on ReplicatedStorage.RoadRageWorld. Clear it to go back.
	Later systems (roadside events) can read WorldService.getPhase() / getWeather().
]]

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))

local WorldBuilder = require(script.Parent:WaitForChild("WorldBuilder"))

local WorldService = {}

local W = Config.World
local WEATHERS = { "Clear", "Cloudy", "Rain", "Storm", "Fog" }

local data: Folder = nil
local rng = Random.new()

local function pickWeather(previous: string?): string
	local total = 0
	for _, name in WEATHERS do
		if name ~= previous then
			total += W.WeatherOdds[name] or 0
		end
	end
	if total <= 0 then
		return "Clear"
	end
	local roll = rng:NextNumber() * total
	for _, name in WEATHERS do
		if name ~= previous then
			roll -= W.WeatherOdds[name] or 0
			if roll <= 0 then
				return name
			end
		end
	end
	return "Clear"
end

local function ensureSky()
	if not Lighting:FindFirstChildOfClass("Atmosphere") then
		local atmosphere = Instance.new("Atmosphere")
		atmosphere.Density = 0.3
		atmosphere.Offset = 0.25
		atmosphere.Color = Color3.fromRGB(199, 199, 199)
		atmosphere.Decay = Color3.fromRGB(106, 112, 125)
		atmosphere.Glare = 0
		atmosphere.Haze = 1
		atmosphere.Parent = Lighting
	end
	if not workspace.Terrain:FindFirstChildOfClass("Clouds") then
		local clouds = Instance.new("Clouds")
		clouds.Cover = 0.5
		clouds.Density = 0.6
		clouds.Parent = workspace.Terrain
	end
end

-- The time of day right now (hours), and the phase index.
function WorldService.getClock(): (number, number)
	local override = data and data:GetAttribute("ClockOverride")
	if typeof(override) == "number" then
		return override % 24, WorldClock.phaseOfHour(override % 24)
	end
	if not W.DayNight then
		-- Our clock doesn't drive the sky, so go by the time players actually see.
		local hours = Lighting.ClockTime
		return hours, WorldClock.phaseOfHour(hours)
	end
	local hours, phase = WorldClock.at(workspace:GetServerTimeNow(), data and data:GetAttribute("ClockEpoch") or 0)
	return hours, phase
end

function WorldService.getPhase()
	local _, phase = WorldService.getClock()
	return W.DayCycle[phase]
end

function WorldService.getWeather(): string
	-- Same check as the clients' (WorldController): a misspelt test override is ignored on both
	-- sides, so the server never picks events for weather nobody can see.
	local override = data and data:GetAttribute("WeatherOverride")
	if typeof(override) == "string" and W.WeatherLooks[override] then
		return override
	end
	local weather = data and data:GetAttribute("Weather")
	return if typeof(weather) == "string" and W.WeatherLooks[weather] then weather else "Clear"
end

function WorldService.init()
	data = ReplicatedStorage:FindFirstChild("RoadRageWorld") :: Folder
	if not data then
		data = Instance.new("Folder")
		data.Name = "RoadRageWorld"
		data.Parent = ReplicatedStorage
	end
	data:SetAttribute("Enabled", W.Enabled)
	if not W.Enabled then
		return
	end
	-- Start the day at the beginning of StartPhase.
	local startAt = WorldClock.phaseStart(math.clamp(W.StartPhase or 1, 1, #W.DayCycle))
	data:SetAttribute("ClockEpoch", workspace:GetServerTimeNow() - startAt)
	data:SetAttribute("DayNight", W.DayNight)
	data:SetAttribute("Weather", "Clear")
	data:SetAttribute("WeatherSince", workspace:GetServerTimeNow())
end

function WorldService.start()
	if not W.Enabled then
		return
	end
	ensureSky()
	if W.Weather then
		task.spawn(function()
			local current = "Clear"
			local first = true
			while true do
				local spell = rng:NextNumber(W.SpellMinutes[1], W.SpellMinutes[2]) * 60
				-- Clear weather lasts the longest spell at first, so a new server opens on a nice day.
				if first then
					spell = W.SpellMinutes[2] * 60
					first = false
				end
				task.wait(spell)
				current = pickWeather(current)
				data:SetAttribute("Weather", current)
				data:SetAttribute("WeatherSince", workspace:GetServerTimeNow())
			end
		end)
	end
	local ok, err = pcall(if W.Scenery then WorldBuilder.build else WorldBuilder.describe, data)
	if not ok then
		warn("[RoadRage] World: building the scenery failed: " .. tostring(err))
	end
	data:SetAttribute("Built", true)
end

return WorldService
