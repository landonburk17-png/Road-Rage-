--[[
	JamPayService: playtime pay. Every Config.JamPay.Interval seconds, each player who is in a car
	and has actually played in that time gets cash, plus a bonus if they spent it next to another
	player (JamService neighbours). This replaced the commute race's finish payout when the race was
	removed (2026-12-03): the game is a social jam now, so you earn by being in it, not by racing.

	"Actually played" (anti-AFK): in the last ActiveWindow seconds the player drove (their car moved
	along the road, or the host's RoadRageEvent saw non-zero drive input), honked, yelled, used Rage
	Mode or a jam action (quick chat, Drive Away, window, snacks...). Auto Drive moving the car does
	NOT count, so the AutoDrive fairness rule still holds: nobody idles all night earning cash.

	Pillars: 2 (sitting next to someone pays more, so rivals have a reason to stay close) and
	5 (no voice needed: driving, honking and quick chat all count as playing).
	Clip: none on its own; it's the quiet engine that funds the sabotage shop.

	The same anti-AFK test also gates the garage's playtime (free crates, "Play for N minutes"
	challenges) through GarageService.setActivityCheck.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath")) -- movement on a loop road is measured the short way round
local Remotes = require(Shared:WaitForChild("Remotes"))
local AutoDriveService = require(script.Parent:WaitForChild("AutoDriveService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local GarageService = require(script.Parent:WaitForChild("GarageService")) -- free playtime crates use our anti-AFK test
local JamService = require(script.Parent:WaitForChild("JamService"))
local RageService = require(script.Parent:WaitForChild("RageService")) -- the rage meter only fills while you really play
local RideService = require(script.Parent:WaitForChild("RideService")) -- passengers have no car of their own
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local PC = Config.JamPay

local JamPayService = {}

-- [Player] = { lastActive, earnedAt (start of this pay period), hadNeighbour, lastS, lastRoad, paidCount, sinceToast }
local players = {}

local Effect = Remotes.event("Effect")
local lobbyActive = {} -- [Player] = os.clock() of their last party-lobby action (crates only, see init)

local function entry(player: Player)
	local e = players[player]
	if not e then
		local now = os.clock()
		e = { lastActive = now, earnedAt = now, hadNeighbour = false, lastS = nil, lastRoad = nil, paidCount = 0, sinceToast = 0 }
		players[player] = e
	end
	return e
end

local function markActive(player: Player)
	if player.Parent then
		entry(player).lastActive = os.clock()
	end
end

-- Only listens: the services that own these remotes still validate and rate-limit them. Nothing a
-- client sends here is read except that it arrived (and, for host input, that it isn't all zero).
local function watchRemotes()
	for _, name in { "Honk", "VoiceRage", "ActivateRage", "JamAction" } do
		Remotes.event(name).OnServerEvent:Connect(markActive)
	end
	local hostName = Config.Integration.HornRemoteName
	if hostName == "" then
		return
	end
	task.spawn(function()
		local remote = ReplicatedStorage:WaitForChild(hostName, 30)
		if not remote or not remote:IsA("RemoteEvent") then
			return
		end
		remote.OnServerEvent:Connect(function(player, action, a, b)
			if action == "input" then
				if
					typeof(a) == "number"
					and typeof(b) == "number"
					and a == a
					and b == b
					and (math.abs(a) > PC.InputDeadzone or math.abs(b) > PC.InputDeadzone)
				then
					markActive(player)
				end
			elseif action == Config.Integration.HornAction or action == "ability" then
				markActive(player)
			end
		end)
	end)
end

-- Warns each different error once per server: a tick that fails for one player every second
-- would otherwise flood the log. The playtest monitor records [RoadRage] warnings.
local warnedErrors: { [string]: boolean } = {}
local function warnOnce(prefix: string, err: any)
	local message = prefix .. tostring(err)
	if not warnedErrors[message] then
		warnedErrors[message] = true
		warn(message)
	end
end

-- One player's minute. Run per player in a pcall by `tick`, so one player's error can't stop
-- pay for everyone after them.
local function tickPlayer(player: Player, now: number)
	do
		local e = entry(player)
		local hasCar = VehicleService.getVehicle(player) ~= nil
		local track = TrafficService.getTrack(player)
		-- Driving yourself counts as playing; Auto Drive crawling for you doesn't.
		-- (delta, not a raw difference: parked on a loop's seam, s flickers between 0 and a whole lap,
		-- which would otherwise read as driving and pay someone who is AFK.)
		if track and not AutoDriveService.isOn(player) then
			if e.lastRoad == track.road and e.lastS and math.abs(LaneMath.delta(track.road, e.lastS, track.s)) >= PC.MoveStuds then
				e.lastActive = now
			end
		end
		if track then
			if e.lastRoad ~= track.road or not e.lastS or math.abs(LaneMath.delta(track.road, e.lastS, track.s)) >= PC.MoveStuds then
				e.lastS, e.lastRoad = track.s, track.road
			end
		else
			e.lastS, e.lastRoad = nil, nil
		end
		if hasCar and #JamService.getNeighbors(player) > 0 then
			e.hadNeighbour = true
		end

		if now - e.earnedAt >= PC.Interval then
			local active = hasCar and now - e.lastActive <= PC.ActiveWindow
			local hadNeighbour = e.hadNeighbour
			-- Marked paid BEFORE paying: if anything below errors, this minute is not paid again
			-- on the next tick.
			e.earnedAt = now
			e.hadNeighbour = false
			if active then
				local amount = PC.Cash + (if hadNeighbour then PC.NeighbourBonus else 0)
				amount = DataService.earnBolts(player, amount) -- what was paid, after VIP's x2
				-- Real cash per active minute (two currencies). HardCash is 0 since 2026-12-04: cash is the
				-- hard, mostly paid currency, so the toasts below only mention it when it's on.
				local split = DataService.hasBolts(player)
				local hard = PC.HardCash or 0
				if split and hard > 0 then
					DataService.addCash(player, hard)
				end
				DataService.bump(player, "jamMinutes")
				e.paidCount += 1
				e.sinceToast += amount
				if e.paidCount == 1 then
					Effect:FireClient(player, "Toast", {
						text = if split and hard > 0
							then string.format("🔩 Jam pay +%d Bolts and +$%d. Every minute you play pays, more next to other drivers", amount, hard)
							elseif split then string.format("🔩 Jam pay +%d Bolts. Every minute you play pays Bolts, more next to other drivers", amount)
							else string.format("💵 Jam pay +$%d. You earn cash every minute you play, more next to other drivers", amount),
					})
					e.sinceToast = 0
				elseif e.paidCount % PC.ToastEvery == 0 then
					Effect:FireClient(player, "Toast", {
						text = if split and hard > 0
							then string.format("🔩 Jam pay +%d Bolts and +$%d for the last %d minutes", e.sinceToast, hard * PC.ToastEvery, PC.ToastEvery)
							elseif split then string.format("🔩 Jam pay +%d Bolts for the last %d minutes", e.sinceToast, PC.ToastEvery)
							else string.format("💵 Jam pay +$%d for the last %d minutes", e.sinceToast, PC.ToastEvery),
					})
					e.sinceToast = 0
				end
			end
		end
	end
end

local function tick(now: number)
	for _, player in Players:GetPlayers() do
		local ok, err = pcall(tickPlayer, player, now)
		if not ok then
			warnOnce("[RoadRage] JamPayService: pay tick failed for a player: ", err)
		end
	end
end

-- True while the player has played in the last ActiveWindow seconds (see the header). The garage's
-- playtime (free crates, "Play for N minutes" challenges) only runs while this is true.
function JamPayService.isActive(player: Player): boolean
	local e = players[player]
	return e ~= nil and os.clock() - e.lastActive <= PC.ActiveWindow
end

function JamPayService.init()
	if PC.Enabled then
		-- The rage meter's slow fill (Config.Rage.BaseMinutes) uses the same anti-AFK test, and
		-- never runs in the party lobby.
		RageService.setActiveCheck(function(player)
			return JamPayService.isActive(player) and not JamService.isHeld(player)
		end, JamService.isHeld)
		-- Gathering a party in the lobby is playing too, for crates only: it never earns jam pay.
		Remotes.event("LobbyAction").OnServerEvent:Connect(function(player)
			lobbyActive[player] = os.clock()
		end)
		GarageService.setActivityCheck(function(player)
			-- A player the pay loop hasn't seen yet has only just joined: their first minutes count.
			if players[player] == nil or JamPayService.isActive(player) then
				return true
			end
			-- A passenger has no car of their own, so the car moving never marks them: ask the ride.
			if RideService.isPassengerActive(player) then
				return true
			end
			local lobby = lobbyActive[player]
			return lobby ~= nil and os.clock() - lobby <= PC.ActiveWindow
		end)
	end
end

function JamPayService.start()
	if not PC.Enabled then
		return
	end
	watchRemotes()
	Players.PlayerRemoving:Connect(function(player)
		players[player] = nil
		lobbyActive[player] = nil
	end)
	while true do
		task.wait(1)
		tick(os.clock())
	end
end

return JamPayService
