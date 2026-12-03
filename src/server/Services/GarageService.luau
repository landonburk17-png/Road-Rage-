--[[ The car collection behind the host's GARAGE button (design: docs/GARAGE.md).

	One DataStore record per player tracks playtime, owned cars, the equipped car, lifetime stat
	counters, spotted cars and the daily streak. The host's cash, products and receipts stay in their
	own stores; this module never touches the wallet. When something here pays cash (the daily
	streak, a spotted car, a finished set) it fires `Garage.Reward` and the host script pays it into
	whichever wallet is live (its own, or the merged one).

	Only the server grants cars: by its own clock, its own counters (`Garage.addStat`, called by the
	add-on services), MarketplaceService for passes, and `Garage.purchased` after the host has taken
	the cash. Clients send a car id and nothing else.

	The host script requires this module before the add-on boots, so it must not require services
	that need the road or traffic (Config, CarCatalog, CarBody and GarageLedger only). ]]
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Marketplace = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local CarBody = require(RS.RoadRage.CarBody)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Ledger = require(script.Parent.GarageLedger)

local CC = Config.Collection
local STAT_KEYS = { honks = true, chats = true, commutes = true, sabotages = true }
local DAY = 86400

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
Garage.Changed = changed.Event -- (player): their garage state changed, resend it
local reward = Instance.new("BindableEvent")
Garage.Reward = reward.Event -- (player, cash, message): the host pays this into the wallet
local notice = Instance.new("BindableEvent")
Garage.Notice = notice.Event -- (player or nil for everyone, message): the host shows a toast

local function retry(fn)
	for i = 1, 3 do
		local success, value = pcall(fn)
		if success then return true, value end
		if i < 3 then task.wait(i) end
	end
	return false, nil
end

local function today()
	return os.time() // DAY
end

local function elapsed(s)
	return math.max(0, math.floor((s.leftAt or os.clock()) - s.joined))
end

-- Lifetime counters: what was saved plus what this visit added.
local function totals(s)
	local out = table.clone(s.stats)
	for key, amount in s.visitStats do
		out[key] = (out[key] or 0) + amount
	end
	return out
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

-- Today's lot: which dealer cars are for sale and at what price. The same on every server, because
-- it is seeded by the UTC day.
local lotDay, lot = -1, {}
local function dealerLot()
	local day = today()
	if day ~= lotDay then
		lotDay, lot = day, {}
		local pool = {}
		for _, car in Catalog.order do
			if car.dealer and car.price then table.insert(pool, car) end
		end
		local random = Random.new(day * 7919 + 17)
		for i = #pool, 2, -1 do
			local j = random:NextInteger(1, i)
			pool[i], pool[j] = pool[j], pool[i]
		end
		for i = 1, math.min(CC.Dealer.Slots, #pool) do
			local car = pool[i]
			local price = if i == 1 then math.floor(car.price * (1 - CC.Dealer.Discount) / 50 + 0.5) * 50 else car.price
			lot[car.id] = price
		end
	end
	return lot
end

-- Game-pass cars are never written to the save: Roblox says pass benefits must come from a live
-- ownership check (a pass can be on a free trial, or refunded). s.pass[id] is "owned" for a bought
-- pass and "trial" during a free trial, rebuilt on every visit.
local function has(s, id)
	return s.owned[id] == true or s.pass[id] ~= nil
end

-- The cars that count for sets, score and "own N cars": earned cars plus bought passes (not trials).
local function counted(s)
	if next(s.pass) == nil then return s.owned end
	local owned = table.clone(s.owned)
	for id, kind in s.pass do
		if kind == "owned" then owned[id] = true end
	end
	return owned
end

-- Re-runs every unlock rule for a session, announces what was earned and pays finished sets.
local function evaluate(player, s, quiet)
	local seconds = s.base + elapsed(s)
	local view = {
		seconds = seconds, owned = counted(s), stats = totals(s), spotted = s.spotted, streakBest = s.streak.best,
	}
	local fresh = Ledger.unlock(view, Catalog.order)
	for _, id in fresh do s.owned[id] = true end
	local nextGoal = nil
	for _, car in Catalog.order do
		if not view.owned[car.id] and car.minutes then
			nextGoal = math.min(nextGoal or math.huge, car.minutes * 60)
		end
	end
	s.nextGoal, s.recheck = nextGoal, false
	-- Sets only exist with the collection on: with it off the catalog is six cars, and a "set" of one
	-- would count as complete.
	local setsDone = if CC.Enabled then Ledger.completedSets(view.owned, Catalog.order) else {}
	local paidSet = false
	for setId in setsDone do
		if not s.setsPaid[setId] then
			s.setsPaid[setId] = true
			paidSet = true
			local set = Catalog.setById[setId]
			-- No cash on a save that didn't load: it can't remember the payment, so it would pay every visit.
			pay(player, if s.real then CC.SetCashReward else 0, string.format("🏆 Set complete: %s! +%s and +%d%% driving cash",
				if set then set.label else setId, money(CC.SetCashReward), math.floor(CC.SetDriveBonus * 100 + 0.5)))
		end
	end
	s.setCount = 0
	for _ in setsDone do s.setCount += 1 end
	if #fresh == 0 and not paidSet then return false end
	s.dirty = true
	for _, id in fresh do
		local car = Catalog.byId[id]
		table.insert(s.fresh, id)
		if not quiet and car and (Catalog.rarities[car.rarity].rank >= CC.AnnounceRank) and CC.Enabled then
			notice:Fire(nil, string.format("✨ %s unlocked the %s %s!", player.DisplayName, string.upper(car.rarity), car.label))
		end
	end
	return true
end

local function save(player, s)
	if not s.real then return end
	-- Serialize snapshots so a final save always includes changes made during an autosave.
	while s.saving do task.wait(0.1) end
	s.saving = true
	local snap = {
		seconds = elapsed(s), owned = table.clone(s.owned), selected = s.selected,
		selectionTime = s.selectionTime, now = os.time(),
		stats = table.clone(s.visitStats), spotted = table.clone(s.spotted), setsPaid = table.clone(s.setsPaid),
		streakPaid = s.streak.paid,
	}
	s.dirty = false
	local saved, record = retry(function()
		return store:UpdateAsync(tostring(player.UserId), function(old)
			return Ledger.checkpoint(old, s.visit, snap, Catalog.order)
		end)
	end)
	if saved and record then
		-- Rebase on what is now stored, keeping whatever was earned while the write was in flight.
		s.base = record.seconds - snap.seconds
		for key, total in record.stats do
			s.stats[key] = total - (snap.stats[key] or 0)
		end
		for id in record.owned do s.owned[id] = true end
		for id in record.spotted do s.spotted[id] = true end
		for id in record.setsPaid do s.setsPaid[id] = true end
		s.streak.paid = math.max(s.streak.paid, record.streak.paid)
	else
		s.dirty = true
		warn("[RoadRage] Garage checkpoint failed for " .. player.UserId)
	end
	s.saving = false
	if not s.leftAt and evaluate(player, s) then changed:Fire(player) end
end

local function grant(player, s, id)
	if sessions[player] == s and s.ready and not s.leftAt and not s.owned[id] then
		s.owned[id] = true
		s.dirty = true
		table.insert(s.fresh, id)
		evaluate(player, s) -- a bought car can finish a set
		changed:Fire(player)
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

-- walletOk = false: the host's wallet didn't load, so cash paid this visit would be thrown away.
-- The garage then loads read-only: nothing is counted, paid or saved, and the player keeps their cars.
function Garage.load(player, joinedAt, walletOk)
	local s = {
		joined = joinedAt, visit = HttpService:GenerateGUID(false), owned = {}, base = 0, pass = {},
		stats = {}, visitStats = {}, spotted = {}, setsPaid = {}, streak = { day = 0, count = 0, best = 0, paid = 0 },
		fresh = {}, near = {}, setCount = 0,
	}
	sessions[player] = s
	local success, data, day = false, nil, today()
	if store then
		if CC.Enabled and walletOk ~= false then
			-- The load is also the daily check-in, done inside one UpdateAsync so two servers can't
			-- both count the same day.
			success, data = retry(function()
				return store:UpdateAsync(tostring(player.UserId), function(old)
					return (Ledger.daily(old, day, CC.Streak.GraceDays))
				end)
			end)
		else
			success, data = retry(function() return store:GetAsync(tostring(player.UserId)) end)
		end
	end
	if sessions[player] ~= s or player.Parent ~= Players then
		if sessions[player] == s then sessions[player] = nil end
		return nil
	end
	local record = Ledger.read(data)
	s.base, s.owned, s.selected = record.seconds, record.owned, record.selected
	s.stats, s.spotted, s.setsPaid, s.streak = record.stats, record.spotted, record.setsPaid, record.streak
	s.ready, s.real = true, success and walletOk ~= false
	-- Today's streak cash is paid when today is counted and not yet marked paid. The mark is stored
	-- separately (and saved straight away), so leaving while the check-in was being written, or a
	-- write that succeeded but reported an error, doesn't lose the day's cash.
	-- Paying before the mark is stored favours the player: a rejoin on another server inside that
	-- save's fraction of a second could be paid twice, where claiming first would lose the cash of
	-- anyone who left during the claim.
	if s.real and CC.Enabled and s.streak.count > 0 and s.streak.day >= day and s.streak.paid < s.streak.day then
		s.streak.paid = s.streak.day
		s.dirty = true
		local cash = CC.Streak.Cash[(s.streak.count - 1) % #CC.Streak.Cash + 1]
		pay(player, cash, string.format("🔥 Day %d streak! +%s", s.streak.count, money(cash)))
		s.lastSave = os.clock()
		task.spawn(save, player, s)
	end
	evaluate(player, s, true)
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
	s.selected = id
	s.selectionTime = DateTime.now().UnixTimestampMillis
	s.dirty = true
	return true
end

-- The cash price of a car the player could buy right now, or nil (owned, not a cash car, or a
-- dealer car that isn't in today's lot). The host takes the cash, then calls Garage.purchased.
function Garage.priceFor(player, id)
	local s, car = sessions[player], Catalog.byId[id]
	if not s or not s.ready or s.leftAt or not car or s.owned[id] or s.pass[id] == "owned" or not car.price then return nil end
	-- A garage that didn't load can't keep the car, so it doesn't sell one (Studio may, for testing).
	if not s.real and not studio then return nil end
	if car.dealer then return dealerLot()[id] end
	return car.price
end

function Garage.purchased(player, id)
	local s = sessions[player]
	if s and Catalog.byId[id] then grant(player, s, id) end
end

-- Counts something the player did (see STAT_KEYS). Called by the add-on services, server side only.
function Garage.addStat(player, key, amount)
	local s = sessions[player]
	if not s or not s.ready or s.leftAt or not STAT_KEYS[key] then return end
	s.visitStats[key] = (s.visitStats[key] or 0) + (amount or 1)
	s.dirty, s.recheck = true, true
end

-- Driving cash with the set bonus applied. The host calls it for its $12-per-5-seconds pay.
function Garage.drivePay(player, amount)
	local s = sessions[player]
	if not s or not s.ready or not CC.Enabled then return amount end
	return math.floor(amount * (1 + math.min(CC.MaxDriveBonus, s.setCount * CC.SetDriveBonus)) + 0.5)
end

function Garage.snapshot(player)
	local s = sessions[player]
	if not s or not s.ready then return nil end
	-- `owned` is what counts (earned cars and bought passes); `trial` lists pass cars on a free trial,
	-- which can be driven but aren't part of the collection.
	local snapshot = { seconds = s.base + elapsed(s), owned = counted(s), temporary = not s.real }
	for id, kind in s.pass do
		if kind == "trial" and not s.owned[id] then
			snapshot.trial = snapshot.trial or {}
			snapshot.trial[id] = true
		end
	end
	if CC.Enabled then
		snapshot.stats = totals(s)
		snapshot.spotted = s.spotted
		snapshot.streak = s.streak.count
		snapshot.lot = dealerLot()
		snapshot.lotEnds = (today() + 1) * DAY - os.time() -- seconds until the lot changes
		snapshot.fresh = s.fresh -- cars unlocked this visit, for the "new car" reveal
		snapshot.bonus = math.min(CC.MaxDriveBonus, s.setCount * CC.SetDriveBonus)
	end
	return snapshot
end

-- The plate over a car: its name in its rarity colour and the driver's collection score. Cars are
-- seen window to window in the jam, so this is where a collection gets shown off.
function Garage.decorate(player, model, root)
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
	else
		label.Text = string.format("★ %d", points)
		label.TextColor3 = Color3.fromRGB(204, 220, 255)
	end
	label.Parent = plate
	plate.Parent = root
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

-- Car spotting: everyone who has stayed within range of another player's collection car for a few
-- seconds gets it in their book, with a one-time cash reward. World distance is fine here: nobody
-- is placed or matched by it.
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
			if other ~= me and car and not me.s.spotted[car.id]
				and (other.position - me.position).Magnitude <= CC.Spot.Range then
				near[car.id] = (me.s.near[car.id] or 0) + 1
				if near[car.id] >= need then
					near[car.id] = nil
					me.s.spotted[car.id] = true
					me.s.dirty, me.s.recheck = true, true
					-- No cash on a save that didn't load: it would be paid again next visit.
					local cash = if me.s.real then CC.Spot.Cash[car.rarity] or 0 else 0
					pay(me.player, cash, string.format("👀 Spotted: %s (%s), driven by %s. +%s",
						car.label, car.rarity, other.player.DisplayName, money(cash)))
					changed:Fire(me.player)
				end
			end
		end
		me.s.near = near
	end
end

function Garage.start()
	if started then return end
	started = true
	Marketplace.PromptGamePassPurchaseFinished:Connect(function(player, passId, purchased)
		local s = sessions[player]
		if not purchased or not s or s.leftAt then return end
		for _, car in Catalog.order do
			-- This also fires when a free trial starts, so ask Roblox what the player really has.
			if car.passId == passId then task.spawn(restorePass, player, s, car) end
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
		local sinceSpot, day = 0, today()
		while true do
			task.wait(1)
			sinceSpot += 1
			if CC.Enabled and sinceSpot >= CC.Spot.Interval then
				sinceSpot = 0
				local spotted, err = pcall(spotCars)
				if not spotted then warn("[RoadRage] Car spotting failed: " .. tostring(err)) end
			end
			local newDay = today() ~= day -- the lot changed at midnight UTC: resend it
			day = today()
			for player, s in sessions do
				if s.ready and not s.leftAt then
					if s.recheck or (s.nextGoal and s.base + elapsed(s) >= s.nextGoal) then
						if evaluate(player, s) then changed:Fire(player) end
					end
					if newDay then changed:Fire(player) end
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
