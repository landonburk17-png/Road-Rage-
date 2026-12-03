--!strict
--[[
	Remotes: every network message, named in one place.
	The server creates them when this module is first required; clients wait for them.

	Server -> client:  State, Standings, Announce, Effect, JamEvent
	Client -> server:  Honk, VoiceRage, ActivateRage, StartCommute, JamAction, BuyItem (RemoteFunction)

	JamAction carries every jam intent as (action, arg): chat, escape, join, window, snack, balloon,
	tune, and MatchService's seek / pass. JamEvent carries the jam's and the matchmaker's one-off events.

	Every client -> server message is type-checked and rate-limited on the server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "RoadRageRemotes"
local EVENTS = { "State", "Standings", "Announce", "Effect", "Honk", "VoiceRage", "ActivateRage", "StartCommute", "JamAction", "JamEvent" }
local FUNCTIONS = { "BuyItem" }

-- Ride along (RideService): RideAction carries every passenger intent as (action, arg): invite,
-- accept, decline, leave, drop, emote, here. RideEvent carries invites, reactions and ride notices.
table.insert(EVENTS, "RideAction")
table.insert(EVENTS, "RideEvent")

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
