--[[
	TutorialService: the server half of the new-player tutorial (Config.Tutorial, steps in
	shared/TutorialSteps, cards drawn by client TutorialController).

	The client shows the coach cards and decides when a card's job is done. The server only does
	what must not be left to a client:
	  - decides who gets it: brand-new saves, which DataService marks `tutorial = { pending = true }`
	    on their first load (saves from before the tutorial have no record and never see it, and a
	    failed load's temporary data doesn't either), told to the HUD through StateService's
	    `tutorial` field;
	  - tells the client when it really heard the honk (RageService.Honked), so the honk step can't
	    be faked into the free rage;
	  - fills the rage meter once per save for the RAGE step (only after that honk, only while the
	    tutorial is running);
	  - saves the result (profile.tutorial = { done, skipped, step, at }) so it shows once per player
	    (a new player who leaves before finishing or skipping gets it again next time);
	  - gives a free crate (Config.Tutorial.Crate) for finishing it, not for skipping, once per
	    account (GarageService.grantOnce, written into the garage save under one receipt id);
	  - logs Roblox's onboarding funnel (AnalyticsService), which only works in published games.

	The record lives in the DataService profile under a key DataService doesn't list: its
	`reconcile` keeps unknown keys, so no change to the save format was needed.

	Testing in Studio (where DataStores are usually off, so every save is temporary and nobody gets
	it): set Config.Tutorial.AlwaysInStudio = true, or in Play run this on the server (command bar
	or the Studio MCP) before driving out of the lobby; it works from any script context:
	  game.Players.<Name>:SetAttribute("RoadRageTutorialReset", true)
]]

local AnalyticsService = game:GetService("AnalyticsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local Steps = require(Shared:WaitForChild("TutorialSteps"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))

local TC = Config.Tutorial

local TutorialService = {}

-- [Player] = { begun, finished, honked, step, funnel } for this server session.
--   begun   the client started showing the cards (stays eligible until finished)
--   finished  finished or skipped this session (nothing more is logged or given)
--   honked  the server heard a honk after the cards began
--   step    the highest step index the client reported finished
--   funnel  the highest onboarding funnel step logged
local sessions = {}
local forced = {} -- [Player] = true: shown again by TutorialService.reset() (testing)
local RESET_ATTRIBUTE = "RoadRageTutorialReset"

local limit = RateLimiter.new(6, 2)

-- Onboarding funnel: 1 = started, then one step per card (honk = 2 ... chat = #Steps + 1),
-- #Steps + 2 = finished (not skipped). Roblox counts only the first time a player reaches a step.
local FUNNEL_NAMES = { "Started" }
for i, step in Steps do
	FUNNEL_NAMES[i + 1] = "Tutorial: " .. step.id
end
FUNNEL_NAMES[#Steps + 2] = "Tutorial finished"

local function logFunnel(player: Player, index: number)
	local session = sessions[player]
	if not session or index <= session.funnel or not FUNNEL_NAMES[index] then
		return
	end
	session.funnel = index
	if RunService:IsStudio() then
		return -- funnel events are only recorded in published games
	end
	task.spawn(function()
		local ok, err = pcall(function()
			AnalyticsService:LogOnboardingFunnelStepEvent(player, index, FUNNEL_NAMES[index])
		end)
		if not ok and Config.Debug then
			warn("[RoadRage] Tutorial funnel event failed: " .. tostring(err))
		end
	end)
end

local function record(profile)
	local value = profile and profile.tutorial
	return if type(value) == "table" then value else nil
end

local function eligible(player: Player): boolean
	if not TC or not TC.Enabled then
		return false
	end
	local profile = DataService.get(player)
	if not profile then
		return false
	end
	local session = sessions[player]
	if session and session.finished then
		return false
	end
	if forced[player] or (TC.AlwaysInStudio and RunService:IsStudio()) then
		return true
	end
	local saved = record(profile)
	return saved ~= nil and saved.pending == true and saved.done ~= true
end

-- Gives the crate for finishing the tutorial (Config.Tutorial.Crate) if the save says it is owed.
-- GarageService.grantOnce lands it at most once per account (one receipt id), so a retry after a
-- write that did land is harmless.
local function giveCrate(player: Player)
	local saved = record(DataService.get(player))
	if not saved or saved.crateOwed ~= true or saved.crateGiven == true or type(TC.Crate) ~= "string" then
		return
	end
	local granted = GarageService.grantOnce(player, "tutorial", TC.Crate, "🎓 Tutorial done: a free %s! Open it in the GARAGE.")
	if granted then
		saved.crateGiven = true
		saved.crateOwed = nil
	end
end

local function finish(player: Player, skipped: boolean)
	local profile = DataService.get(player)
	local session = sessions[player]
	if not profile or not session or not session.begun then
		return
	end
	session.finished = true
	local saved = record(profile) or {}
	saved.pending = nil
	saved.done = true
	saved.skipped = skipped
	saved.step = session.step
	saved.at = os.time()
	profile.tutorial = saved -- saved with the profile on the next autosave or when they leave
	forced[player] = nil
	if not skipped then
		logFunnel(player, #Steps + 2)
		-- The finishing crate: every step reported done, the honk one confirmed by the server. Owed
		-- first, so a grant that fails (they left, the garage save didn't load) is retried next visit.
		if type(TC.Crate) == "string" and session.honked and session.step >= #Steps and not saved.crateGiven then
			saved.crateOwed = true
			task.spawn(giveCrate, player)
		end
	end
end

local function onAction(player: Player, action: any, arg: any)
	if typeof(action) ~= "string" or not limit:allow(player) then
		return
	end
	if not eligible(player) then
		return
	end
	local session = sessions[player]
	if not session then
		session = { begun = false, finished = false, honked = false, step = 0, funnel = 0 }
		sessions[player] = session
	end

	if action == "begin" then
		session.begun = true
		session.begunAt = session.begunAt or os.clock()
		logFunnel(player, 1)
	elseif not session.begun then
		return
	elseif action == "rage" then
		-- The first Rage Mode is on the house, once per save, and only after a honk the server heard.
		local profile = DataService.get(player)
		local saved = record(profile) or {}
		if not TC.GiveRage or not session.honked or saved.rageGiven then
			return
		end
		RageService.fill(player) -- past every cap: RageService.add would give a sliver of it
		-- Only spent once it really filled the meter (fill does nothing during Rage Mode or while the
		-- meter is already full), so the client may ask again.
		if RageService.getState(player).ready then
			saved.rageGiven = true
			profile.tutorial = saved
		end
	elseif action == "step" then
		if typeof(arg) ~= "number" or arg ~= arg or arg % 1 ~= 0 or arg < 1 or arg > #Steps then
			return
		end
		if arg == 1 and not session.honked then
			return -- the honk step is the server's to confirm
		end
		session.step = math.max(session.step, arg)
		logFunnel(player, arg + 1)
	elseif action == "finish" then
		finish(player, arg == true)
	end
end

-- What the HUD needs: nil once done (or for players who never get it), else whether to run it.
function TutorialService.getState(player: Player)
	if not eligible(player) then
		return nil
	end
	local session = sessions[player]
	local saved = record(DataService.get(player))
	return {
		honked = session ~= nil and session.honked,
		rageGiven = saved ~= nil and saved.rageGiven == true,
	}
end

-- True while this player has the coach cards up (began, not finished, at most TutorialHoldMax s): JamService holds the
-- fender bender back until it's done, so a brand-new player's first minute isn't a pile-up of banners.
function TutorialService.isRunning(player: Player): boolean
	local session = sessions[player]
	-- Never for longer than Standstill.TutorialHoldMax: an idle new player mustn't stop fender
	-- benders for the whole server.
	local holdMax = (Config.Standstill and Config.Standstill.TutorialHoldMax) or 150
	return session ~= nil
		and session.begun == true
		and not session.finished
		and os.clock() - (session.begunAt or 0) < holdMax
		and eligible(player)
end

-- Shows the tutorial to a player again this session (testing). From outside this module's own
-- require (the command bar has its own), set the Player attribute RoadRageTutorialReset instead.
-- The cards start the next time the player is on the road for StartDelay seconds.
function TutorialService.reset(player: Player)
	local profile = DataService.get(player)
	if profile then
		profile.tutorial = { pending = true }
	end
	sessions[player] = nil
	forced[player] = true
end

local function watchReset(player: Player)
	local function check()
		if player:GetAttribute(RESET_ATTRIBUTE) == true then
			TutorialService.reset(player)
			player:SetAttribute(RESET_ATTRIBUTE, nil)
		end
	end
	player:GetAttributeChangedSignal(RESET_ATTRIBUTE):Connect(check)
	check()
end

function TutorialService.start()
	local remote = Remotes.event("Tutorial")
	remote.OnServerEvent:Connect(onAction)
	RageService.Honked.Event:Connect(function(player: Player)
		local session = sessions[player]
		if session and session.begun and not session.finished and not session.honked then
			session.honked = true
			remote:FireClient(player, "honked")
			logFunnel(player, 2)
		end
	end)
	-- A crate owed from a visit whose grant failed: try again once the profile has loaded.
	local function retryCrate(player: Player)
		task.spawn(function()
			for _ = 1, 60 do
				if not player.Parent then
					return
				end
				if DataService.get(player) then
					giveCrate(player)
					return
				end
				task.wait(1)
			end
		end)
	end
	Players.PlayerAdded:Connect(function(player)
		watchReset(player)
		retryCrate(player)
	end)
	for _, player in Players:GetPlayers() do
		watchReset(player)
		retryCrate(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		sessions[player] = nil
		forced[player] = nil
	end)
end

return TutorialService
