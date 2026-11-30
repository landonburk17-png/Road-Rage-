--[[
	DataService: player save data (cash, tokens, shields, stats) and the best-commute leaderboard.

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

local DataService = {}

local profiles = {} -- [Player] = profile table
local unsaveable = {} -- [Player] = true when their load failed

local storeOk, store = pcall(function()
	return DataStoreService:GetDataStore(STORE_NAME)
end)
local boardOk, board = pcall(function()
	return DataStoreService:GetOrderedDataStore(BOARD_NAME)
end)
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
	grantDaily(player, profile)
	profiles[player] = profile
	ensureLeaderstats(player)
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
	end
end

function DataService.spendCash(player: Player, amount: number): boolean
	local profile = profiles[player]
	if not profile or profile.cash < amount then
		return false
	end
	profile.cash -= amount
	updateLeaderstats(player)
	return true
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

function DataService.init()
	Players.PlayerAdded:Connect(load)
	for _, player in Players:GetPlayers() do
		task.spawn(load, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		save(player)
		profiles[player] = nil
		unsaveable[player] = nil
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
