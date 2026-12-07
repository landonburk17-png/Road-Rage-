--[[
	StateService: pushes each player's HUD state 4 times per second.
	One small packet is simpler than wiring a dozen events, and it self-heals if one drops.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Remotes = require(Shared:WaitForChild("Remotes"))
local AutoDriveService = require(script.Parent:WaitForChild("AutoDriveService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local MatchService = require(script.Parent:WaitForChild("MatchService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local RideService = require(script.Parent:WaitForChild("RideService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local TutorialService = require(script.Parent:WaitForChild("TutorialService"))
local HostBridge = require(script.Parent.Parent:WaitForChild("HostBridge"))

local PUSH_INTERVAL = 0.25

-- The lobby is the newest piece: if it ever errors, the rest of everyone's HUD keeps updating.
local function lobbyState(player: Player)
	local ok, result = pcall(LobbyService.getState, player)
	if not ok then
		warn("[RoadRage] LobbyService.getState failed: " .. tostring(result))
		return nil
	end
	return result
end

-- The tutorial is newer still: same guard.
local function tutorialState(player: Player)
	local ok, result = pcall(TutorialService.getState, player)
	if not ok then
		warn("[RoadRage] TutorialService.getState failed: " .. tostring(result))
		return nil
	end
	return result
end

local StateService = {}

function StateService.start()
	local State = Remotes.event("State")
	while true do
		for _, player in Players:GetPlayers() do
			local profile = DataService.get(player)
			if profile then
				local rage = RageService.getState(player)
				State:FireClient(player, {
					cash = profile.cash,
					bolts = DataService.getBolts(player), -- 🔩 (the cash balance before a profile is split)
					twoWallets = DataService.hasBolts(player),
					shields = profile.shields,
					tokens = profile.tokens,
					rage = rage.value,
					rageReady = rage.ready,
					raging = rage.raging,
					onRoad = TrafficService.getTrack(player) ~= nil,
					revenge = SabotageService.getRevenge(player),
					cooldowns = SabotageService.getCooldowns(player),
					hostLinked = HostBridge.isLinked(), -- host registered its hooks (Explode/Nuke usable)
					ride = RideService.getState(player), -- 🚗 riding along: your car, passengers, invites
					jam = JamService.getState(player), -- neighbours, Drive Away charge, join button
					match = MatchService.getState(player), -- looking to chat: queue, match, where they are
					autoDrive = AutoDriveService.getState(player), -- 🚗 Auto Drive on / off, seconds left
					lobby = lobbyState(player), -- party lobby: in the garage?, party, invites
					tutorial = tutorialState(player), -- 🎓 new-player tutorial: nil once done or not for them
				})
			end
		end
		task.wait(PUSH_INTERVAL)
	end
end

return StateService
