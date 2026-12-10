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

-- One player's packet. Built inside a pcall by the loop below.
local function packetFor(player: Player)
	local profile = DataService.get(player)
	if not profile then
		return nil
	end
	local rage = RageService.getState(player)
	return {
		cash = profile.cash,
		bolts = DataService.getBolts(player), -- 🔩 (the cash balance before a profile is split)
		twoWallets = DataService.hasBolts(player),
		shields = profile.shields,
		tokens = profile.tokens,
		rage = rage.value,
		rageReady = rage.ready,
		raging = rage.raging,
		rageYelling = rage.yelling, -- 🎤 the mic is filling the meter right now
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
	}
end

-- A packet that errors for one player (a half-left player, a state no one tested with 20 people)
-- skips that player for one tick. Before, the error ended this loop, and every HUD in the server
-- froze. Each different message is warned once per server so the log isn't flooded at 4 Hz.
local warned: { [string]: boolean } = {}

function StateService.start()
	local State = Remotes.event("State")
	while true do
		for _, player in Players:GetPlayers() do
			local ok, packet = pcall(packetFor, player)
			if not ok then
				local message = tostring(packet)
				if not warned[message] then
					warned[message] = true
					warn("[RoadRage] StateService: HUD state failed for a player: " .. message)
				end
			elseif packet and player.Parent then
				State:FireClient(player, packet)
			end
		end
		task.wait(PUSH_INTERVAL)
	end
end

return StateService
