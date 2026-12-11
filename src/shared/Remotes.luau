--!strict
--[[
	Remotes: every network message, named in one place.
	The server creates them when this module is first required; clients wait for them.

	Server -> client:  State, Announce, Effect, JamEvent, LobbyEvent
	Client -> server:  Honk, VoiceRage, ActivateRage, JamAction, LobbyAction, BuyItem (RemoteFunction)

	JamAction carries every jam intent as (action, arg): chat, escape, join, window, snack, balloon,
	tune, and MatchService's seek / pass. JamEvent carries the jam's and the matchmaker's one-off events.
	LobbyAction carries every party-lobby intent as (action, arg): invite, accept, decline, ready, kick,
	leave, emote, ride, prompted, drive, solo. LobbyEvent carries invites, emotes and lobby notices.

	Every client -> server message is type-checked and rate-limited on the server.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local FOLDER_NAME = "RoadRageRemotes"
local EVENTS = { "State", "Announce", "Effect", "Honk", "VoiceRage", "ActivateRage", "JamAction", "JamEvent", "LobbyAction", "LobbyEvent" }
local FUNCTIONS = { "BuyItem" }

-- Ride along (RideService): RideAction carries every passenger intent as (action, arg): invite,
-- accept, decline, leave, drop, emote. RideEvent carries invites, reactions and ride notices.
table.insert(EVENTS, "RideAction")
table.insert(EVENTS, "RideEvent")

-- The in-car phone (PhoneService): PhoneAction carries every phone intent as (action, arg): sync,
-- post, dismiss, react, untag, delete, blocks, up, and typed text (compose, caption, comment,
-- uncomment, comments), and the Texts app's textsList / textsOpen (TextsService, through
-- PhoneService.registerAction). PhoneEvent carries posts, drafts, reactions, notifications, the typed
-- text each phone may see (filtered on the server) and "texts" (contacts and chat channels by name).
-- Chat messages themselves never use these: they travel on TextChatService's private channels.
table.insert(EVENTS, "PhoneAction")
table.insert(EVENTS, "PhoneEvent")

-- Car customization (CustomizeService): client -> server (action, carId, slot, option) with action
-- "buy" or "equip"; server -> client ("state", data) and ("result", ok, text).
table.insert(EVENTS, "Customize")

-- Player settings (SettingsService): client -> server ("audio", { master, effects, ambience, music,
-- interface, musicOn, muted }). The server clamps and saves them and mirrors them in the Player
-- attribute RoadRageAudio, so there is no server -> client message.
table.insert(EVENTS, "Settings")

-- New-player tutorial (TutorialService): client -> server (action, arg) with action "begin",
-- "rage" (fill the meter once, after a honk), "step" (step index finished) or "finish" (skipped:
-- boolean); server -> client ("honked") when the server saw the honk step's honk.
table.insert(EVENTS, "Tutorial")

-- ⚡ Powers: the Laser Blaster (LaserService). Client -> server ("fire", carModel) / ("buy") for
-- Bolts; server -> client ("shot", { from, to, shooter }).
table.insert(EVENTS, "Laser")
-- 💣 The Bomb (BombService). Client -> server ("throw", Vector3 spot) / ("buy") for Bolts; server ->
-- client ("thrown", { id, from, to, landAt, boomAt, radius, thrower }) and ("boom", { id, at }).
table.insert(EVENTS, "Bomb")
-- 🛢️ The Oil Slick (OilService). Client -> server ("drop") / ("buy") for Bolts; server -> client
-- ("dropped", { id, at, radius, slick, untilTime, owner, kind }) and ("slip", { id, at }) when a car
-- slides on it. kind is "drop" (the Oil Slick) or "cannon" (an Oil Cannon shot that landed).
table.insert(EVENTS, "Oil")
-- 🛢️ The Oil Cannon (OilCannonService). Client -> server ("fire", Vector3 spot) / ("buy") for Bolts;
-- server -> client ("fired", { id, from, to, landAt, arc, shooter }). Where it lands, the Oil remote
-- sends the puddle ("dropped" with kind "cannon").
table.insert(EVENTS, "OilCannon")
-- 🛡️ The Force Field (ShieldService). Client -> server ("press") turns it on / keeps it on, ("buy")
-- for Bolts. Its state is the Player attribute RoadRageShieldUntil (server time), set by the server.
table.insert(EVENTS, "Shield")
-- ⚡ The one equipped power (PowerLoadout). Client -> server ("equip", powerName) from the POWERS
-- shop. The equipped power is the Player attribute RoadRagePower, the next allowed swap on the road
-- RoadRagePowerSwapAt (server time), both set by the server. ("boost", boostName) equips the F slot's
-- boost (Config.Boosts), the Player attribute RoadRageBoost.
table.insert(EVENTS, "PowerEquip")
-- ⬆️ Item and boost levels (ItemUpgrades, Config.ItemLevels). Client -> server (name, "bolts" | "cash")
-- buys the next level. The levels are the server-set Player attributes RoadRageLevel<Name>.
table.insert(EVENTS, "ItemUpgrade")
-- 🕹️ The phone's Arcade (ArcadeService). Client -> server ("state"), ("start", gameId, nonce) and
-- ("finish", roundId, endTick, taps, claimedScore); server -> client ("state", data), ("round",
-- { id, game, seed, nonce }), ("result", data) and ("refused", text, roundId?). The server replays
-- every round from its seed and the taps and pays from that score.
table.insert(EVENTS, "Arcade")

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
