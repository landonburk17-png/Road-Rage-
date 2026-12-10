--[[
	VoiceRageController: "yell to rage".

	Measures how loud YOU are yelling into your own mic (AudioAnalyzer.RmsLevel wired to your
	AudioDeviceInput) and sends only that 0..1 number to the server. No audio is recorded,
	stored or sent anywhere by this script.

	Requirements: VoiceChatService.UseAudioApi = Enabled, voice turned on in Game Settings, and a
	voice-eligible player (Roblox requires an age check, 13+). Everyone else builds rage by honking.

	What counts as yelling (the rage rework, Landon 2026-12-10: the meter fills "way faster but only
	for select people actually acting like they're getting mad"): louder than Config.Rage.VoiceThreshold
	AND louder than VoiceOverUsual x your own usual level, a slow average of the last minute or so
	of your mic, quiet included. So normal talking, a hot mic and music playing in the room don't
	count (steady noise becomes "usual" and stops counting), and someone with a quiet mic still can.
	This side is only the honest client's good manners: the server (RageService "Yelling") trusts
	none of it and decides what a report is worth.

	Roblox only processes audio on clients (analyzers read 0 on the server), so this must stay a
	LocalScript-side controller. Verify RmsLevel on a real voice account before relying on it.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VoiceChatService = game:GetService("VoiceChatService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local player = Players.LocalPlayer

local Voice = {}

local controllers = nil

local function findDeviceInput(timeout: number): Instance?
	local deadline = os.clock() + timeout
	repeat
		local device = player:FindFirstChildWhichIsA("AudioDeviceInput")
		if device then
			return device
		end
		task.wait(1)
	until os.clock() > deadline
	return nil
end

local function run()
	local okCheck, enabled = pcall(function()
		return VoiceChatService:IsVoiceEnabledForUserIdAsync(player.UserId)
	end)
	if not okCheck or not enabled then
		return -- no voice for this player: honking still fills the meter
	end
	local device = findDeviceInput(30)
	if not device then
		return
	end

	local analyzer = Instance.new("AudioAnalyzer")
	analyzer.Name = "RoadRageMicAnalyzer"
	analyzer.Parent = device
	local wire = Instance.new("Wire")
	wire.SourceInstance = device
	wire.TargetInstance = analyzer
	wire.Parent = analyzer

	local VoiceRage = Remotes.event("VoiceRage")
	local RC = Config.Rage
	local threshold, loud = RC.VoiceThreshold, RC.VoiceLoud
	local usual = 0 -- this mic's usual level (see the header)
	local loudestSeen = 0
	local startedAt = os.clock()
	local reported = false

	while device.Parent do
		local dt = task.wait(0.25)
		local level = if device.Muted then 0 else analyzer.RmsLevel
		if level ~= level then
			level = 0
		end
		loudestSeen = math.max(loudestSeen, level)
		controllers.HudController.setMic(level / loud)
		-- Yelling starts above the fixed threshold and above your own usual level, whichever is
		-- higher. A mic that is always loud (music in the room) raises its own floor out of reach.
		local floor = threshold
		if RC.VoiceOverUsual > 0 then
			floor = math.max(threshold, usual * RC.VoiceOverUsual)
			usual += (level - usual) * math.min(1, dt / math.max(1, RC.VoiceUsualSeconds))
		end
		local intensity = math.clamp((level - floor) / math.max(loud - floor, 0.1), 0, 1)
		if intensity > 0 then
			VoiceRage:FireServer(intensity)
		end
		if not reported and loudestSeen < 0.001 and os.clock() - startedAt > 120 then
			reported = true
			if Config.Debug then
				warn("[RoadRage] Mic level stayed at 0 for 2 minutes - mic rage may be unavailable on this device")
			end
		end
	end
end

function Voice.start(ctx)
	controllers = ctx
	task.spawn(run)
end

return Voice
