--[[ Run with 'luau tests/garage-ledger.luau' from the project root. ]]
local Ledger = require("../src/server/Services/GarageLedger")
local cars = { { id = "Buggy", minutes = 3 }, { id = "Van", minutes = 10 }, { id = "Pass" } }
local function visit(old, id, seconds, owned, selected, selectionTime)
	return Ledger.checkpoint(old, id, {
		seconds = seconds, owned = owned or {}, selected = selected, selectionTime = selectionTime, now = 3600,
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
print("Garage ledger passed thresholds, retries, overlapping sessions, ownership, selection, older saves, collection rules, streaks and stat counters")
