--[[
	Sfx: the one way the game makes a sound, on the server and on each device.

	Every sound plays in one of four SoundGroups in SoundService.RoadRageAudio ("effects",
	"ambience", "music", "interface"). The server creates the groups, so a sound the server plays
	(a horn on a car) is in the same group on every device, and each device turns its own copy of a
	group up or down (SoundController applies the player's SOUND settings). A group's Volume set
	on a client stays on that client.

	Names are Config.Sounds keys; a raw "rbxassetid://..." id works too. A key whose value is a
	list plays one of the list at random. "" or a missing key plays nothing and returns nil, so
	callers never need to check (every sound also has a visual, so silence is always safe).

	  Sfx.play("Horn", carRoot, { pitch = 1.1 })   -- 3D, from a part or attachment
	  Sfx.play("Click")                            -- 2D on this device (client only)
	  Sfx.loop("Rain", SoundService)               -- returns the looping Sound; you stop it
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local Sfx = {}

Sfx.FOLDER = "RoadRageAudio"
Sfx.GROUPS = { "effects", "ambience", "music", "interface" }

local AUDIO = Config.Audio or {}
local folder: Instance? = nil

local function ensureFolder(): Instance?
	if folder and folder.Parent then
		return folder
	end
	local found = SoundService:FindFirstChild(Sfx.FOLDER)
	if not found and RunService:IsServer() then
		found = Instance.new("Folder")
		found.Name = Sfx.FOLDER
		for _, name in Sfx.GROUPS do
			local group = Instance.new("SoundGroup")
			group.Name = name
			group.Volume = 1
			group.Parent = found
		end
		found.Parent = SoundService
	end
	folder = found
	return found
end

-- The client waits for the server's groups once (SoundController.start); this never yields.
function Sfx.waitForGroups(timeout: number?): Instance?
	if RunService:IsServer() then
		return ensureFolder()
	end
	local found = SoundService:WaitForChild(Sfx.FOLDER, timeout or 10)
	if found then
		folder = found
		for _, name in Sfx.GROUPS do
			found:WaitForChild(name, 5)
		end
	end
	return found
end

function Sfx.group(name: string): SoundGroup?
	local f = ensureFolder()
	local group = f and f:FindFirstChild(name)
	return if group and group:IsA("SoundGroup") then group else nil
end

-- The SoundId for a key (or the id itself). Lists pick one at random.
function Sfx.id(keyOrId: string): string
	if string.find(keyOrId, "://", 1, true) then
		return keyOrId
	end
	local value = (Config.Sounds :: any)[keyOrId]
	if type(value) == "table" then
		value = if #value > 0 then value[math.random(1, #value)] else nil
	end
	return if type(value) == "string" then value else ""
end

function Sfx.volume(key: string): number
	local v = AUDIO.Volume and AUDIO.Volume[key]
	return if type(v) == "number" then v else 0.5
end

function Sfx.groupFor(key: string): string
	local g = AUDIO.Group and AUDIO.Group[key]
	return if type(g) == "string" then g else "effects"
end

type Options = {
	volume: number?, -- replaces Config.Audio.Volume[key]
	pitch: number?, -- PlaybackSpeed
	group: string?, -- replaces Config.Audio.Group[key]
	looped: boolean?,
	range: number?, -- RollOffMaxDistance (3D only)
	lifetime: number?, -- seconds before a one-shot is cleaned up even if it never loads
}

-- A Sound for `keyOrId`, set up but not playing and not parented. nil when the key is silent.
function Sfx.make(keyOrId: string, opts: Options?): Sound?
	if AUDIO.Enabled == false then
		return nil
	end
	local id = Sfx.id(keyOrId)
	if id == "" then
		return nil
	end
	local o = opts or {}
	local sound = Instance.new("Sound")
	sound.Name = "Sfx_" .. (if string.find(keyOrId, "://", 1, true) then "Id" else keyOrId)
	sound.SoundId = id
	sound.Volume = o.volume or Sfx.volume(keyOrId)
	sound.PlaybackSpeed = o.pitch or 1
	sound.Looped = o.looped == true
	if o.range then
		sound.RollOffMaxDistance = o.range
	end
	sound.SoundGroup = Sfx.group(o.group or Sfx.groupFor(keyOrId))
	return sound
end

-- Plays once and cleans up. `parent` = a part or attachment for a sound in the world; nil plays it
-- flat on this device (client only: a flat sound on the server would play for everyone).
function Sfx.play(keyOrId: string, parent: Instance?, opts: Options?): Sound?
	if parent == nil and RunService:IsServer() then
		return nil
	end
	local sound = Sfx.make(keyOrId, opts)
	if not sound then
		return nil
	end
	sound.Parent = parent or SoundService
	sound.Ended:Once(function()
		sound:Destroy()
	end)
	sound:Play()
	local lifetime = (opts and opts.lifetime) or 12
	task.delay(lifetime, function()
		if sound.Parent then
			sound:Destroy() -- a sound that never loads never ends
		end
	end)
	return sound
end

-- A looping sound, playing. The caller stops / destroys it.
function Sfx.loop(keyOrId: string, parent: Instance?, opts: Options?): Sound?
	local o = table.clone(opts or {}) :: Options
	o.looped = true
	local sound = Sfx.make(keyOrId, o)
	if not sound then
		return nil
	end
	sound.Parent = parent or SoundService
	sound:Play()
	return sound
end

return Sfx
