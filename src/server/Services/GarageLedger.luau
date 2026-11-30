--[[ Pure save transform for the collection. A checkpoint carries total seconds for this
	server visit. Retrying one, including after an ambiguous write failure, credits only the delta. ]]
local Ledger = {}

function Ledger.read(raw)
	local old = if type(raw) == "table" then raw else {}
	local data = table.clone(old)
	data.seconds = if type(old.seconds) == "number" then math.max(0, math.floor(old.seconds)) else 0
	data.owned = if type(old.owned) == "table" then table.clone(old.owned) else {}
	data.visits = if type(old.visits) == "table" then table.clone(old.visits) else {}
	return data
end

function Ledger.unlockByTime(owned, seconds, cars)
	for _, car in cars do
		if car.minutes and seconds >= car.minutes * 60 then owned[car.id] = true end
	end
end

function Ledger.checkpoint(old, visitId, snap, cars)
	local result = Ledger.read(old)
	local previous = result.visits[visitId]
	local credited = if previous then previous.seconds else 0
	result.seconds += math.max(0, snap.seconds - credited)
	result.visits[visitId] = { seconds = math.max(credited, snap.seconds), seen = snap.now }
	for id in snap.owned do result.owned[id] = true end
	Ledger.unlockByTime(result.owned, result.seconds, cars)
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
