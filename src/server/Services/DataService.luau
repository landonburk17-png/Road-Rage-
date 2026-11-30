--[[
	DataService: player save data (cash, tokens, shields, stats) and the best-commute leaderboard.

	When Config.Economy.Unified is on this is also the game's ONE wallet: the host game
	(Road_Rage_V2) reads and spends cash and car ownership through HostBridge, and each player's
	old RoadRageV1 save is migrated in once (read-only, so turning Unified off is a clean rollback).

	Simple and safe: UpdateAsync with retries, autosave, BindToClose.
	If a player's data fails to load we give them a temporary profile and NEVER save it,
	so a DataStore outage can't wipe real progress.
	When the economy gets serious, swap the internals for a session-locking library
	(e.g. ProfileStore) and keep this module's API the same.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local STORE_NAME = "RoadRage_Player_v1"
local BOARD_NAME = "RoadRage_BestCommute_v1"
local AUTOSAVE_SECONDS = 120
local EC = Config.Economy

local DataService = {}

local profiles = {} -- [Player] = profile table
local spendLocks = {} -- [Player] = true while a cash pack's save is in flight
local unsaveable = {} -- [Player] = true when their load failed

-- Fires (player, newCash) whenever a player's cash changes, so the host HUD can resync.
local cashChanged = Instance.new("BindableEvent")
DataService.CashChanged = cashChanged.Event

local storeOk, store = pcall(function()
	return DataStoreService:GetDataStore(STORE_NAME)
end)
local boardOk, board = pcall(function()
	return DataStoreService:GetOrderedDataStore(BOARD_NAME)
end)
local legacyOk, legacyStore = false, nil
if EC.Unified then
	legacyOk, legacyStore = pcall(function()
		return DataStoreService:GetDataStore(EC.LegacyStoreName)
	end)
end
if not storeOk then
	warn("[RoadRage] DataStores unavailable (Studio: Game Settings > Security > Enable Studio Access to API Services). Using temporary data.")
end

local function keyFor(player: Player): string
	return "u_" .. player.UserId
end

local function defaultProfile()
	return {
		cash = Config.Sabotage.StartingCash,
		shields = Config.Sabotage.StartingShields,
		tokens = table.clone(Config.Sabotage.StartingTokens),
		bestCommute = nil,
		commutes = 0,
		sabotagesLanded = 0,
		timesSabotaged = 0,
		lastDaily = 0,
		-- Merged economy (Config.Economy). Harmless while Unified is off.
		ownedCars = { [EC.StartingCar] = true },
		selectedCar = EC.StartingCar,
		migratedV1 = false,
		receipts = {}, -- newest cash-pack purchase ids, oldest first
		legacyReceipts = {}, -- [purchaseId] = true, copied from RoadRageV1 so old packs never re-grant
	}
end

local function isCount(value: any): boolean
	return type(value) == "number" and value == value and value >= 0 and value < 1e12
end

-- Fills in missing fields and drops values of the wrong type, so one bad save (an old format,
-- a manual edit in the DataStore editor) can't make cash or tokens error for the whole session.
local function reconcile(saved)
	local profile = defaultProfile()
	if type(saved) ~= "table" then
		return profile
	end
	-- Keys this version doesn't know (e.g. written by a newer server) are kept as they are.
	for key, value in saved do
		if profile[key] == nil and key ~= "bestCommute" then
			profile[key] = value
		end
	end
	if type(saved.bestCommute) == "number" and saved.bestCommute == saved.bestCommute and saved.bestCommute > 0 then
		profile.bestCommute = saved.bestCommute
	end
	for key, default in defaultProfile() do
		local value = saved[key]
		if key == "tokens" then
			if type(value) == "table" then
				local tokens = {}
				for id, count in value do
					if type(id) == "string" and isCount(count) then
						tokens[id] = math.floor(count)
					end
				end
				profile.tokens = tokens
			end
		elseif isCount(value) and type(default) == "number" then
			profile[key] = math.floor(value)
		end
	end
	return profile
end

function DataService.formatTime(seconds: number?): string
	if not seconds then
		return "--"
	end
	return string.format("%d:%04.1f", math.floor(seconds / 60), seconds % 60)
end

local function updateLeaderstats(player: Player)
	local profile = profiles[player]
	local stats = player:FindFirstChild("leaderstats")
	if not profile or not stats then
		return
	end
	local cash = stats:FindFirstChild("Cash")
	if cash and cash:IsA("IntValue") then
		cash.Value = profile.cash
	end
	local best = stats:FindFirstChild("Best")
	if best and best:IsA("StringValue") then
		best.Value = DataService.formatTime(profile.bestCommute)
	end
end

local function ensureLeaderstats(player: Player)
	local stats = player:FindFirstChild("leaderstats")
	if not stats then
		stats = Instance.new("Folder")
		stats.Name = "leaderstats"
		stats.Parent = player
	end
	-- If your game already shows "Cash" or "Best", ours are skipped rather than duplicated.
	if not stats:FindFirstChild("Cash") then
		local cash = Instance.new("IntValue")
		cash.Name = "Cash"
		cash.Parent = stats
	end
	if not stats:FindFirstChild("Best") then
		local best = Instance.new("StringValue")
		best.Name = "Best"
		best.Parent = stats
	end
	updateLeaderstats(player)
end

local function grantDaily(player: Player, profile)
	local today = math.floor(os.time() / 86400)
	if profile.lastDaily == today then
		return
	end
	profile.lastDaily = today
	profile.shields += Config.Sabotage.DailyShields
	for id, count in Config.Sabotage.DailyTokens do
		profile.tokens[id] = (profile.tokens[id] or 0) + count
	end
	task.delay(6, function()
		if player.Parent then
			Remotes.event("Effect"):FireClient(player, "Toast", {
				text = "🎁 Daily reward: free Insurance + a Grandma Convoy token!",
			})
		end
	end)
end

-- Adds a player's old Road_Rage_V2 save (cash, cars, purchase ids) to their profile, once.
-- Never writes RoadRageV1. If it can't be read, nothing changes and we try again next join.
local function migrateLegacy(player: Player, profile)
	if not EC.Unified or profile.migratedV1 or not legacyOk then
		return
	end
	local ok, old = false, nil
	for attempt = 1, 3 do
		ok, old = pcall(function()
			return legacyStore:GetAsync(tostring(player.UserId))
		end)
		if ok then
			break
		end
		task.wait(attempt)
	end
	if not ok then
		warn("[RoadRage] Couldn't read the old save for " .. player.Name .. " - will retry the merge next join.")
		return
	end
	if type(old) == "table" then
		local oldCash = tonumber(old.cash)
		if oldCash and oldCash == oldCash and oldCash > 0 then
			profile.cash += math.floor(math.min(oldCash, 1e9) * EC.LegacyCashRate)
		end
		if type(old.owned) == "table" then
			for carId, owned in old.owned do
				if type(carId) == "string" and owned == true then
					profile.ownedCars[carId] = true
				end
			end
		end
		if type(old.selected) == "string" and profile.ownedCars[old.selected] then
			profile.selectedCar = old.selected
		end
		if type(old.receipts) == "table" then
			for purchaseId in old.receipts do
				if type(purchaseId) == "string" then
					profile.legacyReceipts[purchaseId] = true
				end
			end
		end
	end
	profile.migratedV1 = true
end

local function load(player: Player)
	local ok, saved = false, nil
	if storeOk then
		for attempt = 1, 3 do
			ok, saved = pcall(function()
				return store:GetAsync(keyFor(player))
			end)
			if ok then
				break
			end
			task.wait(attempt)
		end
	end
	if not player.Parent then
		return -- left while loading
	end
	local profile = reconcile(if ok then saved else nil)
	if not ok then
		unsaveable[player] = true
		if storeOk then
			warn("[RoadRage] Could not load data for " .. player.Name .. " - temporary data, saving disabled.")
		end
	end
	if ok then
		-- Only real profiles migrate: a temporary one is never saved, so it would re-merge.
		migrateLegacy(player, profile)
		if not player.Parent then
			return
		end
	end
	-- Older saves predate these fields' contents; make sure the starter car is always owned.
	profile.ownedCars[EC.StartingCar] = true
	if not profile.ownedCars[profile.selectedCar] then
		profile.selectedCar = EC.StartingCar
	end
	grantDaily(player, profile)
	profiles[player] = profile
	ensureLeaderstats(player)
	cashChanged:Fire(player, profile.cash)
end

local function save(player: Player): boolean
	local profile = profiles[player]
	if not profile or unsaveable[player] or not storeOk then
		return false
	end
	for attempt = 1, 3 do
		local ok, err = pcall(function()
			store:UpdateAsync(keyFor(player), function()
				return profile
			end)
		end)
		if ok then
			return true
		end
		warn("[RoadRage] Save failed for " .. player.Name .. ": " .. tostring(err))
		task.wait(attempt)
	end
	return false
end

-- Public API --------------------------------------------------------------------------------

function DataService.get(player: Player)
	return profiles[player]
end

function DataService.waitFor(player: Player, timeout: number?)
	local deadline = os.clock() + (timeout or 10)
	while not profiles[player] and player.Parent and os.clock() < deadline do
		task.wait(0.1)
	end
	return profiles[player]
end

function DataService.addCash(player: Player, amount: number)
	local profile = profiles[player]
	if profile then
		profile.cash = math.max(0, math.floor(profile.cash + amount))
		updateLeaderstats(player)
		cashChanged:Fire(player, profile.cash)
	end
end

function DataService.spendCash(player: Player, amount: number): boolean
	local profile = profiles[player]
	if not profile or spendLocks[player] or amount ~= amount or amount < 0 or profile.cash < amount then
		return false
	end
	profile.cash -= amount
	updateLeaderstats(player)
	cashChanged:Fire(player, profile.cash)
	return true
end

-- Cars (merged economy). Prices and car stats stay in the host game's RoadRageConfig.

function DataService.ownsCar(player: Player, carId: string): boolean
	local profile = profiles[player]
	return profile ~= nil and profile.ownedCars[carId] == true
end

function DataService.unlockCar(player: Player, carId: string)
	local profile = profiles[player]
	if profile then
		profile.ownedCars[carId] = true
	end
end

function DataService.getOwnedCars(player: Player): { [string]: boolean }
	local profile = profiles[player]
	return if profile then table.clone(profile.ownedCars) else { [EC.StartingCar] = true }
end

function DataService.getSelectedCar(player: Player): string
	local profile = profiles[player]
	return if profile then profile.selectedCar else EC.StartingCar
end

function DataService.setSelectedCar(player: Player, carId: string): boolean
	local profile = profiles[player]
	if not profile or not profile.ownedCars[carId] then
		return false
	end
	profile.selectedCar = carId
	return true
end

-- Cash-pack purchase ids (idempotent ProcessReceipt). Old RoadRageV1 receipts count too.

function DataService.hasReceipt(player: Player, purchaseId: string): boolean
	local profile = profiles[player]
	if not profile then
		return false
	end
	return profile.legacyReceipts[purchaseId] == true or table.find(profile.receipts, purchaseId) ~= nil
end

function DataService.addReceipt(player: Player, purchaseId: string)
	local profile = profiles[player]
	if profile then
		table.insert(profile.receipts, purchaseId)
		while #profile.receipts > EC.MaxStoredReceipts do
			table.remove(profile.receipts, 1)
		end
	end
end

function DataService.removeReceipt(player: Player, purchaseId: string)
	local profile = profiles[player]
	local index = profile and table.find(profile.receipts, purchaseId)
	if index then
		table.remove(profile.receipts, index)
	end
end

-- While locked, spendCash refuses, so cash from a not-yet-saved purchase can't be spent and then
-- lost if the save fails (which would let the Robux retry grant it twice).
function DataService.setSpendLock(player: Player, locked: boolean)
	spendLocks[player] = if locked then true else nil
end

-- True once the player's old RoadRageV1 save has been merged in (always true while Unified is off).
function DataService.isMigrated(player: Player): boolean
	local profile = profiles[player]
	return profile ~= nil and (not EC.Unified or profile.migratedV1 == true)
end

-- True if this player's data is real (loaded from the DataStore) and can be saved.
function DataService.isSaveable(player: Player): boolean
	return profiles[player] ~= nil and not unsaveable[player] and storeOk
end

function DataService.addShields(player: Player, count: number)
	local profile = profiles[player]
	if profile then
		profile.shields += count
	end
end

function DataService.useShield(player: Player): boolean
	local profile = profiles[player]
	if not profile or profile.shields <= 0 then
		return false
	end
	profile.shields -= 1
	return true
end

function DataService.addToken(player: Player, itemId: string, count: number)
	local profile = profiles[player]
	if profile then
		profile.tokens[itemId] = (profile.tokens[itemId] or 0) + count
	end
end

function DataService.useToken(player: Player, itemId: string): boolean
	local profile = profiles[player]
	local have = profile and profile.tokens[itemId] or 0
	if have <= 0 then
		return false
	end
	profile.tokens[itemId] = have - 1
	return true
end

function DataService.bump(player: Player, stat: string)
	local profile = profiles[player]
	if profile and type(profile[stat]) == "number" then
		profile[stat] += 1
	end
end

-- Records a finished commute. Returns true if it's a personal best.
function DataService.recordCommute(player: Player, seconds: number): boolean
	local profile = profiles[player]
	if not profile then
		return false
	end
	profile.commutes += 1
	if profile.bestCommute and seconds >= profile.bestCommute then
		return false
	end
	profile.bestCommute = seconds
	updateLeaderstats(player)
	if boardOk and not unsaveable[player] then
		task.spawn(function()
			local ok, err = pcall(function()
				board:SetAsync(keyFor(player), math.floor(seconds * 100))
			end)
			if not ok then
				warn("[RoadRage] Leaderboard write failed: " .. tostring(err))
			end
		end)
	end
	return true
end

-- Fastest commutes ever: { { userId = number, seconds = number } } (yields).
function DataService.getTopCommutes(count: number)
	local results = {}
	if not boardOk then
		return results
	end
	local ok, pages = pcall(function()
		return board:GetSortedAsync(true, count)
	end)
	if ok then
		for _, entry in pages:GetCurrentPage() do
			local userId = tonumber(string.match(entry.key, "^u_(%d+)$"))
			if userId then
				table.insert(results, { userId = userId, seconds = entry.value / 100 })
			end
		end
	end
	return results
end

function DataService.saveAsync(player: Player)
	task.spawn(save, player)
end

-- Saves now and yields until done. Returns false if it couldn't be saved.
function DataService.saveNow(player: Player): boolean
	return save(player)
end

function DataService.init()
	Players.PlayerAdded:Connect(load)
	for _, player in Players:GetPlayers() do
		task.spawn(load, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		save(player)
		profiles[player] = nil
		unsaveable[player] = nil
		spendLocks[player] = nil
	end)
	game:BindToClose(function()
		local pending = 0
		for player in profiles do
			pending += 1
			task.spawn(function()
				save(player)
				pending -= 1
			end)
		end
		local deadline = os.clock() + 25
		while pending > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(AUTOSAVE_SECONDS)
			for player in profiles do
				task.spawn(save, player)
			end
		end
	end)
end

return DataService
