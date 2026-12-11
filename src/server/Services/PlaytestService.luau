--[[
	PlaytestService: what a busy server is doing, for playtests (Config.Playtest).

	Every SnapshotSeconds it writes one line to the server log (F9 > Server in a live game):
	players, the server's physics rate and frame time, memory, network, NPC traffic against the
	server's total and the jam's cap (how many cars hold traffic walls, how many wall slots are short
	of a car, and the share of the wanted traffic each driver gets), DataStore budget left, errors and
	rate-limited remote calls since the last line. It warns when a number crosses
	Config.Playtest.Warn, and when a player's cash, Bolts or car copies grow faster than
	Config.Playtest.Economy allows: a possible exploit to look at, never acted on.

	Testers type /bug <what happened> in chat (not /report: players would take that for Roblox's abuse report). The report is logged at once with where
	they were, what they drove and the server's state, and kept in the server's record. Reports are
	only read by the developers, never shown to other players.

	The record is saved to the DataStore Config.Playtest.StoreName under the server's JobId every
	SaveEvery snapshots and when the server closes, so it survives the server. Read it afterwards
	from Studio's command bar (Game Settings > Security > Enable Studio Access to API Services):
	  require(game.ServerScriptService.RoadRageServer.Services.PlaytestService).report()
	  require(game.ServerScriptService.RoadRageServer.Services.PlaytestService).report("<server key>")
	The first lists recent servers; the second prints one server's full summary.

	Nothing here changes the game: it reads other services and logs. Enabled = false before launch.
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local LogService = game:GetService("LogService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local TextChatService = game:GetService("TextChatService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local PC = Config.Playtest or { Enabled = false }
local WARN = PC.Warn or {}
local ECON = PC.Economy or {}
local BUG = PC.Bug or {}

local PlaytestService = {}

local STUDIO = RunService:IsStudio()
local INDEX_KEY = "index"

local started = os.clock()
local startedAt = os.time()
local serverKey = if game.JobId ~= "" then game.JobId else "studio-" .. tostring(startedAt)

local record = {
	key = serverKey,
	placeId = game.PlaceId,
	placeVersion = game.PlaceVersion,
	startedAt = startedAt,
	snapshots = {}, -- compact rows, oldest first (snapshot below)
	peaks = { players = 0, cars = 0, memory = 0, minFps = 1e9, maxHeartbeat = 0, maxSend = 0 },
	errors = {}, -- [message] = { count, first (seconds since start), kind }
	errorCount = 0,
	warnCount = 0,
	bugs = {},
	economy = {}, -- flagged players
	income = {}, -- per snapshot: median 💵 and 🔩 per minute among players there for both
	-- Per player (key = tostring(UserId)), seconds since the server started, for the playtest's
	-- numbers: join, first time on the road, first honk, first neighbour (another driver within
	-- voice range), first quick chat, first match, and minutes in the server (rejoins add up).
	people = {},
}

-- Errors and [RoadRage] warnings since the last snapshot (LogService). Never print inside the
-- handler: that would feed it its own output.
local errorsSince, warnsSince = 0, 0
local uniqueErrors = 0

-- Per player: the values seen at each snapshot, newest last, for the economy watch.
local history = {} -- [userId] = { { t, cash, bolts, copies } }
local flaggedAt = {} -- [userId] = os.clock() of the last economy flag
local lastWarn = {} -- [kind] = os.clock()
local lastBug = {} -- [userId] = os.clock()
local bugCount = {} -- [userId] = reports filed this server
local lastRejected = 0
local snapshotCount = 0

local store = nil
local function getStore()
	if store == nil then
		local ok, result = pcall(function()
			return DataStoreService:GetDataStore(PC.StoreName or "RoadRage_Playtest_v1")
		end)
		store = if ok then result else nil -- not cached when it failed: turning API access on works without a restart
	end
	return store
end

-- Other services, found when first needed: this one boots last and only reads them.
local services = {}
local function service(name: string)
	if services[name] == nil then
		local module = script.Parent:FindFirstChild(name)
		local ok, result = false, nil
		if module then
			ok, result = pcall(require, module)
		end
		services[name] = if ok then result else false
	end
	return services[name] or nil
end

local function rateLimiter()
	if services.RateLimiter == nil then
		local util = script.Parent.Parent:FindFirstChild("Util")
		local module = util and util:FindFirstChild("RateLimiter")
		local ok, result = false, nil
		if module then
			ok, result = pcall(require, module)
		end
		services.RateLimiter = if ok then result else false
	end
	return services.RateLimiter or nil
end

local function stat(name: string): number?
	local ok, value = pcall(function()
		return (Stats :: any)[name]
	end)
	if ok and typeof(value) == "number" then
		return value
	end
	return nil
end

local function round(value: number?, places: number?): number?
	if typeof(value) ~= "number" or value ~= value then
		return nil
	end
	local m = 10 ^ (places or 0)
	return math.floor(value * m + 0.5) / m
end

local function clock(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	return string.format("%d:%02d", seconds // 3600, (seconds % 3600) // 60)
end

local function warnOnce(kind: string, text: string)
	local now = os.clock()
	if now - (lastWarn[kind] or -1e9) < (WARN.Cooldown or 60) then
		return
	end
	lastWarn[kind] = now
	warn("[Playtest] " .. text)
end

-- Cuts a string to at most maxBytes without splitting a character. DataStores refuse a record that
-- holds invalid UTF-8, and one cut emoji in a bug report would stop every later save of it.
local function cut(text: string, maxBytes: number): string
	if utf8.len(text) == nil then
		text = (string.gsub(text, "[\128-\255]", "?"))
	end
	if #text <= maxBytes then
		return text
	end
	local stop = maxBytes
	while stop > 0 and utf8.len(string.sub(text, 1, stop)) == nil do
		stop -= 1
	end
	return string.sub(text, 1, stop)
end

local function median(list: { number }): number?
	if #list == 0 then
		return nil
	end
	table.sort(list)
	local mid = (#list + 1) / 2
	return (list[math.floor(mid)] + list[math.ceil(mid)]) / 2
end

--------------------------------------------------------------------------------------------------
-- What a player has, for the economy watch and bug reports
--------------------------------------------------------------------------------------------------

local function wallet(player: Player)
	local data = service("DataService")
	local profile = data and data.get(player)
	if not profile then
		return nil, nil
	end
	return profile.cash, profile.bolts
end

local function copiesOf(player: Player): number?
	local garage = service("GarageService")
	if not garage or not garage.audit then
		return nil
	end
	local ok, audit = pcall(garage.audit, player)
	if ok and type(audit) == "table" then
		return audit.copies
	end
	return nil
end

local function carOf(player: Player): (string?, Vector3?)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local cars = workspace:FindFirstChild("RageCars")
	for _, model in (if cars then cars:GetChildren() else {}) do
		if model:GetAttribute("DriverId") == player.UserId and model:IsA("Model") then
			return model:GetAttribute("CarId"), model:GetPivot().Position
		end
	end
	return nil, if root and root:IsA("BasePart") then root.Position else nil
end

local function inLobby(player: Player): boolean?
	local lobby = service("LobbyService")
	if lobby and lobby.isInLobby then
		local ok, result = pcall(lobby.isInLobby, player)
		if ok then
			return result == true
		end
	end
	return nil
end

-- Compares each player's cash, Bolts and copies with WindowSeconds ago and flags fast growth. Also
-- works out this snapshot's income: the median change per minute among players seen last time too.
local function watchEconomy(t: number)
	local window = ECON.WindowSeconds or 600
	local cashRates, boltRates = {}, {}
	local seen = {}
	for _, player in Players:GetPlayers() do
		local cash, bolts = wallet(player)
		if cash then
			local id = player.UserId
			seen[id] = true
			local copies = copiesOf(player)
			local rows = history[id] or {}
			history[id] = rows
			local previous = rows[#rows]
			if previous and t > previous.t then
				local minutes = (t - previous.t) / 60
				table.insert(cashRates, (cash - previous.cash) / minutes)
				if bolts and previous.bolts then
					table.insert(boltRates, (bolts - previous.bolts) / minutes)
				end
			end
			table.insert(rows, { t = t, cash = cash, bolts = bolts, copies = copies })
			-- The oldest row still inside the window is the baseline.
			while #rows > 2 and rows[2].t <= t - window do
				table.remove(rows, 1)
			end
			local base = rows[1]
			if base and base.t < t and os.clock() - (flaggedAt[id] or -1e9) >= window then
				local cashUp = cash - base.cash
				local boltsUp = if bolts and base.bolts then bolts - base.bolts else 0
				local copiesUp = if copies and base.copies then copies - base.copies else 0
				local why = {}
				if cashUp >= (ECON.Cash or math.huge) then
					table.insert(why, string.format("+$%d cash", cashUp))
				end
				if boltsUp >= (ECON.Bolts or math.huge) then
					table.insert(why, string.format("+%d Bolts", boltsUp))
				end
				if copiesUp >= (ECON.Copies or math.huge) then
					table.insert(why, string.format("+%d cars", copiesUp))
				end
				if #why > 0 then
					flaggedAt[id] = os.clock()
					local minutes = math.max(1, math.floor((t - base.t) / 60 + 0.5))
					local text = string.format("%s (%d) gained %s in %d min. Check it isn't an exploit.",
						player.Name, id, table.concat(why, ", "), minutes)
					warn("[Playtest] ECONOMY " .. text)
					if #record.economy < 100 then
						table.insert(record.economy, { t = t, u = id, n = player.Name, text = text })
					end
				end
			end
		end
	end
	for id in history do
		if not seen[id] then
			history[id] = nil -- left: their next visit starts a new baseline
		end
	end
	local cashRate, boltRate = median(cashRates), median(boltRates)
	if cashRate or boltRate then
		table.insert(record.income, { t = t, cash = round(cashRate), bolts = round(boltRate), n = #cashRates })
		while #record.income > (PC.KeepSnapshots or 240) do
			table.remove(record.income, 1)
		end
	end
	return cashRate, boltRate
end

--------------------------------------------------------------------------------------------------
-- Snapshots
--------------------------------------------------------------------------------------------------

local function dataStoreBudget(): number?
	local lowest = nil
	for _, kind in { Enum.DataStoreRequestType.GetAsync, Enum.DataStoreRequestType.UpdateAsync, Enum.DataStoreRequestType.SetIncrementAsync } do
		local ok, budget = pcall(function()
			return DataStoreService:GetRequestBudgetForRequestType(kind)
		end)
		if ok and typeof(budget) == "number" then
			lowest = if lowest then math.min(lowest, budget) else budget
		end
	end
	return lowest
end

local settleMinutes: () -> () -- below, with the per-player timings

local function save()
	if not PC.Enabled or (STUDIO and not PC.SaveInStudio) then
		return
	end
	local target = getStore()
	if not target then
		return
	end
	record.savedAt = os.time()
	record.seconds = math.floor(os.clock() - started)
	pcall(settleMinutes)
	local ok, err = pcall(function()
		target:SetAsync(serverKey, record)
	end)
	if not ok then
		warn("[Playtest] Couldn't save this server's record: " .. tostring(err))
		return
	end
	-- The index lists recent servers for report(): one row per server, newest last.
	local trimmed = {}
	pcall(function()
		target:UpdateAsync(INDEX_KEY, function(old)
			local rows = if type(old) == "table" then old else {}
			local row = nil
			for _, existing in rows do
				if existing.key == serverKey then
					row = existing
				end
			end
			if not row then
				row = { key = serverKey }
				table.insert(rows, row)
			end
			row.startedAt = startedAt
			row.seconds = record.seconds
			row.players = record.peaks.players
			row.version = record.placeVersion
			while #rows > (PC.KeepServers or 30) do
				local dropped = table.remove(rows, 1)
				if type(dropped) == "table" and type(dropped.key) == "string" then
					table.insert(trimmed, dropped.key)
				end
			end
			return rows
		end)
	end)
	-- Records that fell off the index go too: they hold user ids, names and testers' text.
	for _, key in trimmed do
		pcall(function()
			target:RemoveAsync(key)
		end)
	end
end

-- Saves soon, at most once every 7 seconds (DataStore throttles writes to one key closer together).
local saving, saveAgain, lastSave = false, false, -1e9
local function saveSoon()
	if saving then
		saveAgain = true
		return
	end
	saving = true
	task.spawn(function()
		local waitFor = 7 - (os.clock() - lastSave)
		if waitFor > 0 then
			task.wait(waitFor)
		end
		repeat
			saveAgain = false
			lastSave = os.clock()
			save()
			if saveAgain then
				task.wait(7)
			end
		until not saveAgain
		saving = false
	end)
end

local function snapshot()
	local t = math.floor(os.clock() - started)
	local players = Players:GetPlayers()
	local row: { [string]: any } = { t = t, p = #players }
	local lobbyCount = 0
	for _, player in players do
		if inLobby(player) then
			lobbyCount += 1
		end
	end
	row.lobby = lobbyCount
	row.fps = round(workspace:GetRealPhysicsFPS(), 1)
	row.hb = round(stat("HeartbeatTimeMs"), 1)
	row.phys = round(stat("PhysicsStepTimeMs"), 1)
	row.mem = round(Stats:GetTotalMemoryUsageMb())
	row.send = round(stat("DataSendKbps"))
	row.recv = round(stat("DataReceiveKbps"))
	row.inst = stat("InstanceCount")
	row.moving = stat("MovingPrimitivesCount")
	local traffic = service("TrafficService")
	if traffic and traffic.stats then
		local ok, s = pcall(traffic.stats)
		if ok and type(s) == "table" then
			row.cars = s.total
			row.walls = s.walls
			row.drivers = s.drivers
			row.jam = s.groups and s.groups.highway and s.groups.highway[1]
			row.jamCap = s.jamCap -- the jam's real cap (its own budget plus the loop round city joins)
			row.cap = s.serverCap -- every budget together (nil: no total)
			row.share = s.share -- of what the road round drivers wanted, after stretching it thin
			row.short = s.wallShort -- wall slots with no car
			row.cityCars = 0
			for group, pair in s.groups or {} do
				if group ~= "highway" then
					row.cityCars += pair[1]
				end
			end
		end
	end
	row.ds = dataStoreBudget()
	row.err, row.warn = errorsSince, warnsSince
	errorsSince, warnsSince = 0, 0
	local limiter = rateLimiter()
	if limiter and typeof(limiter.rejected) == "number" then
		row.limited = limiter.rejected - lastRejected
		lastRejected = limiter.rejected
	end
	local cashRate, boltRate = watchEconomy(t)
	row.cashMin, row.boltsMin = round(cashRate), round(boltRate)

	table.insert(record.snapshots, row)
	while #record.snapshots > (PC.KeepSnapshots or 240) do
		table.remove(record.snapshots, 1)
	end
	local peaks = record.peaks
	peaks.players = math.max(peaks.players, row.p)
	peaks.cars = math.max(peaks.cars, row.cars or 0)
	peaks.memory = math.max(peaks.memory, row.mem or 0)
	peaks.maxSend = math.max(peaks.maxSend, row.send or 0)
	peaks.maxHeartbeat = math.max(peaks.maxHeartbeat, row.hb or 0)
	if row.p > 0 and row.fps then
		peaks.minFps = math.min(peaks.minFps, row.fps)
	end

	-- One line in the server log.
	print(string.format(
		"[Playtest] %s | %d players (%d in lobby) | physics %s fps, frame %s ms | %s MB | send %s kbps | NPC %s/%s (jam %s/%s, walls %s, %s short, city %s, share %s) | DS %s | errors %d, warnings %d, limited %s | per player %s $/min, %s bolts/min",
		clock(t), row.p, lobbyCount, tostring(row.fps or "?"), tostring(row.hb or "?"), tostring(row.mem or "?"),
		tostring(row.send or "?"), tostring(row.cars or "?"), tostring(row.cap or "-"), tostring(row.jam or "?"), tostring(row.jamCap or "?"),
		tostring(row.walls or "?"), tostring(row.short or "?"), tostring(row.cityCars or "?"), tostring(row.share or "?"), tostring(row.ds or "?"), row.err, row.warn,
		tostring(row.limited or "?"), tostring(row.cashMin or "?"), tostring(row.boltsMin or "?")
	))

	-- Warnings, each at most once a minute.
	if row.p > 0 then
		if row.fps and WARN.PhysicsFps and row.fps < WARN.PhysicsFps then
			warnOnce("fps", string.format("Server physics at %.1f fps with %d players and %s NPC cars.", row.fps, row.p, tostring(row.cars or "?")))
		end
		if row.hb and WARN.HeartbeatMs and row.hb > WARN.HeartbeatMs then
			warnOnce("hb", string.format("Server frame time %.1f ms with %d players.", row.hb, row.p))
		end
		if row.mem and WARN.MemoryMb and row.mem > WARN.MemoryMb then
			warnOnce("mem", string.format("Server memory at %d MB.", row.mem))
		end
		if row.send and WARN.SendKbps and row.send > WARN.SendKbps then
			warnOnce("send", string.format("Server sending %d kbps to %d players.", row.send, row.p))
		end
		if row.ds and WARN.DataStoreBudget and row.ds < WARN.DataStoreBudget then
			warnOnce("ds", string.format("DataStore budget down to %d requests: saves may queue.", row.ds))
		end
	end

	snapshotCount += 1
	if snapshotCount % math.max(1, PC.SaveEvery or 10) == 0 then
		saveSoon()
	end
end

--------------------------------------------------------------------------------------------------
-- Per-player timings (the playtest's "time to first conversation" and "how long they stayed")
--------------------------------------------------------------------------------------------------

local PEOPLE_MAX = 200 -- players kept per server record (a public server could see many)
local peopleCount = 0
local joinedAt = {} -- [Player] = os.clock() of this visit's join

local function personOf(player: Player)
	local key = tostring(player.UserId)
	local person = record.people[key]
	if not person then
		if peopleCount >= PEOPLE_MAX then
			return nil
		end
		peopleCount += 1
		person = { name = cut(player.Name, 40), join = math.floor(os.clock() - started), minutes = 0, visits = 0 }
		record.people[key] = person
	end
	return person
end

-- Sets a "first time" field once.
local function first(player: Player, field: string)
	local person = personOf(player)
	if person and person[field] == nil then
		person[field] = math.floor(os.clock() - started)
	end
end

local function onJoin(player: Player)
	local person = personOf(player)
	if person then
		person.visits += 1
	end
	joinedAt[player] = os.clock()
end

local function onLeave(player: Player)
	local person = personOf(player)
	local since = joinedAt[player]
	joinedAt[player] = nil
	if person and since then
		person.minutes = round(person.minutes + (os.clock() - since) / 60, 1)
		person.left = math.floor(os.clock() - started)
	end
end

-- Honks come in through the host's RoadRageEvent as well as our Honk remote, so they're read from
-- RageService.Honked (one fire per honk it accepted). Connected on the first poll, once the game's
-- services have loaded.
local honkConnected = false
local function connectHonks()
	if honkConnected then
		return
	end
	local rage = service("RageService")
	if rage and typeof(rage.Honked) == "Instance" and rage.Honked:IsA("BindableEvent") then
		rage.Honked.Event:Connect(function(player)
			if typeof(player) == "Instance" and player:IsA("Player") then
				first(player, "honk")
			end
		end)
		honkConnected = true
	end
end

-- Every few seconds: who is on the road, next to another driver, or matched. Read-only.
local function pollPeople()
	connectHonks()
	local traffic = service("TrafficService")
	local jam = service("JamService")
	local match = service("MatchService")
	for _, player in Players:GetPlayers() do
		if traffic and traffic.getTrack and traffic.getTrack(player) ~= nil then
			first(player, "road")
		end
		if jam and jam.getNeighbors then
			local neighbours = jam.getNeighbors(player)
			if type(neighbours) == "table" and #neighbours > 0 then
				first(player, "neighbour")
			end
		end
		if match and match.getPartner and match.getPartner(player) ~= nil then
			first(player, "matched")
		end
	end
end

local function watchPeople()
	Players.PlayerAdded:Connect(onJoin)
	Players.PlayerRemoving:Connect(onLeave)
	for _, player in Players:GetPlayers() do
		onJoin(player)
	end
	-- An extra listener on the game's own JamAction remote, only to note the first quick chat TAP
	-- (before JamService's checks: cooldown, chat permission, filter). It never answers or changes
	-- anything; JamService still handles the call.
	task.spawn(function()
		local folder = ReplicatedStorage:WaitForChild("RoadRageRemotes", 60)
		local action = folder and folder:WaitForChild("JamAction", 30)
		if action and action:IsA("RemoteEvent") then
			action.OnServerEvent:Connect(function(player, kind)
				if kind == "chat" then
					first(player, "chat")
				end
			end)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(5)
			local ok, err = pcall(pollPeople)
			if not ok then
				warnOnce("timings", "Player timings failed: " .. tostring(err)) -- and keep polling
			end
		end
	end)
end

-- Before a save: add the time so far for everyone still here (the record must be right even if
-- the server dies before they leave).
settleMinutes = function()
	local now = os.clock()
	for player, since in joinedAt do
		local person = personOf(player)
		if person then
			person.minutes = round(person.minutes + (now - since) / 60, 1)
		end
		joinedAt[player] = now
	end
end

--------------------------------------------------------------------------------------------------
-- /bug reports
--------------------------------------------------------------------------------------------------

local function onBug(player: Player, text: string)
	if type(text) ~= "string" then
		return
	end
	text = text:gsub("^%s*/%a+%s*", ""):gsub("^%s+", ""):gsub("%s+$", "")
	local id = player.UserId
	local now = os.clock()
	local effect = ReplicatedStorage:FindFirstChild("RoadRageRemotes")
	effect = effect and effect:FindFirstChild("Effect")
	local function tell(message: string)
		if effect and effect:IsA("RemoteEvent") then
			effect:FireClient(player, "Toast", { text = message })
		end
	end
	if text == "" then
		tell("🐞 Type /bug and then what happened, for example: /bug my car fell through the road")
		return
	end
	if now - (lastBug[id] or -1e9) < (BUG.Cooldown or 20) then
		tell("🐞 Got your last report. Wait a few seconds before the next one.")
		return
	end
	if (bugCount[id] or 0) >= (BUG.MaxPerPlayer or 15) or #record.bugs >= (BUG.MaxPerServer or 150) then
		tell("🐞 Thanks! That's all the reports this server can take from you.")
		return
	end
	lastBug[id] = now
	bugCount[id] = (bugCount[id] or 0) + 1
	text = cut((string.gsub(text, "%c", " ")), BUG.MaxLength or 300) -- no newlines: they could fake log lines
	local carId, position = carOf(player)
	local t = math.floor(now - started)
	local report = {
		t = t,
		u = id,
		n = player.Name,
		text = text,
		car = carId,
		pos = if position then { round(position.X), round(position.Y), round(position.Z) } else nil,
		lobby = inLobby(player),
		players = #Players:GetPlayers(),
		fps = round(workspace:GetRealPhysicsFPS(), 1),
	}
	table.insert(record.bugs, report)
	warn(string.format("[Playtest] BUG #%d from %s at %s (%s, %s): %s", #record.bugs, player.Name, clock(t),
		tostring(carId or "no car"), if position then string.format("%d, %d, %d", position.X, position.Y, position.Z) else "?", text))
	tell("🐞 Bug noted for the developers. Thanks! (To report a player, use Report in the Roblox menu.)")
	saveSoon() -- reports are the most useful part: don't wait five minutes
end

local function setupBugCommand()
	-- Both ways are set up, whatever ChatVersion says: the place still reads LegacyChatService in
	-- Studio, but Roblox runs every live server on TextChatService since the 2025 migration, so
	-- trusting the property could leave /bug dead live. The same report arriving both ways (or
	-- twice) within a few seconds is filed once.
	local lastText = {} -- [Player] = { text, at }
	local function report(player: Player, text: string)
		local key = string.lower((text:gsub("^%s*/%a+%s*", "")))
		local previous = lastText[player]
		if previous and previous[1] == key and os.clock() - previous[2] < 5 then
			return
		end
		lastText[player] = { key, os.clock() }
		onBug(player, text)
	end
	Players.PlayerRemoving:Connect(function(player)
		lastText[player] = nil
	end)
	-- TextChatService: a real chat command, so "/bug ..." isn't sent to everyone as a message.
	pcall(function()
		local command = Instance.new("TextChatCommand")
		command.Name = "RoadRageBugCommand"
		command.PrimaryAlias = "/bug"
		command.Triggered:Connect(function(source, text)
			local player = source and Players:GetPlayerByUserId(source.UserId)
			if player then
				report(player, text)
			end
		end)
		command.Parent = TextChatService
	end)
	-- The legacy chat (and any chat that still fires Player.Chatted): plain messages that start with /bug.
	local function watch(player: Player)
		player.Chatted:Connect(function(message)
			local lower = string.lower(message)
			if string.sub(lower, 1, 4) == "/bug" then
				report(player, message)
			end
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
end

--------------------------------------------------------------------------------------------------
-- Errors
--------------------------------------------------------------------------------------------------

local function onMessage(message: string, kind: Enum.MessageType)
	local isError = kind == Enum.MessageType.MessageError
	local isOurWarning = kind == Enum.MessageType.MessageWarning and string.sub(message, 1, 10) == "[RoadRage]"
	if not isError and not isOurWarning then
		return
	end
	if isError then
		errorsSince += 1
		record.errorCount += 1
	else
		warnsSince += 1
		record.warnCount += 1
	end
	-- Group repeats: the same message with different numbers in it is the same problem.
	local key = cut((string.gsub(message, "%d+", "#")), 200)
	local entry = record.errors[key]
	if entry then
		entry[1] += 1
	elseif uniqueErrors < (PC.KeepErrors or 40) then
		uniqueErrors += 1
		record.errors[key] = { 1, math.floor(os.clock() - started), if isError then "error" else "warning" }
	end
end

--------------------------------------------------------------------------------------------------
-- Reading results (Studio command bar)
--------------------------------------------------------------------------------------------------

-- The playtest's numbers, per player: minutes after THEY joined (not after the server started).
local function addPeople(r, add)
	local rows = {}
	for userId, person in r.people or {} do
		table.insert(rows, { id = userId, p = person })
	end
	if #rows > 0 then
		table.sort(rows, function(a, b)
			return (a.p.join or 0) < (b.p.join or 0)
		end)
		local function after(person, field): number?
			local at = person[field]
			return if at and person.join then round((at - person.join) / 60, 1) else nil
		end
		local medians = { road = {}, honk = {}, neighbour = {}, chat = {}, matched = {}, minutes = {} }
		add(string.format("  Players (%d). Minutes after they joined: on the road, first honk, first neighbour, first quick chat tap, first match; then minutes played:", #rows))
		for _, row in rows do
			local person = row.p
			local values = {}
			for _, field in { "road", "honk", "neighbour", "chat", "matched" } do
				local value = after(person, field)
				values[field] = value
				if value then
					table.insert(medians[field], value)
				end
			end
			table.insert(medians.minutes, person.minutes or 0)
			add(string.format("    %-20s joined %s  road %s  honk %s  neighbour %s  chat %s  match %s  played %s min (%s visits)", tostring(person.name),
				clock(person.join or 0), tostring(values.road or "-"), tostring(values.honk or "-"), tostring(values.neighbour or "-"),
				tostring(values.chat or "-"), tostring(values.matched or "-"), tostring(person.minutes), tostring(person.visits)))
		end
		local function m(list)
			return if #list > 0 then string.format("%s (%d of %d)", tostring(round(median(list), 1)), #list, #rows) else "-"
		end
		add(string.format("  Medians: road %s, first honk %s, first neighbour %s, first quick chat tap %s, first match %s, minutes played %s",
			m(medians.road), m(medians.honk), m(medians.neighbour), m(medians.chat), m(medians.matched), m(medians.minutes)))
	end
end

local function summary(r): string
	local lines = {}
	local function add(text: string)
		table.insert(lines, text)
	end
	add(string.format("Server %s (place version %s), started %s UTC, ran %s", tostring(r.key), tostring(r.placeVersion),
		os.date("!%Y-%m-%d %H:%M", r.startedAt or 0), clock(r.seconds or 0)))
	local peaks = r.peaks or {}
	add(string.format("  Peak %s players | min physics %s fps | max frame %s ms | peak memory %s MB | peak NPC %s | max send %s kbps",
		tostring(peaks.players), tostring(if peaks.minFps and peaks.minFps < 1e9 then peaks.minFps else "?"), tostring(peaks.maxHeartbeat),
		tostring(peaks.memory), tostring(peaks.cars), tostring(peaks.maxSend)))
	add(string.format("  %s errors, %s [RoadRage] warnings, %d bug reports, %d economy flags", tostring(r.errorCount),
		tostring(r.warnCount), #(r.bugs or {}), #(r.economy or {})))
	-- Income while the server was busy (5+ players): the median of each snapshot's median.
	local cashes, bolts = {}, {}
	for _, row in r.income or {} do
		if (row.n or 0) >= 5 then
			if row.cash then table.insert(cashes, row.cash) end
			if row.bolts then table.insert(bolts, row.bolts) end
		end
	end
	if #cashes > 0 then
		add(string.format("  Income with 5+ players: about $%s cash and %s Bolts a minute per player (net, after spending)",
			tostring(round(median(cashes))), tostring(round(median(bolts)))))
	end
	-- Every 10th snapshot, to show the shape of the session.
	add("  time  players  physics  frame  memory  NPC/total (jam/cap, walls, short, share)  send")
	for index, row in r.snapshots or {} do
		if index % 10 == 1 or index == #r.snapshots then
			add(string.format("  %5s  %7s  %7s  %5s  %6s  %s/%s (%s/%s, %s, %s, %s)  %s", clock(row.t or 0), tostring(row.p), tostring(row.fps),
				tostring(row.hb), tostring(row.mem), tostring(row.cars), tostring(row.cap or "-"), tostring(row.jam), tostring(row.jamCap),
				tostring(row.walls), tostring(row.short or "-"), tostring(row.share or "-"), tostring(row.send)))
		end
	end
	local sorted = {}
	for message, entry in r.errors or {} do
		table.insert(sorted, { message = message, count = entry[1], first = entry[2], kind = entry[3] })
	end
	table.sort(sorted, function(a, b)
		return a.count > b.count
	end)
	if #sorted > 0 then
		add("  Errors and warnings (most frequent first):")
		for index = 1, math.min(15, #sorted) do
			local e = sorted[index]
			add(string.format("    %dx %s (first at %s): %s", e.count, e.kind, clock(e.first or 0), e.message))
		end
	end
	local listed, listError = pcall(addPeople, r, add)
	if not listed then
		add("  (player timings couldn't be listed: " .. tostring(listError) .. ")")
	end
	if #(r.bugs or {}) > 0 then
		add("  Bug reports:")
		for _, bug in r.bugs do
			add(string.format("    %s %s (%s, %s players, %s fps%s): %s", clock(bug.t or 0), tostring(bug.n), tostring(bug.car or "no car"),
				tostring(bug.players), tostring(bug.fps), if bug.pos then ", at " .. table.concat(bug.pos, ", ") else "", tostring(bug.text)))
		end
	end
	if #(r.economy or {}) > 0 then
		add("  Economy flags:")
		for _, flag in r.economy do
			add("    " .. clock(flag.t or 0) .. " " .. tostring(flag.text))
		end
	end
	return table.concat(lines, "\n")
end

-- report(): lists the saved servers. report(key): prints that server's summary and returns its
-- record as JSON (HttpService:JSONEncode), so it can be pasted for a closer look.
function PlaytestService.report(key: string?)
	local target = getStore()
	if not target then
		warn("[Playtest] No DataStore. Open the PUBLISHED place (File > Open from Roblox, not a local .rbxlx) and turn on Game Settings > Security > Enable Studio Access to API Services.")
		return nil
	end
	if not key then
		local ok, rows = pcall(function()
			return target:GetAsync(INDEX_KEY)
		end)
		if not ok or type(rows) ~= "table" or #rows == 0 then
			print("[Playtest] No saved servers yet." .. (if ok then "" else " " .. tostring(rows)))
			return nil
		end
		print("[Playtest] Saved servers, newest last. report(\"<key>\") prints one:")
		for _, row in rows do
			print(string.format("  %s  started %s UTC  ran %s  peak %s players  version %s", tostring(row.key),
				os.date("!%Y-%m-%d %H:%M", row.startedAt or 0), clock(row.seconds or 0), tostring(row.players), tostring(row.version)))
		end
		return rows
	end
	local ok, r = pcall(function()
		return target:GetAsync(key)
	end)
	if not ok or type(r) ~= "table" then
		warn("[Playtest] Couldn't read " .. key .. ": " .. tostring(r))
		return nil
	end
	print(summary(r))
	local encoded, json = pcall(HttpService.JSONEncode, HttpService, r)
	return if encoded then json else r
end

-- returners(): who came back. Reads every saved server and lists each player with the UTC days
-- they played on, so "came back the next day" can be counted without asking anyone.
function PlaytestService.returners()
	local target = getStore()
	if not target then
		warn("[Playtest] No DataStore. Open the PUBLISHED place and turn on Studio Access to API Services.")
		return nil
	end
	local ok, rows = pcall(function()
		return target:GetAsync(INDEX_KEY)
	end)
	if not ok or type(rows) ~= "table" then
		print("[Playtest] No saved servers yet.")
		return nil
	end
	local days = {} -- [userId] = { name, set = { [day] = minutes } }
	for _, row in rows do
		local read, r = pcall(function()
			return target:GetAsync(row.key)
		end)
		if read and type(r) == "table" and type(r.people) == "table" then
			for userId, person in r.people do
				local day = os.date("!%Y-%m-%d", (r.startedAt or 0) + (person.join or 0))
				local entry = days[userId] or { name = person.name, set = {} }
				days[userId] = entry
				entry.set[day] = (entry.set[day] or 0) + (person.minutes or 0)
			end
		end
		task.wait(0.2) -- gentle on the DataStore budget
	end
	local total, back = 0, 0
	local lines = {}
	for _, entry in days do
		total += 1
		local list = {}
		for day, minutes in entry.set do
			table.insert(list, day .. " (" .. tostring(round(minutes, 1)) .. " min)")
		end
		table.sort(list)
		if #list > 1 then
			back += 1
		end
		table.insert(lines, string.format("  %-20s %s", tostring(entry.name), table.concat(list, ", ")))
	end
	table.sort(lines)
	print(string.format("[Playtest] %d players seen, %d played on more than one day (UTC):", total, back))
	for _, line in lines do
		print(line)
	end
	return back, total
end

-- This server's summary so far (for the command bar during a Studio test, or the server console).
function PlaytestService.now(): string
	record.seconds = math.floor(os.clock() - started)
	pcall(settleMinutes)
	local text = summary(record)
	print(text)
	return text
end

--------------------------------------------------------------------------------------------------

-- Everything starts in init(), and this service is first in Main's ORDER: if another service's
-- require or init fails, Main stops before any start() runs, and that is exactly when the log,
-- /bug and the saved record are needed. It finds other services lazily, so it needs none of them.
local initialized = false
function PlaytestService.init()
	if not PC.Enabled or initialized or not RunService:IsServer() or not RunService:IsRunning() then
		return
	end
	initialized = true
	-- What was logged before this ran (requires further up Main) counts too.
	local ok, history = pcall(function()
		return LogService:GetLogHistory()
	end)
	if ok and type(history) == "table" then
		for _, entry in history do
			if type(entry) == "table" and type(entry.message) == "string" then
				onMessage(entry.message, entry.messageType)
			end
		end
	end
	LogService.MessageOut:Connect(onMessage)
	task.spawn(PlaytestService.run)
end

function PlaytestService.start() end

function PlaytestService.run()
	local bugReady, bugError = pcall(setupBugCommand)
	if not bugReady then
		warn("[Playtest] /bug is off: " .. tostring(bugError))
	end
	local watching, watchError = pcall(watchPeople)
	if not watching then
		warn("[Playtest] Player timings off: " .. tostring(watchError))
	end
	game:BindToClose(function()
		record.closed = true
		save()
	end)
	print(string.format("[Playtest] Monitor on: a line every %d s, saved as server %s. Testers report bugs with /bug <what happened>.",
		PC.SnapshotSeconds or 30, serverKey))
	while true do
		task.wait(PC.SnapshotSeconds or 30)
		local ok, err = pcall(snapshot)
		if not ok then
			warn("[Playtest] Snapshot failed: " .. tostring(err))
		end
	end
end

-- Main requires every service before it inits any. If a later service fails to load, Main stops
-- before init() is called here, so the monitor also starts itself once this module has loaded.
-- (Not in Studio's edit mode, where report() is run from the command bar.)
task.defer(PlaytestService.init)

return PlaytestService
