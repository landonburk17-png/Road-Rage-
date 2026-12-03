--[[ Pure save transforms for the car collection: no Roblox services, so `luau tests/garage-ledger.luau`
	can run it.

	The record is written with UpdateAsync and is built to survive two servers holding the same
	player for a moment (a teleport, a rejoin racing the old server's last save) without a session lock:
	  * playtime and stat counters are credited per VISIT. A checkpoint carries this visit's totals;
	    retrying one, including after an ambiguous write failure, credits only the difference.
	  * owned cars, spotted cars and paid set rewards are sets that only ever grow (a union).
	  * the daily streak only moves forward inside `daily`, which the load runs once per UTC day. ]]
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
	data.owned = if type(old.owned) == "table" then table.clone(old.owned) else {}
	data.visits = if type(old.visits) == "table" then table.clone(old.visits) else {}
	data.stats = counters(old.stats)
	data.spotted = flags(old.spotted)
	data.setsPaid = flags(old.setsPaid)
	local streak = if type(old.streak) == "table" then old.streak else {}
	-- paid = the last day whose streak cash was handed over (it can trail `day` if the player left mid-load).
	data.streak = { day = count(streak.day), count = count(streak.count), best = count(streak.best), paid = count(streak.paid) }
	return data
end

-- Sets whose every car is owned: { [setId] = true }, and how many.
function Ledger.completedSets(owned, cars)
	local missing, seen = {}, {}
	for _, car in cars do
		if car.set then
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
function Ledger.daily(old, today, grace)
	local result = Ledger.read(old)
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

function Ledger.checkpoint(old, visitId, snap, cars)
	local result = Ledger.read(old)
	local previous = result.visits[visitId]
	local credited = if previous then previous.seconds else 0
	result.seconds += math.max(0, snap.seconds - credited)
	-- Stat counters work like seconds: this visit's totals, credited by difference.
	local creditedStats = if previous and type(previous.stats) == "table" then previous.stats else {}
	local visitStats = table.clone(creditedStats)
	for key, amount in snap.stats or {} do
		local before = count(creditedStats[key])
		result.stats[key] = (result.stats[key] or 0) + math.max(0, amount - before)
		visitStats[key] = math.max(before, amount)
	end
	result.visits[visitId] = { seconds = math.max(credited, snap.seconds), seen = snap.now, stats = visitStats }
	for id in snap.owned do result.owned[id] = true end
	for id in snap.spotted or {} do result.spotted[id] = true end
	for id in snap.setsPaid or {} do result.setsPaid[id] = true end
	result.streak.paid = math.max(result.streak.paid, count(snap.streakPaid)) -- only moves forward, like streak.day
	Ledger.unlock({
		seconds = result.seconds, owned = result.owned, stats = result.stats,
		spotted = result.spotted, streakBest = result.streak.best,
	}, cars)
	-- A delayed autosave on a departing server cannot revert a newer equip on another.
	if snap.selectionTime and snap.selectionTime >= (result.selectionTime or 0) then
		result.selected, result.selectionTime = snap.selected, snap.selectionTime
	end
	for id, visit in result.visits do
		if visit.seen < snap.now - 7 * 86400 then result.visits[id] = nil end
	end
	return result
end

return Ledger
