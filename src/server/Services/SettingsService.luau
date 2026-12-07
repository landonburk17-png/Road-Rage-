--[[
	SettingsService: each player's own settings, saved with their profile. Today: 🔊 sound volumes.

	The client sends ("audio", { master, effects, ambience, music, interface, musicOn, muted }) from
	the SOUND panel (SoundController). The server type-checks and clamps every value, keeps only
	the known keys, stores them in the DataService profile (profile.settings.audio; DataService keeps
	keys it doesn't know, so no schema change is needed) and mirrors them as JSON in the Player
	attribute RoadRageAudio, which is how the client reads its settings back after a rejoin.

	It also creates the four SoundGroups (shared/Sfx) at boot, so they exist before any client looks.
	Settings change nothing for anyone else and cost nothing: they are only numbers.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))

local ATTRIBUTE = "RoadRageAudio"
local NUMBERS = { "master", "effects", "ambience", "music", "interface" }
local FLAGS = { "musicOn", "muted" }

local SettingsService = {}

local limit = RateLimiter.new(4, 2) -- the client already waits Config.Audio.SaveDelay after the last change

local function defaults()
	local d = (Config.Audio and Config.Audio.Defaults) or {}
	local out = {}
	for _, key in NUMBERS do
		out[key] = if type(d[key]) == "number" then d[key] else 1
	end
	for _, key in FLAGS do
		out[key] = d[key] == true
	end
	return out
end

-- Known keys only, numbers clamped to 0..1 and NaN dropped; anything missing or wrong keeps `base`.
local function clean(raw: any, base)
	local out = table.clone(base)
	if type(raw) ~= "table" then
		return out
	end
	for _, key in NUMBERS do
		local v = raw[key]
		if type(v) == "number" and v == v then
			out[key] = math.clamp(math.floor(v * 100 + 0.5) / 100, 0, 1)
		end
	end
	for _, key in FLAGS do
		if type(raw[key]) == "boolean" then
			out[key] = raw[key]
		end
	end
	return out
end

local function publish(player: Player, audio)
	local ok, json = pcall(HttpService.JSONEncode, HttpService, audio)
	if ok then
		player:SetAttribute(ATTRIBUTE, json)
	end
end

local function onPlayer(player: Player)
	publish(player, defaults()) -- working defaults at once, replaced by the saved ones below
	local profile = nil
	while player.Parent and not profile do
		profile = DataService.waitFor(player, 30) -- a slow DataStore: keep waiting, never save over it
	end
	if not profile or not player.Parent then
		return
	end
	local settings = if type(profile.settings) == "table" then profile.settings else {}
	profile.settings = settings
	settings.audio = clean(settings.audio, defaults())
	publish(player, settings.audio)
end

local function onSettings(player: Player, kind: any, data: any)
	if kind ~= "audio" or type(data) ~= "table" then
		return
	end
	local profile = DataService.get(player)
	if not profile then
		return -- not loaded yet: the client's defaults stand until the saved ones arrive
	end
	if not limit:allow(player) then
		return
	end
	local settings = if type(profile.settings) == "table" then profile.settings else {}
	profile.settings = settings
	settings.audio = clean(data, clean(settings.audio, defaults()))
	publish(player, settings.audio) -- saved with the profile's next autosave or on leave
end

function SettingsService.init()
	Sfx.waitForGroups() -- creates SoundService.RoadRageAudio and its groups on the server
end

function SettingsService.start()
	Remotes.event("Settings").OnServerEvent:Connect(onSettings)
	Players.PlayerAdded:Connect(function(player)
		onPlayer(player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayer, player)
	end
end

return SettingsService
