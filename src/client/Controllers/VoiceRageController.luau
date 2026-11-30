--[[
	VoiceRageController: "yell to rage".

	Measures how loud YOU are yelling into your own mic (AudioAnalyzer.RmsLevel wired to your
	AudioDeviceInput) and sends only that 0..1 number to the server. No audio is recorded,
	stored or sent anywhere by this script.

	Requirements: VoiceChatService.UseAudioApi = Enabled, voice turned on in Game Settings, and a
	voice-eligible player (Roblox requires an age check, 13+). Everyone else builds rage by honking.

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
	local threshold, loud = Config.Rage.VoiceThreshold, Config.Rage.VoiceLoud
	local loudestSeen = 0
	local startedAt = os.clock()
	local reported = false

	while device.Parent do
		task.wait(0.25)
		local level = if device.Muted then 0 else analyzer.RmsLevel
		loudestSeen = math.max(loudestSeen, level)
		controllers.HudController.setMic(level / loud)
		local intensity = math.clamp((level - threshold) / (loud - threshold), 0, 1)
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
