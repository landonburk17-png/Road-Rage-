--[[ The car collection behind the host's GARAGE button (design: docs/GARAGE.md).

	Cars come out of crates or are bought outright at the cash dealership. Free crates are earned by
	playing (since 2026-12-07 only the daily and weekly challenge bonuses and the tutorial's, see
	Config.Collection.Challenges); the better tiers are sold for Robux. One DataStore record per player holds playtime, owned cars, the equipped car, lifetime
	counters, spotted cars, the streak, unopened crates, crate receipts and the challenge period.

	How the pieces stay honest:
	  * Every write is GarageLedger.checkpoint (this visit's totals, credited by difference) plus at
	    most one operation (open crates, record a Robux receipt) inside ONE UpdateAsync, see `write`.
	    The transform can run more than once, so it has no side effects and every random roll is made
	    before it is called. What comes out is paid or shown only after the write succeeded.
	  * The server decides everything. Clients send `Garage.request(player, what, a, b)` with a tier or
	    car id and a count; odds, prices, rewards and what a crate gives never come from a client.
	  * Crates sold for Robux or for cash (cash can be bought with Robux) are paid random items: the
	    book shows every car's odds before a purchase, and players PolicyService reports as
	    restricted can't buy them, and can open only crates they earned by playing (the save counts
	    the bought ones of each tier, `bought`).
	  * Cars are copies (Config.Collection.Copies, shared CarCopies): several of one car, each with a
	    condition and maybe a Signature edition. The save holds them (`items`), and they only ever
	    change inside a write: a crate adds one, the dealership hands one over as a `mint`, SCRAP
	    takes one out for cash. `s.owned` (car id -> true) is worked out from them after every write.
	  * Players can trade copies with each other (Config.Collection.Trading): GarageTrades runs the
	    trade on these sessions, and the two saves swap the copies in GarageLedger's handoff.
	  * Players can sell copies to each other for cash (Config.Collection.Market): GarageMarket runs
	    the market on these sessions; the listed copy waits in the seller's save, and what a sale
	    pays (or a void purchase gives back) is added to the save's `owed` and paid by `write`.
	  * The host's cash, products and receipts stay in their own stores; this module never touches the
	    wallet. When something here pays cash (the streak, a challenge, a duplicate car, a spotted
	    car, a finished set) it fires `Garage.Reward` and the host script pays it into whichever
	    wallet is live. Crate receipts reach `Garage.processReceipt` through the game's one
	    ProcessReceipt (SabotageService.processReceipt forwards them).
	  * A session whose save (or the host's wallet) didn't load is read-only: nothing is paid, counted,
	    opened, sold or saved. In Studio a failed load becomes an in-memory record instead, so crates,
	    challenges and purchases can be play-tested without API access.

	The host script requires this module before the add-on boots, so it must not require services
	that need the road or traffic (Config, CarCatalog, CarBody, GarageLedger, GarageTrades,
	GarageMarket and the RateLimiter helper only).

	Limited crates (shared CrateSeasons): a retired tier is refused by "buy" and never handed out (a
	reward that names it gives its `retiredGives`), and its cars are refused by the dealership.
	Opening crates a player still holds, trading and trade-ups don't ask whether a tier has retired. ]]
local DataStoreService = game:GetService("DataStoreService")
local Debris = game:GetService("Debris")
local HttpService = game:GetService("HttpService")
local Marketplace = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local PolicyService = game:GetService("PolicyService")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local GroupService = game:GetService("GroupService")
local CarBody = require(RS.RoadRage.CarBody)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies) -- condition and the Signature edition of each copy
local TradeUp = require(RS.RoadRage.CarTradeUp) -- the trade-up contract's rules and exact odds
local Seasons = require(RS.RoadRage.CrateSeasons) -- limited crates and when they retire
local Ledger = require(script.Parent.GarageLedger)
local Trades = require(script.Parent.GarageTrades) -- player trading, run on this module's sessions
local Market = require(script.Parent.GarageMarket) -- the Cash market, run on this module's sessions
local CarModelLoader = require(script.Parent.CarModelLoader) -- real car models, prepared once at start
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))

local CC = Config.Collection
local CR = CC.Crates
local CP = CC.Copies
local COPIES = Copies.enabled -- several copies of a car, each with a condition (docs/CAR_ECONOMY.md)
local TU = CC.TradeUp
local TR = CC.Trading
-- What Garage.addStat counts: the `stat` names of Config.Collection.Challenges. `spots` is added by
-- car spotting below; `crates` (opened) is counted by Ledger.open inside the save, never from here.
local STAT_KEYS = { honks = true, chats = true, rages = true, sabotages = true, spots = true, crates = true }
local DAY = 86400
-- Garage.request: a burst of 8, then 2 a second. The host's own limiter (4 actions a second) sits in
-- front of this; opening crates has its own cooldown on top (Crates.OpenCooldown).
local REQUEST_BURST, REQUEST_WINDOW = 8, 4

local Garage = {}
local sessions = {}
local started = false
local studio = RunService:IsStudio()
local rng = Random.new() -- crate rolls: server side, drawn before the save's transform runs
local requestLimit = RateLimiter.new(REQUEST_BURST, REQUEST_WINDOW)
local receiptsInFlight = {} -- [userId_purchaseId] = true while that receipt is being written
local store
local ok, result = pcall(function()
	return DataStoreService:GetDataStore(if studio then "RoadRage_Garage_Studio_v1" else "RoadRage_Garage_v1")
end)
if ok then store = result end
local changed = Instance.new("BindableEvent")
Garage.Changed = changed.Event -- (player): their garage state changed, resend it
local reward = Instance.new("BindableEvent")
Garage.Reward = reward.Event -- (player, cash, message): the host pays this into the wallet
local notice = Instance.new("BindableEvent")
Garage.Notice = notice.Event -- (player or nil for everyone, message): the host shows a toast
-- A calendar day's shop item (Config.Collection.Streak.Items). Shields and tokens aren't ours, so
-- SabotageService registers the handler that grants them. The host loads this module and pays the
-- streak before the add-on boots, so items that arrive first wait here (per player) for it.
local streakItemHandler = nil -- function(player, itemId, count)
local pendingStreakItems = {} -- [Player] = { { id, count } }
local function giveStreakItem(player, id, count)
	if streakItemHandler then
		task.spawn(streakItemHandler, player, id, count)
	else
		pendingStreakItems[player] = pendingStreakItems[player] or {}
		table.insert(pendingStreakItems[player], { id = id, count = count })
	end
end
function Garage.setStreakItemHandler(fn)
	streakItemHandler = fn
	for player, items in pendingStreakItems do
		if player.Parent then
			for _, item in items do
				task.spawn(fn, player, item.id, item.count)
			end
		end
	end
	table.clear(pendingStreakItems)
end

local function retry(fn)
	local err
	for i = 1, 3 do
		local success, value = pcall(fn)
		if success then return true, value end
		err = value
		if i < 3 then task.wait(i) end
	end
	return false, nil, err -- the last error, for callers that need to know why
end

local function today()
	return os.time() // DAY
end

-- Playtime this visit, in whole seconds. It is ACTIVE time: the 1-second loop in Garage.start adds
-- a second only while the activity check (set by JamPayService, which already decides who is really
-- playing for jam pay) says the player is playing, so an idle player earns no playtime crates and
-- no "Play for N minutes" progress. With no check registered every second counts.
local function elapsed(s)
	return math.max(0, math.floor(s.played or 0))
end

local activityCheck = nil -- function(player): boolean, or nil = all time counts

-- JamPayService registers its anti-AFK test here. (GarageService must not require road or traffic
-- services, because the host script loads it before the add-on boots, so the check comes to it.)
function Garage.setActivityCheck(fn)
	activityCheck = fn
end

-- Adds the time since the last call to this visit's playtime, if the player is playing.
local function countPlaytime(player, s)
	local now = os.clock()
	local dt = math.clamp(now - (s.tickAt or now), 0, 5) -- a stalled loop never pays a lump
	s.tickAt = now
	if dt <= 0 then return false end
	local active = true
	if activityCheck then
		local ok, result = pcall(activityCheck, player)
		active = not ok or result == true -- a broken check must not freeze everyone's playtime
	end
	if active then
		s.played += dt
	end
	-- Tell the book when playtime pauses or resumes, so its countdown stops or runs again.
	local idle = not active
	if idle ~= (s.idle == true) then
		s.idle = idle
		return true
	end
	return false
end

-- Lifetime counters: what was saved plus what this visit added.
local function totals(s)
	local out = table.clone(s.stats)
	for key, amount in s.visitStats do
		out[key] = (out[key] or 0) + amount
	end
	return out
end

-- The same plus total playtime: what challenge progress is measured on (Ledger.progress).
local function lifetime(s)
	local out = totals(s)
	out.seconds = s.base + elapsed(s)
	return out
end

-- Whether this session may earn, pay, open and buy. A save that didn't load can't remember any of
-- it. `sandbox` is Studio's in-memory record (no API access), which stands in for the store.
local function usable(s)
	return s.real or s.sandbox ~= nil
end

-- Unopened crates of a tier as this session sees them: what the last write stored, plus what the
-- visit has earned since that write.
local function crateCount(s, tierId)
	local total = s.crates[tierId] or 0
	for _, tier in s.marks do
		if tier == tierId then total += 1 end
	end
	return total
end

-- A uid for a new copy. Copies will move between players (trading), so it is random, not a counter.
local function newUid()
	return string.sub(string.gsub(HttpService:GenerateGUID(false), "-", ""), 1, 16)
end

-- The session's copies: what the last write stored plus the ones still waiting for a write.
local function eachCopy(s)
	local all = table.clone(s.items)
	for uid, item in s.mints do
		all[uid] = item
	end
	return all
end

-- Works `s.owned` out again from the copies, and tells the book they changed.
local function recount(s)
	local owned = {}
	for _, item in s.items do owned[item.c] = true end
	for _, item in s.mints do owned[item.c] = true end
	s.owned = owned
	s.itemsRev += 1
end

local function copiesOf(s, carId)
	local total = 0
	for _, item in eachCopy(s) do
		if item.c == carId then total += 1 end
	end
	return total
end

-- The best copy of a car the session holds (a Signature first, then the least wear), or nil.
local function bestCopy(s, carId)
	local best = nil
	for uid, item in eachCopy(s) do
		if item.c == carId then
			local copy = { uid = uid, car = item.c, wear = item.w, signature = item.s == true }
			if not best or Copies.better(copy, best) then best = copy end
		end
	end
	return best
end

local function sameCopies(a, b)
	for uid, item in a do
		local other = b[uid]
		if not other or other.c ~= item.c or other.w ~= item.w or other.s ~= item.s or other.p ~= item.p then return false end
	end
	for uid in b do
		if not a[uid] then return false end
	end
	return true
end

-- What scrapping a copy pays. Pure (it runs inside the save's transform).
local function scrapValue(item)
	local car = Catalog.byId[item.c]
	return if car then Copies.scrapValue(car.rarity, item.s == true) else 0
end

local function money(amount)
	return "$" .. tostring(amount):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
end

local function pay(player, amount, message)
	if amount > 0 then
		reward:Fire(player, amount, message)
	elseif message then
		notice:Fire(player, message)
	end
end

-- Today's deals: a few dealership cars at a discount. The same on every server, because the pick is
-- seeded by the UTC day. Every priced car is for sale every day; these are just cheaper today.
local dealDay, deals = -1, {}
local function dailyDeals()
	local day = today()
	if day ~= dealDay then
		dealDay, deals = day, {}
		-- A retired car is no longer sold, so it is no deal either. Asked for the start of the UTC
		-- day (a crate retires at 00:00 UTC), so every server picks from the same list all day.
		local priced = {}
		for _, car in Catalog.order do
			-- (⚡ Powers are never a deal: that also keeps the cars on sale the same as before they came.)
			if car.price and not car.power and not Seasons.carRetired(car.id, day * DAY) then table.insert(priced, car) end
		end
		for _, car in Ledger.challenges(priced, CC.Dealership.DailyDeals, day * 7919 + 17) do
			deals[car.id] = math.floor(car.price * (1 - CC.Dealership.Discount) / 50 + 0.5) * 50
		end
	end
	return deals
end

-- The challenges that are active today and this week: the same for everyone, picked by the date.
local challengeDay, dailyChallenges, weeklyChallenges = -1, {}, {}
local function activeChallenges()
	local day = today()
	if day ~= challengeDay then
		challengeDay = day
		-- The fixed ones (Challenges.*.Fixed) come first, every day / week, then the pool's picks.
		local function withFixed(period, picked)
			if type(period.Fixed) ~= "table" then return picked end
			local list = table.clone(period.Fixed)
			for _, challenge in picked do table.insert(list, challenge) end
			return list
		end
		dailyChallenges = withFixed(CC.Challenges.Daily, Ledger.challenges(CC.Challenges.Daily.Pool, CC.Challenges.Daily.Count, day))
		weeklyChallenges = withFixed(CC.Challenges.Weekly, Ledger.challenges(CC.Challenges.Weekly.Pool, CC.Challenges.Weekly.Count, Ledger.week(day)))
	end
	return dailyChallenges, weeklyChallenges
end

-- Game-pass cars are never written to the save: Roblox says pass benefits must come from a live
-- ownership check (a pass can be on a free trial, or refunded). s.pass[id] is "owned" for a bought
-- pass and "trial" during a free trial, rebuilt on every visit.
local function has(s, id)
	return s.owned[id] == true or s.pass[id] ~= nil
end

-- The cars that count for score and "own N cars": earned cars plus bought passes (not trials).
-- Sets skip passOnly cars (GarageLedger.completedSets).
local function counted(s)
	if next(s.pass) == nil then return s.owned end
	local owned = table.clone(s.owned)
	for id, kind in s.pass do
		if kind == "owned" then owned[id] = true end
	end
	return owned
end

-- The period's bonus (Config.Collection.Challenges.*.Bonus) with its text filled in, or nil.
local function bonusOf(period, list)
	local bonus = period and period.Bonus
	if type(bonus) ~= "table" or type(bonus.id) ~= "string" or #list == 0 then return nil end
	return { id = bonus.id, crate = bonus.crate, goal = #list,
		text = string.format(bonus.text or "Finish all %d challenges", #list) }
end

-- How many challenges of `list` this period has paid.
local function doneCount(s, list, prefix)
	local done = 0
	for _, challenge in list do
		if s.challengePaid[prefix .. challenge.id] then done += 1 end
	end
	return done
end

-- Pays every challenge of `list` whose goal is reached and that this period hasn't paid yet, then
-- the period's bonus crate once every one of them is paid (Landon 2026-12-07: one Commuter crate a
-- day, one Rush Hour crate a week). The bonus goes through the same flag + mark as a challenge
-- crate, so two servers can't both hand it over.
-- Returns whether one was paid, and the total playtime at which the next "minutes" challenge is due.
local function settle(player, s, list, title, prefix, now, base, period)
	local paid, due = false, nil
	for _, challenge in list do
		local key = prefix .. challenge.id
		if not s.challengePaid[key] then
			if Ledger.progress(challenge, now, base) >= challenge.goal then
				-- The flag and a crate reward go into the same write (snap.challengePaid, snap.marks),
				-- and the record adds the crate only if it didn't hold the flag yet, so two servers
				-- holding the player can't both hand it over. Cash is paid now, like the streak's:
				-- see the note in Garage.load.
				s.challengePaid[key] = true
				paid = true
				-- A challenge that names a retired crate gives its stand-in (CrateSeasons.grants).
				local tierId = Seasons.grants(challenge.crate, os.time())
				local tier = tierId and CR.Tiers[tierId]
				if tier then
					s.marks[key] = tierId
					pay(player, 0, string.format("✅ %s challenge: %s. +1 %s", title, challenge.text, tier.label))
				else
					local cash = challenge.cash or 0
					pay(player, cash, string.format("✅ %s challenge: %s. +%s", title, challenge.text, money(cash)))
				end
			elseif challenge.stat == "minutes" then
				due = math.min(due or math.huge, (base.seconds or 0) + challenge.goal * 60)
			end
		end
	end
	local bonus = bonusOf(period, list)
	local key = bonus and prefix .. bonus.id
	if bonus and not s.challengePaid[key] and doneCount(s, list, prefix) >= bonus.goal then
		local tierId = Seasons.grants(bonus.crate, os.time())
		local tier = tierId and CR.Tiers[tierId]
		if tier then
			s.challengePaid[key] = true
			s.marks[key] = tierId
			paid = true
			pay(player, 0, string.format("🎉 All %s challenges done! +1 %s. Open it in the GARAGE.", string.lower(title), tier.label))
		end
	end
	return paid, due
end

-- Re-checks what a session has earned: finished sets and challenges (collection on), or the six
-- playtime cars (collection off). Pays and announces it. Returns true when the client needs new state.
local function evaluate(player, s)
	local seconds = s.base + elapsed(s)
	local owned = counted(s)
	local fresh, nextGoal = {}, nil
	if not CC.Enabled then
		-- With the collection on there are no rule cars: they come from crates and the dealership.
		fresh = Ledger.unlock({
			seconds = seconds, owned = owned, stats = totals(s), spotted = s.spotted, streakBest = s.streak.best,
		}, Catalog.order)
		for _, id in fresh do s.owned[id] = true end
		for _, car in Catalog.order do
			if not owned[car.id] and car.minutes then
				nextGoal = math.min(nextGoal or math.huge, car.minutes * 60)
			end
		end
	end
	-- Sets only exist with the collection on: with it off the catalog is six cars, and a "set" of one
	-- would count as complete.
	local setsDone = if CC.Enabled then Ledger.completedSets(owned, Catalog.order) else {}
	-- The one-time cash is for sets finished with cars of the player's own (pulled, bought, traded
	-- up): a set that needs a car received in a trade counts for everything else, but doesn't pay,
	-- or one full set lent around a group would pay every one of them.
	local cashSets = setsDone
	if CC.Enabled and COPIES and TR.SetCashNeedsOwnCars and next(setsDone) ~= nil then
		local own = {}
		for _, item in eachCopy(s) do
			-- (A car bought on the market counts like a traded one.)
			if item.o ~= "trade" and item.o ~= "market" and not item.b then own[item.c] = true end
		end
		for id, kind in s.pass do
			if kind == "owned" then own[id] = true end
		end
		cashSets = Ledger.completedSets(own, Catalog.order)
	end
	local paid = false
	for setId in setsDone do
		local set = Catalog.setById[setId]
		if s.setsPaid[setId] then
			continue
		elseif cashSets[setId] then
			s.setsPaid[setId] = true
			paid = true
			-- No cash on a save that didn't load: it can't remember the payment, so it would pay every visit.
			pay(player, if usable(s) then CC.SetCashReward else 0, string.format("🏆 Set complete: %s! +%s and +%d%% driving cash",
				if set then set.label else setId, money(CC.SetCashReward), math.floor(CC.SetDriveBonus * 100 + 0.5)))
		elseif not s.setsTold[setId] then
			s.setsTold[setId] = true -- said once a visit
			pay(player, 0, string.format("🏆 Set complete: %s! +%d%% driving cash. The %s is paid once every car is one you didn't get in a trade.",
				if set then set.label else setId, math.floor(CC.SetDriveBonus * 100 + 0.5), money(CC.SetCashReward)))
		end
	end
	s.setCount = 0
	for _ in setsDone do s.setCount += 1 end
	if CC.Enabled and usable(s) then
		local day = today()
		if s.challenges.day < day then
			-- The save is still on an earlier day. The next write rolls it over and sets the new
			-- starting counters; until then nothing can be judged (the autosave picks this up).
			s.dirty = true
		elseif s.challenges.day == day then
			local now = lifetime(s)
			local daily, weekly = activeChallenges()
			local paidDaily, dueDaily = settle(player, s, daily, "Daily", "d" .. day .. ":", now, s.challenges.dayBase, CC.Challenges.Daily)
			local paidWeekly, dueWeekly = false, nil
			if s.challenges.week == Ledger.week(day) then
				paidWeekly, dueWeekly = settle(player, s, weekly, "Weekly", "w" .. s.challenges.week .. ":", now, s.challenges.weekBase, CC.Challenges.Weekly)
			end
			paid = paid or paidDaily or paidWeekly
			if dueDaily or dueWeekly then
				nextGoal = math.min(dueDaily or math.huge, dueWeekly or math.huge)
			end
		end
	end
	s.nextGoal, s.recheck = nextGoal, false
	if #fresh == 0 and not paid then return false end
	s.dirty = true
	for _, id in fresh do
		table.insert(s.fresh, id)
	end
	return true
end

-- True for a challenge flag ("d<day>:<id>" / "w<week>:<id>") of the given day or week.
local function currentFlag(key, day, week)
	local kind, period = string.match(key, "^([dw])(%d+):")
	return kind ~= nil and tonumber(period) == (if kind == "d" then day else week)
end

--[[ The one way anything is written: this visit's checkpoint plus, optionally, one `operation(record)`
	(open crates, record a purchase) in the same UpdateAsync. Returns (saved, record, operation result).

	UpdateAsync may call the transform several times, and `retry` calls UpdateAsync again after an
	error, so the transform is pure: `operation` must only change the record it is given, must not
	yield, and must give the same answer for the same record (random rolls are made by the caller).
	Its result counts only when `saved` is true.

	Writes are serialised per session, so a final save always includes what an autosave or an open
	in flight changed. ]]
local deliver -- defined below, with the crate reveal
local showOff -- the pull over the car for the players around (the crate reveal, below)

local function write(player, s, operation)
	if not usable(s) then return false, nil, nil end
	while s.saving do task.wait(0.1) end
	s.saving = true
	local day = today()
	local snap = {
		seconds = elapsed(s), mints = table.clone(s.mints), claimed = s.claimed, selected = s.selected,
		selectionTime = s.selectionTime, now = os.time(),
		stats = table.clone(s.visitStats), spotted = table.clone(s.spotted), setsPaid = table.clone(s.setsPaid),
		streakPaid = s.streak.paid,
		marks = table.clone(s.marks), challengePaid = table.clone(s.challengePaid),
		day = day,
		playtime = if CC.Enabled and CR.Playtime.Enabled ~= false then CR.Playtime else nil,
		rules = if CC.Enabled then false else nil,
		-- A trade this save leads and a dead server left half done is undone once it is this old.
		tradeStale = TR.StaleSeconds,
	}
	s.dirty = false
	local outcome = nil
	local function transform(old)
		local record = Ledger.checkpoint(old, s.visit, snap, Catalog.order)
		outcome = if operation then operation(record) else nil
		return record
	end
	local saved, record
	if s.sandbox then
		saved, record = pcall(transform, s.sandbox)
		if saved then s.sandbox = record end
	else
		saved, record = retry(function()
			return store:UpdateAsync(tostring(player.UserId), transform)
		end)
	end
	saved = saved and type(record) == "table"
	local refresh = false
	if saved then
		-- Rebase on what is now stored, keeping whatever was earned while the write was in flight.
		s.base = record.seconds - snap.seconds
		for key, total in record.stats do
			s.stats[key] = total - (snap.stats[key] or 0)
		end
		-- The record's copies are the truth. Mints this write carried are in it now (or were, and
		-- have left again); ones made while it was in flight wait for the next write.
		for uid in snap.mints do s.mints[uid] = nil end
		if not sameCopies(s.items, record.items) or next(snap.mints) ~= nil then
			local driven = if COPIES and s.selected then bestCopy(s, s.selected) else nil
			s.items = table.clone(record.items)
			recount(s)
			refresh = true
			-- The plate shows the best copy of the car being driven: redraw it when that changed.
			local now = if COPIES and s.selected then bestCopy(s, s.selected) else nil
			if (driven and driven.uid) ~= (now and now.uid) and not s.leftAt then
				task.defer(function()
					if sessions[player] == s and not s.leftAt then Garage.refreshPlate(player) end
				end)
			end
		end
		for id in record.spotted do s.spotted[id] = true end
		for id in record.setsPaid do s.setsPaid[id] = true end
		s.streak.paid = math.max(s.streak.paid, record.streak.paid)
		-- Playtime crates are granted inside the checkpoint, from the record's own total. The count
		-- for the day says how many this write (or another server's) added without being asked.
		local earned = if record.crateDay == s.crateDay then record.crateDayCount - s.crateDayCount else record.crateDayCount
		s.crates = table.clone(record.crates)
		-- The crates this write carried are in the record now (or it already had their mark).
		for key in snap.marks do s.marks[key] = nil end
		s.playCrates, s.crateDay, s.crateDayCount = record.playCrates, record.crateDay, record.crateDayCount
		local challenges = record.challenges
		refresh = refresh or earned > 0 or challenges.day ~= s.challenges.day or challenges.week ~= s.challenges.week
		s.challenges = {
			day = challenges.day, week = challenges.week,
			dayBase = table.clone(challenges.dayBase), weekBase = table.clone(challenges.weekBase),
		}
		-- Paid flags are a union; the ones from a day or week that has ended are no use any more.
		local flags = table.clone(challenges.paid)
		for key in s.challengePaid do
			if currentFlag(key, challenges.day, challenges.week) then flags[key] = true end
		end
		s.challengePaid = flags
		-- An open is shown and its duplicates paid from here, whichever write brings it back: the one
		-- that made it, or a later one after a write that landed but reported a failure.
		local visit = record.visits[s.visit]
		local last = type(visit) == "table" and visit.opened
		if type(last) == "table" and type(last.seq) == "number" and last.seq > s.openSeq and not s.leftAt then
			deliver(player, s, last)
			refresh = true
		end
		-- A trade-up contract is shown the same way: once, by the write that brings it back.
		local traded = type(visit) == "table" and visit.traded
		if type(traded) == "table" and traded.ok == true and type(traded.seq) == "number" and traded.seq > s.tradeSeq and not s.leftAt then
			s.tradeSeq = traded.seq
			s.traded = { seq = traded.seq, id = traded.id, w = traded.w, s = traded.s == true, duplicate = traded.duplicate == true }
			local car = Catalog.byId[traded.id]
			if car then
				if Catalog.rarities[car.rarity].rank >= CC.AnnounceRank then
					notice:Fire(nil, string.format("🔁 %s traded up to the %s %s (%s)!", player.DisplayName,
						string.upper(car.rarity), car.label, Copies.label(traded.w, traded.s == true)))
				end
				task.defer(function()
					local shown, err = pcall(showOff, player, car)
					if not shown then warn("[RoadRage] Trade-up reveal failed: " .. tostring(err)) end
				end)
			end
			refresh = true
		end
		-- Scrap cash, market sales and market refunds. The save holds what it owes (`owed`) until a session has paid it and said so
		-- (`claimed`, in the next checkpoint), so leaving mid-write loses nothing: the next write or
		-- the next visit pays it. Writes are serialised, so nothing was claimed while this one flew.
		-- Paying before the claim is stored favours the player, like the streak's cash (Garage.load).
		local scrapped = type(visit) == "table" and visit.scrapped
		local fresh = type(scrapped) == "table" and type(scrapped.seq) == "number" and scrapped.seq > s.scrapSeq
		if fresh then s.scrapSeq = scrapped.seq end
		local owed = if type(record.owed) == "number" then math.max(0, math.floor(record.owed)) else 0
		if owed > 0 and not s.leftAt then
			s.claimed += owed
			s.dirty = true
			local car = fresh and type(scrapped.cars) == "table" and Catalog.byId[scrapped.cars[1]]
			pay(player, owed, if car then string.format("♻ Scrapped %s: +%s", car.label, money(owed))
				else string.format("💵 From your garage (sales, refunds, scrap): +%s", money(owed)))
			refresh = true
		end
		-- Trading: the day's count, the history, and any half-done trade the record still holds.
		-- (Behind a pcall: an error here would leave `s.saving` set and stop every later save.)
		local synced, more = pcall(Trades.sync, player, s, record)
		if not synced then
			warn("[RoadRage] Trade sync failed: " .. tostring(more))
		elseif more then
			refresh = true
		end
		-- The market: the player's listings and log, and any purchase the record still has to finish.
		local listed, moreMarket = pcall(Market.sync, player, s, record)
		if not listed then
			warn("[RoadRage] Market sync failed: " .. tostring(moreMarket))
		elseif moreMarket then
			refresh = true
		end
		if earned > 0 and CC.Enabled and not s.leftAt then
			local tier = CR.Tiers[CR.Playtime.Tier]
			local label = if tier then tier.label else "Crate"
			notice:Fire(player, if earned == 1
				then string.format("📦 %s earned! Open it in the GARAGE.", label)
				else string.format("📦 %d %ss earned! Open them in the GARAGE.", earned, label))
		end
	else
		s.dirty = true
		warn("[RoadRage] Garage checkpoint failed for " .. player.UserId)
	end
	s.saving = false
	if not s.leftAt then
		local earnedMore = evaluate(player, s)
		if earnedMore or refresh then changed:Fire(player) end
	end
	if saved then
		return true, record, outcome
	end
	return false, nil, nil
end

local function save(player, s)
	write(player, s, nil)
end

local function grant(player, s, id, how)
	if sessions[player] == s and s.ready and not s.leftAt and not s.owned[id] then
		-- A dealership car: one new copy, handed to the save as a mint (Ledger.mint adds it once).
		-- Nothing about it is random: a fixed wear, never a Signature. A power bought with 🔩 Bolts
		-- (how = "bolts") is marked so and starts on hold (Config.Powers.BoltsBought): that keeps
		-- turning Bolts into cash on the market slow.
		local now = os.time()
		local mint = { c = id, w = Copies.round(CP.DealerWear), o = "dealer", p = true, t = now }
		if how == "bolts" then
			local rules = (Config.Powers and Config.Powers.BoltsBought) or {}
			mint.o = "bolts"
			mint.h = now + math.max(0, rules.HoldDays or 7) * 86400
		end
		s.mints[newUid()] = mint
		recount(s)
		s.dirty = true
		table.insert(s.fresh, id)
		evaluate(player, s) -- a bought car can finish a set
		changed:Fire(player)
		-- The cash is already spent, so don't leave the car to the next autosave.
		if usable(s) then
			s.lastSave = os.clock()
			task.spawn(save, player, s)
		end
	end
end

-- Asks Roblox whether the player has this car's pass. GetPassOwnershipAsync tells a purchase (Owned)
-- from a free trial (Active only); UserOwnsGamePassAsync and the purchase signal are true for both.
-- Returns (the check worked, the player has access).
-- quiet: the check made on joining, which must not replay the "new car" reveal every visit.
local function restorePass(player, s, car, quiet)
	local checked, ownership = retry(function()
		return Marketplace:GetPassOwnershipAsync(player, car.passId)
	end)
	local kind = nil
	if checked and type(ownership) == "table" then
		kind = if ownership.Owned == true then "owned" elseif ownership.Active == true then "trial" else nil
	end
	-- A check that worked and found nothing also lands here, so a trial that ran out is taken back.
	if checked and sessions[player] == s and s.ready and not s.leftAt and s.pass[car.id] ~= kind then
		if kind and not quiet and not has(s, car.id) then table.insert(s.fresh, car.id) end
		s.pass[car.id] = kind
		evaluate(player, s) -- a bought pass can finish a set
		changed:Fire(player)
	end
	return checked, kind ~= nil
end

-- Paid random items (the Robux crate tiers) are not allowed for every player: Roblox's PolicyService
-- says who. Unknown counts as "not allowed", except in Studio, where a failed call must not block
-- testing. A failed check is asked again the next time the player wants a paid tier.
local function checkPolicy(player, s)
	if s.policyKnown then return s.paidOk end
	if s.policyChecking then
		while s.policyChecking do task.wait(0.1) end
		return s.paidOk
	end
	s.policyChecking = true
	local checked, info = retry(function()
		return PolicyService:GetPolicyInfoForPlayerAsync(player)
	end)
	s.policyChecking = nil
	if checked and type(info) == "table" then
		s.policyKnown = true
		s.paidOk = info.ArePaidRandomItemsRestricted == false -- anything but a clear "not restricted" is a no
		-- Trading paid items (every car: crates and the dealership cost cash) has its own flag, and
		-- only a clear yes counts.
		s.tradeOk = info.IsPaidItemTradingAllowed == true
	else
		s.policyKnown = studio
		s.paidOk = studio
		s.tradeOk = studio
	end
	-- Whether this player can trade is now known: their TRADE tab and the others' lists say so.
	if s.policyKnown then
		task.defer(function() pcall(Trades.roster) end)
	end
	return s.paidOk
end

-- Studio only (Config.Collection.Copies.StudioFullGarage, Landon 2026-12-10: "a full inventory"):
-- the in-memory record Studio uses when the save can't load gets two or three copies of every car
-- that can be owned, spread over every condition, some Signature and a few on trade hold, so the
-- INVENTORY tab, its sorts and its filters can be tried. It only ever touches `s.sandbox`, which is
-- never written to any DataStore, never runs outside Studio, and Garage.load calls it only when
-- Studio's API access is off (see there).
local function fillStudioGarage(record)
	if not (studio and COPIES and CP.StudioFullGarage) then return end
	if type(record) ~= "table" or type(record.items) ~= "table" then return end
	if type(record.owned) ~= "table" then record.owned = {} end
	-- Every set is complete now: mark them paid, or the visit would open with twelve "Set complete"
	-- toasts and their cash.
	if type(record.setsPaid) ~= "table" then record.setsPaid = {} end
	for _, set in Catalog.sets do
		record.setsPaid[set.id] = true
	end
	local test = Random.new()
	local room = CP.MaxCopies - Ledger.copyCount(record)
	local now = os.time()
	for index, car in Catalog.order do
		if not car.passOnly then -- game-pass cars are never saved: their pass unlocks them
			for k = 1, if index % 3 == 0 then 3 else 2 do
				if room <= 0 then return end
				record.items[newUid()] = {
					c = car.id,
					w = Copies.rollWear(test:NextNumber(), test:NextNumber()),
					s = if Copies.rollSignature(test:NextNumber()) then true else nil,
					h = if k == 1 and index % 7 == 0 then now + 2 * DAY + 5 * 3600 else nil,
					o = "studio",
				}
				record.owned[car.id] = true
				room -= 1
			end
		end
	end
end

-- Config.Collection.OwnerGrant: whether this player is the game's owner. Worked out on the server
-- from the place's creator (or the creating group's owner) and the config list, never from anything
-- a client sends. The group lookup is asked once per server.
local OG = CC.OwnerGrant
local groupOwner -- nil = not asked yet, false = unknown or not a group game
local function isOwner(player)
	if not (OG and OG.Enabled) then return false end
	for _, id in OG.UserIds or {} do
		if id == player.UserId then return true end
	end
	if not OG.Creator or game.CreatorId <= 0 then return false end
	if game.CreatorType == Enum.CreatorType.User then
		return player.UserId == game.CreatorId
	end
	if game.CreatorType == Enum.CreatorType.Group then
		if groupOwner == nil then
			local ok, info = retry(function() return GroupService:GetGroupInfoAsync(game.CreatorId) end)
			local owner = ok and type(info) == "table" and type(info.Owner) == "table" and info.Owner.Id
			groupOwner = if type(owner) == "number" then owner else false
		end
		return groupOwner ~= false and player.UserId == groupOwner
	end
	return false
end

-- The owner's full garage: one bound copy (`b`, see GarageLedger's copyOf) of every car they own no
-- copy of, handed to the save as mints like a dealership car, so Ledger.mint adds each one once.
-- Every set is marked paid first, so no set cash comes of it. A later visit only fills gaps (a car
-- added to the catalog since), and bound copies can't leave, so it never grows past one per car.
local function grantOwnerGarage(player, s)
	if not (COPIES and usable(s) and isOwner(player)) then return end
	if sessions[player] ~= s or s.leftAt then return end
	local room = CP.MaxCopies
	for _ in eachCopy(s) do room -= 1 end
	local now, given, skipped = os.time(), 0, 0
	for _, set in Catalog.sets do
		s.setsPaid[set.id] = true
	end
	for _, car in Catalog.order do
		if not car.passOnly and not s.owned[car.id] then -- game-pass cars: their pass unlocks them
			if room <= 0 then
				skipped += 1
			else
				s.mints[newUid()] = { c = car.id, w = Copies.round(OG.Wear or 0), o = "owner", b = true, t = now }
				s.owned[car.id] = true
				room -= 1
				given += 1
			end
		end
	end
	if skipped > 0 then
		warn(string.format("[RoadRage] Owner garage: %d cars not given, the garage is full (%d copies). Scrap some and rejoin.", skipped, CP.MaxCopies))
	end
	if given > 0 then
		recount(s)
		s.dirty = true
		s.lastSave = os.clock()
		task.spawn(save, player, s)
		pay(player, 0, string.format("🔑 Owner garage: %d cars added. They stay in your garage (no trading, selling or scrapping).", given))
	end
end

-- walletOk = false: the host's wallet didn't load, so cash paid this visit would be thrown away.
-- The garage then loads read-only: nothing is counted, paid or saved, and the player keeps their cars.
function Garage.load(player, joinedAt, walletOk)
	local s = {
		joined = joinedAt, played = 0, tickAt = os.clock(), visit = HttpService:GenerateGUID(false), owned = {}, base = 0, pass = {},
		stats = {}, visitStats = {}, spotted = {}, setsPaid = {}, streak = { day = 0, count = 0, best = 0, paid = 0 },
		fresh = {}, near = {}, sighted = {}, setCount = 0, setsTold = {}, tradeOk = false,
		-- Copies: `items` is what the last write stored, `mints` are new ones waiting for a write.
		-- itemsRev counts changes, so the book is only sent the list when it has changed.
		items = {}, mints = {}, itemsRev = 0, scrapSeq = 0,
		claimed = 0, -- scrap cash this visit has paid out of the save's `owed`
		tradeSeq = 0, -- numbers this visit's trade-up contracts, like openSeq
		leaving = {}, -- car ids whose last copy a write in flight is taking: Garage.equip refuses them
		-- Crates: `crates` is what the last write stored; `marks` are reward crates (a challenge flag
		-- or "streak" -> tier) earned since, which the next write hands to the record.
		crates = {}, marks = {}, playCrates = 0, crateDay = 0, crateDayCount = 0,
		challenges = { day = 0, week = 0, dayBase = {}, weekBase = {} }, challengePaid = {},
		paidOk = false, openSeq = 0,
	}
	sessions[player] = s
	local success, data, day = false, nil, today()
	local loadErr
	-- A trade this save leads that a dead server left half done is undone as the save loads.
	local tradeSweep = { now = os.time(), stale = TR.StaleSeconds }
	if store then
		if CC.Enabled and walletOk ~= false then
			-- The load is also the daily check-in (and starts the challenge day), done inside one
			-- UpdateAsync so two servers can't both count the same day.
			success, data, loadErr = retry(function()
				return store:UpdateAsync(tostring(player.UserId), function(old)
					return (Ledger.daily(old, day, CC.Streak.GraceDays, tradeSweep))
				end)
			end)
		else
			success, data, loadErr = retry(function() return store:GetAsync(tostring(player.UserId)) end)
		end
	end
	if sessions[player] ~= s or player.Parent ~= Players then
		if sessions[player] == s then sessions[player] = nil end
		return nil
	end
	if not success and studio and walletOk ~= false then
		-- Studio without DataStore access (an unpublished place, or API access switched off): keep
		-- the record in memory so crates, challenges and purchases can be play-tested. `write`
		-- applies the same transforms to it; nothing is saved, and the book says "session-only".
		s.sandbox = if CC.Enabled then (Ledger.daily(nil, day, CC.Streak.GraceDays)) else Ledger.read(nil)
		-- The test garage only when Studio's API access is off: then no DataStore can be written in
		-- this session, the wallet included, so nothing made from those copies (scrap cash, a
		-- trade, a trade-up) can reach a real save. A plain load failure gets the empty record.
		if string.find(tostring(loadErr), "StudioAccessToApisNotAllowed", 1, true) then
			fillStudioGarage(s.sandbox)
		end
		data = s.sandbox
	end
	local record = Ledger.read(data)
	s.base, s.owned, s.selected = record.seconds, record.owned, record.selected
	s.items, s.itemsRev = record.items, 1
	-- Scrap cash an earlier visit left unpaid: the first write pays it, so ask for one soon.
	if record.owed > 0 then s.dirty = true end
	s.stats, s.spotted, s.setsPaid, s.streak = record.stats, record.spotted, record.setsPaid, record.streak
	s.crates = record.crates
	s.playCrates, s.crateDay, s.crateDayCount = record.playCrates, record.crateDay, record.crateDayCount
	s.challenges = {
		day = record.challenges.day, week = record.challenges.week,
		dayBase = record.challenges.dayBase, weekBase = record.challenges.weekBase,
	}
	s.challengePaid = record.challenges.paid
	s.ready, s.real = true, success and walletOk ~= false
	-- Trading: the day's count and history, and a trade a dead server left half done is settled now.
	Trades.attach(player, s, record)
	-- The market: their listings, and a purchase a dead server left half done is settled now.
	local attached, attachErr = pcall(Market.attach, player, s, record)
	if not attached then warn("[RoadRage] Market attach failed: " .. tostring(attachErr)) end
	if CC.Enabled then
		s.policyRetryAt = os.clock() + 30
		task.spawn(function()
			checkPolicy(player, s)
			if sessions[player] == s and not s.leftAt then changed:Fire(player) end
		end)
	end
	-- Today's streak cash is paid when today is counted and not yet marked paid. The mark is stored
	-- separately (and saved straight away), so leaving while the check-in was being written, or a
	-- write that succeeded but reported an error, doesn't lose the day's cash.
	-- Paying before the mark is stored favours the player: a rejoin on another server inside that
	-- save's fraction of a second could be paid twice, where claiming first would lose the cash of
	-- anyone who left during the claim. The streak's crate has no such gap: the write that stores the
	-- mark adds it, and only if the record didn't have the mark yet.
	if usable(s) and CC.Enabled and s.streak.count > 0 and s.streak.day >= day and s.streak.paid < s.streak.day then
		s.streak.paid = s.streak.day
		s.dirty = true
		local cycleDay = (s.streak.count - 1) % #CC.Streak.Cash + 1
		local cash = CC.Streak.Cash[cycleDay]
		local message = string.format("🔥 Day %d streak! +%s", s.streak.count, money(cash))
		local tierId = Seasons.grants(CC.Streak.Crates[cycleDay], os.time())
		local tier = tierId and CR.Tiers[tierId]
		if tier then
			s.marks.streak = tierId
			message ..= " and a " .. tier.label
		end
		-- A free shop item rides on the same once-a-day mark as the cash.
		local item = CC.Streak.Items and CC.Streak.Items[cycleDay]
		if item and type(item.id) == "string" and type(item.count) == "number" and item.count > 0 then
			message ..= string.format(" and %s%s", if item.count > 1 then item.count .. "x " else "a free ", item.label or item.id)
			giveStreakItem(player, item.id, math.floor(item.count))
		end
		pay(player, cash, message)
		s.lastSave = os.clock()
		task.spawn(save, player, s)
	end
	grantOwnerGarage(player, s)
	evaluate(player, s)
	Trades.roster() -- the others' lists of players to trade with gain this one
	-- The first join of a new server can beat the car models: give them a moment, so the car the
	-- host spawns next gets its real body.
	CarModelLoader.wait(CC.Models.WaitSeconds)
	if sessions[player] ~= s or player.Parent ~= Players then return nil end
	-- Passes are checked live on every visit. The equipped car's pass is checked before returning,
	-- so the host can spawn the player straight back into it.
	for _, car in Catalog.order do
		if car.passId and car.passId > 0 and not s.owned[car.id] then
			if car.id == s.selected then
				restorePass(player, s, car, true)
				if sessions[player] ~= s or player.Parent ~= Players then return nil end
			else
				task.spawn(restorePass, player, s, car, true)
			end
		end
	end
	return s.selected
end

function Garage.owns(player, id)
	local s = sessions[player]
	return s ~= nil and s.ready and has(s, id)
end

function Garage.equip(player, id)
	local s = sessions[player]
	if not s or not s.ready or s.leftAt then return false end
	if Catalog.byId[id] and not has(s, id) then return false end
	-- ⚡ A power (the Laser Blaster) is owned like a car but never driven.
	if Catalog.byId[id] and Catalog.byId[id].power then return false end
	-- A scrap of this car is being written: it was allowed because the car wasn't being driven.
	if s.leaving[id] then return false end
	-- Every copy of it is in the player's trade offer: it would leave while being driven.
	if Trades.offersAll(player, s, id) then return false end
	s.selected = id
	s.selectionTime = DateTime.now().UnixTimestampMillis
	s.dirty = true
	return true
end

-- The dealership's cash price of a car the player could buy right now (today's deal price when it
-- is on sale), or nil (owned, or a car without a price: a pass exclusive). Every priced car is for
-- sale every day. The host takes the cash, then calls Garage.purchased.
function Garage.priceFor(player, id)
	local s, car = sessions[player], Catalog.byId[id]
	if not s or not s.ready or s.leftAt or not car or s.owned[id] or s.pass[id] == "owned" or not car.price then return nil end
	-- A limited car whose crate has retired is no longer sold: a trade or a trade-up is the way now.
	if Seasons.carRetired(id, os.time()) then return nil end
	-- A garage that didn't load can't keep the car, so it doesn't sell one (Studio may, for testing).
	if not usable(s) and not studio then return nil end
	-- A full garage takes no more copies (crates refuse too).
	if COPIES and Ledger.copyCount({ items = eachCopy(s) }) >= CP.MaxCopies then return nil end
	return dailyDeals()[id] or car.price
end

-- how: nil for the dealership (cash), "bolts" for a power the POWERS shop sold for Bolts.
function Garage.purchased(player, id, how)
	local s = sessions[player]
	if s and Catalog.byId[id] then grant(player, s, id, if how == "bolts" then "bolts" else nil) end
end

-- Counts something the player did (see STAT_KEYS). Called by the add-on services, server side only.
function Garage.addStat(player, key, amount)
	local s = sessions[player]
	-- Nothing is counted on a save that didn't load: it couldn't be kept, and it must not pay.
	if not s or not s.ready or s.leftAt or not usable(s) or not STAT_KEYS[key] then return end
	s.visitStats[key] = (s.visitStats[key] or 0) + (amount or 1)
	s.dirty, s.recheck = true, true
end

-- Driving cash: the host's $12-per-5-seconds pay, scaled by Config.Economy.DrivePayScale (so the
-- balance lives in Config, not in the host script), with the set bonus applied.
function Garage.drivePay(player, amount)
	if typeof(amount) ~= "number" or amount ~= amount then return 0 end
	local scale = Config.Economy.DrivePayScale or 1
	local s = sessions[player]
	local bonus = if s and s.ready and CC.Enabled then math.min(CC.MaxDriveBonus, s.setCount * CC.SetDriveBonus) else 0
	return math.max(0, math.floor(amount * scale * (1 + bonus) + 0.5))
end

-- One list of challenges for the book: { { id, text, goal, progress, done, cash, crate } }.
-- live = false while the save is still on an earlier day or week (the next write starts the new one).
-- `crate` is the tier it gives today (the stand-in of a retired one).
local function challengeRows(s, list, prefix, now, base, live, period)
	local rows, clock = {}, os.time()
	for _, challenge in list do
		local done = s.challengePaid[prefix .. challenge.id] == true
		table.insert(rows, {
			id = challenge.id, text = challenge.text, goal = challenge.goal,
			progress = if done then challenge.goal elseif live then Ledger.progress(challenge, now, base) else 0,
			done = done, cash = challenge.cash, crate = Seasons.grants(challenge.crate, clock),
		})
	end
	-- The bonus crate for finishing them all is the last row, counted in challenges done.
	local bonus = bonusOf(period, list)
	if bonus then
		local done = s.challengePaid[prefix .. bonus.id] == true
		table.insert(rows, {
			id = bonus.id, text = bonus.text, goal = bonus.goal,
			progress = if done then bonus.goal elseif live then doneCount(s, list, prefix) else 0,
			done = done, crate = Seasons.grants(bonus.crate, clock),
		})
	end
	return rows
end

-- What the book shows, sent to the client by the host with every state message.
function Garage.snapshot(player)
	local s = sessions[player]
	if not s or not s.ready then return nil end
	-- `owned` is what counts (earned cars and bought passes); `trial` lists pass cars on a free trial,
	-- which can be driven but aren't part of the collection.
	-- temporary: nothing is being saved (a failed load, or Studio's in-memory record).
	-- idle: playtime is paused (the book stops its crate countdown instead of running it to 0:00).
	local snapshot = { seconds = s.base + elapsed(s), owned = counted(s), temporary = not s.real, idle = s.idle == true }
	-- A crate treats only saved cars as duplicates; a bought game-pass car is owned but not saved. The
	-- odds sheet reads this list, so each player's odds match what the roll will do.
	if next(s.pass) ~= nil then
		snapshot.earned = s.owned
	end
	for id, kind in s.pass do
		if kind == "trial" and not s.owned[id] then
			snapshot.trial = snapshot.trial or {}
			snapshot.trial[id] = true
		end
	end
	if CC.Enabled then
		local day, clock = today(), os.time()
		local week = Ledger.week(day)
		snapshot.stats = totals(s)
		snapshot.spotted = s.spotted
		snapshot.streak = s.streak.count
		snapshot.fresh = s.fresh -- cars bought or unlocked by a pass this visit, for the "new car" reveal
		snapshot.bonus = math.min(CC.MaxDriveBonus, s.setCount * CC.SetDriveBonus)
		snapshot.deals = dailyDeals()
		snapshot.dayEnds = (day + 1) * DAY - clock -- seconds until 00:00 UTC: new deals and daily challenges
		snapshot.weekEnds = ((week + 1) * 7 - 3) * DAY - clock -- seconds until Monday 00:00 UTC
		snapshot.crates = {}
		for _, tierId in CR.Order do
			snapshot.crates[tierId] = crateCount(s, tierId)
		end
		-- nil while Roblox hasn't answered yet: the book then says it is still checking.
		snapshot.paidCrates = if s.policyKnown then s.paidOk == true else nil
		local daily, weekly = activeChallenges()
		local dailyBonus = bonusOf(CC.Challenges.Daily, daily)
		if CR.Playtime.Enabled ~= false and (s.playCrates == 0 or not dailyBonus) then
			-- The playtime rule (off since 2026-12-07): `seconds` is the total playtime at the next one.
			snapshot.nextCrate = {
				seconds = CR.Playtime.First + s.playCrates * CR.Playtime.Every,
				today = if s.crateDay == day then s.crateDayCount else 0,
				cap = CR.Playtime.DailyCap,
			}
		elseif dailyBonus then
			-- Today's free crate is the bonus for finishing every daily challenge: the CRATES tab
			-- shows how far along that is (`text`; `cap` / `today` say whether it's done).
			local prefix = "d" .. day .. ":"
			local done = s.challenges.day == day and s.challengePaid[prefix .. dailyBonus.id] == true
			local tier = CR.Tiers[Seasons.grants(dailyBonus.crate, clock) or ""]
			snapshot.nextCrate = {
				today = if done then 1 else 0, cap = 1,
				text = if done then nil else string.format("📦 Free %s today: finish all %d daily challenges (%d of %d done)",
					if tier then tier.label else "crate", dailyBonus.goal,
					if s.challenges.day == day then doneCount(s, daily, prefix) else 0, dailyBonus.goal),
			}
		end
		local now = lifetime(s)
		snapshot.challenges = {
			daily = challengeRows(s, daily, "d" .. day .. ":", now, s.challenges.dayBase, s.challenges.day == day, CC.Challenges.Daily),
			weekly = challengeRows(s, weekly, "w" .. week .. ":", now, s.challenges.weekBase, s.challenges.week == week, CC.Challenges.Weekly),
		}
		snapshot.opened = s.opened -- the latest crate open of this visit: { seq, tier, results }
		snapshot.traded = s.traded -- the latest trade-up contract of this visit: { seq, id, w, s, duplicate }
		if COPIES then
			-- Every copy as { uid, car id, wear, Signature, paid for, on hold until }. The host resends state on every bump
			-- and cash tick, so the list only goes out when it has changed since it was last sent;
			-- `copiesRev` always goes, and a book that is behind asks again ("copies").
			snapshot.copiesRev = s.itemsRev
			snapshot.copiesMax = CP.MaxCopies
			if s.itemsSent ~= s.itemsRev then
				s.itemsSent = s.itemsRev
				local rows = {}
				for uid, item in eachCopy(s) do
					table.insert(rows, { uid, item.c, item.w, item.s == true, item.p == true, item.h })
				end
				snapshot.copies = rows
			end
			local sent, err = pcall(Trades.snapshot, player, s, snapshot)
			if not sent then warn("[RoadRage] Trade state failed: " .. tostring(err)) end
			local marketSent, marketErr = pcall(Market.snapshot, player, s, snapshot)
			if not marketSent then warn("[RoadRage] Market state failed: " .. tostring(marketErr)) end
		end
	end
	return snapshot
end

-- Another service that dresses a freshly built car after the plate (CustomizeService: paint, rims,
-- underglow, tuning). Set at its start; the host only ever calls Garage.decorate.
local decorator = nil
function Garage.setDecorator(fn)
	decorator = fn
end

-- The plate over a car: its name in its rarity colour and the driver's collection score. Cars are
-- seen window to window in the jam, so this is where a collection gets shown off.
local function addPlate(player, model, root)
	if not CC.Enabled then return end
	local s = sessions[player]
	local car = Catalog.byId[model:GetAttribute("CarId")]
	if not s or not s.ready then return end
	local plate = Instance.new("BillboardGui")
	plate.Name = "CollectionPlate"
	-- Same anchor as the host's name tag, with the text a fixed 26 px above it: a gap in studs would
	-- shrink with distance while the text doesn't, and the two lines would run into each other.
	plate.Size = UDim2.fromOffset(190, 70)
	plate.StudsOffset = Vector3.new(0, CarBody.tagHeight(car), 0)
	plate.MaxDistance = CC.PlateDistance
	plate.AlwaysOnTop = false
	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 0, 18)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBold
	label.TextSize = 12
	label.TextStrokeTransparency = 0.4
	local points = Catalog.score(counted(s))
	if car then
		label.Text = string.format("%s  ·  ★ %d", string.upper(car.label), points)
		label.TextColor3 = Catalog.rarities[car.rarity].color
		model:SetAttribute("Rarity", car.rarity)
		-- The copy being driven is the player's best one of this car: its condition goes on a second
		-- line, and a Signature is marked in front of the name. (A game-pass car has no copy.)
		local copy = if COPIES then bestCopy(s, car.id) else nil
		if copy then
			if copy.signature then label.Text = CP.SignatureMark .. " " .. label.Text end
			local band = Copies.condition(copy.wear)
			local condition = Instance.new("TextLabel")
			condition.Name = "Condition"
			condition.Size = UDim2.new(1, 0, 0, 13)
			-- Above the name. The plate is centred on its anchor, so it grows 13 px at both ends and
			-- the name moves down 13: the name stays exactly where it was on screen.
			plate.Size = UDim2.fromOffset(190, 96)
			label.Position = UDim2.fromOffset(0, 13)
			condition.BackgroundTransparency = 1
			condition.Font = Enum.Font.GothamBold
			condition.TextSize = 10
			condition.TextStrokeTransparency = 0.4
			condition.TextColor3 = if copy.signature then CP.SignatureColor else band.color
			condition.Text = string.upper(if copy.signature then CP.SignatureLabel .. "  ·  " .. band.label else band.label)
			condition.Parent = plate
			model:SetAttribute("Wear", copy.wear)
			model:SetAttribute("Signature", copy.signature)
		end
	else
		label.Text = string.format("★ %d", points)
		label.TextColor3 = Color3.fromRGB(204, 220, 255)
	end
	-- VIP pass (PassService sets the attribute): a gold plate and a VIP tag.
	if player:GetAttribute("RoadRageVIP") == true then
		label.Text = "👑 VIP  ·  " .. label.Text
		label.TextColor3 = Config.Passes.VIP.PlateColor
	end
	label.Parent = plate
	plate.Parent = root
end

-- Rebuilds the plate (and looks) on the player's car now: a VIP pass bought or confirmed after the
-- car spawned shows at once instead of at the next respawn.
function Garage.refreshPlate(player)
	local cars = workspace:FindFirstChild("RageCars")
	if not cars then return end
	for _, model in cars:GetChildren() do
		if model:IsA("Model") and model:GetAttribute("DriverId") == player.UserId and model.PrimaryPart then
			local old = model.PrimaryPart:FindFirstChild("CollectionPlate")
			if old then old:Destroy() end
			Garage.decorate(player, model, model.PrimaryPart)
		end
	end
end

function Garage.decorate(player, model, root)
	addPlate(player, model, root)
	if decorator then
		local ok, err = pcall(decorator, player, model, root)
		if not ok then warn("[RoadRage] Car decorator failed: " .. tostring(err)) end
	end
end

-- Called by the host's rate-limited garage action. The client supplies only the catalog ID.
function Garage.checkPass(player, id)
	local s, car = sessions[player], Catalog.byId[id]
	if not s or not s.ready or s.leftAt or not car or not car.passId or car.passId <= 0 then return end
	if s.checking or (s.checkAfter or 0) > os.clock() then return end
	s.checking, s.checkAfter = true, os.clock() + 2
	local checked = restorePass(player, s, car)
	s.checking = nil
	if sessions[player] ~= s or s.leftAt then return end
	if not checked then return "Roblox could not verify this pass. Try again." end
	-- Someone on a free trial can still buy the pass.
	if not s.owned[id] and s.pass[id] ~= "owned" then
		local prompted = pcall(function() Marketplace:PromptGamePassPurchase(player, car.passId) end)
		if not prompted then return "Roblox could not open this pass. Try again." end
	end
end

-- Shows a crate pull over the opener's car for the cars around them: "📦 SUN KING" in its rarity
-- colour with the rarity underneath, above the collection plate. Seen window to window in the jam.
local function reveal(player, car, mark)
	local folder = workspace:FindFirstChild("RageCars")
	if not folder then return end
	for _, model in folder:GetChildren() do
		local root = model:IsA("Model") and model.PrimaryPart
		if root and model:GetAttribute("DriverId") == player.UserId then
			local old = root:FindFirstChild("CrateReveal")
			if old then old:Destroy() end
			local color = Catalog.rarities[car.rarity].color
			local gui = Instance.new("BillboardGui")
			gui.Name = "CrateReveal"
			-- Anchored where the name tag and the plate are, and tall enough that its two lines (the
			-- top 46 px) sit above the plate's text whatever the distance: see Garage.decorate.
			gui.Size = UDim2.fromOffset(280, 196) -- (196: clear of the plate's condition line too)
			gui.StudsOffset = Vector3.new(0, CarBody.tagHeight(Catalog.byId[model:GetAttribute("CarId")]), 0)
			gui.MaxDistance = CR.RevealDistance
			gui.AlwaysOnTop = true -- five seconds of showing off, even with a truck in the way
			gui.LightInfluence = 0
			local name = Instance.new("TextLabel")
			name.Size = UDim2.new(1, 0, 0, 28)
			name.BackgroundTransparency = 1
			name.Font = Enum.Font.GothamBlack
			name.TextSize = 22
			name.TextStrokeTransparency = 0.2
			name.TextColor3 = color
			name.Text = (mark or "📦") .. " " .. string.upper(car.label)
			name.Parent = gui
			local rarity = Instance.new("TextLabel")
			rarity.Size = UDim2.new(1, 0, 0, 18)
			rarity.Position = UDim2.fromOffset(0, 28)
			rarity.BackgroundTransparency = 1
			rarity.Font = Enum.Font.GothamBold
			rarity.TextSize = 13
			rarity.TextStrokeTransparency = 0.3
			rarity.TextColor3 = color
			rarity.Text = string.upper(car.rarity)
			rarity.Parent = gui
			gui.Parent = root
			Debris:AddItem(gui, CR.RevealSeconds)
		end
	end
end

function showOff(player, car)
	reveal(player, car, "🔁")
end

-- Hands a finished open to the player: the result for the book, one payment for the duplicates, the
-- server announcement and the reveal over the car. Called once per open, by `write`.
function deliver(player, s, opened)
	s.openSeq = opened.seq
	s.opened = { seq = opened.seq, tier = opened.tier, results = opened.results }
	local tier = CR.Tiers[opened.tier]
	local label = if tier then tier.label else "crate"
	local cash, duplicates, best = 0, 0, nil
	for _, result in opened.results do
		local car = Catalog.byId[result.id]
		-- With copies on every pull is a car (result.uid); a duplicate is paid out only with them off.
		local paidOut = result.duplicate and result.uid == nil
		if paidOut then
			cash += result.cash
			duplicates += 1
		elseif car and Catalog.rarities[car.rarity].rank >= CC.AnnounceRank then
			local what = string.upper(car.rarity) .. " " .. car.label
			if type(result.w) == "number" then
				what ..= " (" .. Copies.label(result.w, result.s == true) .. ")"
			end
			notice:Fire(nil, string.format("✨ %s pulled the %s from a %s!", player.DisplayName, what, label))
		end
		-- The best pull goes over the car; between equals, a Signature, then a new car beats a duplicate.
		if car then
			local rank = Catalog.rarities[car.rarity].rank * 4 + (if result.s == true then 2 else 0) + (if paidOut then 0 else 1)
			if not best or rank > best.rank then best = { car = car, rank = rank } end
		end
	end
	if duplicates > 0 then
		-- One payment for the whole batch. A player who left while the write was in flight keeps the
		-- cars but not this cash: the wallet is the host's, and it is gone with them.
		pay(player, cash, string.format("♻ %d duplicate%s: +%s", duplicates, if duplicates == 1 then "" else "s", money(cash)))
	end
	if best then
		local shown, err = pcall(reveal, player, best.car)
		if not shown then warn("[RoadRage] Crate reveal failed: " .. tostring(err)) end
	end
end

-- Tiers that are also handed out free (challenge bonuses, the tutorial, and playtime or the streak
-- when Config gives those a crate).
local EARNED_TIERS = {}
if CR.Playtime.Enabled ~= false then EARNED_TIERS[CR.Playtime.Tier] = true end
local TUTORIAL_CRATE = Config.Tutorial and Config.Tutorial.Enabled and Config.Tutorial.Crate
if type(TUTORIAL_CRATE) == "string" then EARNED_TIERS[TUTORIAL_CRATE] = true end
for _, tierId in CC.Streak.Crates do EARNED_TIERS[tierId] = true end
for _, period in CC.Challenges do
	for _, list in { period.Pool, period.Fixed or {}, { period.Bonus or {} } } do
		for _, challenge in list do
			if challenge.crate then EARNED_TIERS[challenge.crate] = true end
		end
	end
end
-- Tiers that were handed out free before the free-crate cut of 2026-12-07 (weekly Rage Mode's
-- Turbo, the streak's day-7 Green Light): a restricted account may still open the ones it earned
-- (the save's `bought` count keeps it off the bought ones), as before.
local ONCE_EARNED = { Turbo = true, GreenLight = true }
-- Limited crates (CrateSeasons), checked once at startup. A reward that names a tier with an end
-- date needs a stand-in for afterwards, and that stand-in must already be a tier players earn
-- (it is NOT made one here: that would open a paid-only tier to restricted accounts).
for tierId, tier in CR.Tiers do
	if tier.retires ~= nil and EARNED_TIERS[tierId] then
		local last = Seasons.grants(tierId, math.huge) -- what it gives once everything with a date has retired
		if not last then
			warn(string.format("[RoadRage] Crate %s retires and is a streak or challenge reward, but its retiredGives doesn't end at a tier that never retires: that reward would give nothing.", tierId))
		elseif not EARNED_TIERS[last] then
			warn(string.format("[RoadRage] Crate %s: retiredGives ends at %s, which isn't a tier players earn. Name an earned tier.", tierId, last))
		end
	end
	if tier.retires ~= nil and type(tier.productId) == "number" and tier.productId > 0 then
		-- A receipt is always granted (that player has paid), and a client can open Roblox's
		-- prompt for a product id by itself.
		warn(string.format("[RoadRage] Crate %s has a Robux product and an end date: take the product off sale in Creator Hub on %s.", tierId, tostring(tier.retires)))
	end
end
-- Playtime crates are counted inside the save from total playtime, so their tier can't change over
-- by date: keep it a plain tier.
do
	local playTier = CR.Tiers[CR.Playtime.Tier]
	if CR.Playtime.Enabled ~= false and playTier and (playTier.retires ~= nil or playTier.exclusive) then
		warn("[RoadRage] Config.Collection.Crates.Playtime.Tier must be a tier that never retires and isn't exclusive.")
	end
end

-- A crate bought for cash must never pay back its price in duplicates, or a collector who owns
-- everything could buy and open it in a loop for free cash. Checked once at startup.
for tierId, tier in CR.Tiers do
	if type(tier.cashPrice) == "number" and tier.cashPrice > 0 then
		local back = 0
		-- With copies every pull can be scrapped, and a Signature scraps for more.
		local signature = if COPIES then 1 + CP.SignatureChance / 100 * (CP.SignatureScrap - 1) else 1
		for _, entry in Catalog.cratePool(tierId) do
			back += entry.chance / 100 * (CR.DuplicateCash[entry.car.rarity] or 0) * signature
		end
		if back >= tier.cashPrice * 0.9 then
			warn(string.format("[RoadRage] %s: duplicates pay back $%d of its $%d price. Lower DuplicateCash or raise cashPrice.", tierId, math.floor(back), math.floor(tier.cashPrice)))
		end
	end
end

-- Condition odds are printed on the odds sheet as they are written, so they must add up.
do
	local total = 0
	for _, band in CP.Conditions do total += band.odds end
	if COPIES and math.abs(total - 100) > 1e-6 then
		warn(string.format("[RoadRage] Config.Collection.Copies.Conditions odds add up to %s, not 100.", tostring(total)))
	end
end

-- Whether a Robux tier may be bought or opened by this player. Asks PolicyService again when the
-- check at load failed. Yields.
local function paidAllowed(player, s)
	if not s.policyKnown then checkPolicy(player, s) end
	return s.paidOk == true
end

-- Opens up to `amount` crates of one tier: the rolls are drawn here, the record decides in one write
-- how many crates there really were and what they gave, and only then is anything paid or shown.
local function openCrates(player, s, tierId, tier, amount)
	-- Robux tiers, and cash tiers that are never handed out free (Turbo, Gold), stay shut for an
	-- account PolicyService restricts, even ones bought before the restriction.
	-- A tier that is both sold and earned (Rush Hour, the season's limited crate): a restricted
	-- account opens the ones it earned by playing; the save knows how many were bought.
	local sold = tier.productId ~= nil or type(tier.cashPrice) == "number"
	local earnedOnly = false
	if sold and not paidAllowed(player, s) then
		if tier.productId ~= nil or not (EARNED_TIERS[tierId] or ONCE_EARNED[tierId]) then
			return "Robux crates aren't available for your account."
		end
		earnedOnly = true
	end
	if sessions[player] ~= s or s.leftAt then return nil end
	local have = crateCount(s, tierId)
	if have < 1 then return "You don't have a " .. tier.label .. " to open." end
	amount = math.min(amount, have)
	if COPIES then
		local room = CP.MaxCopies - Ledger.copyCount({ items = eachCopy(s) })
		if room < 1 then
			return string.format("Your garage is full (%d cars). Scrap a copy first.", CP.MaxCopies)
		end
		amount = math.min(amount, room)
	end
	-- Everything random about each crate is drawn here, before the write: which car ([0, 1)), and
	-- the copy's wear and edition. A copy out of a tier that is sold counts as paid for.
	local paid = tier.productId ~= nil or type(tier.cashPrice) == "number"
	local rolls, now = table.create(amount), os.time()
	for i = 1, amount do
		rolls[i] = {
			roll = rng:NextNumber(), uid = newUid(),
			w = Copies.rollWear(rng:NextNumber(), rng:NextNumber()),
			s = Copies.rollSignature(rng:NextNumber()),
			p = paid, o = "crate:" .. tierId, t = now,
		}
	end
	local pool = Catalog.cratePool(tierId)
	-- The number is used up only by an open that landed. If a write lands but reports a failure, the
	-- record still holds that open under this number: the next successful write of any kind delivers
	-- it (see `write`), and a retry carrying the same number gets it back instead of opening more.
	local seq = s.openSeq + 1
	local saved, _, opened = write(player, s, function(record)
		-- Copies on: every crate adds a copy, up to the cap. Off: a car already owned pays cash.
		return Ledger.openOnce(record, s.visit, seq, tierId, amount, rolls, pool,
			if COPIES then nil else CR.DuplicateCash, if COPIES then CP.MaxCopies else nil, earnedOnly)
	end)
	if not saved or type(opened) ~= "table" then return "Couldn't open that crate. Try again." end
	if #opened.results == 0 then
		changed:Fire(player) -- the save had none left (opened on another server): show the real count
		if earnedOnly and crateCount(s, tierId) > 0 then
			return "Those crates were bought, and bought crates can't be opened on your account."
		end
		return "You don't have a " .. tier.label .. " to open."
	end
	return nil -- `write` has already delivered it
end

-- Scraps one copy for cash (Copies.scrapValue). The record decides in the write whether the copy is
-- still there; the cash is paid by `write` once the save holds the scrap.
local function scrapCopy(player, s, uid)
	local item = s.items[uid]
	if not item then
		return if s.mints[uid] then "That car is still being delivered. Try again in a moment." else "You don't have that copy any more."
	end
	local car = Catalog.byId[item.c]
	if Trades.offered(player, uid) then return "That car is in your trade offer. Take it out first." end
	if item.b then return "That car was a gift from the game and stays in your garage: it can't be traded, sold or scrapped." end -- the owner's free copies (OwnerGrant)
	if s.selected == item.c and copiesOf(s, item.c) <= 1 then
		return string.format("You're driving your only %s. Switch cars first.", if car then car.label else "copy")
	end
	local seq = s.scrapSeq + 1
	s.leaving[item.c] = true -- Garage.equip refuses this car until the write is back
	local ran, saved, _, scrapped = pcall(write, player, s, function(record)
		return Ledger.scrapOnce(record, s.visit, seq, { uid }, scrapValue)
	end)
	s.leaving[item.c] = nil
	if not ran then error(saved, 0) end
	if not saved or type(scrapped) ~= "table" then return "Couldn't scrap that car. Try again." end
	if scrapped.count == 0 then
		changed:Fire(player)
		return "That copy can't be scrapped right now."
	end
	return nil -- `write` has already paid it
end

--[[ Signs a trade-up contract (shared CarTradeUp): the copies `uids` for one car of the next rarity.
	The session's copies are checked first, for a clear answer; the record then decides again inside
	the write, on its own copies, with the roll drawn here. Random and maybe paid for, so the book
	only sends it with the list of possible cars on screen, and a restricted account can't sign a
	contract that holds a paid-for copy. ]]
local function tradeUp(player, s, uids)
	local inputs, paid, perCar = {}, false, {}
	for _, uid in uids do
		local item = s.items[uid]
		if not item then return "You don't have one of those copies any more." end
		if Trades.offered(player, uid) then return "One of those cars is in your trade offer. Take it out first." end
		if item.b then return "That car was a gift from the game and stays in your garage: it can't be traded, sold or scrapped." end -- the owner's free copies (OwnerGrant)
		table.insert(inputs, { car = item.c, wear = item.w, signature = item.s == true })
		paid = paid or item.p == true
		perCar[item.c] = (perCar[item.c] or 0) + 1
	end
	local plan, why = TradeUp.plan(inputs)
	if not plan then return why end
	if s.selected and perCar[s.selected] and copiesOf(s, s.selected) - perCar[s.selected] < 1 then
		local car = Catalog.byId[s.selected]
		return string.format("Keep one %s: you're driving it. Switch cars first.", if car then car.label else "copy")
	end
	if paid and not paidAllowed(player, s) then
		return "Trade-ups with cars from bought crates aren't available for your account."
	end
	if sessions[player] ~= s or s.leftAt then return nil end
	local roll, outUid, now = rng:NextNumber(), newUid(), os.time()
	-- Pure: runs inside the save's transform, on the record's own copies.
	local function resolve(items)
		local list, anyPaid, hold = {}, false, nil
		for _, item in items do
			table.insert(list, { car = item.c, wear = item.w, signature = item.s == true })
			anyPaid = anyPaid or item.p == true
			-- A contract must not wash a trade hold off: the result waits as long as its inputs would.
			if type(item.h) == "number" then hold = math.max(hold or 0, item.h) end
		end
		local agreed = TradeUp.plan(list)
		if not agreed then return nil end
		-- The policy gate above was passed for what the session saw: a paid-for copy it didn't see
		-- as one must not slip through.
		if anyPaid and not paid then return nil end
		return { c = TradeUp.pick(agreed, roll).id, w = agreed.wear, s = agreed.signature, p = anyPaid, o = "tradeup", t = now,
			h = if hold and hold > now then hold else nil }
	end
	local seq = s.tradeSeq + 1
	-- Cars whose every copy is going in can't be equipped while the write is out.
	local held = {}
	for carId, amount in perCar do
		if copiesOf(s, carId) - amount < 1 then
			held[carId] = true
			s.leaving[carId] = true
		end
	end
	local ran, saved, _, traded = pcall(write, player, s, function(record)
		return Ledger.tradeUpOnce(record, s.visit, seq, uids, outUid, resolve)
	end)
	for carId in held do s.leaving[carId] = nil end
	if not ran then error(saved, 0) end
	if not saved or type(traded) ~= "table" then return "Couldn't sign that contract. Try again." end
	if not traded.ok then
		changed:Fire(player)
		return if traded.driving then "Keep one copy of the car you're driving. Switch cars first."
			else "That contract can't be signed right now."
	end
	-- The save answered with an earlier contract under this number: that one had landed although its
	-- write reported a failure. It has just been delivered; this one was not signed.
	if traded.uid ~= outUid then
		changed:Fire(player)
		return "Your earlier contract went through. Sign this one again."
	end
	return nil -- `write` has already delivered it
end

-- The host's cash wallet, for crates sold for cash (tier.cashPrice). The garage never reaches into a
-- wallet itself (the host script may own it), so the host hands over spend(player, amount) -> bool
-- and refund(player, amount) with Garage.setWallet.
local walletSpend, walletRefund = nil, nil
function Garage.setWallet(spend, refund)
	walletSpend, walletRefund = spend, refund
end

-- Buys one crate for cash. Cash can be bought with Robux, so this is a paid random item: the book
-- only sends it from the odds sheet, and PolicyService-restricted accounts are refused. The cash is
-- taken first; the crate is written under a made-up purchase id, and if that write can't be
-- confirmed it is tried once more with the SAME id (Ledger.purchase grants an id once), so a write
-- that landed but reported a failure is never refunded and granted both.
local function buyCashCrate(player, s, tierId, tier)
	if not paidAllowed(player, s) then return "Crates aren't available for your account." end
	if sessions[player] ~= s or s.leftAt then return nil end
	if not walletSpend or not walletRefund then return "Coming soon" end
	local price = math.floor(tier.cashPrice)
	if not walletSpend(player, price) then return "Not enough cash for a " .. tier.label end
	local purchaseId, now = "cash-" .. HttpService:GenerateGUID(false), os.time()
	local saved = false
	for attempt = 1, 5 do
		saved = write(player, s, function(record)
			return Ledger.purchase(record, purchaseId, tierId, now, CR.MaxStoredReceipts)
		end)
		-- Two tries while they're here; a player who left can't be refunded (their wallet is gone),
		-- so then the crate keeps being written instead.
		if saved or (attempt >= 2 and player.Parent == Players) then break end
		task.wait(attempt)
	end
	if not saved then
		if player.Parent ~= Players then
			warn("[RoadRage] Cash crate for " .. player.UserId .. " couldn't be saved after they left: " .. purchaseId)
			return nil
		end
		walletRefund(player, price)
		return "Couldn't add that crate, so your cash was refunded. Try again."
	end
	changed:Fire(player)
	return string.format("📦 %s added to your garage! Open it on the CRATES tab.", tier.label)
end

-- Buys one crate of a Robux tier. The purchase itself is Roblox's prompt; the crate is granted by
-- Garage.processReceipt when the receipt arrives. The book has shown the odds before this is sent.
local function buyCrate(player, s, tierId, tier)
	if not paidAllowed(player, s) then return "Robux crates aren't available for your account." end
	if sessions[player] ~= s or s.leftAt then return nil end
	if tier.productId > 0 then
		local prompted = pcall(function() Marketplace:PromptProductPurchase(player, tier.productId) end)
		if not prompted then return "Roblox could not open this purchase. Try again." end
		return nil
	end
	-- No product yet. In Studio the flow can still be tested: the crate goes through the same
	-- receipt path, with a made-up purchase id.
	if not (studio and CR.StudioTestPurchases) then return "Coming soon" end
	local purchaseId, now = "studio-" .. HttpService:GenerateGUID(false), os.time()
	local saved, _, granted = write(player, s, function(record)
		return Ledger.purchase(record, purchaseId, tierId, now, CR.MaxStoredReceipts)
	end)
	if not saved then return "Couldn't add that crate. Try again." end
	changed:Fire(player)
	return if granted then string.format("📦 %s added to your garage!", tier.label) else nil
end

-- Everything the book asks for besides buying and equipping a car. Called by the host's remote
-- handler with whatever the client sent, so every argument is checked here. Returns a message for
-- the player, or nil.
--   "open", tierId, count   open up to `count` crates of that tier
--   "buy", tierId           buy one crate: for cash (tier.cashPrice) or Robux (tier.productId)
--   "pass", carId           check (and offer) that car's game pass
--   "copies"                send the list of copies again (the book missed a change)
--   "scrap", uid            scrap that copy for cash
--   "tradeup", { uid, ... } sign a trade-up contract with those copies
--   "trade", action, arg    player trading (GarageTrades): invite / accept / decline (a user id),
--                           add / remove (a uid), lock, unlock, confirm, cancel, state, log
--   "market", action, arg   the Cash market (GarageMarket): state, board, browse (a car id), log,
--                           list ({ uid, price }), cancel (a listing id), buy ({ listing id, price })
function Garage.request(player, what, a, b)
	local s = sessions[player]
	if not s or not s.ready or s.leftAt or type(what) ~= "string" then return nil end
	if not requestLimit:allow(player) then return nil end
	if what == "trade" then
		local ran, message = pcall(Trades.request, player, s, a, b)
		if not ran then
			warn("[RoadRage] Garage request trade failed: " .. tostring(message))
			return "Something went wrong. Try again."
		end
		return message
	end
	if what == "market" then
		local ran, message = pcall(Market.request, player, s, a, b)
		if not ran then
			warn("[RoadRage] Garage request market failed: " .. tostring(message))
			return "Something went wrong. Try again."
		end
		return message
	end
	if what == "pass" then
		if type(a) ~= "string" then return nil end
		return Garage.checkPass(player, a)
	end
	if what == "copies" then
		if COPIES and os.clock() >= (s.copiesAfter or 0) then
			s.copiesAfter = os.clock() + 2
			s.itemsSent = nil
			changed:Fire(player)
		end
		return nil
	end
	if what == "scrap" then
		if not COPIES or type(a) ~= "string" or #a > 40 then return nil end
		if not usable(s) then return "Your garage didn't load this visit, so cars can't be scrapped. Rejoin to try again." end
		if s.busy or os.clock() < (s.scrapAfter or 0) then return nil end
		s.busy = true
		local ran, message = pcall(scrapCopy, player, s, a)
		s.busy = nil
		s.scrapAfter = os.clock() + CP.ScrapCooldown
		if not ran then
			warn("[RoadRage] Garage request scrap failed: " .. tostring(message))
			return "Something went wrong. Try again."
		end
		return message
	end
	if what == "tradeup" then
		if not TradeUp.enabled or type(a) ~= "table" then return nil end
		-- Exactly the contract's number of different, plausible uids, as a plain list.
		local uids, seen = {}, {}
		for index = 1, TradeUp.inputs do
			local uid = rawget(a, index)
			if type(uid) ~= "string" or #uid > 40 or seen[uid] then return nil end
			seen[uid] = true
			uids[index] = uid
		end
		if rawget(a, TradeUp.inputs + 1) ~= nil then return nil end
		if not usable(s) then return "Your garage didn't load this visit, so contracts are switched off. Rejoin to try again." end
		if s.busy or os.clock() < (s.tradeAfter or 0) then return nil end
		s.busy = true
		local ran, message = pcall(tradeUp, player, s, uids)
		s.busy = nil
		s.tradeAfter = os.clock() + TU.Cooldown
		if not ran then
			warn("[RoadRage] Garage request tradeup failed: " .. tostring(message))
			return "Something went wrong. Try again."
		end
		return message
	end
	if what ~= "open" and what ~= "buy" then return nil end
	if not CC.Enabled or type(a) ~= "string" then return nil end
	local tier = CR.Tiers[a]
	if not tier then return nil end
	if Seasons.paused(a) then
		-- Switched off for now (Config `paused`): crates a player holds stay in the save, untouched.
		return string.format("The %s is off for now. Crates you have are kept safe in your garage.", tier.label)
	end
	local amount = 1
	if what == "open" then
		if type(b) ~= "number" or b ~= b then return nil end
		amount = math.clamp(math.floor(b), 1, CR.OpenMax)
	elseif type(tier.productId) ~= "number" and type(tier.cashPrice) ~= "number" then
		return nil -- an earned-only tier is never for sale
	elseif Seasons.retired(a, os.time()) then
		-- (A Robux receipt that arrives after the day is still granted: that player has paid.)
		return string.format("The %s has retired. It can't be bought any more.", tier.label)
	end
	if not usable(s) then return "Your garage didn't load this visit, so crates are switched off. Rejoin to try again." end
	-- One open or purchase at a time per player, with a pause between opens.
	if s.busy then return nil end
	if what == "open" and os.clock() < (s.openAfter or 0) then return nil end
	s.busy = true
	local ran, message
	if what == "open" then
		ran, message = pcall(openCrates, player, s, a, tier, amount)
		s.openAfter = os.clock() + CR.OpenCooldown
	else
		-- A tier with a cash price is sold for cash; a Robux product tier through Roblox's prompt.
		ran, message = pcall(if type(tier.cashPrice) == "number" and tier.cashPrice > 0 then buyCashCrate else buyCrate, player, s, a, tier)
	end
	s.busy = nil
	if not ran then
		warn("[RoadRage] Garage request " .. what .. " failed: " .. tostring(message))
		return "Something went wrong. Try again."
	end
	return message
end

-- A free crate a game pass gives once per UTC day (PassService: VIP's daily crate). Written like a
-- purchase under the id "<key>-<day>", so it lands once per day however many servers ask. Only an
-- earned tier may be given this way. Returns true when this call added it, and the tier it gave
-- (the stand-in, when the one asked for has retired).
function Garage.grantDaily(player, key, tierId)
	if not CC.Enabled or type(key) ~= "string" or not EARNED_TIERS[tierId] or not CR.Tiers[tierId] then return false end
	tierId = Seasons.grants(tierId, os.time()) -- a retired tier's stand-in
	if not tierId then return false end
	local waited = 0
	while waited < 20 and player.Parent == Players and not (sessions[player] and sessions[player].ready) do
		waited += task.wait(0.25)
	end
	local s = sessions[player]
	if not s or not s.ready or s.leftAt or not usable(s) then return false end
	local purchaseId, now = key .. "-" .. today(), os.time()
	local saved, _, granted = write(player, s, function(record)
		return Ledger.purchase(record, purchaseId, tierId, now, CR.MaxStoredReceipts, true) -- a gift, not bought
	end)
	if saved and granted then
		changed:Fire(player)
		return true, tierId
	end
	return false
end

-- A free crate given once per account under `key` (TutorialService: the crate for finishing the
-- tutorial). Written like a purchase under the id "once-<key>", so it lands once however many
-- servers ask. Only an earned tier. Returns true when this call added it, and the tier it gave.
-- `message` (with "%s" for the crate's name) is shown to the player when it lands.
-- (Receipt ids are pruned after MaxStoredReceipts newer ones, so the caller must also remember it
-- gave the crate, as TutorialService's saved `crateGiven` does.)
function Garage.grantOnce(player, key, tierId, message)
	if not CC.Enabled or type(key) ~= "string" or not EARNED_TIERS[tierId] or not CR.Tiers[tierId] then return false end
	tierId = Seasons.grants(tierId, os.time())
	if not tierId then return false end
	local waited = 0
	while waited < 20 and player.Parent == Players and not (sessions[player] and sessions[player].ready) do
		waited += task.wait(0.25)
	end
	local s = sessions[player]
	if not s or not s.ready or s.leftAt or not usable(s) then return false end
	local purchaseId, now = "once-" .. key, os.time()
	local saved, _, granted = write(player, s, function(record)
		return Ledger.purchase(record, purchaseId, tierId, now, CR.MaxStoredReceipts, true) -- a gift, not bought
	end)
	if saved and granted then
		changed:Fire(player)
		if type(message) == "string" then pay(player, 0, string.format(message, CR.Tiers[tierId].label)) end
		return true, tierId
	end
	return false
end

-- The crate tier a developer product sells, or nil when the product isn't one of ours.
local productTier = {}
for tierId, tier in CR.Tiers do
	if type(tier.productId) == "number" and tier.productId > 0 then
		productTier[tier.productId] = tierId
	end
end
function Garage.crateProduct(productId)
	return if type(productId) == "number" and productId > 0 then productTier[productId] else nil
end

-- A crate purchase from the game's one ProcessReceipt (SabotageService.processReceipt forwards crate
-- products here). The crate is added by the same kind of write as everything else, keyed by the
-- purchase id, and PurchaseGranted is returned only once that write has succeeded. Anything else is
-- NotProcessedYet, so Roblox asks again later.
function Garage.processReceipt(info)
	local notYet = Enum.ProductPurchaseDecision.NotProcessedYet
	local tierId = Garage.crateProduct(info.ProductId)
	if not tierId then return notYet end
	local player = Players:GetPlayerByUserId(info.PlayerId)
	if not player then return notYet end
	-- Roblox resends an unfinished receipt as the player joins: give the save a moment to load.
	local waited = 0
	while waited < 15 and player.Parent == Players and not (sessions[player] and sessions[player].ready) do
		waited += task.wait(0.25)
	end
	local s = sessions[player]
	if not s or not s.ready or s.leftAt or not usable(s) then return notYet end
	local purchaseId = tostring(info.PurchaseId)
	local key = info.PlayerId .. "_" .. purchaseId
	if receiptsInFlight[key] then return notYet end -- Roblox asked again while the first call is still writing
	receiptsInFlight[key] = true
	local now = os.time()
	local ran, saved, _, granted = pcall(write, player, s, function(record)
		return Ledger.purchase(record, purchaseId, tierId, now, CR.MaxStoredReceipts)
	end)
	receiptsInFlight[key] = nil
	if not ran then
		warn("[RoadRage] Crate receipt " .. key .. " failed: " .. tostring(saved))
		return notYet
	end
	if not saved then return notYet end
	-- granted == false: this purchase id is already in the save (an earlier call's write landed).
	if granted then
		notice:Fire(player, string.format("📦 %s added to your garage!", CR.Tiers[tierId].label))
		changed:Fire(player)
	end
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

-- Car spotting: staying within range of another player's collection car for a few seconds counts as
-- a sighting, once per player and car per visit ("spots", for the challenges). The first time a car
-- is ever seen it also goes in the book with a one-time cash reward. World distance is fine here:
-- nobody is placed or matched by it.
local function spotCars()
	local folder = workspace:FindFirstChild("RageCars")
	if not folder then return end
	local seen = {}
	for _, model in folder:GetChildren() do
		local root = model:IsA("Model") and model.PrimaryPart
		local driver = root and Players:GetPlayerByUserId(model:GetAttribute("DriverId") or 0)
		local s = driver and sessions[driver]
		if s and s.ready and not s.leftAt then
			table.insert(seen, { player = driver, s = s, position = root.Position, carId = model:GetAttribute("CarId") })
		end
	end
	local need = math.ceil(CC.Spot.Seconds / CC.Spot.Interval)
	for _, me in seen do
		local near = {}
		for _, other in seen do
			local car = Catalog.byId[other.carId]
			local key = car and (other.player.UserId .. ":" .. car.id)
			if other ~= me and car and not me.s.sighted[key]
				and (other.position - me.position).Magnitude <= CC.Spot.Range then
				near[key] = (me.s.near[key] or 0) + 1
				if near[key] >= need then
					near[key] = nil
					me.s.sighted[key] = true
					Garage.addStat(me.player, "spots", 1)
					if not me.s.spotted[car.id] then
						me.s.spotted[car.id] = true
						me.s.dirty = true
						-- No cash on a save that didn't load: it would be paid again next visit.
						local cash = if usable(me.s) then CC.Spot.Cash[car.rarity] or 0 else 0
						pay(me.player, cash, string.format("👀 Spotted: %s (%s), driven by %s. +%s",
							car.label, car.rarity, other.player.DisplayName, money(cash)))
					end
					changed:Fire(me.player)
				end
			end
		end
		me.s.near = near
	end
end

--[[ A write to ANY player's save, for the one case that needs it: a trade asks the other player's
	save what became of it, and may undo or clear a note there (GarageLedger "Trading").
	`fn(record)` gets a clean copy (Ledger.read) and returns (changed, value); nothing is written
	unless it changed. Pure, like every transform. Returns (the call worked, value). ]]
local function updateRecord(userId, fn)
	-- Studio's in-memory record stands in for the store here too.
	for player, s in sessions do
		if player.UserId == userId and s.sandbox then
			local record = Ledger.read(s.sandbox)
			local ran, altered, value = pcall(fn, record)
			if not ran then return false, nil end
			if altered then
				s.sandbox = record
				s.dirty = true
			end
			return true, value
		end
	end
	if not store then return false, nil end
	local value = nil
	local worked = retry(function()
		store:UpdateAsync(tostring(userId), function(old)
			local record = Ledger.read(old)
			local altered, result = fn(record)
			value = result
			return if altered then record else nil
		end)
		return true
	end)
	if worked then
		-- A session of theirs here shows what its next write finds.
		for player, s in sessions do
			if player.UserId == userId and not s.leftAt then s.dirty = true end
		end
	end
	return worked, value
end

Trades.init({
	sessions = sessions,
	write = write,
	update = updateRecord,
	usable = usable,
	seconds = function(s) return s.base + elapsed(s) end,
	tradeAllowed = function(player, s)
		if not s.policyKnown then checkPolicy(player, s) end
		return s.tradeOk == true
	end,
	changed = function(player) changed:Fire(player) end,
	notify = function(player, text) notice:Fire(player, text) end,
	uid = newUid,
	copyCount = function(s, carId) return Ledger.copyCount({ items = eachCopy(s) }, carId) end,
	studio = studio,
})

Market.init({
	sessions = sessions,
	write = write,
	update = updateRecord,
	usable = usable,
	seconds = function(s) return s.base + elapsed(s) end,
	changed = function(player) changed:Fire(player) end,
	notify = function(player, text) notice:Fire(player, text) end,
	uid = newUid,
	copyCount = function(s, carId) return Ledger.copyCount({ items = eachCopy(s) }, carId) end,
	offered = Trades.offered,
	-- The host's cash wallet (Garage.setWallet). Without one nothing can be bought.
	spend = function(player, amount)
		return walletSpend ~= nil and walletRefund ~= nil and walletSpend(player, amount) == true
	end,
	refund = function(player, amount)
		if walletRefund then walletRefund(player, amount) end
	end,
	money = money,
	studio = studio,
})

function Garage.start()
	if started then return end
	started = true
	task.spawn(CarModelLoader.start)
	Marketplace.PromptGamePassPurchaseFinished:Connect(function(player, passId, purchased)
		local s = sessions[player]
		if not purchased or not s or s.leftAt then return end
		for _, car in Catalog.order do
			-- This also fires when a free trial starts, so ask Roblox what the player really has.
			if car.passId == passId then task.spawn(restorePass, player, s, car) end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		pendingStreakItems[player] = nil -- the add-on never booted: nothing to hand over
		local s = sessions[player]
		if not s then return end
		-- An open trade is cancelled (a swap already running goes on: it only needs the saves).
		local left, err = pcall(Trades.left, player)
		if not left then warn("[RoadRage] Trade cleanup failed: " .. tostring(err)) end
		s.leftAt = os.clock()
		save(player, s)
		sessions[player] = nil
		pcall(Trades.roster)
	end)
	game:BindToClose(function()
		local pending = 0
		for player, s in sessions do
			s.leftAt = s.leftAt or os.clock()
			pending += 1
			task.spawn(function()
				save(player, s)
				pending -= 1
			end)
		end
		while pending > 0 do task.wait(0.1) end
		-- A swap that is running only needs the saves: give it a moment to reach its end. (If it
		-- doesn't, the saves settle it at the next load.)
		local waited = 0
		while (Trades.busy() or Market.busy()) and waited < 15 do waited += task.wait(0.1) end
	end)
	task.spawn(function()
		local sinceSpot, day = 0, today()
		while true do
			task.wait(1)
			sinceSpot += 1
			if CC.Enabled and sinceSpot >= CC.Spot.Interval then
				sinceSpot = 0
				local spotted, err = pcall(spotCars)
				if not spotted then warn("[RoadRage] Car spotting failed: " .. tostring(err)) end
			end
			local newDay = today() ~= day -- midnight UTC: new deals and challenges, resend them
			day = today()
			for player, s in sessions do
				if s.ready and not s.leftAt then
					if countPlaytime(player, s) then changed:Fire(player) end
					local played = s.base + elapsed(s)
					if s.recheck or newDay or (s.nextGoal and played >= s.nextGoal) then
						if evaluate(player, s) then changed:Fire(player) end
					end
					-- A playtime crate is due: it is granted by the checkpoint itself, so ask for one
					-- soon instead of waiting for the minute's autosave.
					if CC.Enabled and CR.Playtime.Enabled ~= false and usable(s) and played >= CR.Playtime.First + s.playCrates * CR.Playtime.Every then
						s.dirty = true
					end
					if newDay then changed:Fire(player) end
					-- The policy check failed at load: keep asking, or the book would hide the Robux
					-- tiers (and the only buttons that ask again) for the whole visit.
					if CC.Enabled and not s.policyKnown and not s.policyChecking and os.clock() >= (s.policyRetryAt or 0) then
						s.policyRetryAt = os.clock() + 30
						task.spawn(function()
							checkPolicy(player, s)
							if s.policyKnown and sessions[player] == s and not s.leftAt then changed:Fire(player) end
						end)
					end
					local since = os.clock() - (s.lastSave or s.joined)
					if usable(s) and not s.saving and (since >= 60 or (s.dirty and since >= 10)) then
						s.lastSave = os.clock()
						task.spawn(save, player, s)
					end
				end
			end
		end
	end)
end

-- For the playtest monitor (PlaytestService): how many car copies and unopened crates this player
-- holds right now, so a garage that grows suspiciously fast shows up in the log. Read-only.
function Garage.audit(player)
	local s = sessions[player]
	if not s or not s.ready then return nil end
	local copies = 0
	for _ in eachCopy(s) do copies += 1 end
	local crates = 0
	for _, tierId in CR.Order do crates += crateCount(s, tierId) end
	return { copies = copies, crates = crates }
end

return Garage
