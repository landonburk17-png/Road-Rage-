--[[ Pure save transforms for the car collection: no Roblox services, so `luau tests/garage-ledger.luau`
	can run it.

	The record is written with UpdateAsync and is built to survive two servers holding the same
	player for a moment (a teleport, a rejoin racing the old server's last save) without a session lock:
	  * playtime, stat counters and the crates a visit EARNED (challenges, the streak) are credited per
	    VISIT. A checkpoint carries this visit's totals; retrying one, including after an ambiguous
	    write failure, credits only the difference.
	  * spotted cars, paid set rewards and paid challenge rewards are sets that only ever grow (a
	    union). Challenge flags carry their day or week, so an old one can't pay a new period.
	  * cars are COPIES (`items`: uid -> { c = car id, w = wear, s = Signature, o = where it came
	    from, p = paid for, t = when }). A copy can leave again (scrapped; later traded up, traded or
	    sold), so copies are never a union: every change to them happens on the record itself, inside
	    the write. A session hands over new copies as `mints`, each under a uid the visit remembers
	    (`visits[id].minted`), so a late or repeated checkpoint can't bring back a copy that has
	    since left. `owned` (car id -> true) is always worked out from the copies.
	  * the daily streak only moves forward inside `daily`, which the load runs once per UTC day, and
	    the challenge day / week only move forward inside `rollover`.
	  * playtime crates are counted from the record's own total playtime (`playCrates` remembers how
	    many that total has already paid for), so no server can grant the same one twice.
	  * a trade between two players is two saves, so it is a handoff in steps under one trade id (see
	    "Trading" below): both saves first set their copies aside (`trades[id]`, held), then the
	    LEAD's save decides (done, or the entry is gone = undone), then the other save follows that
	    decision. Every step can be asked twice, and a half-done trade is finished or undone by
	    whichever server loads either save next. A copy is in `items` or in exactly one `trades`
	    entry, never both and never neither.
	  * a copy listed on the Cash market waits in `listings[id]` in its seller's save (see "The Cash
	    market" below): a purchase is decided by ONE write to that save, which takes the listing
	    out, leaves a `sold` note for the buyer and adds the price (less the fee) to `owed`. The
	    buyer's save holds a `buys` note from before that write until the copy has arrived or the
	    cash is owed back. So a copy is in `items`, in one `trades` entry or in one `listings`
	    entry, and never in two places.
	  * unopened crates are a plain count that only this module changes: `open` takes them and gives
	    cars (or cash for a duplicate), `purchase` adds one per Robux receipt id, once. Both run on the
	    record inside the same UpdateAsync as a checkpoint, so the transform may run again safely as
	    long as the caller rolled its random numbers beforehand. ]]
local Ledger = {}

local function count(value)
	return if type(value) == "number" and value == value then math.max(0, math.floor(value)) else 0
end

local function flags(value)
	local out = {}
	if type(value) == "table" then
		for key, on in value do
			if type(key) == "string" and on == true then
				out[key] = true
			end
		end
	end
	return out
end

-- Legacy cars (owned before copies existed) and rule-unlocked cars get this wear: a Garage Kept copy.
local PLAIN_WEAR = 0.1

-- One copy, cleaned. nil when it isn't one. Fields this version doesn't know are kept.
local function copyOf(value)
	if type(value) ~= "table" or type(value.c) ~= "string" then
		return nil
	end
	local item = table.clone(value)
	local wear = value.w
	item.w = if type(wear) == "number" and wear == wear then math.clamp(wear, 0, 1) else PLAIN_WEAR
	item.s = if value.s == true then true else nil
	-- A car from before copies existed may have come from a bought crate or the dealership, and the
	-- save can't tell: it counts as paid for, so the paid random item rules cover it.
	item.p = if value.p == true or value.o == "legacy" then true else nil
	-- h = on hold until this time (os.time): it arrived in a trade and can't be traded on yet.
	item.h = if type(value.h) == "number" and value.h == value.h then value.h else nil
	-- b = bound to this garage for good (the game owner's free copies, Config.Collection.OwnerGrant):
	-- it can be driven and shown, never traded, listed, scrapped or put into a trade-up.
	item.b = if value.b == true then true else nil
	return item
end

local function copies(value)
	local out = {}
	if type(value) == "table" then
		for uid, item in value do
			if type(uid) == "string" then
				out[uid] = copyOf(item)
			end
		end
	end
	return out
end

-- Trades in flight: id -> { role, st, with, t, give, get }. Nothing is ever dropped here: an
-- entry may be holding copies, so even one this version can't read stays in the save as it is.
local function tradesOf(value)
	local out = {}
	if type(value) == "table" then
		for id, entry in value do
			if type(id) == "string" and type(entry) == "table" then
				local clean = table.clone(entry)
				clean.give = if type(entry.give) == "table" then copies(entry.give) else nil
				clean.get = if type(entry.get) == "table" then copies(entry.get) else nil
				out[id] = clean
			else
				out[id] = entry
			end
		end
	end
	return out
end

-- Market listings: id -> { c = the copy, u = its uid, p = price, t = listed, x = runs out }. Like
-- `trades`, nothing is ever dropped here: an entry holds a copy, so one this version can't read
-- stays in the save as it is.
local function listingsOf(value)
	local out = {}
	if type(value) == "table" then
		for id, entry in value do
			if type(id) == "string" and type(entry) == "table" then
				local clean = table.clone(entry)
				clean.c = copyOf(entry.c) or entry.c
				out[id] = clean
			else
				out[id] = entry
			end
		end
	end
	return out
end

-- Notes keyed by an id (a sale waiting for its buyer, a purchase waiting for its car): kept as they are.
local function notesOf(value)
	local out = {}
	if type(value) == "table" then
		for id, entry in value do
			out[id] = if type(entry) == "table" then table.clone(entry) else entry
		end
	end
	return out
end

-- Car id -> true for every car there is at least one copy of.
local function ownedFrom(items)
	local owned = {}
	for _, item in items do
		owned[item.c] = true
	end
	return owned
end

local function counters(value)
	local out = {}
	if type(value) == "table" then
		for key, amount in value do
			if type(key) == "string" then
				out[key] = count(amount)
			end
		end
	end
	return out
end

-- A clean copy of a saved record, with every field this version uses filled in. Unknown fields
-- (written by a newer server) are kept.
function Ledger.read(raw)
	local old = if type(raw) == "table" then raw else {}
	local data = table.clone(old)
	data.seconds = count(old.seconds)
	-- Copies. A save from before copies existed has only `owned`: each of those cars becomes one
	-- copy under a uid made from its id, so two servers doing this at once make the same copies.
	if type(old.items) == "table" then
		data.items = copies(old.items)
	else
		data.items = {}
		if type(old.owned) == "table" then
			for id, on in old.owned do
				if type(id) == "string" and on == true then
					data.items["L-" .. id] = copyOf({ c = id, w = PLAIN_WEAR, o = "legacy" })
				end
			end
		end
	end
	data.owned = ownedFrom(data.items)
	-- Scrap cash the save still owes the player (see Ledger.scrapOnce).
	data.owed = count(old.owed)
	-- Trading: trades in flight, the history, and how many trades the save made on its last trade day.
	data.trades = tradesOf(old.trades)
	data.tradeLog = if type(old.tradeLog) == "table" then table.clone(old.tradeLog) else {}
	data.tradeDay, data.tradeDayCount = count(old.tradeDay), count(old.tradeDayCount)
	-- The Cash market: copies up for sale, sales the buyer hasn't collected, purchases still being
	-- finished, purchases this save has declared void, the player's own recent sales and
	-- purchases, and how many they bought on their last buying day.
	data.listings = listingsOf(old.listings)
	data.sold = notesOf(old.sold)
	data.buys = notesOf(old.buys)
	data.marketVoid = counters(old.marketVoid)
	data.marketLog = if type(old.marketLog) == "table" then table.clone(old.marketLog) else {}
	data.buyDay, data.buyDayCount = count(old.buyDay), count(old.buyDayCount)
	data.visits = if type(old.visits) == "table" then table.clone(old.visits) else {}
	data.stats = counters(old.stats)
	data.spotted = flags(old.spotted)
	data.setsPaid = flags(old.setsPaid)
	local streak = if type(old.streak) == "table" then old.streak else {}
	-- paid = the last day whose streak cash was handed over (it can trail `day` if the player left mid-load).
	data.streak = { day = count(streak.day), count = count(streak.count), best = count(streak.best), paid = count(streak.paid) }
	data.crates = counters(old.crates) -- unopened crates by tier
	-- How many of those were bought (cash or Robux) and not earned: an account PolicyService
	-- restricts may still open what it earned by playing, never what was paid for.
	data.bought = counters(old.bought)
	data.playCrates = count(old.playCrates) -- playtime crates the total playtime has paid for so far
	data.crateDay, data.crateDayCount = count(old.crateDay), count(old.crateDayCount)
	data.receipts = counters(old.receipts) -- crate purchase id -> when it was granted
	local challenges = if type(old.challenges) == "table" then old.challenges else {}
	data.challenges = {
		day = count(challenges.day), week = count(challenges.week),
		dayBase = counters(challenges.dayBase), weekBase = counters(challenges.weekBase),
		paid = flags(challenges.paid),
	}
	return data
end

-- Weeks start on Monday (day 0, 1 January 1970, was a Thursday).
function Ledger.week(day)
	return (day + 3) // 7
end

-- Crates earned by `seconds` of total playtime under rule = { First, Every }.
function Ledger.playCrates(seconds, rule)
	if seconds < rule.First then
		return 0
	end
	return 1 + (seconds - rule.First) // rule.Every
end

-- What the challenges count, as lifetime totals: every stat counter plus total playtime. A
-- challenge's progress is one of these minus its value when the day (or week) started. Taking all
-- the counters means a new kind of challenge needs no change here.
local function lifetime(record)
	local out = table.clone(record.stats)
	out.seconds = record.seconds
	return out
end

local function dropFlags(paid, prefix)
	for key in paid do
		if string.sub(key, 1, 1) == prefix then
			paid[key] = nil
		end
	end
end

-- Starts a new challenge day and / or week on a record made by Ledger.read. Forward only: a server
-- whose clock is behind can't reopen yesterday's challenges.
function Ledger.rollover(record, day)
	local challenges = record.challenges
	if day > challenges.day then
		challenges.day = day
		challenges.dayBase = lifetime(record)
		dropFlags(challenges.paid, "d")
	end
	local week = Ledger.week(day)
	if week > challenges.week then
		challenges.week = week
		challenges.weekBase = lifetime(record)
		dropFlags(challenges.paid, "w")
	end
end

-- Sets whose every car is owned: { [setId] = true }, and how many.
function Ledger.completedSets(owned, cars)
	local missing, seen = {}, {}
	for _, car in cars do
		-- Game-pass cars never count toward a set: a set made of them would be a set reward sold for
		-- Robux, and a pass car inside a crate set would put that set behind a purchase.
		-- Limited cars (`crate`) don't either: once their crate retires a late player couldn't
		-- finish the set, and a set reward must stay earnable by everyone.
		-- ⚡ Powers (`power`) are items, not cars: a set of one would pay for owning it.
		if car.set and not car.passOnly and not car.crate and not car.power then
			seen[car.set] = true
			if not owned[car.id] then
				missing[car.set] = true
			end
		end
	end
	local done, total = {}, 0
	for set in seen do
		if not missing[set] then
			done[set] = true
			total += 1
		end
	end
	return done, total
end

local function size(map)
	local total = 0
	for _ in map do
		total += 1
	end
	return total
end

-- How many copies a record holds, and how many of one car.
function Ledger.copyCount(record, carId)
	if carId == nil then
		return size(record.items)
	end
	local total = 0
	for _, item in record.items do
		if item.c == carId then
			total += 1
		end
	end
	return total
end

local function visitOf(record, visitId)
	local visit = record.visits[visitId]
	if type(visit) ~= "table" then
		visit = { seconds = 0, seen = 0, stats = {}, gained = {} }
		record.visits[visitId] = visit
	end
	return visit
end

-- Adds one new copy under `uid`, once: the visit remembers every uid it has minted, so the same
-- mint arriving again (a retried write, a late autosave from a server the player has left) adds
-- nothing, even when the copy has been scrapped or traded away in between. Returns whether it was added.
function Ledger.mint(record, visitId, uid, item)
	local copy = copyOf(item)
	if type(uid) ~= "string" or not copy then
		return false
	end
	local visit = visitOf(record, visitId)
	local minted = if type(visit.minted) == "table" then table.clone(visit.minted) else {}
	if minted[uid] or record.items[uid] then
		return false
	end
	minted[uid] = true
	visit.minted = minted
	record.items[uid] = copy
	record.owned[copy.c] = true
	return true
end

-- Applies every rule that needs no purchase (playtime, streak, stats, spotting, sets, collection size)
-- to `view = { seconds, owned, stats, spotted, streakBest }`. Marks the cars in view.owned and returns
-- the ids that were newly unlocked. Loops because one unlock can finish a set that unlocks another.
function Ledger.unlock(view, cars)
	local fresh = {}
	for _ = 1, 6 do
		local _, setCount = Ledger.completedSets(view.owned, cars)
		local ownedCount = 0
		for _, car in cars do
			if view.owned[car.id] then
				ownedCount += 1
			end
		end
		local spotCount = size(view.spotted or {})
		local changed = false
		for _, car in cars do
			if not view.owned[car.id] then
				local stat = car.stat
				local earned = (car.minutes ~= nil and view.seconds >= car.minutes * 60)
					or (car.streak ~= nil and (view.streakBest or 0) >= car.streak)
					or (stat ~= nil and ((view.stats or {})[stat.key] or 0) >= stat.goal)
					or (car.spots ~= nil and spotCount >= car.spots)
					or (car.sets ~= nil and setCount >= car.sets)
					or (car.cars ~= nil and ownedCount >= car.cars)
				if earned then
					view.owned[car.id] = true
					table.insert(fresh, car.id)
					changed = true
				end
			end
		end
		if not changed then
			break
		end
	end
	return fresh
end

-- Kept for older callers: playtime unlocks only.
function Ledger.unlockByTime(owned, seconds, cars)
	for _, car in cars do
		if car.minutes and seconds >= car.minutes * 60 then
			owned[car.id] = true
		end
	end
end

-- The daily check-in. `today` is the UTC day number (os.time() // 86400). Returns the new record and
-- whether today was newly counted. A gap of up to 1 + grace days keeps the streak going.
-- It also starts the challenge day (and week), so a fresh session can judge today's challenges at once.
-- `sweep` = { now, stale } (optional): a trade this save leads that a dead server left held is undone
-- here, so its cars are back the moment the player is (Ledger.tradeSweep).
function Ledger.daily(old, today, grace, sweep)
	local result = Ledger.read(old)
	if type(sweep) == "table" then
		Ledger.tradeSweep(result, sweep.now, sweep.stale)
		Ledger.marketSweep(result, sweep.now) -- listings that ran out while the player was away
	end
	Ledger.rollover(result, today)
	local streak = result.streak
	if streak.day >= today then
		return result, false -- already counted today (or a server with a clock ahead of ours did)
	end
	local kept = streak.day > 0 and today - streak.day <= 1 + (grace or 0)
	streak.count = if kept then streak.count + 1 else 1
	streak.best = math.max(streak.best, streak.count)
	streak.day = today
	return result, true
end

-- True for a challenge flag ("d<day>:<id>" / "w<week>:<id>") of the record's current day or week.
local function currentFlag(challenges, key)
	local kind, period = string.match(key, "^([dw])(%d+):")
	if not kind then
		return false
	end
	return tonumber(period) == (if kind == "d" then challenges.day else challenges.week)
end

--[[ One visit's totals folded into the record. `snap` is
	{ seconds, stats, spotted, setsPaid, streakPaid, selected, selectionTime, now } plus, all optional:
		claimed        scrap cash this visit has paid out so far (credited by difference, like stats):
		               taken off `owed`
		mints          new copies this visit hands over, { [uid] = copy } (a dealership car): see Ledger.mint
		gained         crates this visit earned so far, by tier (credited by difference, like stats)
		marks          reward crates tied to a mark, { [challenge flag or "streak"] = tier }: added only
		               if the record doesn't hold that mark yet, so two servers can't both grant one
		challengePaid  flags of challenge rewards this visit handed out
		day            the UTC day: moves the challenge day / week forward
		playtime       Config.Collection.Crates.Playtime: grants the playtime crates (needs `day`)
		rules = false  the collection is on, so there are no rule-unlocked cars to look for
		tradeStale     seconds after which a trade this save leads and still holds is undone
		               (Ledger.tradeSweep) ]]
function Ledger.checkpoint(old, visitId, snap, cars)
	local result = Ledger.read(old)
	local previous = if type(result.visits[visitId]) == "table" then result.visits[visitId] else nil
	local credited = if previous then count(previous.seconds) else 0
	result.seconds += math.max(0, snap.seconds - credited)
	-- Stat counters work like seconds: this visit's totals, credited by difference.
	local creditedStats = if previous and type(previous.stats) == "table" then previous.stats else {}
	local visitStats = table.clone(creditedStats)
	for key, amount in snap.stats or {} do
		local before = count(creditedStats[key])
		result.stats[key] = (result.stats[key] or 0) + math.max(0, amount - before)
		visitStats[key] = math.max(before, amount)
	end
	-- So do the crates this visit earned: a retried checkpoint can't hand the same crate over twice.
	local creditedGained = if previous and type(previous.gained) == "table" then previous.gained else {}
	local visitGained = table.clone(creditedGained)
	for tier, amount in snap.gained or {} do
		local before = count(creditedGained[tier])
		result.crates[tier] = (result.crates[tier] or 0) + math.max(0, amount - before)
		visitGained[tier] = math.max(before, amount)
	end
	-- Built on the old entry so that what else it holds (`opened`, see openOnce) survives.
	local visit = if previous then table.clone(previous) else {}
	visit.seconds, visit.seen = math.max(credited, snap.seconds), snap.now
	visit.stats, visit.gained = visitStats, visitGained
	-- Scrap cash this visit has handed to the wallet comes off what the save owes, once.
	local creditedClaim = if previous then count(previous.claimed) else 0
	local claim = math.max(creditedClaim, count(snap.claimed))
	result.owed = math.max(0, result.owed - (claim - creditedClaim))
	visit.claimed = claim
	result.visits[visitId] = visit
	if type(snap.mints) == "table" then
		for uid, item in snap.mints do
			Ledger.mint(result, visitId, uid, item)
		end
	end
	for id in snap.spotted or {} do result.spotted[id] = true end
	for id in snap.setsPaid or {} do result.setsPaid[id] = true end
	local marks = if type(snap.marks) == "table" then snap.marks else {}
	-- The streak's crate goes with the day's paid mark: only the write that moves the mark adds it.
	if marks.streak and count(snap.streakPaid) > result.streak.paid then
		result.crates[marks.streak] = (result.crates[marks.streak] or 0) + 1
	end
	result.streak.paid = math.max(result.streak.paid, count(snap.streakPaid)) -- only moves forward, like streak.day
	if snap.rules ~= false then
		-- Rule cars (collection switched off) become a copy under a uid made from the car's id.
		local fresh = Ledger.unlock({
			seconds = result.seconds, owned = result.owned, stats = result.stats,
			spotted = result.spotted, streakBest = result.streak.best,
		}, cars)
		for _, id in fresh do
			if not result.items["R-" .. id] then
				result.items["R-" .. id] = { c = id, w = PLAIN_WEAR, o = "rule" }
			end
		end
	end
	-- Playtime crates come from the record's total, so they are right whichever server writes. The
	-- day only moves forward, like the streak's. Crates past the daily cap are forfeited.
	local rule = snap.playtime
	if rule and snap.day then
		local earned = Ledger.playCrates(result.seconds, rule)
		local new = earned - result.playCrates
		if snap.day > result.crateDay then
			result.crateDay, result.crateDayCount = snap.day, 0
		end
		local granted = math.max(0, math.min(new, rule.DailyCap - result.crateDayCount))
		if granted > 0 then
			result.crates[rule.Tier] = (result.crates[rule.Tier] or 0) + granted
			result.crateDayCount += granted
		end
		result.playCrates = earned
	end
	-- A challenge crate earned in the last seconds of a day (or week) is often saved after midnight.
	-- It is credited against the record's own period here, before the rollover drops that period's
	-- flags, so it isn't lost; a second server sending the same mark finds the flag or a newer day.
	for key, tier in marks do
		if key ~= "streak" and (snap.challengePaid or {})[key] == true and currentFlag(result.challenges, key)
			and not result.challenges.paid[key] then
			result.crates[tier] = (result.crates[tier] or 0) + 1
			result.challenges.paid[key] = true
		end
	end
	if snap.day then
		Ledger.rollover(result, snap.day)
	end
	-- After the rollover, so a reward paid for a day that has ended isn't carried into the new one.
	for key, on in snap.challengePaid or {} do
		if on == true and type(key) == "string" and currentFlag(result.challenges, key) then
			-- A challenge's crate goes with its flag, once.
			if marks[key] and not result.challenges.paid[key] then
				result.crates[marks[key]] = (result.crates[marks[key]] or 0) + 1
			end
			result.challenges.paid[key] = true
		end
	end
	-- A delayed autosave on a departing server cannot revert a newer equip on another.
	if snap.selectionTime and snap.selectionTime >= (result.selectionTime or 0) then
		result.selected, result.selectionTime = snap.selected, snap.selectionTime
	end
	for id, entry in result.visits do
		if type(entry) ~= "table" or count(entry.seen) < snap.now - 7 * 86400 then result.visits[id] = nil end
	end
	if snap.tradeStale then
		Ledger.tradeSweep(result, snap.now, snap.tradeStale)
	end
	-- Market listings that have run out come back, and void marks older than a day go: the
	-- purchase they refused was given up minutes after it began.
	Ledger.marketSweep(result, snap.now)
	for bid, at in result.marketVoid do
		if at < snap.now - 86400 then result.marketVoid[bid] = nil end
	end
	result.owned = ownedFrom(result.items)
	return result
end

-- The car a roll in [0, 1) lands on. `pool` is CarCatalog.cratePool(tier): { { car, chance } } with
-- the chances in percent. The last entry also catches whatever rounding leaves over.
function Ledger.pick(pool, roll)
	local target, sum = roll * 100, 0
	for _, entry in pool do
		sum += entry.chance
		if target < sum then
			return entry.car
		end
	end
	local last = pool[#pool]
	return last and last.car
end

--[[ Opens up to `amount` crates of one tier on a record made by Ledger.read. `rolls[i]` is what the
	caller drew for crate i before the write: { roll = which car, in [0, 1), uid, w = wear,
	s = Signature, p = paid for, o = origin, t = time }. Each crate adds one copy.
	`cap` = the most copies a record may hold: no more crates are opened than there is room for.
	`duplicateCash` (a table by rarity) switches copies off: a car the record already has pays that
	cash instead of a second copy.
	`earnedOnly` = open only crates that were earned by playing (an account restricted from paid
	random items): the bought ones of the tier stay shut. Otherwise bought crates are opened first,
	so what is left for an account that is restricted later is what it earned.
	Returns { { id, rarity, duplicate, cash, uid, w, s } }, empty when there was nothing to open.
	`duplicate` = the record already had this car (with copies on that is only "one more of these"). ]]
function Ledger.open(record, tierId, amount, rolls, pool, duplicateCash, cap, earnedOnly)
	local have = record.crates[tierId] or 0
	local bought = math.min(have, record.bought[tierId] or 0)
	local openable = if earnedOnly then have - bought else have
	local opening = if #pool > 0 then math.max(0, math.min(count(amount), openable, #rolls)) else 0
	if cap then
		opening = math.max(0, math.min(opening, count(cap) - size(record.items)))
	end
	local results = {}
	for i = 1, opening do
		local drawn = rolls[i]
		local car = Ledger.pick(pool, drawn.roll)
		local duplicate = record.owned[car.id] == true
		local result = { id = car.id, rarity = car.rarity, duplicate = duplicate, cash = 0 }
		if duplicate and duplicateCash then
			result.cash = duplicateCash[car.rarity] or 0
		elseif type(drawn.uid) == "string" and not record.items[drawn.uid] then
			local copy = copyOf({ c = car.id, w = drawn.w, s = drawn.s, p = drawn.p, o = drawn.o, t = drawn.t })
			record.items[drawn.uid] = copy
			record.owned[car.id] = true
			result.uid = drawn.uid
			-- With copies off the condition is never shown, so it isn't reported either.
			if not duplicateCash then
				result.w, result.s = copy.w, copy.s == true
			end
		end
		table.insert(results, result)
	end
	if opening > 0 then
		record.crates[tierId] = have - opening
		record.stats.crates = (record.stats.crates or 0) + opening
		if not earnedOnly then
			local left = bought - opening
			record.bought[tierId] = if left > 0 then left else nil
		end
	end
	return results
end

-- Ledger.open that can be asked twice. `seq` numbers this visit's opens; the result is kept in the
-- visit's entry, so when a write landed but reported a failure, the retry (or the player's next
-- try, which reuses the number) gets that open back instead of opening more crates.
-- Call it after Ledger.checkpoint. Returns { seq, tier, results }.
function Ledger.openOnce(record, visitId, seq, tierId, amount, rolls, pool, duplicateCash, cap, earnedOnly)
	local visit = visitOf(record, visitId)
	local last = visit.opened
	if type(last) == "table" and last.seq == seq and type(last.results) == "table" then
		return last
	end
	local opened = { seq = seq, tier = tierId, results = Ledger.open(record, tierId, amount, rolls, pool, duplicateCash, cap, earnedOnly) }
	if #opened.results > 0 then
		visit.opened = opened
	end
	return opened
end

--[[ Scraps copies for cash. `uids` are the copies asked for; `valueOf(copy)` is what one pays.
	A uid the record doesn't hold is skipped, and so is the last copy of the equipped car (the
	player would be driving a car they no longer have). Returns { cash, count, cars = { car id } }. ]]
function Ledger.scrap(record, uids, valueOf)
	local out = { cash = 0, count = 0, cars = {} }
	for _, uid in uids do
		local item = if type(uid) == "string" then record.items[uid] else nil
		if item and not item.b and not (record.selected == item.c and Ledger.copyCount(record, item.c) <= 1) then
			record.items[uid] = nil
			out.cash += count(valueOf(item))
			out.count += 1
			table.insert(out.cars, item.c)
		end
	end
	record.owned = ownedFrom(record.items)
	return out
end

--[[ Ledger.scrap that can be asked twice, like openOnce: the visit keeps its last scrap under `seq`.
	The cash is not handed over here: it is added to `owed`, which stays in the save until a session
	has paid it into the wallet and said so (`snap.claimed`). So a player who leaves while the write
	is in flight, or whose write landed but reported a failure, is paid by the next write or the next
	visit instead of losing the cash with the car.
	Call it after Ledger.checkpoint. Returns { seq, cash, count, cars }. ]]
function Ledger.scrapOnce(record, visitId, seq, uids, valueOf)
	local visit = visitOf(record, visitId)
	local last = visit.scrapped
	if type(last) == "table" and last.seq == seq then
		return last
	end
	local scrapped = Ledger.scrap(record, uids, valueOf)
	scrapped.seq = seq
	if scrapped.count > 0 then
		visit.scrapped = scrapped
		record.owed = count(record.owed) + scrapped.cash
	end
	return scrapped
end

--[[ A trade-up contract: the copies `uids` leave and one new copy arrives under `outUid`, in one
	step. `resolve(inputs)` is the caller's pure rule (CarTradeUp, with the roll it drew beforehand):
	given the record's own copies for those uids, in order, it returns the new copy or nil when they
	don't make a contract. Nothing changes unless everything holds: every uid is a different copy the
	record has, and the equipped car keeps at least one copy.
	Returns { ok, id, uid, w, s, duplicate, used = { car ids } }; ok = false leaves the record alone. ]]
function Ledger.tradeUp(record, uids, outUid, resolve)
	local inputs, seen = {}, {}
	for _, uid in uids do
		local item = if type(uid) == "string" then record.items[uid] else nil
		if not item or seen[uid] or item.b then
			return { ok = false }
		end
		seen[uid] = true
		table.insert(inputs, item)
	end
	if type(outUid) ~= "string" or record.items[outUid] then
		return { ok = false }
	end
	if record.selected then
		local leaving = 0
		for _, item in inputs do
			if item.c == record.selected then
				leaving += 1
			end
		end
		if leaving > 0 and Ledger.copyCount(record, record.selected) - leaving < 1 then
			return { ok = false, driving = true }
		end
	end
	local out = copyOf(resolve(inputs))
	if not out then
		return { ok = false }
	end
	local used = {}
	for _, uid in uids do
		table.insert(used, record.items[uid].c)
		record.items[uid] = nil
	end
	local duplicate = Ledger.copyCount(record, out.c) > 0
	record.items[outUid] = out
	record.owned = ownedFrom(record.items)
	record.stats.tradeups = (record.stats.tradeups or 0) + 1
	return { ok = true, id = out.c, uid = outUid, w = out.w, s = out.s == true, duplicate = duplicate, used = used }
end

-- Ledger.tradeUp that can be asked twice, like openOnce: the visit keeps its last contract under
-- `seq`, so a write that landed but reported a failure is delivered by whichever write brings it back.
-- Call it after Ledger.checkpoint. Returns the contract's result with `seq`.
function Ledger.tradeUpOnce(record, visitId, seq, uids, outUid, resolve)
	local visit = visitOf(record, visitId)
	local last = visit.traded
	if type(last) == "table" and last.seq == seq then
		return last
	end
	local traded = Ledger.tradeUp(record, uids, outUid, resolve)
	traded.seq = seq
	if traded.ok then
		visit.traded = traded
	end
	return traded
end

--[[ Trading. A trade moves copies between TWO saves, and no write covers both, so it is a handoff
	in steps under one trade id. One player is the LEAD (their save decides), the other FOLLOWS:

	  1. tradeHold on the lead's save, then on the follower's: each save checks its own copies and
	     sets them aside in `trades[id]` (state "held") with a note of what it is to receive.
	  2. tradeCommit on the lead's save: THE decision. Its held copies are dropped, the received ones
	     arrive, and the entry stays as "done" so the follower can still be told.
	  3. tradeCommit on the follower's save, then tradeAck on the lead's (the "done" note goes).

	If anything stops in between, the lead's save is the one truth (tradeVerdict reads it):
	  held  not decided yet. Once it is old (`stale`) anyone may undo it there, atomically.
	  done  the follower must commit too.
	  gone  it was undone (or never held): the follower takes its own copies back (tradeVoid).
	A follower never undoes by itself, and a "done" note is only removed after the follower has
	let go of its side, so the two saves can never disagree about who has a copy.

	Received copies get NEW uids (`deal.get` is keyed by them): uids such as "L-<car>" of a migrated
	save are the same in every save. Each function changes only the record it is given and gives the
	same answer for the same record, so all of them are safe inside UpdateAsync and safe to ask twice. ]]

-- { { c, w, s } } of a map of copies, in uid order (the same list on every server).
local function brief(map)
	local uids = {}
	for uid in map do
		table.insert(uids, uid)
	end
	table.sort(uids)
	local out = {}
	for _, uid in uids do
		local item = map[uid]
		table.insert(out, { c = item.c, w = item.w, s = item.s })
	end
	return out
end

-- A free key for a copy coming (back) into `items`.
local function freeUid(items, uid)
	while items[uid] do
		uid ..= "x"
	end
	return uid
end

--[[ Step 1, on either save. `deal` = {
		role = "lead" | "follow", with = the other player's user id, t = now, day = the UTC day,
		give = { [uid] = { c, w, s, p } }  the copies this save hands over, as the trade screen showed
		                                them: one that has changed or left refuses the whole trade
		get  = { [new uid] = copy }     what it is to receive
		limits = { cap, daily, minSeconds }  all optional
	}
	Returns { ok } or { ok = false, why }: "pending" (an earlier trade isn't finished), "playtime",
	"daily", "gone", "hold" (a copy on hold), "bound" (an owner copy), "driving" (the equipped car's last copy), "full", "empty". ]]
function Ledger.tradeHold(record, id, deal)
	local existing = record.trades[id]
	if existing then
		-- Asked again after a write that landed but reported a failure.
		local same = type(existing) == "table" and existing.st == "held" and existing.role == deal.role and existing.with == deal.with
		return { ok = same, again = true, why = if same then nil else "pending" }
	end
	for _, entry in record.trades do
		if type(entry) == "table" and entry.st == "held" then
			return { ok = false, why = "pending" }
		end
	end
	local limits = if type(deal.limits) == "table" then deal.limits else {}
	if limits.minSeconds and record.seconds < limits.minSeconds then
		return { ok = false, why = "playtime" }
	end
	if limits.daily and deal.day and record.tradeDay >= deal.day and record.tradeDayCount >= limits.daily then
		return { ok = false, why = "daily" }
	end
	local giving, perCar = 0, {}
	for uid, expected in deal.give do
		local item = if type(uid) == "string" then record.items[uid] else nil
		if not item or type(expected) ~= "table" or item.c ~= expected.c or item.w ~= expected.w
			or (item.s == true) ~= (expected.s == true) or (item.p == true) ~= (expected.p == true) then
			return { ok = false, why = "gone" }
		end
		if item.h and item.h > deal.t then
			return { ok = false, why = "hold" }
		end
		if item.b then
			return { ok = false, why = "bound" }
		end
		giving += 1
		perCar[item.c] = (perCar[item.c] or 0) + 1
	end
	local get = copies(deal.get)
	local getting = size(get)
	if giving + getting < 1 then
		return { ok = false, why = "empty" }
	end
	local driven = record.selected
	if driven and perCar[driven] and Ledger.copyCount(record, driven) - perCar[driven] < 1 then
		return { ok = false, why = "driving" }
	end
	if limits.cap and size(record.items) - giving + getting > limits.cap then
		return { ok = false, why = "full" }
	end
	local give = {}
	for uid in deal.give do
		give[uid] = record.items[uid]
		record.items[uid] = nil
	end
	record.trades[id] = { role = deal.role, st = "held", with = deal.with, t = deal.t, give = give, get = get }
	record.owned = ownedFrom(record.items)
	return { ok = true }
end

--[[ Steps 2 and 3: a held trade goes through on this save. The set-aside copies are gone for good
	and the received ones arrive, marked as traded (`o`), on hold for `opts.relock` seconds (`h`)
	and counted as paid for (`p`): what was given for them may have been bought, so the paid random
	item rules must cover whatever they are turned into next (a trade-up contract).
	The lead's entry stays as a "done" note; the follower's entry goes.
	The history row keeps the other player's user id only, never a name (a name can change or be
	moderated later), and rows older than `opts.logAge` seconds are dropped.
	`opts` = { now, day, relock, logSize, logAge }.
	Returns { ok, got = { { uid, c, w, s } }, gave = { { c, w, s } }, with }, or
	{ ok = true, again = true } for the lead's "done" note, or { ok = false, gone = true } when the
	save holds nothing under this id (already finished, or undone). ]]
function Ledger.tradeCommit(record, id, opts)
	local entry = record.trades[id]
	if type(entry) ~= "table" then
		return { ok = false, gone = true }
	end
	if entry.st == "done" then
		return { ok = true, again = true }
	end
	if entry.st ~= "held" then
		return { ok = false }
	end
	local arriving = entry.get or {}
	local uids = {}
	for uid in arriving do
		table.insert(uids, uid)
	end
	table.sort(uids)
	local got = {}
	for _, uid in uids do
		local copy = table.clone(arriving[uid])
		copy.o, copy.t, copy.p = "trade", opts.now, true
		copy.h = if opts.relock and opts.relock > 0 then opts.now + opts.relock else nil
		local key = freeUid(record.items, uid)
		record.items[key] = copy
		table.insert(got, { uid = key, c = copy.c, w = copy.w, s = copy.s == true })
	end
	local gave = brief(entry.give or {})
	-- The history, newest first.
	local log = { { t = opts.now, w = entry.with, g = gave, r = brief(arriving) } }
	local keep = math.max(1, count(opts.logSize))
	for _, row in record.tradeLog do
		if #log >= keep then
			break
		end
		if type(row) == "table" and not (opts.logAge and count(row.t) < opts.now - opts.logAge) then
			table.insert(log, row)
		end
	end
	record.tradeLog = log
	-- The day's count only moves forward, like the streak's day.
	if opts.day and opts.day > record.tradeDay then
		record.tradeDay, record.tradeDayCount = opts.day, 0
	end
	record.tradeDayCount += 1
	record.stats.trades = (record.stats.trades or 0) + 1
	if entry.role == "lead" then
		record.trades[id] = { role = "lead", st = "done", with = entry.with, t = opts.now }
	else
		record.trades[id] = nil
	end
	record.owned = ownedFrom(record.items)
	return { ok = true, got = got, gave = gave, with = entry.with }
end

-- Undoes a held trade on this save: its copies come back. Only ever called on the lead's save, or
-- on the follower's once the lead's save says the trade is gone. A "done" note can't be undone.
-- Returns { ok, back = how many copies returned }.
function Ledger.tradeVoid(record, id)
	local entry = record.trades[id]
	if type(entry) ~= "table" then
		return { ok = true, back = 0, gone = true }
	end
	if entry.st ~= "held" then
		return { ok = false, done = entry.st == "done" }
	end
	local back = 0
	for uid, copy in entry.give or {} do
		record.items[freeUid(record.items, uid)] = copy
		back += 1
	end
	record.trades[id] = nil
	record.owned = ownedFrom(record.items)
	return { ok = true, back = back }
end

--[[ What the LEAD's save says about a trade: "done", "void" or "wait" (held and not old yet). A held
	trade that is `stale` seconds old is undone here and now, which is what makes "void" final: the
	lead's commit can't land any more. Returns (verdict, whether the record changed). ]]
function Ledger.tradeVerdict(record, id, now, stale)
	local entry = record.trades[id]
	if type(entry) ~= "table" then
		return "void", false
	end
	if entry.st == "done" then
		return "done", false
	end
	if entry.st == "held" and entry.role == "lead" and now - count(entry.t) >= stale then
		Ledger.tradeVoid(record, id)
		return "void", true
	end
	return "wait", false
end

-- The follower has let go of its side: the lead's "done" note can go. Returns whether it did.
function Ledger.tradeAck(record, id)
	local entry = record.trades[id]
	if type(entry) == "table" and entry.role == "lead" and entry.st == "done" then
		record.trades[id] = nil
		return true
	end
	return false
end

-- Undoes every trade this save LEADS and has held for `stale` seconds: the server running it died,
-- or lost the save. (A trade it follows waits for the lead's verdict instead.) Returns how many.
function Ledger.tradeSweep(record, now, stale)
	local old = {}
	for id, entry in record.trades do
		if type(entry) == "table" and entry.st == "held" and entry.role == "lead" and now - count(entry.t) >= stale then
			table.insert(old, id)
		end
	end
	for _, id in old do
		Ledger.tradeVoid(record, id)
	end
	return #old
end

--[[ The Cash market. A listed copy leaves `items` and waits in `listings[id]` in its SELLER's save;
	a server-wide index (GarageMarket) only says which listings exist, and is never trusted.

	A purchase is two saves, and no write covers both, so it is a handoff under one purchase id:

	  1. marketBuyNote on the buyer's save (their cash is already taken): "I am buying listing L".
	  2. marketSell on the seller's save: THE decision. The listing goes, a `sold` note stays for
	     the buyer, and the price less the fee is added to `owed` (paid to the seller by their next
	     write, like scrap cash).
	  3. marketBuyTake on the buyer's save (the copy arrives under a new uid, the note goes), then
	     marketAck on the seller's (the `sold` note goes).

	If anything stops in between, the seller's save is the one truth (marketVerdict reads it):
	  done  its `sold` note names this purchase: the buyer takes the copy.
	  void  the listing is gone (sold to someone else, cancelled, run out), or this purchase was
	        declared void there: the buyer's cash is owed back (marketBuyRefund).
	  wait  the listing is still up and the purchase is young: step 2 may still be on its way. Once
	        it is `stale` the verdict writes a void mark, and marketSell refuses that purchase id.
	A buyer's note is only ever removed by taking the copy or by a refund that follows a "void", and
	a `sold` note only after the buyer's save has let go, so cash and copy can't both be kept.

	Each function changes only the record it is given and gives the same answer for the same
	record, so all of them are safe inside UpdateAsync and safe to ask twice. ]]

-- A listing this version can read.
local function listed(entry)
	return type(entry) == "table" and type(entry.c) == "table" and type(entry.c.c) == "string"
end

-- The player's own recent sales and purchases, newest first.
local function marketRow(record, row, keep)
	local log = { row }
	for _, old in record.marketLog do
		if #log >= math.max(1, count(keep)) then
			break
		end
		if type(old) == "table" then
			table.insert(log, old)
		end
	end
	record.marketLog = log
end

--[[ Puts the copy `uid` up for sale as listing `id`. `expected` = { c, w, s } is the copy as the
	seller saw it: one that has changed or left is refused. `opts` = { price, now, expires, max }.
	Returns { ok } or { ok = false, why }: "gone", "hold" (it arrived in a trade and is on hold),
	"driving" (the equipped car's last copy), "max" (too many listings). ]]
function Ledger.marketList(record, id, uid, expected, opts)
	if type(id) ~= "string" or type(uid) ~= "string" then
		return { ok = false, why = "gone" }
	end
	local existing = record.listings[id]
	if existing ~= nil then
		-- Asked again after a write that landed but reported a failure.
		local same = listed(existing) and existing.u == uid
		return { ok = same, again = true, why = if same then nil else "gone" }
	end
	local item = record.items[uid]
	if not item or type(expected) ~= "table" or item.c ~= expected.c or item.w ~= expected.w
		or (item.s == true) ~= (expected.s == true) then
		return { ok = false, why = "gone" }
	end
	if item.h and item.h > opts.now then
		return { ok = false, why = "hold" }
	end
	if item.b then
		return { ok = false, why = "bound" }
	end
	if record.selected == item.c and Ledger.copyCount(record, item.c) <= 1 then
		return { ok = false, why = "driving" }
	end
	if opts.max and size(record.listings) >= opts.max then
		return { ok = false, why = "max" }
	end
	record.items[uid] = nil
	record.listings[id] = { c = item, u = uid, p = count(opts.price), t = opts.now, x = opts.expires }
	record.owned = ownedFrom(record.items)
	return { ok = true }
end

-- Takes a listing down: its copy comes back. Returns { ok, uid, c = car id }, or
-- { ok = false, gone = true } when the save holds no such listing (sold, or already back).
function Ledger.marketCancel(record, id)
	local entry = record.listings[id]
	if entry == nil then
		return { ok = false, gone = true }
	end
	if not listed(entry) then
		return { ok = false } -- written by a newer server: left alone
	end
	local uid = freeUid(record.items, if type(entry.u) == "string" then entry.u else id)
	record.items[uid] = entry.c
	record.listings[id] = nil
	record.owned = ownedFrom(record.items)
	return { ok = true, uid = uid, c = entry.c.c }
end

-- Every listing that has run out comes back. Returns their ids, in order.
function Ledger.marketSweep(record, now)
	local old = {}
	for id, entry in record.listings do
		if listed(entry) and count(entry.x) > 0 and now >= entry.x then
			table.insert(old, id)
		end
	end
	table.sort(old)
	for _, id in old do
		Ledger.marketCancel(record, id)
	end
	return old
end

--[[ Step 2, on the SELLER's save: purchase `bid` buys listing `id`. `opts` = { buyer = user id,
	price = what the buyer was shown and has paid, fee, now, logSize }.
	Returns { ok, copy = { c, w, s }, price, net } (and again = true when this purchase had already
	gone through), or { ok = false, why }: "gone" (sold, cancelled or run out), "price" (it isn't
	listed at that price), "void" (this purchase was given up on). ]]
function Ledger.marketSell(record, id, bid, opts)
	local note = record.sold[id]
	if type(note) == "table" then
		if note.bid == bid then
			return { ok = true, again = true, copy = note.c, price = note.p }
		end
		return { ok = false, why = "gone" }
	end
	if type(bid) ~= "string" or record.marketVoid[bid] then
		return { ok = false, why = "void" }
	end
	local entry = record.listings[id]
	if not listed(entry) or (count(entry.x) > 0 and opts.now >= entry.x) then
		return { ok = false, why = "gone" }
	end
	if entry.p ~= opts.price then
		return { ok = false, why = "price" }
	end
	local copy = { c = entry.c.c, w = entry.c.w, s = entry.c.s }
	local net = math.max(0, entry.p - count(opts.fee))
	record.listings[id] = nil
	record.sold[id] = { bid = bid, b = opts.buyer, p = entry.p, t = opts.now, c = copy }
	record.owed = count(record.owed) + net
	marketRow(record, { k = "sold", t = opts.now, c = copy.c, w = copy.w, s = copy.s, p = entry.p, n = net }, opts.logSize)
	record.stats.sales = (record.stats.sales or 0) + 1
	return { ok = true, copy = copy, price = entry.p, net = net }
end

--[[ What the SELLER's save says about purchase `bid` of listing `id`, which began at `began`:
	"done" (with the copy), "void" or "wait". A purchase the save knows nothing about while the
	listing is still up is void once it is `stale` seconds old, and that is written down here and
	now so that step 2 can't land afterwards. Returns (verdict, whether the record changed, copy). ]]
function Ledger.marketVerdict(record, id, bid, now, began, stale)
	local note = record.sold[id]
	if type(note) == "table" and note.bid == bid then
		return "done", false, note.c
	end
	if record.marketVoid[bid] then
		return "void", false, nil
	end
	-- Gone for good: a listing id is never used twice, so step 2 can't find it any more either.
	if record.listings[id] == nil then
		return "void", false, nil
	end
	if now - count(began) >= stale then
		record.marketVoid[bid] = now
		return "void", true, nil
	end
	return "wait", false, nil
end

-- The buyer has the copy: the seller's `sold` note can go. Returns whether it did.
function Ledger.marketAck(record, id, bid)
	local note = record.sold[id]
	if type(note) == "table" and note.bid == bid then
		record.sold[id] = nil
		return true
	end
	return false
end

--[[ Step 1, on the BUYER's save. `note` = { lid = listing id, s = seller's user id, p = price paid,
	c = car id, t = now }; `limits` = { day, daily, cap, pending }, all optional.
	Returns { ok } or { ok = false, why }: "pending" (too many purchases still being finished),
	"daily", "full" (no room in the garage, counting the cars on their way). ]]
function Ledger.marketBuyNote(record, bid, note, limits)
	if type(bid) ~= "string" or type(note) ~= "table" then
		return { ok = false, why = "gone" }
	end
	if record.buys[bid] ~= nil then
		return { ok = true, again = true }
	end
	if record.marketVoid[bid] then
		return { ok = false, why = "void" } -- its cash has already been handed back (marketBuyBack)
	end
	limits = if type(limits) == "table" then limits else {}
	if limits.pending and size(record.buys) >= limits.pending then
		return { ok = false, why = "pending" }
	end
	if limits.daily and limits.day and record.buyDay >= limits.day and record.buyDayCount >= limits.daily then
		return { ok = false, why = "daily" }
	end
	if limits.cap and size(record.items) + size(record.buys) + 1 > limits.cap then
		return { ok = false, why = "full" }
	end
	-- The day's count only moves forward, like the streak's day.
	if limits.day and limits.day > record.buyDay then
		record.buyDay, record.buyDayCount = limits.day, 0
	end
	record.buyDayCount += 1
	record.buys[bid] = { lid = note.lid, s = note.s, p = count(note.p), c = note.c, t = count(note.t) }
	return { ok = true }
end

--[[ Step 3, on the buyer's save: the copy the seller's save handed over arrives under `uid` (or a
	free one), bought (`o`), paid for (`p`) and on hold for `opts.relock` seconds like a traded car,
	so it can't be flipped or passed along at once. `opts` = { now, relock, logSize }.
	Returns { ok, uid, c, w, s, p = price }, or { ok = false, gone = true } when the save holds no
	such purchase (it has already arrived, or was refunded). ]]
function Ledger.marketBuyTake(record, bid, copy, uid, opts)
	local note = record.buys[bid]
	if type(note) ~= "table" then
		return { ok = false, gone = true }
	end
	local item = if type(copy) == "table" then copyOf({
		c = copy.c, w = copy.w, s = copy.s, o = "market", p = true, t = opts.now,
		h = if opts.relock and opts.relock > 0 then opts.now + opts.relock else nil,
	}) else nil
	if not item or type(uid) ~= "string" then
		return { ok = false }
	end
	local key = freeUid(record.items, uid)
	record.items[key] = item
	record.buys[bid] = nil
	record.owned = ownedFrom(record.items)
	marketRow(record, { k = "bought", t = opts.now, c = item.c, w = item.w, s = item.s, p = count(note.p) }, opts.logSize)
	record.stats.buys = (record.stats.buys or 0) + 1
	return { ok = true, uid = key, c = item.c, w = item.w, s = item.s == true, p = count(note.p) }
end

--[[ The purchase is void: its cash is owed back (paid by the next write, like scrap cash).
	Returns { ok, cash, c = car id } or { ok = false, gone = true }.
	With `now`, the buyer's save also remembers for a day that this purchase's cash went back (the
	same `marketVoid` marks a seller's save keeps: purchase ids are unique, and nobody buys their own
	listing), so marketBuyBack can't pay it a second time. A note whose mark is already there is
	removed without paying. ]]
function Ledger.marketBuyRefund(record, bid, now)
	local note = record.buys[bid]
	if type(note) ~= "table" then
		return { ok = false, gone = true }
	end
	record.buys[bid] = nil
	if record.marketVoid[bid] then
		return { ok = true, again = true, cash = 0, c = note.c }
	end
	record.owed = count(record.owed) + count(note.p)
	if type(now) == "number" then
		record.marketVoid[bid] = now
	end
	return { ok = true, cash = count(note.p), c = note.c }
end

--[[ On the buyer's save: purchase `bid` took `price` out of the wallet and then never reached the
	seller's save (step 1 couldn't be confirmed, or was refused after the player had left). The cash
	is owed back exactly once, whether or not the note was written: a note is removed, and a mark
	(`marketVoid[bid]`, kept a day) makes asking again, a late marketBuyRefund and a late
	marketBuyNote all pay nothing more. Never call it for a purchase whose step 2 may have run:
	that one is settled by the seller's save (marketVerdict).
	Returns { ok, cash } (again = true when it had already been done). ]]
function Ledger.marketBuyBack(record, bid, price, now)
	if type(bid) ~= "string" or type(now) ~= "number" then
		return { ok = false }
	end
	if record.marketVoid[bid] then
		record.buys[bid] = nil
		return { ok = true, again = true, cash = 0 }
	end
	local note = record.buys[bid]
	local cash = if type(note) == "table" then count(note.p) else count(price)
	record.buys[bid] = nil
	record.marketVoid[bid] = now
	record.owed = count(record.owed) + cash
	return { ok = true, cash = cash }
end

-- One crate purchase (Robux or cash). Returns false when this purchase id was already granted. Only the
-- newest `maxReceipts` ids are kept: Roblox stops resending a receipt once it has been acknowledged.
-- `free` = a gift written under an id so it lands once (a pass's daily crate): it isn't counted as bought.
function Ledger.purchase(record, purchaseId, tierId, now, maxReceipts, free)
	if record.receipts[purchaseId] then
		return false
	end
	record.receipts[purchaseId] = now
	record.crates[tierId] = (record.crates[tierId] or 0) + 1
	if not free then
		record.bought[tierId] = (record.bought[tierId] or 0) + 1
	end
	local others = {}
	for id in record.receipts do
		if id ~= purchaseId then
			table.insert(others, id)
		end
	end
	-- Oldest first; the id breaks ties so every server prunes the same ones.
	table.sort(others, function(a, b)
		local ta, tb = record.receipts[a], record.receipts[b]
		if ta ~= tb then
			return ta < tb
		end
		return a < b
	end)
	for i = 1, #others + 1 - math.max(1, maxReceipts) do
		record.receipts[others[i]] = nil
	end
	return true
end

-- `amount` entries of `pool`, chosen by `seed` alone and returned in pool order: every server picks
-- the same challenges for the same day. Plain arithmetic instead of Random keeps this pure, and
-- every product stays below 2^53, so it is exact everywhere.
function Ledger.challenges(pool, amount, seed)
	-- Neighbouring seeds (today and tomorrow) must not give neighbouring picks, which a linear
	-- generator alone would: square the seed a few times first.
	local MIX = 94906249 -- a prime whose square still fits in a double
	local mixed = count(math.abs(seed)) % MIX
	for round = 1, 3 do
		mixed = (mixed * mixed + round * 7919 + 1) % MIX
	end
	local MODULUS = 2147483647
	local state = mixed % (MODULUS - 1) + 1
	local function step()
		state = (state * 48271) % MODULUS -- Lehmer generator
		return state
	end
	local total = #pool
	local order = table.create(total)
	for i = 1, total do
		order[i] = i
	end
	local taking = math.min(count(amount), total)
	local chosen = {}
	for i = 1, taking do
		local j = i + step() % (total - i + 1)
		order[i], order[j] = order[j], order[i]
		chosen[order[i]] = true
	end
	local out = {}
	for i, entry in pool do
		if chosen[i] then
			table.insert(out, entry)
		end
	end
	return out
end

-- How far a challenge is: its lifetime counter now (`totals`: { honks, ..., seconds }) minus the same
-- counter when the day or week started (`base`), from 0 to the goal. `stat = "minutes"` counts playtime.
function Ledger.progress(challenge, totals, base)
	local value
	if challenge.stat == "minutes" then
		value = ((totals.seconds or 0) - (base.seconds or 0)) // 60
	else
		value = (totals[challenge.stat] or 0) - (base[challenge.stat] or 0)
	end
	return math.max(0, math.min(challenge.goal, value))
end

return Ledger
