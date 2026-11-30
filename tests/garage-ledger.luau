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
print("Garage ledger passed thresholds, retries, overlapping sessions, ownership, selection and older saves")
