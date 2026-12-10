--[[ Car customization (design: docs/CUSTOMIZE.md; options in Config.Customize; looks in CarMods).

	Every collection car can be customized on its own: paint, finish, stripes, rims, trim, window
	tint, underglow, horn, and three tuning upgrades (engine, turbo, tires). Options are bought per
	car, with cash, so a new car starts stock and the money sunk into one car is a reason to keep
	driving it. Owned options swap back and forth for free; stock is always free.

	How it stays honest:
	  * The client sends intents only: ("buy" | "equip", carId, slot, option). The server checks the
	    types, the rate, that the player owns the car (GarageService.owns), that the option exists,
	    that a tuning level's previous level is owned, and takes the price from Config, never from
	    the client.
	  * Cash: the merged wallet (HostBridge) when Config.Economy.Unified is on, else the host
	    script's wallet through its spendCash / addCash / getCash hooks. The cash is taken first;
	    the purchase is then written at once in one UpdateAsync, and if that fails the option is
	    taken back and the cash refunded. No Robux, nothing random.
	  * Saves: DataStore RoadRage_Mods_v1 (a separate store in Studio), one record per player:
	    { v = 1, cars = { [carId] = { own = { ["slot:option"] = true }, on = { [slot] = option }, spent } } }.
	    Owned options only ever grow (a union of what is stored and what this server holds), so two
	    servers holding a player for a moment can't lose a purchase. What is worn is last-writer-wins.
	  * A save that didn't load leaves customization read-only for that visit (cars drive stock),
	    except in Studio without API access, where an in-memory record stands in so the panel can
	    be play-tested.

	The look goes on the car in Garage.decorate (the host calls it after building each car), through
	Garage.setDecorator, and straight onto the live car when the player changes something. ]]
local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = RS:WaitForChild("RoadRage")
local Config = require(Shared.Config)
local Catalog = require(Shared.CarCatalog)
local CarMods = require(Shared.CarMods)
local Remotes = require(Shared.Remotes)
local CarRig = require(script.Parent.CarRig)
local GarageService = require(script.Parent.GarageService)
local PassService = require(script.Parent:WaitForChild("PassService")) -- Pro Paint options
local HostBridge = require(script.Parent.Parent:WaitForChild("HostBridge"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))

local CFG = Config.Customize
local MAX_ID = 40 -- longest car, slot or option id a client may send

local CustomizeService = {}
local sessions = {}
local studio = RunService:IsStudio()
local limit = RateLimiter.new(6, 2) -- a burst of 6, then 3 a second (taps through swatches are client-side)
local remote
local inFlight = 0 -- writes under way (BindToClose waits for them)
local store
do
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(if studio then "RoadRage_Mods_Studio_v1" else "RoadRage_Mods_v1")
	end)
	if ok then store = result end
end

local function retry(fn)
	for i = 1, 3 do
		local ok, value = pcall(fn)
		if ok then return true, value end
		if i < 3 then task.wait(i) end
	end
	return false, nil
end

-- Customization is paid in 🔩 Bolts once the two currencies are on (Config.Economy.Bolts): it is
-- one of the "items and lower priced things", while cash is kept for cars and crates.
local BOLTS = Config.Economy.Bolts
local boltsOn = Config.Economy.Unified == true and BOLTS ~= nil and BOLTS.Enabled == true

local function money(amount)
	local digits = tostring(math.floor(amount)):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return if boltsOn then BOLTS.Icon .. " " .. digits else "$" .. digits
end

-- Cash functions (spend, refund, balance), or nil when no wallet can be reached: the economies are
-- separate and the host script hasn't registered its wallet hooks (an older host script).
local function wallet(player)
	if HostBridge.isEnabled() then
		if not HostBridge.canSave(player) then return nil end -- the merged wallet didn't load
		if boltsOn then
			return function(amount) return HostBridge.spendBolts(player, amount) end,
				function(amount) HostBridge.addBolts(player, amount) end,
				function() return HostBridge.getBolts(player) end
		end
		return function(amount) return HostBridge.spendCash(player, amount) end,
			function(amount) HostBridge.addCash(player, amount) end,
			function() return HostBridge.getCash(player) end
	end
	local spend, add, get = HostBridge.getHook("spendCash"), HostBridge.getHook("addCash"), HostBridge.getHook("getCash")
	if not spend or not add then return nil end
	return function(amount) return spend(player, amount) == true end,
		function(amount) add(player, amount) end,
		function() return if get then tonumber(get(player)) or 0 else 0 end
end

local function usable(s)
	return s.ready and (s.real or s.sandbox ~= nil) and not s.leftAt
end

local function carOf(s, carId)
	local car = s.cars[carId]
	if not car then
		car = { own = {}, on = {}, spent = 0 }
		s.cars[carId] = car
	end
	return car
end

-- A stored record's car entries, read defensively (the store may hold anything).
local function readRecord(record, s)
	if type(record) ~= "table" or type(record.cars) ~= "table" then return end
	for carId, stored in record.cars do
		if type(carId) ~= "string" or type(stored) ~= "table" or not Catalog.byId[carId] then continue end
		local car = carOf(s, carId)
		if type(stored.own) == "table" then
			for key, value in stored.own do
				if type(key) == "string" and value == true then car.own[key] = true end
			end
		end
		if type(stored.on) == "table" and not s.touched[carId] then
			car.on = CarMods.clean(stored.on)
		end
		if type(stored.spent) == "number" and stored.spent == stored.spent then
			car.spent = math.max(car.spent, math.floor(stored.spent))
		end
	end
end

--[[ Writes this session into the store: owned options are a union, worn options of the cars changed
	this visit replace the stored ones. The transform works on a copy taken before the call, so it
	gives the same answer however often UpdateAsync runs it. Returns whether it was saved. ]]
local function write(player, s)
	if not s.real and not s.sandbox then return false end
	while s.saving do task.wait(0.1) end
	s.saving = true
	inFlight += 1
	local snap = {}
	for carId, car in s.cars do
		snap[carId] = { own = table.clone(car.own), on = table.clone(car.on), spent = car.spent, touched = s.touched[carId] == true }
	end
	s.dirty = false
	local function transform(old)
		local record = if type(old) == "table" then old else {}
		record.v = 1
		if type(record.cars) ~= "table" then record.cars = {} end
		for carId, car in snap do
			local stored = record.cars[carId]
			if type(stored) ~= "table" then stored = {} end
			if type(stored.own) ~= "table" then stored.own = {} end
			for key in car.own do stored.own[key] = true end
			if car.touched or type(stored.on) ~= "table" then stored.on = table.clone(car.on) end
			local before = if type(stored.spent) == "number" and stored.spent == stored.spent then stored.spent else 0
			stored.spent = math.max(before, car.spent)
			record.cars[carId] = stored
		end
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
	if saved then
		readRecord(record, s) -- picks up anything another server bought in the meantime
	else
		s.dirty = true
		warn("[RoadRage] Customization save failed for " .. player.UserId)
	end
	s.saving = false
	inFlight -= 1
	return saved
end

-- The player's car on the road (the host's Model in workspace.RageCars), if any.
local function liveCar(player)
	local folder = workspace:FindFirstChild("RageCars")
	if not folder then return nil end
	for _, model in folder:GetChildren() do
		if model:IsA("Model") and model:GetAttribute("DriverId") == player.UserId and model.PrimaryPart then
			return model
		end
	end
	return nil
end

-- Puts the player's saved look and tuning on one of their built cars.
local function dress(player, model, root)
	local s = sessions[player]
	local carId = model:GetAttribute("CarId")
	local spec = Catalog.byId[carId]
	if not s or not s.ready or not spec or not root then return end
	local car = s.cars[carId]
	local mods = if car and CFG.Enabled then car.on else {}
	CarMods.apply(model, spec, mods, root)
	CarRig.setTune(root, CarMods.tune(spec, mods))
	-- The plate shows how far the car is tuned: "⚙ 7" after the name.
	local plate = root:FindFirstChild("CollectionPlate")
	local label = plate and plate:FindFirstChildOfClass("TextLabel")
	if label then
		local base = label:GetAttribute("BaseText")
		if base == nil then
			base = label.Text
			label:SetAttribute("BaseText", base)
		end
		local level = CarMods.tuneLevel(mods)
		label.Text = if level > 0 then string.format("%s  ·  ⚙ %d", base, level) else base
	end
end

local function push(player)
	local s = sessions[player]
	if not s or not remote then return end
	local cars = {}
	for carId, car in s.cars do
		cars[carId] = { own = car.own, on = car.on, spent = car.spent }
	end
	local _, _, balance = wallet(player)
	local note = nil
	if not s.ready then
		note = "Loading your paint shop…"
	elseif not (s.real or s.sandbox) then
		note = "Customization couldn't load. Try again later."
	elseif not wallet(player) then
		-- With the merged wallet the only cause is a save that didn't load (always, in Studio without
		-- API access); the host-hook path means the host script is too old.
		note = if HostBridge.isEnabled()
			then "Your save didn't load, so the paint shop is closed this session. Rejoin to try again."
			else "Customization needs the updated host script (docs/CUSTOMIZE.md)."
	elseif s.sandbox then
		note = "Studio: customization isn't saved."
	end
	remote:FireClient(player, "state", {
		enabled = CFG.Enabled == true, ready = s.ready, canBuy = usable(s) and wallet(player) ~= nil,
		note = note, cars = cars, cash = if balance then balance() else nil, bolts = boltsOn,
	})
end

local function result(player, ok, text)
	if remote then remote:FireClient(player, "result", ok, text) end
end

local function refreshLive(player, carId)
	local model = liveCar(player)
	if model and model:GetAttribute("CarId") == carId then
		dress(player, model, model.PrimaryPart)
	end
end

local function buy(player, s, carId, slotId, optionId)
	local option = CarMods.option(slotId, optionId)
	if not option then return end
	local car = carOf(s, carId)
	local key = slotId .. ":" .. optionId
	if car.own[key] then return end
	local slot = CarMods.slotById[slotId]
	if slot.kind == "tune" then
		local index = CarMods.index(slotId, optionId) or 1
		if index > 1 then
			local previous = slot.options[index - 1]
			if not car.own[slotId .. ":" .. previous.id] then
				result(player, false, "Buy " .. previous.label .. " first")
				return
			end
		end
	end
	-- A pass-only option (Pro Paint) once that pass exists: owning the pass is needed to buy it.
	-- Options already bought stay yours either way.
	if type(option.pass) == "string" and PassService.isLive(option.pass) and not PassService.has(player, option.pass) then
		result(player, false, "This one comes with the Pro Paint pass")
		return
	end
	local spend, refund = wallet(player)
	if not spend then
		result(player, false, "Customization isn't available on this server yet")
		return
	end
	local price = math.max(0, math.floor(option.price or 0))
	if s.busy then
		result(player, false, "Still saving your last part…")
		return
	end
	s.busy = true
	if not spend(price) then
		s.busy = false
		result(player, false, if boltsOn then "Not enough Bolts" else "Not enough cash")
		return
	end
	local previous = car.on[slotId]
	car.own[key] = true
	car.on[slotId] = optionId
	car.spent += price
	s.touched[carId] = true
	if write(player, s) then
		result(player, true, string.format("%s %s fitted", option.label, slot.label))
	elseif sessions[player] == s and player.Parent == Players then
		car.own[key] = nil
		car.on[slotId] = previous
		car.spent -= price
		refund(price)
		result(player, false, "Couldn't save that. Your " .. money(price) .. " was refunded.")
	else
		-- They left while it was saving: their wallet is already saved without the cash, so a
		-- refund would go nowhere. Keep the part and try once more to save it instead.
		if not write(player, s) then
			warn("[RoadRage] Customization purchase for " .. player.UserId .. " couldn't be saved after they left (" .. key .. ")")
		end
	end
	s.busy = false
	refreshLive(player, carId)
	push(player)
end

local function equip(player, s, carId, slotId, optionId)
	local car = carOf(s, carId)
	if optionId == nil then
		car.on[slotId] = nil -- stock is always free
	elseif car.own[slotId .. ":" .. optionId] and CarMods.option(slotId, optionId) then
		car.on[slotId] = optionId
	else
		return
	end
	s.touched[carId] = true
	s.dirty = true
	refreshLive(player, carId)
	push(player)
end

local function validId(value)
	return type(value) == "string" and #value > 0 and #value <= MAX_ID
end

local function onRequest(player, action, carId, slotId, optionId)
	if not limit:allow(player) then return end
	local s = sessions[player]
	if not s then return end
	if action == "sync" then
		push(player)
		return
	end
	if not CFG.Enabled or not usable(s) then return end
	if (action ~= "buy" and action ~= "equip") or not validId(carId) or not validId(slotId) then return end
	if optionId ~= nil and not validId(optionId) then return end
	if not Catalog.byId[carId] or Catalog.byId[carId].power or not CarMods.slotById[slotId] then return end -- (a ⚡ power isn't a car)
	if not GarageService.owns(player, carId) then
		result(player, false, "You don't own that car")
		return
	end
	if action == "buy" and optionId then
		buy(player, s, carId, slotId, optionId)
	elseif action == "equip" then
		equip(player, s, carId, slotId, optionId)
	end
end

local function load(player)
	local s = { ready = false, real = false, sandbox = nil, cars = {}, touched = {}, dirty = false }
	sessions[player] = s
	push(player)
	local ok, data = false, nil
	if store then
		ok, data = retry(function()
			return store:GetAsync(tostring(player.UserId))
		end)
	end
	if sessions[player] ~= s then return end
	if ok then
		s.real = true
		readRecord(data, s)
	elseif studio then
		s.sandbox = {} -- no API access in Studio: play-test with a record that lives in memory
	else
		warn("[RoadRage] Customization for " .. player.UserId .. " didn't load; read-only this visit")
	end
	s.ready = true
	local model = liveCar(player)
	if model then dress(player, model, model.PrimaryPart) end
	push(player)
end

local function leave(player)
	local s = sessions[player]
	if not s then return end
	if s.dirty and s.ready then write(player, s) end
	s.leftAt = os.clock()
	sessions[player] = nil
end

function CustomizeService.init()
	remote = Remotes.event("Customize")
end

function CustomizeService.start()
	GarageService.setDecorator(dress)
	remote.OnServerEvent:Connect(function(player, action, carId, slotId, optionId)
		if type(action) ~= "string" then return end
		onRequest(player, action, carId, slotId, optionId)
	end)
	Players.PlayerAdded:Connect(load)
	Players.PlayerRemoving:Connect(leave)
	for _, player in Players:GetPlayers() do
		if not sessions[player] then task.spawn(load, player) end
	end
	game:BindToClose(function()
		local threads = 0
		for player, s in sessions do
			if s.dirty and s.ready then
				threads += 1
				task.spawn(function()
					write(player, s)
					threads -= 1
				end)
			end
		end
		-- Wait for these and for any write already under way (a purchase, a leave), within the deadline.
		local deadline = os.clock() + 25
		while (threads > 0 or inFlight > 0) and os.clock() < deadline do task.wait(0.1) end
	end)
	while true do
		task.wait(CFG.SaveEvery)
		for player, s in sessions do
			if s.dirty and s.ready and not s.saving then task.spawn(write, player, s) end
		end
	end
end

-- Another server-side caller (a future reward, an admin tool) can ask what a car has on.
function CustomizeService.modsFor(player, carId)
	local s = sessions[player]
	local car = s and s.cars[carId]
	return if car then table.clone(car.on) else {}
end

return CustomizeService
