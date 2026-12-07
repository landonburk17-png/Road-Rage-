--[[ Run with 'luau tests/garage-ledger.luau' from the project root. ]]
local Ledger = require("../src/server/Services/GarageLedger")
local cars = { { id = "Buggy", minutes = 3 }, { id = "Van", minutes = 10 }, { id = "Pass" } }
-- `owned` = cars this visit hands over as new copies (mints), under a uid made from the visit and car.
local function visit(old, id, seconds, owned, selected, selectionTime)
	local mints = {}
	for car in owned or {} do
		mints[id .. "-" .. car] = { c = car, w = 0.25 }
	end
	return Ledger.checkpoint(old, id, {
		seconds = seconds, mints = mints, selected = selected, selectionTime = selectionTime, now = 3600,
	}, cars)
end

local first = visit(nil, "A", 179)
assert(first.seconds == 179 and not first.owned.Buggy)
local again = visit(first, "A", 179)
assert(again.seconds == 179)
local unlocked = visit(again, "B", 1, { Pass = true }, "Buggy", 300)
assert(unlocked.seconds == 180 and unlocked.owned.Buggy and unlocked.owned.Pass)
local late = visit(unlocked, "A", 182, {}, "Starter", 100)
assert(late.seconds == 183 and late.selected == "Buggy" and late.owned.Pass)
local rejoin = visit(late, "C", 417, {}, "Van", 400)
assert(rejoin.seconds == 600 and rejoin.owned.Van and rejoin.selected == "Van")
local earlier = visit(rejoin, "C", 350)
assert(earlier.seconds == 600 and earlier.selected == "Van")
local old = { owned = { OldCar = true }, selected = "OldCar", future = "keep" }
local migrated = visit(old, "D", 600)
assert(migrated.owned.OldCar and migrated.owned.Van and migrated.future == "keep")
assert(not migrated.owned.Pass and not old.owned.Van)
assert(Ledger.read(false).seconds == 0)

-- Collection rules: playtime, stats, streak, spotting, sets and collection size, chained.
local book = {
	{ id = "Time", minutes = 1, set = "A" }, { id = "Honk", stat = { key = "honks", goal = 10 }, set = "A" },
	{ id = "Streak", streak = 3, set = "B" }, { id = "Spot", spots = 2, set = "B" },
	{ id = "Sets", sets = 1, set = "C" }, { id = "Many", cars = 4, set = "C" },
}
local view = { seconds = 60, owned = {}, stats = { honks = 10 }, spotted = {}, streakBest = 0 }
local fresh = Ledger.unlock(view, book)
assert(view.owned.Time and view.owned.Honk and view.owned.Sets and not view.owned.Many and #fresh == 3)
view.streakBest = 3
Ledger.unlock(view, book)
assert(view.owned.Streak and view.owned.Many and not view.owned.Spot)
local done, doneCount = Ledger.completedSets(view.owned, book)
assert(done.A and done.C and not done.B and doneCount == 2)

-- Daily check-in: once per day, one day of grace, then a reset that keeps the best streak.
local d1, c1 = Ledger.daily(nil, 100, 1)
assert(c1 and d1.streak.count == 1)
local d2, c2 = Ledger.daily(d1, 100, 1)
assert(not c2 and d2.streak.count == 1)
local d3 = Ledger.daily(d2, 101, 1)
local d4 = Ledger.daily(d3, 103, 1)
assert(d4.streak.count == 3 and d4.streak.best == 3)
local d5 = Ledger.daily(d4, 106, 1)
assert(d5.streak.count == 1 and d5.streak.best == 3 and d5.streak.day == 106 and d5.streak.paid == 0)

-- Stat counters are credited per visit, like seconds; spotted cars are a union.
local s1 = Ledger.checkpoint(d5, "A", { seconds = 5, owned = {}, now = 3600, stats = { honks = 4 }, spotted = { X = true }, streakPaid = 106 }, book)
assert(s1.stats.honks == 4 and s1.spotted.X and s1.streak.best == 3 and s1.owned.Streak and s1.streak.paid == 106)
local s2 = Ledger.checkpoint(s1, "A", { seconds = 5, owned = {}, now = 3600, stats = { honks = 4 } }, book)
assert(s2.stats.honks == 4 and s2.spotted.X and s2.streak.paid == 106)
local s3 = Ledger.checkpoint(s2, "B", { seconds = 1, owned = {}, now = 3600, stats = { honks = 6 }, spotted = { Y = true } }, book)
assert(s3.stats.honks == 10 and s3.owned.Honk and s3.owned.Spot)
-- Crates, challenges and receipts (collection on: `rules = false`, so no rule cars are looked for).
local ruled = Ledger.checkpoint(nil, "A", { seconds = 600, owned = {}, now = 3600, rules = false }, cars)
assert(ruled.seconds == 600 and not ruled.owned.Buggy)

-- Weeks start on Monday (day 4 was the first one).
assert(Ledger.week(3) == 0 and Ledger.week(4) == 1 and Ledger.week(10) == 1 and Ledger.week(11) == 2)

-- Playtime crates: the first at `First` seconds, then one every `Every`, at most `DailyCap` a day.
local rule = { Tier = "Commuter", First = 180, Every = 900, DailyCap = 2 }
assert(Ledger.playCrates(179, rule) == 0 and Ledger.playCrates(180, rule) == 1)
assert(Ledger.playCrates(1079, rule) == 1 and Ledger.playCrates(1080, rule) == 2)
local function play(old, id, seconds, day, extra)
	local snap = { seconds = seconds, owned = {}, now = 3600, day = day, playtime = rule, rules = false }
	for key, value in extra or {} do
		snap[key] = value
	end
	return Ledger.checkpoint(old, id, snap, {})
end
local p1 = play(nil, "A", 179, 200)
assert(p1.playCrates == 0 and (p1.crates.Commuter or 0) == 0 and p1.crateDay == 200)
local p2 = play(p1, "A", 180, 200)
assert(p2.playCrates == 1 and p2.crates.Commuter == 1 and p2.crateDayCount == 1)
local p3 = play(p2, "A", 180, 200) -- a retried checkpoint grants nothing
assert(p3.playCrates == 1 and p3.crates.Commuter == 1 and p3.crateDayCount == 1)
local p4 = play(p3, "A", 2880, 200) -- three more thresholds at once: one fits under the cap
assert(p4.playCrates == 4 and p4.crates.Commuter == 2 and p4.crateDayCount == 2)
local p5 = play(p4, "A", 3780, 200) -- at the cap: counted, not granted
assert(p5.playCrates == 5 and p5.crates.Commuter == 2)
local p6 = play(p5, "B", 900, 201) -- a new day reopens the cap
assert(p6.seconds == 4680 and p6.playCrates == 6 and p6.crates.Commuter == 3)
assert(p6.crateDay == 201 and p6.crateDayCount == 1)
local p7 = play(p6, "B", 1800, 200) -- a server whose clock is behind doesn't reopen it
assert(p7.playCrates == 7 and p7.crates.Commuter == 4 and p7.crateDay == 201 and p7.crateDayCount == 2)
local p8 = play(p7, "B", 2700, 200)
assert(p8.playCrates == 8 and p8.crates.Commuter == 4 and p8.challenges.day == 201)

-- Crates a visit earned (challenges, the streak) are credited by difference, per visit.
local g1 = play(nil, "A", 10, 300, { gained = { RushHour = 1 } })
assert(g1.crates.RushHour == 1 and g1.visits.A.gained.RushHour == 1)
local g2 = play(g1, "A", 10, 300, { gained = { RushHour = 1 } })
assert(g2.crates.RushHour == 1)
local g3 = play(g2, "A", 20, 300, { gained = { RushHour = 2, Commuter = 1 } })
assert(g3.crates.RushHour == 2 and g3.crates.Commuter == 1)
local g4 = play(g3, "B", 5, 300, { gained = { RushHour = 1 } })
assert(g4.crates.RushHour == 3 and g4.visits.A.gained.RushHour == 2 and g4.visits.B.gained.RushHour == 1)

-- Rolling a car: cumulative chances, the last entry catches the top of the range.
local pool = {
	{ car = { id = "C1", rarity = "Common" }, chance = 50 },
	{ car = { id = "C2", rarity = "Common" }, chance = 30 },
	{ car = { id = "R1", rarity = "Rare" }, chance = 19.5 },
	{ car = { id = "L1", rarity = "Legendary" }, chance = 0.5 },
}
assert(Ledger.pick(pool, 0).id == "C1" and Ledger.pick(pool, 0.499999).id == "C1" and Ledger.pick(pool, 0.5).id == "C2")
assert(Ledger.pick(pool, 0.9).id == "R1" and Ledger.pick(pool, 0.994999).id == "R1")
assert(Ledger.pick(pool, 0.996).id == "L1" and Ledger.pick(pool, 0.999999).id == "L1" and Ledger.pick(pool, 1).id == "L1")

-- Opening: fewer crates than asked, an owned car and a repeat inside the batch both pay cash.
local cash = { Common = 400, Rare = 2000, Legendary = 10000 }
local box = Ledger.read({ crates = { Commuter = 3 }, owned = { R1 = true } })
local function drawn(list) -- plain rolls as the tables Ledger.open takes
	local out = {}
	for i, roll in list do
		out[i] = { roll = roll, uid = "u" .. i .. "-" .. roll, w = 0.2, s = i == 1 }
	end
	return out
end
local pulls = Ledger.open(box, "Commuter", 5, drawn({ 0, 0.1, 0.9, 0.6, 0.6 }), pool, cash)
assert(#pulls == 3 and box.crates.Commuter == 0 and box.stats.crates == 3)
assert(pulls[1].id == "C1" and not pulls[1].duplicate and pulls[1].cash == 0)
assert(pulls[2].id == "C1" and pulls[2].duplicate and pulls[2].cash == 400)
assert(pulls[3].id == "R1" and pulls[3].duplicate and pulls[3].cash == 2000 and pulls[3].rarity == "Rare")
assert(box.owned.C1 and not box.owned.C2)
assert(#Ledger.open(box, "Commuter", 1, drawn({ 0.5 }), pool, cash) == 0 and box.stats.crates == 3)
local box2 = Ledger.read({ crates = { Commuter = 3 } }) -- one roll opens one crate, whatever was asked
assert(#Ledger.open(box2, "Commuter", 3, drawn({ 0.6 }), pool, cash) == 1 and box2.crates.Commuter == 2 and box2.owned.C2)
assert(#Ledger.open(box2, "Gold", 1, drawn({ 0.6 }), pool, cash) == 0 and #Ledger.open(box2, "Commuter", 1, drawn({ 0.6 }), {}, cash) == 0)

-- openOnce: asking again with the same number returns the first open instead of opening more.
local once = Ledger.checkpoint({ crates = { Commuter = 2 } }, "A", { seconds = 1, owned = {}, now = 3600, rules = false }, {})
local o1 = Ledger.openOnce(once, "A", 1, "Commuter", 1, drawn({ 0 }), pool, cash)
local o2 = Ledger.openOnce(once, "A", 1, "Commuter", 1, drawn({ 0.6 }), pool, cash)
assert(#o1.results == 1 and o2 == o1 and once.crates.Commuter == 1 and not once.owned.C2)
local kept = Ledger.checkpoint(once, "A", { seconds = 2, owned = {}, now = 3600, rules = false }, {})
assert(kept.visits.A.opened.seq == 1 and kept.crates.Commuter == 1 and kept.owned.C1)
local o3 = Ledger.openOnce(kept, "A", 2, "Commuter", 1, drawn({ 0.6 }), pool, cash)
assert(o3.seq == 2 and o3.tier == "Commuter" and o3.results[1].id == "C2" and kept.crates.Commuter == 0)
local o4 = Ledger.openOnce(kept, "A", 3, "Commuter", 1, drawn({ 0.6 }), pool, cash) -- nothing left: nothing remembered
assert(#o4.results == 0 and kept.visits.A.opened.seq == 2)

-- A Robux crate is granted once per purchase id; only the newest ids are kept.
local shop = Ledger.read(nil)
assert(Ledger.purchase(shop, "p1", "Turbo", 100, 2) and shop.crates.Turbo == 1)
assert(not Ledger.purchase(shop, "p1", "Turbo", 150, 2) and shop.crates.Turbo == 1 and shop.receipts.p1 == 100)
assert(Ledger.purchase(shop, "p2", "Turbo", 200, 2) and Ledger.purchase(shop, "p3", "Gold", 300, 2))
assert(shop.crates.Turbo == 2 and shop.crates.Gold == 1)
assert(not shop.receipts.p1 and shop.receipts.p2 == 200 and shop.receipts.p3 == 300)
local reread = Ledger.read(shop) -- the ids survive a save
assert(not Ledger.purchase(reread, "p3", "Gold", 400, 2) and reread.crates.Gold == 1 and shop.receipts.p3 == 300)

-- Challenges: the day and week start with a base, move forward only, and take their paid flags along.
local r1 = Ledger.checkpoint(nil, "A", { seconds = 120, owned = {}, now = 3600, stats = { honks = 5 }, day = 1000, rules = false,
	challengePaid = { ["d1000:d_honk"] = true, ["w143:w_honk"] = true, ["d999:d_chat"] = true } }, {})
assert(r1.challenges.day == 1000 and r1.challenges.week == 143)
assert(r1.challenges.dayBase.honks == 5 and r1.challenges.dayBase.seconds == 120 and r1.challenges.weekBase.honks == 5)
assert(r1.challenges.paid["d1000:d_honk"] and r1.challenges.paid["w143:w_honk"] and not r1.challenges.paid["d999:d_chat"])
local honk = { id = "d_honk", stat = "honks", goal = 25 }
local minutes = { id = "d_minutes", stat = "minutes", goal = 20 }
local r2 = Ledger.checkpoint(r1, "A", { seconds = 720, owned = {}, now = 3600, stats = { honks = 12 }, day = 1000, rules = false }, {})
local totals = { honks = r2.stats.honks, seconds = r2.seconds }
assert(Ledger.progress(honk, totals, r2.challenges.dayBase) == 7 and Ledger.progress(minutes, totals, r2.challenges.dayBase) == 10)
assert(Ledger.progress(honk, { honks = 99 }, { honks = 5 }) == 25 and Ledger.progress(honk, { honks = 1 }, { honks = 5 }) == 0)
assert(Ledger.progress(minutes, { seconds = 59 }, {}) == 0 and Ledger.progress(minutes, { seconds = 60 }, {}) == 1)
-- The next day of the same week: the daily base and flags start over, the weekly ones stay.
local r3 = Ledger.checkpoint(r2, "A", { seconds = 720, owned = {}, now = 3600, stats = { honks = 12 }, day = 1001, rules = false,
	challengePaid = { ["d1000:d_honk"] = true } }, {})
assert(r3.challenges.day == 1001 and r3.challenges.week == 143)
assert(r3.challenges.dayBase.honks == 12 and r3.challenges.dayBase.seconds == 720 and r3.challenges.weekBase.honks == 5)
assert(not r3.challenges.paid["d1000:d_honk"] and r3.challenges.paid["w143:w_honk"])
-- A checkpoint from a server still on yesterday counts its honks and moves nothing back.
local r4 = Ledger.checkpoint(r3, "A", { seconds = 800, owned = {}, now = 3600, stats = { honks = 20 }, day = 1000, rules = false }, {})
assert(r4.challenges.day == 1001 and r4.challenges.dayBase.honks == 12 and r4.stats.honks == 20 and r4.seconds == 800)
-- Day 1005 is a Monday: a new week.
local r5 = Ledger.checkpoint(r4, "A", { seconds = 800, owned = {}, now = 3600, day = 1005, rules = false }, {})
assert(Ledger.week(1004) == 143 and r5.challenges.week == 144 and r5.challenges.weekBase.honks == 20)
assert(not r5.challenges.paid["w143:w_honk"])
local r6 = Ledger.daily(r5, 1006, 1) -- the load's check-in rolls the day over too
assert(r6.challenges.day == 1006 and r6.challenges.week == 144 and r6.challenges.dayBase.seconds == 800)

-- Reward crates ride on a mark (the streak's paid day, a challenge's flag): the first write that sets
-- the mark adds the crate, and a second server sending the same mark adds nothing.
local m0 = Ledger.checkpoint(nil, "A", { seconds = 10, owned = {}, now = 3600, day = 2000, rules = false }, {})
local m1 = Ledger.checkpoint(m0, "A", { seconds = 20, owned = {}, now = 3600, day = 2000, rules = false, streakPaid = 2000,
	marks = { streak = "Commuter", ["d2000:d_chat"] = "Commuter", ["w286:w_honk"] = "RushHour" },
	challengePaid = { ["d2000:d_chat"] = true, ["w286:w_honk"] = true } }, {})
assert(Ledger.week(2000) == 286 and m1.crates.Commuter == 2 and m1.crates.RushHour == 1 and m1.streak.paid == 2000)
local m2 = Ledger.checkpoint(m1, "B", { seconds = 5, owned = {}, now = 3600, day = 2000, rules = false, streakPaid = 2000,
	marks = { streak = "Commuter", ["d2000:d_chat"] = "Commuter", ["w286:w_honk"] = "RushHour" },
	challengePaid = { ["d2000:d_chat"] = true, ["w286:w_honk"] = true } }, {})
assert(m2.crates.Commuter == 2 and m2.crates.RushHour == 1)
-- A crate earned just before midnight and saved after it still arrives, once: it is credited against
-- the record's own day before the rollover. A mark without its flag adds nothing.
local m3 = Ledger.checkpoint(m2, "B", { seconds = 6, owned = {}, now = 3600, day = 2001, rules = false,
	marks = { ["d2001:d_spot"] = "Commuter", ["d2000:d_minutes"] = "Commuter" },
	challengePaid = { ["d2000:d_minutes"] = true } }, {})
assert(m3.crates.Commuter == 3 and m3.challenges.day == 2001 and not m3.challenges.paid["d2000:d_minutes"])
-- The same mark again, from this or another server: the record has moved on, so nothing is added.
local m3b = Ledger.checkpoint(m3, "A", { seconds = 21, owned = {}, now = 3600, day = 2001, rules = false,
	marks = { ["d2000:d_minutes"] = "Commuter" }, challengePaid = { ["d2000:d_minutes"] = true } }, {})
assert(m3b.crates.Commuter == 3)
-- The next day's streak crate is a new mark.
local m4 = Ledger.checkpoint(m3, "B", { seconds = 7, owned = {}, now = 3600, day = 2001, rules = false, streakPaid = 2001,
	marks = { streak = "RushHour" } }, {})
assert(m4.crates.RushHour == 2 and m4.streak.paid == 2001)

-- The day's challenges: the same on every server, in pool order, never more than the pool.
local letters = { { id = "a" }, { id = "b" }, { id = "c" }, { id = "d" }, { id = "e" }, { id = "f" }, { id = "g" } }
local function ids(list)
	local out = {}
	for _, entry in list do
		table.insert(out, entry.id)
	end
	return table.concat(out, ",")
end
assert(ids(Ledger.challenges(letters, 3, 20425)) == "b,c,g" and ids(Ledger.challenges(letters, 3, 20425)) == "b,c,g")
assert(ids(Ledger.challenges(letters, 3, 1000)) == "c,e,f" and ids(Ledger.challenges(letters, 3, 20426)) == "a,c,d")
assert(ids(Ledger.challenges(letters, 10, 5)) == "a,b,c,d,e,f,g")
assert(#Ledger.challenges(letters, 0, 5) == 0 and #Ledger.challenges({}, 3, 5) == 0)
print("Garage ledger passed thresholds, retries, overlapping sessions, ownership, selection, older saves, collection rules, streaks, stat counters, crates, receipts, challenges and reward marks")

-- Copies. A save from before copies has one copy per owned car, under a uid made from the car id.
local legacy = Ledger.read({ owned = { A = true, B = true } })
assert(legacy.items["L-A"].c == "A" and legacy.items["L-B"].w == 0.1 and legacy.owned.A and Ledger.copyCount(legacy) == 2)
assert(legacy.items["L-A"].p == true) -- where it came from is unknown, so it counts as paid for
assert(Ledger.copyCount(Ledger.read(legacy)) == 2) -- reading it again adds nothing
-- With copies on (no duplicate cash) a repeat is one more copy, each with what was drawn for it.
local garage = Ledger.read({ crates = { Commuter = 5 } })
local got = Ledger.open(garage, "Commuter", 3, drawn({ 0, 0.1, 0.9 }), pool, nil, 250)
assert(#got == 3 and Ledger.copyCount(garage) == 3 and Ledger.copyCount(garage, "C1") == 2 and garage.crates.Commuter == 2)
assert(not got[1].duplicate and got[1].s == true and got[1].w == 0.2 and got[2].duplicate and got[2].cash == 0 and got[2].uid)
-- The cap: no more crates are opened than there is room for, and the rest stay unopened.
local full = Ledger.open(garage, "Commuter", 2, drawn({ 0.5, 0.6 }), pool, nil, 4)
assert(#full == 1 and Ledger.copyCount(garage) == 4 and garage.crates.Commuter == 1)
assert(#Ledger.open(garage, "Commuter", 1, drawn({ 0.5 }), pool, nil, 4) == 0 and garage.crates.Commuter == 1)
-- A mint lands once per visit, even after the copy has left again.
local lot = Ledger.checkpoint(nil, "A", { seconds = 1, now = 3600, rules = false, mints = { m1 = { c = "C1", w = 0.25, p = true } } }, {})
assert(lot.items.m1.c == "C1" and lot.items.m1.p == true and lot.owned.C1 and lot.visits.A.minted.m1)
local function value(item) return if item.s then 100 else 50 end
local gone = Ledger.scrap(lot, { "m1", "m1", "nope" }, value)
assert(gone.cash == 50 and gone.count == 1 and gone.cars[1] == "C1" and not lot.items.m1 and not lot.owned.C1)
local late = Ledger.checkpoint(lot, "A", { seconds = 2, now = 3600, rules = false, mints = { m1 = { c = "C1", w = 0.25 } } }, {})
assert(not late.items.m1 and not late.owned.C1)
-- The last copy of the equipped car can't be scrapped; a spare one can.
local driven = Ledger.checkpoint(nil, "A", { seconds = 1, now = 3600, rules = false, selected = "C1", selectionTime = 5,
	mints = { a = { c = "C1", w = 0.3 }, b = { c = "C1", w = 0.1, s = true } } }, {})
local s1 = Ledger.scrapOnce(driven, "A", 1, { "b" }, value)
assert(s1.count == 1 and s1.cash == 100 and driven.items.a and not driven.items.b)
assert(Ledger.scrapOnce(driven, "A", 1, { "a" }, value) == s1 and driven.items.a) -- the same number: the first answer
local s2 = Ledger.scrapOnce(driven, "A", 2, { "a" }, value)
assert(s2.count == 0 and driven.items.a and driven.owned.C1 and driven.visits.A.scrapped.seq == 1)
-- Scrap cash stays owed in the save until a visit says it paid it out, and comes off once.
assert(driven.owed == 100)
local paid = Ledger.checkpoint(driven, "A", { seconds = 2, now = 3600, rules = false, claimed = 100 }, {})
assert(paid.owed == 0 and paid.visits.A.claimed == 100)
assert(Ledger.checkpoint(paid, "A", { seconds = 3, now = 3600, rules = false, claimed = 100 }, {}).owed == 0)
local unpaid = Ledger.checkpoint(driven, "B", { seconds = 1, now = 3600, rules = false }, {}) -- another visit, nothing claimed
assert(unpaid.owed == 100)
-- Trade-up: the inputs leave and one copy arrives, or nothing changes at all.
local function contract(mints, selected)
	return Ledger.checkpoint(nil, "A", { seconds = 1, now = 3600, rules = false, selected = selected, selectionTime = 5, mints = mints }, {})
end
local function upgrade(inputs) -- stands in for CarTradeUp: needs two Commons, gives a Rare of their average wear
	if #inputs ~= 2 then return nil end
	return { c = "R1", w = (inputs[1].w + inputs[2].w) / 2, s = inputs[1].s and inputs[2].s, p = inputs[1].p or inputs[2].p, o = "tradeup" }
end
local desk = contract({ a = { c = "C1", w = 0.2, s = true }, b = { c = "C2", w = 0.4, s = true, p = true }, c = { c = "C1", w = 0.5 } })
local t1 = Ledger.tradeUpOnce(desk, "A", 1, { "a", "b" }, "out1", upgrade)
assert(t1.ok and t1.id == "R1" and t1.uid == "out1" and t1.s == true and not t1.duplicate and math.abs(t1.w - 0.3) < 1e-9)
assert(not desk.items.a and not desk.items.b and desk.items.c and desk.items.out1.p == true and desk.items.out1.o == "tradeup")
assert(desk.owned.R1 and desk.owned.C1 and not desk.owned.C2 and desk.stats.tradeups == 1 and #t1.used == 2)
assert(Ledger.tradeUpOnce(desk, "A", 1, { "c", "out1" }, "out2", upgrade) == t1 and desk.items.c) -- the same number: the first answer
-- A missing copy, the same copy twice, a taken uid or a contract the rule refuses changes nothing.
for _, bad in { { "c", "gone" }, { "c", "c" }, { "c" } } do
	assert(not Ledger.tradeUp(desk, bad, "out3", upgrade).ok and desk.items.c and desk.items.out1 and not desk.items.out3)
end
assert(not Ledger.tradeUp(desk, { "c", "out1" }, "out1", upgrade).ok and desk.items.c)
-- The equipped car keeps a copy: its only one can't go in, a spare can.
local wheel = contract({ a = { c = "C1", w = 0.2 }, b = { c = "C2", w = 0.4 }, c = { c = "C1", w = 0.6 } }, "C2")
local refused = Ledger.tradeUp(wheel, { "a", "b" }, "out", upgrade)
assert(not refused.ok and refused.driving and wheel.items.a and wheel.items.b)
assert(Ledger.tradeUp(wheel, { "a", "c" }, "out", upgrade).ok and wheel.items.b and wheel.owned.R1 and not wheel.owned.C1)
print("garage-ledger: all tests passed")
