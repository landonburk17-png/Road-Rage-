--!strict
--[[
	Remotes: every network message, named in one place.
	The server creates them when this module is first required; clients wait for them.

	Server -> client:  State, Standings (retired), Announce, Effect, JamEvent
	Client -> server:  Honk, VoiceRage, ActivateRage, StartCommute (retired), JamAction, BuyItem (RemoteFunction)
	Retired: Standings and StartCommute belonged to the removed commute race. Nothing on the server
	fires or listens to them; they stay declared until the HUD rewrite (PR #21) stops referencing
	them, then delete them from EVENTS.

	JamAction carries every jam intent as (action, arg): chat, escape, join, window, snack, balloon,
	tune, and MatchService's seek / pass. JamEvent carries the jam's and the matchmaker's one-off events.
	LobbyAction carries every party-lobby intent as (action, arg): invite, accept, decline, ready, kick,
	leave, emote, ride, prompted, drive, solo. LobbyEvent carries invites, emotes and lobby notices.

	Every client -> server message is type-checked and rate-limited on the server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "RoadRageRemotes"
local EVENTS = { "State", "Standings", "Announce", "Effect", "Honk", "VoiceRage", "ActivateRage", "StartCommute", "JamAction", "JamEvent", "LobbyAction", "LobbyEvent" }
local FUNCTIONS = { "BuyItem" }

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
