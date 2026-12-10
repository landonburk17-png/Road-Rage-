--[[
	ArcadeService: the phone's 🕹️ Arcade (Config.Arcade; Landon 2026-12-10). Short skill games on
	the in-car phone (Car Stacker, Fast Lane) whose score pays 🔩 Bolts, up to a daily cap.

	Why no betting: Landon first asked for Bolt gambling. Roblox's Community Standards ban playable
	AND simulated gambling, whatever the currency (read 2026-12-10, docs/PHONE_AND_FIRST_PERSON.md
	"Arcade"), so he chose skill games instead. Keep it that way: every play is free, nothing is
	staked, there is no entry fee and no random prize, and the Bolts come from the score alone.

	The server decides every score. A round:
	  1. ("start", gameId, nonce): the server picks a seed, remembers it with the time, and answers
	     ("round", { id, game, seed, nonce }) (the nonce lets the phone ignore a late answer to an
	     earlier PLAY). One round per player at a time; a new start replaces it.
	  2. The phone plays it with shared/ArcadeGames and records every tap with its tick.
	  3. ("finish", id, endTick, taps, claimed): the server checks the taps (ArcadeGames.checkTaps),
	     that the round didn't run faster than real time (endTick ticks can't arrive sooner than
	     endTick / TickRate seconds after the start, minus LateSlack) and isn't stale, then REPLAYS it
	     from the seed and pays from the replay's score: ArcadeGames.boltsFor, at most MaxBolts a
	     round and DailyBolts a day (profile.arcade, reset at 00:00 UTC), through
	     DataService.earnBolts (VIP's x2 on top, like other Bolts earned by playing). `claimed` is
	     the phone's own score, used only to warn when the two ever disagree (a desync bug).
	  ("state"): today's Bolts, the cap, personal bests and this server's best per game.
	Server -> client on the same remote: ("state", data), ("round", data), ("result", data) and
	("refused", text, roundId?) (with the id when a finish was turned down, so its card stops waiting).
	Nothing here saves on its own: profile.arcade goes with DataService's autosave and the save on
	leaving, like jam pay (a save per round would spend the DataStore's write budget for one key).

	What a cheat can do: a client that plays perfectly from the seed (a bot) still earns at most
	MaxBolts a round, one round per StartGap, DailyBolts a day. Nothing it sends is a number we pay.
	With Bolts off (Config.Economy.Bolts) the arcade still keeps scores but pays nothing: it never
	pays cash, the hard currency.

	Pillars: 5 (fun alone, no voice) and 4 (the clip: thumbing a traffic game on your phone while
	stuck in the real jam, then rear-ending the car in front). No driving penalty: it's the phone,
	so the only cost is split attention.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local ArcadeGames = require(Shared:WaitForChild("ArcadeGames"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))

local AC = Config.Arcade
local TICK_RATE = ArcadeGames.TickRate
local DAY = 86400

local ArcadeService = {}

local remote: RemoteEvent
local actionLimit = RateLimiter.new(6, 2) -- every message on the remote
local rounds = {} -- [Player] = { id, game, seed, startedAt }
local lastStart = {} -- [Player] = os.clock() of their last start
local warnedDesync = {} -- [Player] = true once a desync was logged for them
local nextId = 0
local random = Random.new()
local top = {} -- [gameId] = { name, score, userId }: this server's best since it started

local function today(): number
	return os.time() // DAY
end

-- profile.arcade, repaired and rolled over to today. nil while the profile hasn't loaded.
local function recordFor(player: Player)
	local profile = DataService.get(player)
	if not profile then
		return nil
	end
	local a = profile.arcade
	if type(a) ~= "table" then
		a = {}
		profile.arcade = a
	end
	if type(a.day) ~= "number" or a.day ~= a.day then
		a.day = 0
	end
	if type(a.earned) ~= "number" or a.earned ~= a.earned or a.earned < 0 then
		a.earned = 0
	end
	if type(a.best) ~= "table" then
		a.best = {}
	end
	for gameId, score in a.best do
		if not ArcadeGames.exists(gameId) or type(score) ~= "number" or score ~= score or score < 0 then
			a.best[gameId] = nil
		end
	end
	local day = today()
	if a.day ~= day then
		a.day = day
		a.earned = 0
	end
	return a
end

local function topList()
	local out = {}
	for gameId, entry in top do
		out[gameId] = { name = entry.name, score = entry.score }
	end
	return out
end

local function stateFor(player: Player)
	local a = recordFor(player)
	return {
		on = AC.Enabled == true,
		pays = DataService.hasBolts(player),
		earned = if a then math.floor(a.earned) else 0,
		cap = AC.DailyBolts,
		resetIn = (today() + 1) * DAY - os.time(),
		best = if a then table.clone(a.best) else {},
		top = topList(),
	}
end

local function refuse(player: Player, text: string, roundId: number?)
	remote:FireClient(player, "refused", text, roundId)
end

local function onStart(player: Player, gameId: any, nonce: any)
	if not AC.Enabled or not ArcadeGames.exists(gameId) then
		return
	end
	if LobbyService.isInLobby(player) then
		refuse(player, "🕹️ The arcade opens once you're on the road")
		return
	end
	if nonce ~= nil and (type(nonce) ~= "number" or nonce ~= nonce or math.abs(nonce) > 1e9) then
		return
	end
	local now = os.clock()
	-- The phone waits StartGap between requests; half a second of slack for network jitter.
	if lastStart[player] and now - lastStart[player] < math.max(0.5, AC.StartGap - 0.5) then
		refuse(player, "🕹️ One sec...")
		return
	end
	if not recordFor(player) then
		refuse(player, "🕹️ Still loading your save. Try again in a moment")
		return
	end
	lastStart[player] = now
	nextId += 1
	local round = { id = nextId, game = gameId, seed = random:NextInteger(1, 2 ^ 31 - 1), startedAt = now }
	rounds[player] = round
	remote:FireClient(player, "round", { id = round.id, game = round.game, seed = round.seed, nonce = nonce })
end

local function onFinish(player: Player, id: any, endTick: any, taps: any, claimed: any)
	local round = rounds[player]
	if type(id) ~= "number" or id ~= id then
		return
	end
	if not round or id ~= round.id then
		refuse(player, "🕹️ That round didn't count", id) -- an old round, or one this server never started
		return
	end
	rounds[player] = nil -- used up before anything else: a round is scored once
	local gameId = round.game
	local rules = ArcadeGames.rules(gameId)
	if not ArcadeGames.checkTaps(gameId, taps, endTick) then
		refuse(player, "🕹️ That round didn't count", id)
		return
	end
	local elapsed = os.clock() - round.startedAt
	if endTick / TICK_RATE > elapsed + AC.LateSlack then
		refuse(player, "🕹️ That round ran too fast to count", id)
		return
	end
	if elapsed > rules.MaxTicks / TICK_RATE + AC.Countdown + AC.ExpireAfter then
		refuse(player, "🕹️ That round timed out", id)
		return
	end
	local a = recordFor(player)
	local state = a and ArcadeGames.replay(gameId, round.seed, taps, endTick)
	if not a or not state then
		refuse(player, "🕹️ Couldn't score that round", id)
		return
	end
	local score = math.floor(state.score)
	if type(claimed) == "number" and claimed == claimed and claimed ~= score and not warnedDesync[player] then
		warnedDesync[player] = true
		warn(string.format("[RoadRage] Arcade: %s's phone scored %s %s, the replay %d (taps %d, ticks %d)", player.Name, gameId, tostring(claimed), score, #taps // 2, endTick))
	end

	-- Pay: the score's worth, cut to what's left of today's cap. Counted before paying, so an
	-- error in the payment can never pay the same Bolts twice.
	local worth = ArcadeGames.boltsFor(gameId, score)
	local room = math.max(0, AC.DailyBolts - a.earned)
	local pays = DataService.hasBolts(player)
	local base = if pays then math.min(worth, room) else 0
	a.earned += base
	local paid = if base > 0 then DataService.earnBolts(player, base) else 0

	local best = a.best[gameId] or 0
	local newBest = score > best
	if newBest then
		a.best[gameId] = score
	end
	local held = top[gameId]
	local newTop = score > 0 and (not held or score > held.score)
	if newTop then
		top[gameId] = { name = player.DisplayName, score = score, userId = player.UserId }
	end
	remote:FireClient(player, "result", {
		id = round.id,
		game = gameId,
		score = score,
		crashed = state.crashed == true,
		bolts = paid,
		capped = pays and worth > base, -- the daily cap cut this round's pay
		pays = pays,
		earned = math.floor(a.earned),
		cap = AC.DailyBolts,
		resetIn = (today() + 1) * DAY - os.time(),
		best = math.max(best, score),
		newBest = newBest and best > 0, -- the very first score isn't a "new best"
		top = topList(),
		newTop = newTop,
	})
end

function ArcadeService.init()
	remote = Remotes.event("Arcade")
end

function ArcadeService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any, a: any, b: any, c: any, d: any)
		if typeof(action) ~= "string" or not actionLimit:allow(player) then
			return
		end
		if action == "state" then
			remote:FireClient(player, "state", stateFor(player))
		elseif action == "start" then
			onStart(player, a, b)
		elseif action == "finish" then
			onFinish(player, a, b, c, d)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		rounds[player] = nil
		lastStart[player] = nil
		warnedDesync[player] = nil
	end)
end

return ArcadeService
