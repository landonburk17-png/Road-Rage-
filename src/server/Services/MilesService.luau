--[[
	MilesService: miles driven, and the leaderboards for them (Config.Miles).

	Landon 2026-12-10: "Neighbors has a leaderboard based off playtime, could we have one based off
	miles driven?" So every player has a lifetime and a weekly distance, shown three ways:
	  - "Miles" in the Roblox player list (a leaderstat, made the primary stat so the list sorts by it)
	  - THIS SERVER, THIS WEEK and ALL TIME boards behind the lobby's 🏆 TOP DRIVERS button
	    (client MilesBoardView), the last two global through OrderedDataStores.

	Measured on the server, from the car the server simulates, never from anything a client says:
	every SampleSeconds the flat distance the player's own car (VehicleService.getVehicle) moved.
	Only a car the server owns counts (VehicleService.isServerOwned: Road_Rage_V2's cars are), because
	a client-owned car's position is whatever its client says. A client-simulated car kit earns none.
	A sample counts nothing when
	  - the server teleported the car lately (placeOnLane: shuffles, Airlift, lobby, unsticks), or the
	    car is a new model (a reset or a car swap), or it moved faster than JumpSpeed (a reset or
	    anything else that moved it at once);
	  - the player is in the party lobby, or riding as a passenger (no car of their own);
	  - nobody is at the wheel: the host's RoadRageEvent saw no drive input in the last InputWindow
	    seconds (being pushed by traffic or a sabotage while AFK isn't driving);
	  - Auto Drive is moving it (AutoDriveShare, 0 since the start: the board is for driving).
	and never more than MaxSpeed studs a second.

	Saves: whole studs go straight into the DataService profile (driveStuds, weekStuds, milesWeek),
	so the normal save covers them and nothing waits for PlayerRemoving. Global boards get a player's
	totals every BoardWriteEvery seconds and when they leave, only from real (saveable) profiles, and
	only ever upward (UpdateAsync keeps the larger value), so a stale server can't lower anyone.

	Clients get the boards as JSON attributes on ReplicatedStorage.RoadRageMiles (Week, AllTime,
	WeekId, WeekEnds, Online), and each player's own totals as Player attributes (RoadRageMiles,
	RoadRageMilesWeek), which the THIS SERVER tab reads. No remotes: there is nothing to ask for.

	Pillars: 4 (a rank worth a screenshot) and 5 (no voice needed). Clip: the board opening on
	"#1 THIS WEEK" with your name in amber.
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserService = game:GetService("UserService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local AutoDriveService = require(script.Parent:WaitForChild("AutoDriveService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local MC = Config.Miles

local MilesService = {}

local WEEK = 7 * 86400
local WEEK_START = 4 * 86400 -- the Unix epoch was a Thursday: weeks start on the Monday after it

-- [Player] = { last: Vector3?, model: Model?, at: number, frac: number, wroteTotal, wroteWeek,
--   wroteWeekId, wroteAt, total, week, weekId, saveable, milestone (nil until the save is loaded) }
local entries = {}
local lastInput = {} -- [Player] = os.clock() of their last non-zero host drive input
local hostInput = false -- true once the host's input remote is found (otherwise no input rule)

local folder: Folder
local boards = { week = {}, allTime = {} } -- raw rows from the global stores: { id, studs }
local boardWeekId = -1
local boardsOnline = false
local names: { [number]: string } = {} -- UserId -> display name, for players not in this server
local nameRetry: { [number]: number } = {} -- UserId -> os.clock() after which a failed lookup is tried again

local allTimeStore = nil
local weekStores = {} -- [weekId] = OrderedDataStore

local warned: { [string]: boolean } = {}
local function warnOnce(message: string)
	if not warned[message] then
		warned[message] = true
		warn(message)
	end
end

-- Weeks are numbered from Monday 00:00 UTC.
function MilesService.weekNumber(t: number?): number
	return math.floor(((t or os.time()) - WEEK_START) / WEEK)
end

local function weekEnds(weekId: number): number
	return (weekId + 1) * WEEK + WEEK_START
end

local function toMiles(studs: number): number
	return math.floor(studs / MC.StudsPerMile * 10) / 10 -- one decimal, rounded down
end

local function weekStore(weekId: number)
	local store = weekStores[weekId]
	if store == nil then
		local ok, result = pcall(function()
			return DataStoreService:GetOrderedDataStore(MC.WeekStorePrefix .. weekId)
		end)
		store = if ok then result else false
		weekStores[weekId] = store
	end
	return store or nil
end

local function entry(player: Player)
	local e = entries[player]
	if not e then
		e = { at = 0, frac = 0, wroteTotal = -1, wroteWeek = -1, wroteWeekId = -1, wroteAt = os.clock(), total = 0, week = 0, weekId = MilesService.weekNumber(), milestone = nil }
		entries[player] = e
	end
	return e
end

-- A new week starts everyone's weekly total at zero.
local function rollWeek(profile, weekId: number)
	if profile.milesWeek ~= weekId then
		profile.milesWeek = weekId
		profile.weekStuds = 0
	end
end

--------------------------------------------------------------------------------------------------
-- Shown in this server: leaderstat and Player attributes
--------------------------------------------------------------------------------------------------

local function showTotals(player: Player, e)
	player:SetAttribute("RoadRageMiles", toMiles(e.total))
	player:SetAttribute("RoadRageMilesWeek", toMiles(e.week))
	local stats = player:FindFirstChild("leaderstats")
	local value = stats and stats:FindFirstChild("Miles")
	if value and value:IsA("IntValue") and value:GetAttribute("RoadRage") then
		value.Value = math.floor(e.total / MC.StudsPerMile)
	end
end

local function addLeaderstat(player: Player)
	if not MC.Leaderstat then
		return
	end
	local stats = player:FindFirstChild("leaderstats")
	if not stats then
		stats = Instance.new("Folder")
		stats.Name = "leaderstats"
		stats.Parent = player
	end
	if stats:FindFirstChild("Miles") then
		return -- the game already shows its own
	end
	local value = Instance.new("IntValue")
	value.Name = "Miles"
	value:SetAttribute("RoadRage", true)
	-- IsPrimary puts Miles first and sorts the player list by it, as Neighbors does with playtime.
	local primary = Instance.new("BoolValue")
	primary.Name = "IsPrimary"
	primary.Value = true
	primary.Parent = value
	value.Parent = stats
end

-- Copies the saved totals into the entry once the profile has loaded.
local function adopt(player: Player)
	local profile = DataService.waitFor(player, 60)
	if not profile or not player.Parent then
		return
	end
	local e = entry(player)
	local weekId = MilesService.weekNumber()
	rollWeek(profile, weekId)
	e.total, e.week, e.weekId = profile.driveStuds, profile.weekStuds, weekId
	e.saveable = DataService.isSaveable(player)
	-- One repair write per session (a no-op when the board already has it): last session's leave
	-- write may have failed or been skipped for budget.
	e.wroteTotal, e.wroteWeek, e.wroteWeekId = -1, -1, -1
	e.wroteAt = -math.huge
	local miles = e.total / MC.StudsPerMile
	e.milestone = 0
	for i, mark in MC.Milestones do
		if miles >= mark then
			e.milestone = i
		end
	end
	addLeaderstat(player)
	showTotals(player, e)
end

--------------------------------------------------------------------------------------------------
-- Measuring
--------------------------------------------------------------------------------------------------

local Effect = Remotes.event("Effect")

local function credit(player: Player, e, profile, studs: number)
	e.frac += studs
	local whole = math.floor(e.frac)
	if whole <= 0 then
		return
	end
	e.frac -= whole
	profile.driveStuds += whole
	profile.weekStuds += whole
	e.total, e.week, e.weekId = profile.driveStuds, profile.weekStuds, profile.milesWeek
	showTotals(player, e)
	local nextIndex = (e.milestone or 0) + 1
	local mark = MC.Milestones[nextIndex]
	if e.milestone and mark and e.total / MC.StudsPerMile >= mark then
		e.milestone = nextIndex
		Effect:FireClient(player, "Toast", { text = string.format("🏁 %d miles driven! Your rank is on 🏆 TOP DRIVERS in the lobby", mark) })
	end
end

local function sample(player: Player, now: number)
	local e = entry(player)
	local profile = DataService.get(player)
	if not profile or e.milestone == nil then
		e.last = nil -- not loaded (adopt hasn't run yet)
		return
	end
	e.saveable = DataService.isSaveable(player)
	local weekId = MilesService.weekNumber()
	if profile.milesWeek ~= weekId then
		rollWeek(profile, weekId)
		e.week, e.weekId = 0, weekId
		showTotals(player, e)
	end
	local model, root = VehicleService.getVehicle(player)
	if not model or not root or LobbyService.isInLobby(player) then
		e.last, e.model = nil, nil
		return
	end
	-- Only a car the server simulates: a client-owned car's position is whatever that client says.
	if not VehicleService.isServerOwned(root) then
		e.last, e.model = nil, nil
		return
	end
	local pos = root.Position
	local last, lastModel, lastAt = e.last, e.model, e.at
	e.last, e.model, e.at = pos, model, now
	if not last or lastModel ~= model then
		return
	end
	if VehicleService.secondsSinceTeleport(player) < MC.TeleportGrace then
		return
	end
	local dt = now - lastAt
	if dt <= 0 or dt > MC.SampleSeconds * 4 then
		return -- a server hitch: too long a gap to trust
	end
	local flat = Vector3.new(pos.X - last.X, 0, pos.Z - last.Z).Magnitude
	if flat ~= flat or flat > MC.JumpSpeed * dt then
		return
	end
	local studs = math.min(flat, MC.MaxSpeed * dt)
	local share
	if AutoDriveService.isOn(player) then
		share = MC.AutoDriveShare
	elseif not hostInput or now - (lastInput[player] or -math.huge) <= MC.InputWindow then
		share = 1
	else
		share = 0
	end
	if share > 0 and studs > 0.05 then
		credit(player, e, profile, studs * share)
	end
end

-- Listens to the host's RoadRageEvent for drive input. Only reads that a non-zero input arrived;
-- the host's own script validates and rate-limits it.
local function watchInput()
	local hostName = Config.Integration.HornRemoteName
	if hostName == "" then
		return
	end
	local remote = ReplicatedStorage:WaitForChild(hostName, 30)
	if not remote or not remote:IsA("RemoteEvent") then
		warn("[RoadRage] MilesService: the host's " .. hostName .. " RemoteEvent wasn't found, so miles count without the driver-input check")
		return
	end
	hostInput = true
	remote.OnServerEvent:Connect(function(player, action, a, b)
		if action == "input" and typeof(a) == "number" and typeof(b) == "number" and a == a and b == b then
			if math.abs(a) > MC.InputDeadzone or math.abs(b) > MC.InputDeadzone then
				lastInput[player] = os.clock()
			end
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Global boards
--------------------------------------------------------------------------------------------------

-- Requests left in this server's budget of one kind. Unknown (the enum or the call failed): no
-- limit from here, the pcalls round the requests still catch a throttle.
local function budget(kindName: string): number
	local ok, n = pcall(function()
		return DataStoreService:GetRequestBudgetForRequestType((Enum.DataStoreRequestType :: any)[kindName])
	end)
	return if ok and typeof(n) == "number" then n else math.huge
end

-- Keeps the larger of what the store has and `studs`: never lowers a score.
local function raise(store, key: string, studs: number): boolean
	local ok, err = false, nil
	for attempt = 1, 2 do
		ok, err = pcall(function()
			store:UpdateAsync(key, function(old)
				if typeof(old) == "number" and old >= studs then
					return nil -- nothing new: no write
				end
				return studs
			end)
		end)
		if ok then
			return true
		end
		if attempt < 2 then
			task.wait(attempt)
		end
	end
	warnOnce("[RoadRage] MilesService: a leaderboard write failed: " .. tostring(err))
	return false
end

-- Writes one player's totals if they changed. `force` (leaving, shutting down) skips the timer.
local function writeBoards(player: Player, e, force: boolean?)
	-- e.saveable, not DataService.isSaveable: when they leave, DataService may drop the profile first.
	if not allTimeStore or not e.saveable or e.writing then
		return -- e.writing: a leave write and the shutdown write can both reach the same player
	end
	if not force and os.clock() - e.wroteAt < MC.BoardWriteEvery then
		return
	end
	local minStuds = MC.MinMilesForBoard * MC.StudsPerMile
	local key = "u_" .. player.UserId
	local needTotal = e.total >= minStuds and e.total ~= e.wroteTotal
	local needWeek = e.week >= minStuds and (e.week ~= e.wroteWeek or e.weekId ~= e.wroteWeekId)
	if not needTotal and not needWeek then
		return
	end
	local writes = (if needTotal then 1 else 0) + (if needWeek then 1 else 0)
	-- An ordered UpdateAsync reads as well as writes: both budgets must have room.
	if budget("SetIncrementSortedAsync") < writes or budget("GetAsync") < writes then
		return -- try again next round
	end
	e.wroteAt = os.clock()
	e.writing = true
	local total, week, weekId = e.total, e.week, e.weekId
	local ok, err = pcall(function()
		if needTotal and raise(allTimeStore, key, total) then
			e.wroteTotal = total
		end
		local store = needWeek and weekStore(weekId)
		if store and raise(store, key, week) then
			e.wroteWeek, e.wroteWeekId = week, weekId
		end
	end)
	e.writing = false
	if not ok then
		warnOnce("[RoadRage] MilesService: board write failed: " .. tostring(err))
	end
end

local function readBoard(store): { { id: number, studs: number } }?
	local ok, result = pcall(function()
		local page = store:GetSortedAsync(false, MC.BoardSize, MC.MinMilesForBoard * MC.StudsPerMile)
		return page:GetCurrentPage()
	end)
	if not ok then
		warnOnce("[RoadRage] MilesService: couldn't read a leaderboard (Studio needs API access): " .. tostring(result))
		return nil
	end
	local rows = {}
	for _, item in result do
		local id = tonumber(string.match(tostring(item.key), "^u_(%d+)$"))
		if id and typeof(item.value) == "number" and not table.find(MC.Blocked, id) then
			table.insert(rows, { id = id, studs = item.value })
		end
	end
	return rows
end

-- Display names for board rows whose player isn't in this server, fetched once per id.
local function fetchNames(rows)
	local missing = {}
	for _, row in rows do
		if names[row.id] == nil and os.clock() >= (nameRetry[row.id] or 0) and not Players:GetPlayerByUserId(row.id) then
			table.insert(missing, row.id)
		end
	end
	if #missing == 0 then
		return
	end
	local ok, infos = pcall(UserService.GetUserInfosByUserIdsAsync, UserService, missing)
	if ok and typeof(infos) == "table" then
		for _, info in infos do
			if typeof(info) == "table" and typeof(info.Id) == "number" then
				names[info.Id] = if typeof(info.DisplayName) == "string" and info.DisplayName ~= "" then info.DisplayName else tostring(info.Username)
			end
		end
	end
	for _, id in missing do
		if names[id] == nil then
			local okName, name = pcall(Players.GetNameFromUserIdAsync, Players, id)
			if okName and typeof(name) == "string" then
				names[id] = name
			else
				nameRetry[id] = os.clock() + 600 -- shown as "Driver" until then
			end
		end
	end
end

local function refreshBoards()
	if not allTimeStore then
		return
	end
	if budget("GetSortedAsync") < 2 then
		return
	end
	local weekId = MilesService.weekNumber()
	local allTime = readBoard(allTimeStore)
	local store = weekStore(weekId)
	local week = store and readBoard(store)
	boardsOnline = allTime ~= nil
	if allTime then
		boards.allTime = allTime
		fetchNames(allTime)
	end
	if week then
		boards.week = week
		boardWeekId = weekId
		fetchNames(week)
	end
end

-- The global rows, with everyone in this server folded in at their live totals: the stores lag a
-- few minutes, and seeing yourself climb right away is the point.
local function merged(rows, weekly: boolean)
	local byId = {}
	local list = {}
	local weekId = MilesService.weekNumber()
	local rowsUsable = not weekly or boardWeekId == weekId
	if rowsUsable then
		for _, row in rows do
			local copy = { id = row.id, studs = row.studs }
			byId[row.id] = copy
			table.insert(list, copy)
		end
	end
	local minStuds = MC.MinMilesForBoard * MC.StudsPerMile
	for player, e in entries do
		if player.Parent and e.milestone ~= nil and not table.find(MC.Blocked, player.UserId) then
			local studs = if weekly then (if e.weekId == weekId then e.week else 0) else e.total
			local row = byId[player.UserId]
			if row then
				row.studs = math.max(row.studs, studs)
			elseif studs >= minStuds then
				table.insert(list, { id = player.UserId, studs = studs })
			end
		end
	end
	table.sort(list, function(a, b)
		if a.studs ~= b.studs then
			return a.studs > b.studs
		end
		return a.id < b.id
	end)
	local out = {}
	for i = 1, math.min(#list, MC.BoardSize) do
		local row = list[i]
		local inServer = Players:GetPlayerByUserId(row.id)
		table.insert(out, {
			id = row.id,
			name = if inServer then inServer.DisplayName else (names[row.id] or "Driver"),
			miles = toMiles(row.studs),
		})
	end
	return out
end

local lastPublished = { week = "", allTime = "" }
local function publish()
	local weekId = MilesService.weekNumber()
	local week = HttpService:JSONEncode(merged(boards.week, true))
	local allTime = HttpService:JSONEncode(merged(boards.allTime, false))
	if week ~= lastPublished.week then
		lastPublished.week = week
		folder:SetAttribute("Week", week)
	end
	if allTime ~= lastPublished.allTime then
		lastPublished.allTime = allTime
		folder:SetAttribute("AllTime", allTime)
	end
	folder:SetAttribute("WeekId", weekId)
	folder:SetAttribute("WeekEnds", weekEnds(weekId))
	folder:SetAttribute("Online", boardsOnline)
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function MilesService.init()
	if not MC.Enabled then
		return
	end
	folder = Instance.new("Folder")
	folder.Name = "RoadRageMiles"
	folder:SetAttribute("StudsPerMile", MC.StudsPerMile)
	folder:SetAttribute("Online", false)
	folder:SetAttribute("Week", "[]")
	folder:SetAttribute("AllTime", "[]")
	folder.Parent = ReplicatedStorage
	local ok, store = pcall(function()
		return DataStoreService:GetOrderedDataStore(MC.StoreName)
	end)
	allTimeStore = if ok then store else nil
end

function MilesService.start()
	if not MC.Enabled then
		return
	end
	task.spawn(watchInput)
	Players.PlayerAdded:Connect(function(player)
		adopt(player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(adopt, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		local e = entries[player]
		entries[player] = nil
		lastInput[player] = nil
		-- The saved totals are already in the profile; this is only the global boards, from the
		-- totals cached in the entry (DataService may drop the profile first).
		if e and e.milestone ~= nil then
			writeBoards(player, e, true)
		end
	end)
	game:BindToClose(function()
		-- Best effort, all at once, CloseSeconds at most: whatever doesn't make it is written next session.
		local pending = 0
		for player, e in entries do
			if e.milestone ~= nil then
				pending += 1
				task.spawn(function()
					pcall(writeBoards, player, e, true)
					pending -= 1
				end)
			end
		end
		local deadline = os.clock() + MC.CloseSeconds
		while pending > 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)

	-- Board loop: reads every BoardRefresh seconds, writes on each player's timer, publishes the
	-- merged boards every few seconds (cheap: only changed JSON is set).
	task.spawn(function()
		local nextRead = 0
		while true do
			local now = os.clock()
			if now >= nextRead then
				nextRead = now + MC.BoardRefresh
				local okRead, err = pcall(refreshBoards)
				if not okRead then
					warnOnce("[RoadRage] MilesService: board refresh failed: " .. tostring(err))
				end
			end
			for player, e in entries do
				if player.Parent and e.milestone ~= nil then
					local okWrite, err = pcall(writeBoards, player, e)
					if not okWrite then
						warnOnce("[RoadRage] MilesService: board write failed: " .. tostring(err))
					end
				end
			end
			local okPub, err = pcall(publish)
			if not okPub then
				warnOnce("[RoadRage] MilesService: publishing the boards failed: " .. tostring(err))
			end
			task.wait(MC.PublishSeconds)
		end
	end)

	-- Measuring loop. One player's error never stops the others.
	while true do
		task.wait(MC.SampleSeconds)
		local now = os.clock()
		for _, player in Players:GetPlayers() do
			local ok, err = pcall(sample, player, now)
			if not ok then
				warnOnce("[RoadRage] MilesService: sample failed for a player: " .. tostring(err))
			end
		end
	end
end

return MilesService
