--[[ Collection owned by the host's GARAGE button. A separate record tracks time, permanent
	unlocks, and the equipped ID. Legacy cash, products, receipts and the add-on wallet stay in
	their own stores. Only server time and MarketplaceService can grant collection cars. ]]
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Marketplace = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Catalog = require(RS.RoadRage.CarCatalog)
local Ledger = require(script.Parent.GarageLedger)

local Garage = {}
local sessions = {}
local started = false
local studio = RunService:IsStudio()
local store
local ok, result = pcall(function()
	return DataStoreService:GetDataStore(if studio then "RoadRage_Garage_Studio_v1" else "RoadRage_Garage_v1")
end)
if ok then store = result end
local changed = Instance.new("BindableEvent")
Garage.Changed = changed.Event

local function retry(fn)
	for i = 1, 3 do
		local success, value = pcall(fn)
		if success then return true, value end
		if i < 3 then task.wait(i) end
	end
	return false, nil
end

local function elapsed(s)
	return math.max(0, math.floor((s.leftAt or os.clock()) - s.joined))
end

local function updateTime(s)
	local seconds = s.base + elapsed(s)
	local nextGoal = nil
	for _, car in Catalog.order do
		if not s.owned[car.id] and car.minutes then
			local goal = car.minutes * 60
			if seconds >= goal then
				s.owned[car.id] = true
				s.dirty = true
			else
				nextGoal = math.min(nextGoal or goal, goal)
			end
		end
	end
	s.nextGoal = nextGoal
end

local function save(player, s)
	if not s.real then return end
	-- Serialize snapshots so a final save always includes changes made during an autosave.
	while s.saving do task.wait(0.1) end
	s.saving = true
	local previousGoal = s.nextGoal
	updateTime(s)
	local snap = {
		seconds = elapsed(s), owned = table.clone(s.owned), selected = s.selected,
		selectionTime = s.selectionTime, now = os.time(),
	}
	s.dirty = false
	local saved, record = retry(function()
		return store:UpdateAsync(tostring(player.UserId), function(old)
			return Ledger.checkpoint(old, s.visit, snap, Catalog.order)
		end)
	end)
	if saved then
		s.base = record.seconds - snap.seconds
		for id in record.owned do s.owned[id] = true end
		updateTime(s)
	else
		s.dirty = true
		warn("[RoadRage] Garage checkpoint failed for " .. player.UserId)
	end
	s.saving = false
	if previousGoal ~= s.nextGoal and not s.leftAt then changed:Fire(player) end
end

local function grant(player, s, id)
	if sessions[player] == s and s.ready and not s.leftAt and not s.owned[id] then
		s.owned[id] = true
		s.dirty = true
		changed:Fire(player)
	end
end

local function restorePass(player, s, car)
	local owns, hasPass = retry(function()
		return Marketplace:UserOwnsGamePassAsync(player.UserId, car.passId)
	end)
	if owns and hasPass then grant(player, s, car.id) end
	return owns, hasPass
end

function Garage.load(player, joinedAt)
	local s = { joined = joinedAt, visit = HttpService:GenerateGUID(false), owned = {}, base = 0 }
	sessions[player] = s
	local success, data = false, nil
	if store then
		success, data = retry(function() return store:GetAsync(tostring(player.UserId)) end)
	end
	if sessions[player] ~= s or player.Parent ~= Players then
		if sessions[player] == s then sessions[player] = nil end
		return nil
	end
	local record = Ledger.read(data)
	s.base, s.owned, s.selected = record.seconds, record.owned, record.selected
	s.ready, s.real = true, success
	updateTime(s)
	-- Restore passes bought outside the game, or during a failed checkpoint.
	for _, car in Catalog.order do
		if car.passId and car.passId > 0 and not s.owned[car.id] then
			task.spawn(restorePass, player, s, car)
		end
	end
	return s.selected
end

function Garage.owns(player, id)
	local s = sessions[player]
	return s ~= nil and s.ready and s.owned[id] == true
end

function Garage.equip(player, id)
	local s = sessions[player]
	if not s or not s.ready or s.leftAt then return false end
	if Catalog.byId[id] and not s.owned[id] then return false end
	s.selected = id
	s.selectionTime = DateTime.now().UnixTimestampMillis
	s.dirty = true
	return true
end

function Garage.snapshot(player)
	local s = sessions[player]
	if not s or not s.ready then return nil end
	return { seconds = s.base + elapsed(s), owned = s.owned, temporary = not s.real }
end

-- Called by the host's rate-limited garage action. The client supplies only the catalog ID.
function Garage.checkPass(player, id)
	local s, car = sessions[player], Catalog.byId[id]
	if not s or not s.ready or s.leftAt or not car or not car.passId or car.passId <= 0 then return end
	if s.checking or (s.checkAfter or 0) > os.clock() then return end
	s.checking, s.checkAfter = true, os.clock() + 2
	local checked, owned = restorePass(player, s, car)
	s.checking = nil
	if sessions[player] ~= s or s.leftAt then return end
	if not checked then return "Roblox could not verify this pass. Try again." end
	if not owned and not s.owned[id] then
		local prompted = pcall(function() Marketplace:PromptGamePassPurchase(player, car.passId) end)
		if not prompted then return "Roblox could not open this pass. Try again." end
	end
end

function Garage.start()
	if started then return end
	started = true
	Marketplace.PromptGamePassPurchaseFinished:Connect(function(player, passId, purchased)
		local s = sessions[player]
		if not purchased or not s or s.leftAt then return end
		for _, car in Catalog.order do
			if car.passId == passId then grant(player, s, car.id) end
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		local s = sessions[player]
		if not s then return end
		s.leftAt = os.clock()
		save(player, s)
		sessions[player] = nil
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
	end)
	task.spawn(function()
		while true do
			task.wait(1)
			for player, s in sessions do
				if s.ready and not s.leftAt then
					if s.nextGoal and s.base + elapsed(s) >= s.nextGoal then
						updateTime(s)
						changed:Fire(player)
					end
					local since = os.clock() - (s.lastSave or s.joined)
					if s.real and not s.saving and (since >= 60 or (s.dirty and since >= 10)) then
						s.lastSave = os.clock()
						task.spawn(save, player, s)
					end
				end
			end
		end
	end)
end

return Garage
