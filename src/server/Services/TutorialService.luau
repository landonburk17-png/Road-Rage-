--[[
	TutorialService: the server half of the new-player tutorial (Config.Tutorial, steps in
	shared/TutorialSteps, cards drawn by client TutorialController).

	The client shows the coach cards and decides when a card's job is done. The server only does
	what must not be left to a client:
	  - decides who gets it: saves with no `tutorial` record and at most NewPlayerMinutes of jam pay
	    (so players from before the tutorial existed never see it), told to the HUD through
	    StateService's `tutorial` field;
	  - tells the client when it really heard the honk (RageService.Honked), so the honk step can't
	    be faked into the free rage;
	  - fills the rage meter once per save for the RAGE step (only after that honk, only while the
	    tutorial is running);
	  - saves the result (profile.tutorial = { done, skipped, step, at }) so it shows once per player;
	  - logs Roblox's onboarding funnel (AnalyticsService), which only works in published games.

	The record lives in the DataService profile under a key DataService doesn't list: its
	`reconcile` keeps unknown keys, so no change to the save format was needed.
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

local TC = Config.Tutorial

local TutorialService = {}

-- [Player] = { begun, honked, step, funnel } for this server session.
--   begun   the client started showing the cards (stays eligible until finished)
--   honked  the server heard a honk after the cards began
--   step    the highest step index the client reported finished
--   funnel  the highest onboarding funnel step logged
local sessions = {}
local forced = {} -- [Player] = true: TutorialService.reset() from the command bar (testing)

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
	local saved = record(profile)
	if saved and saved.done == true then
		return false
	end
	if forced[player] or (TC.AlwaysInStudio and RunService:IsStudio()) then
		return true
	end
	local session = sessions[player]
	if session and session.begun then
		return true -- started this session: let them finish even if jam pay passed the limit
	end
	local minutes = profile.jamMinutes
	return type(minutes) ~= "number" or minutes <= (TC.NewPlayerMinutes or 3)
end

local function finish(player: Player, skipped: boolean)
	local profile = DataService.get(player)
	local session = sessions[player]
	if not profile or not session or not session.begun then
		return
	end
	local saved = record(profile) or {}
	saved.done = true
	saved.skipped = skipped
	saved.step = session.step
	saved.at = os.time()
	profile.tutorial = saved -- saved with the profile on the next autosave or when they leave
	forced[player] = nil
	if not skipped then
		logFunnel(player, #Steps + 2)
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
		session = { begun = false, honked = false, step = 0, funnel = 0 }
		sessions[player] = session
	end

	if action == "begin" then
		session.begun = true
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
		saved.rageGiven = true
		profile.tutorial = saved
		RageService.add(player, Config.Rage.Max, "tutorial")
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

-- Testing from the Studio command bar (server): shows the tutorial to a player again this session.
--   require(game.ServerScriptService.RoadRageServer.Services.TutorialService).reset(game.Players.<Name>)
-- The client only starts it on its next reach of the road, so reset before driving out of the lobby.
function TutorialService.reset(player: Player)
	local profile = DataService.get(player)
	if profile then
		profile.tutorial = nil
	end
	sessions[player] = nil
	forced[player] = true
end

function TutorialService.start()
	local remote = Remotes.event("Tutorial")
	remote.OnServerEvent:Connect(onAction)
	RageService.Honked.Event:Connect(function(player: Player)
		local session = sessions[player]
		if session and session.begun and not session.honked then
			session.honked = true
			remote:FireClient(player, "honked")
			logFunnel(player, 2)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		sessions[player] = nil
		forced[player] = nil
	end)
end

return TutorialService
