# Add-on code: server

Every script in `src\server` (it becomes `ServerScriptService.RoadRageServer` in Studio). The repo copy is the source of truth.

## src/server/Main.server.luau

````lua
--[[
	Road Rage server entry point. Boots every service in dependency order.

	Each service may define:
	  init()  - set up state; must not yield for long
	  start() - connect remotes and run loops (runs in its own thread, may loop forever)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
require(Shared:WaitForChild("Remotes")) -- creates the RemoteEvents before anything else needs them

local Services = script.Parent:WaitForChild("Services")
require(Services:WaitForChild("DemoMapBuilder")).buildIfMissing()

local ORDER = {
	"DataService",
	"TrafficService",
	"RageService",
	"CommuteService",
	"SabotageService",
	"StateService",
}

local services = {}
for _, name in ORDER do
	services[name] = require(Services:WaitForChild(name))
end

for _, name in ORDER do
	local service = services[name]
	if service.init then
		service.init()
	end
end

for _, name in ORDER do
	local service = services[name]
	if service.start then
		task.spawn(service.start)
	end
end

print("[RoadRage] Server started")
````

## src/server/Services/CommuteService.luau

````lua
--[[
	CommuteService: the core loop. Start a commute, beat the clock to work, get paid.

	Flow: the player taps START COMMUTE -> their car drops in behind the on-ramp line ("staged")
	-> crossing Workspace.RoadRage.StartLine starts the timer ("driving")
	-> crossing FinishLine pays out and posts the time.
	Also keeps live standings, which sabotage targeting ("Leader", "Ahead", "Behind") uses.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local CC = Config.Commute

local CommuteService = {}

local road = nil
local startS, finishS = 0, 0
local runs = {} -- [Player] = { state = "staged" | "driving", startTime, progress, sabotagesLanded, lastSeen }
local rng = Random.new()
local startLimit = RateLimiter.new(1, 3)

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

local function serverNow(): number
	return workspace:GetServerTimeNow()
end

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

-- Distance along the main road (measured on lane 1), or nil if not driving on it.
local function distanceAlong(player: Player): number?
	if not road then
		return nil
	end
	local track = TrafficService.getTrack(player)
	if not track or track.road ~= road then
		return nil
	end
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return nil
	end
	return (LaneMath.project(road.lanes[1].path, root.Position))
end

local function playerNear(lane, s: number): boolean
	for _, other in Players:GetPlayers() do
		local track = TrafficService.getTrack(other)
		if track and track.lane == lane and math.abs(track.s - s) < 22 then
			return true
		end
	end
	return false
end

local function onStart(player: Player)
	if not startLimit:allow(player) then
		return
	end
	if not road then
		toast(player, "No road is set up yet - see README > Map setup")
		return
	end
	if not VehicleService.getVehicle(player) then
		toast(player, "Hop in a car first! 🚗")
		return
	end

	-- Find a free spot behind the on-ramp line, in a random lane.
	local lanes = table.clone(road.lanes)
	for i = #lanes, 2, -1 do
		local j = rng:NextInteger(1, i)
		lanes[i], lanes[j] = lanes[j], lanes[i]
	end
	local chosenLane, chosenS = lanes[1], math.max(8, startS - 25)
	local found = false
	for back = 0, 4 do
		for _, lane in lanes do
			local s = math.max(8, startS - 25 - back * 22)
			if not playerNear(lane, s) then
				chosenLane, chosenS, found = lane, s, true
				break
			end
		end
		if found then
			break
		end
	end

	TrafficService.clearSpot(chosenLane, chosenS, 30)
	if not VehicleService.placeOnLane(player, LaneMath.cframeAt(chosenLane.path, chosenS)) then
		toast(player, "Couldn't move your car - try again")
		return
	end
	runs[player] = { state = "staged", startTime = nil, progress = 0, sabotagesLanded = 0, lastSeen = serverNow() }
	toast(player, "Floor it past the on-ramp sign to clock in! ⏱️")
end

local function finish(player: Player, run)
	runs[player] = nil
	local elapsed = serverNow() - run.startTime
	local onTime = elapsed <= CC.ParTime
	local reward = CC.BaseReward
		+ math.max(0, math.floor((CC.ParTime - elapsed) * CC.OnTimeBonusPerSecond))
		+ run.sabotagesLanded * CC.SabotageHitBonus
	DataService.addCash(player, reward)
	local personalBest = DataService.recordCommute(player, elapsed)
	RageService.reset(player)
	Effect:FireClient(player, "CommuteFinished", {
		elapsed = elapsed,
		reward = reward,
		onTime = onTime,
		personalBest = personalBest,
	})
	Announce:FireAllClients({
		kind = "finish",
		text = string.format(
			"🏁 %s clocked in at %s%s",
			player.DisplayName,
			DataService.formatTime(elapsed),
			if personalBest then " - NEW PB!" elseif onTime then "" else " (LATE 😬)"
		),
	})
end

local function tick()
	local now = serverNow()
	for player, run in runs do
		if not player.Parent then
			runs[player] = nil
			continue
		end
		local s = distanceAlong(player)
		if s then
			run.lastSeen = now
		end
		if run.state == "staged" then
			if s and s >= startS then
				run.state = "driving"
				run.startTime = now
				Effect:FireClient(player, "CommuteStarted", { startTime = now })
			end
		elseif s then
			run.progress = math.clamp((s - startS) / math.max(finishS - startS, 1), 0, 1)
			if s >= finishS then
				finish(player, run)
				continue
			end
		end
		if now - run.lastSeen > CC.AbandonAfterNoVehicle then
			runs[player] = nil
			toast(player, "Commute abandoned 🚶 Tap START COMMUTE to try again")
		end
	end
end

-- Public API ----------------------------------------------------------------------------------

-- Drivers currently on the clock, best progress first: { { player, progress } }
function CommuteService.getStandings()
	local list = {}
	for player, run in runs do
		if run.state == "driving" and player.Parent then
			table.insert(list, { player = player, progress = run.progress })
		end
	end
	table.sort(list, function(a, b)
		return a.progress > b.progress
	end)
	return list
end

local function indexIn(list, player: Player): number?
	for i, entry in list do
		if entry.player == player then
			return i
		end
	end
	return nil
end

function CommuteService.getLeader(exclude: Player?): Player?
	for _, entry in CommuteService.getStandings() do
		if entry.player ~= exclude then
			return entry.player
		end
	end
	return nil
end

function CommuteService.getAhead(player: Player): Player?
	local list = CommuteService.getStandings()
	local i = indexIn(list, player)
	if not i then
		return CommuteService.getLeader(player)
	end
	return if i > 1 then list[i - 1].player else nil
end

function CommuteService.getBehind(player: Player): Player?
	local list = CommuteService.getStandings()
	local i = indexIn(list, player)
	local entry = if i then list[i + 1] else nil
	return if entry then entry.player else nil
end

function CommuteService.isCommuting(player: Player): boolean
	local run = runs[player]
	return run ~= nil and run.state == "driving"
end

function CommuteService.creditSabotage(player: Player)
	local run = runs[player]
	if run then
		run.sabotagesLanded += 1
	end
end

function CommuteService.getRunInfo(player: Player)
	local run = runs[player]
	if not run then
		return { state = "none" }
	end
	local position, total = nil, 0
	if run.state == "driving" then
		local list = CommuteService.getStandings()
		total = #list
		position = indexIn(list, player)
	end
	return {
		state = run.state,
		startTime = run.startTime,
		progress = run.progress,
		position = position,
		total = total,
	}
end

function CommuteService.init()
	road = TrafficService.getMainRoad()
	if not road then
		return
	end
	local lane1 = road.lanes[1].path
	startS = CC.StartOffset
	finishS = lane1.length - CC.FinishOffset
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local startPart = root and root:FindFirstChild("StartLine")
	if startPart and startPart:IsA("BasePart") then
		startS = (LaneMath.project(lane1, startPart.Position))
	end
	local finishPart = root and root:FindFirstChild("FinishLine")
	if finishPart and finishPart:IsA("BasePart") then
		finishS = (LaneMath.project(lane1, finishPart.Position))
	end
	if finishS <= startS + 100 then
		warn("[RoadRage] FinishLine must be well past StartLine - using the road's defaults instead")
		startS = CC.StartOffset
		finishS = lane1.length - CC.FinishOffset
	end
end

function CommuteService.start()
	Remotes.event("StartCommute").OnServerEvent:Connect(onStart)
	Players.PlayerRemoving:Connect(function(player)
		runs[player] = nil
	end)
	local Standings = Remotes.event("Standings")
	local sinceStandings = 0
	while true do
		local dt = task.wait(0.2)
		tick()
		sinceStandings += dt
		if sinceStandings >= CC.StandingsInterval then
			sinceStandings = 0
			local payload = {}
			for i, entry in CommuteService.getStandings() do
				if i > 8 then
					break
				end
				table.insert(payload, {
					userId = entry.player.UserId,
					name = entry.player.DisplayName,
					progress = entry.progress,
				})
			end
			Standings:FireAllClients(payload)
		end
	end
end

return CommuteService
````

## src/server/Services/DataService.luau

````lua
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

local function reconcile(saved)
	local profile = defaultProfile()
	if type(saved) == "table" then
		for key, value in saved do
			profile[key] = value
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
````

## src/server/Services/DemoMapBuilder.luau

````lua
--[[
	DemoMapBuilder: the first time the game runs without Workspace.RoadRage.Roads, this builds a
	4-lane test highway with an on-ramp gantry, an exit gantry and lane waypoints, so traffic works
	in an empty baseplate. Set Config.Demo.BuildIfMissing = false once your real roads are set up.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local DemoMapBuilder = {}

local function part(parent: Instance, name: string, size: Vector3, position: Vector3, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.Position = position
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function gantry(parent: Instance, name: string, position: Vector3, width: number, text: string, color: Color3)
	local model = Instance.new("Model")
	model.Name = name .. "Gantry"
	local steel = Color3.fromRGB(90, 90, 95)
	part(model, "PostL", Vector3.new(2, 22, 2), position + Vector3.new(-width / 2 - 2, 11, 0), steel)
	part(model, "PostR", Vector3.new(2, 22, 2), position + Vector3.new(width / 2 + 2, 11, 0), steel)
	local sign = part(model, "Sign", Vector3.new(width + 6, 6, 1), position + Vector3.new(0, 21, 0), color)
	sign.CanCollide = false
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Back -- drivers head toward -Z, so they see the +Z (Back) face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = text
	label.Parent = gui
	gui.Parent = sign
	model.Parent = parent
end

local function marker(parent: Instance, name: string, position: Vector3, width: number)
	local p = part(parent, name, Vector3.new(width, 1, 1), position + Vector3.new(0, 0.5, 0), Color3.new(1, 1, 1))
	p.Transparency = 1
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
end

function DemoMapBuilder.buildIfMissing(): boolean
	if not Config.Demo.BuildIfMissing then
		return false
	end
	local existingRoot = workspace:FindFirstChild(Config.Map.RootFolderName)
	if existingRoot and existingRoot:FindFirstChild(Config.Map.RoadsFolderName) then
		return false
	end

	local demo = Config.Demo
	local laneWidth = Config.Map.LaneWidth
	local origin = demo.Origin
	local length = demo.Length
	local lanesWidth = demo.Lanes * laneWidth
	local roadWidth = lanesWidth + 16 -- 8-stud shoulders
	local forward = Vector3.new(0, 0, -1)

	local root = existingRoot or Instance.new("Folder")
	root.Name = Config.Map.RootFolderName
	local roads = Instance.new("Folder")
	roads.Name = Config.Map.RoadsFolderName
	local road = Instance.new("Model")
	road.Name = "DemoHighway"
	road:SetAttribute("SpeedLimit", Config.Map.DefaultSpeedLimit)
	local scenery = Instance.new("Folder")
	scenery.Name = "DemoScenery"

	-- Asphalt (top surface at origin.Y), barriers, invisible walls, edge lines.
	local segment = 500
	for z = 0, length - 1, segment do
		local segLength = math.min(segment, length - z)
		local centre = origin + forward * (z + segLength / 2)
		part(scenery, "Asphalt", Vector3.new(roadWidth, 1, segLength), centre - Vector3.new(0, 0.5, 0), Color3.fromRGB(48, 48, 52), Enum.Material.Asphalt)
		for _, side in { -1, 1 } do
			local x = side * (roadWidth / 2 + 1)
			part(scenery, "Barrier", Vector3.new(2, 3, segLength), centre + Vector3.new(x, 1.5, 0), Color3.fromRGB(170, 170, 165), Enum.Material.Concrete)
			local wall = part(scenery, "InvisibleWall", Vector3.new(2, 40, segLength), centre + Vector3.new(x, 20, 0), Color3.new(1, 1, 1))
			wall.Transparency = 1
			local edge = part(scenery, "EdgeLine", Vector3.new(0.6, 0.05, segLength), centre + Vector3.new(side * lanesWidth / 2, 0.03, 0), if side < 0 then Color3.fromRGB(240, 200, 40) else Color3.new(1, 1, 1))
			edge.CanCollide = false
		end
	end

	-- Dashed lane dividers.
	for i = 1, demo.Lanes - 1 do
		local x = -lanesWidth / 2 + i * laneWidth
		for z = 10, length - 10, 40 do
			local dash = part(scenery, "Dash", Vector3.new(0.5, 0.05, 12), origin + forward * z + Vector3.new(x, 0.03, 0), Color3.new(1, 1, 1))
			dash.CanCollide = false
		end
	end

	-- Lane waypoints. Driving toward -Z, the leftmost lane (Lane1) is on the -X side.
	for i = 1, demo.Lanes do
		local lane = Instance.new("Folder")
		lane.Name = "Lane" .. i
		local x = -lanesWidth / 2 + (i - 0.5) * laneWidth
		local index = 1
		for z = 0, length, 100 do
			local waypoint = part(lane, tostring(index), Vector3.new(1, 1, 1), origin + forward * z + Vector3.new(x, 0.5, 0), Color3.fromRGB(0, 255, 120))
			waypoint.CanCollide = false
			waypoint.Transparency = 0.5
			index += 1
		end
		lane.Parent = road
	end

	gantry(scenery, "Start", origin + forward * Config.Commute.StartOffset, roadWidth, "ON-RAMP ➜ CLOCK IN ⏱️", Color3.fromRGB(20, 110, 60))
	gantry(scenery, "Finish", origin + forward * (length - Config.Commute.FinishOffset), roadWidth, "EXIT 42 • WORK 🏢", Color3.fromRGB(30, 80, 170))
	marker(root, "StartLine", origin + forward * Config.Commute.StartOffset, roadWidth)
	marker(root, "FinishLine", origin + forward * (length - Config.Commute.FinishOffset), roadWidth)

	road.Parent = roads
	roads.Parent = root
	scenery.Parent = root
	root.Parent = workspace
	print(string.format(
		"[RoadRage] Built the demo highway at %s. Set Config.Demo.BuildIfMissing = false once your own roads are set up.",
		tostring(origin)
	))
	return true
end

return DemoMapBuilder
````

## src/server/Services/RageService.luau

````lua
--[[
	RageService: the rage meter, honking, mic rage and RAGE MODE.

	Rage fills from honking, yelling into the mic (VoiceRage), being sabotaged, getting
	brake-checked, and crawling in traffic. At 100 the player can trigger RAGE MODE:
	a few seconds of boost where NPC cars around you get launched out of the way.
	It's the release valve for the frustration - and the moment people clip.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local RC = Config.Rage

local RageService = {}

local rage = {} -- [Player] = 0..Max
local ready = {} -- [Player] = true when Rage Mode can be triggered
local ragingUntil = {} -- [Player] = os.clock() time
local clownUntil = {} -- [Player] = os.clock() time (Clown Horn sabotage)

local honkLimit = RateLimiter.new(4, 1)
local voiceLimit = RateLimiter.new(5, 1)
local activateLimit = RateLimiter.new(2, 1)

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

function RageService.add(player: Player, amount: number, _reason: string?)
	if amount <= 0 or ready[player] then
		return
	end
	if (ragingUntil[player] or 0) > os.clock() then
		return
	end
	local value = math.min(RC.Max, (rage[player] or 0) + amount)
	rage[player] = value
	if value >= RC.Max then
		ready[player] = true
		Effect:FireClient(player, "RageReady", {})
	end
end

function RageService.reset(player: Player)
	rage[player] = 0
	ready[player] = nil
end

function RageService.getState(player: Player)
	return {
		value = rage[player] or 0,
		ready = ready[player] == true,
		raging = (ragingUntil[player] or 0) > os.clock(),
	}
end

function RageService.setClownHorn(player: Player, duration: number)
	clownUntil[player] = os.clock() + duration
end

local function playSound(parent: Instance, soundId: string)
	if soundId == "" then
		return
	end
	local sound = Instance.new("Sound")
	sound.SoundId = soundId
	sound.RollOffMaxDistance = 250
	sound.Parent = parent
	sound:Play()
	Debris:AddItem(sound, 5)
end

-- A floating "HONK!" so the honk reads even with sound off (and for players without voice).
local function showHonk(root: BasePart, clown: boolean)
	if root:FindFirstChild("RoadRageHonk") then
		return
	end
	local gui = Instance.new("BillboardGui")
	gui.Name = "RoadRageHonk"
	gui.Size = UDim2.fromOffset(130, 40)
	gui.StudsOffset = Vector3.new(0, 7, 0)
	gui.MaxDistance = 160
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = if clown then "🤡 HONK HONK" else "📯 HONK!"
	label.TextColor3 = if clown then Color3.fromRGB(255, 120, 220) else Color3.fromRGB(255, 230, 60)
	label.TextStrokeTransparency = 0.2
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Parent = gui
	gui.Parent = root
	Debris:AddItem(gui, 0.7)
end

local function onHonk(player: Player)
	if not honkLimit:allow(player) then
		return
	end
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return
	end
	local clown = (clownUntil[player] or 0) > os.clock()
	playSound(root, if clown then Config.Sounds.ClownHorn else Config.Sounds.Horn)
	showHonk(root, clown)
	RageService.add(player, RC.FromHonk, "honk")
	TrafficService.onHonk(player)
end

-- level = how loud the player is yelling, 0..1, measured on their own device.
local function onVoice(player: Player, level: any)
	if typeof(level) ~= "number" or level ~= level then
		return -- not a number, or NaN
	end
	if not voiceLimit:allow(player) or not VehicleService.getVehicle(player) then
		return
	end
	RageService.add(player, math.clamp(level, 0, 1) * RC.FromVoicePerReport, "voice")
end

local function onActivate(player: Player)
	if not activateLimit:allow(player) or not ready[player] then
		return
	end
	local model = VehicleService.getVehicle(player)
	if not model then
		return
	end
	ready[player] = nil
	rage[player] = 0
	local untilTime = os.clock() + RC.RageModeDuration
	ragingUntil[player] = untilTime
	local serverPhysics = VehicleService.applyServerPhysics(player, "push", {
		boost = RC.RageModeBoost,
		duration = RC.RageModeDuration,
	})
	Effect:FireClient(player, "RageMode", {
		duration = RC.RageModeDuration,
		boost = RC.RageModeBoost,
		serverPhysics = serverPhysics,
	})
	Announce:FireAllClients({ kind = "rage", text = "🤬 " .. player.DisplayName .. " is in RAGE MODE!" })

	local glow = Instance.new("Highlight")
	glow.FillColor = Color3.fromRGB(255, 40, 20)
	glow.OutlineColor = Color3.fromRGB(255, 200, 0)
	glow.FillTransparency = 0.5
	glow.Parent = model
	Debris:AddItem(glow, RC.RageModeDuration)

	task.spawn(function()
		while os.clock() < untilTime and player.Parent do
			TrafficService.flingNear(player, RC.RageModeFlingRadius)
			task.wait(0.2)
		end
	end)
end

function RageService.start()
	Remotes.event("Honk").OnServerEvent:Connect(onHonk)
	Remotes.event("VoiceRage").OnServerEvent:Connect(onVoice)
	Remotes.event("ActivateRage").OnServerEvent:Connect(onActivate)

	-- Honks through the host game's own horn remote count too (Config.Integration).
	local hornRemoteName = Config.Integration.HornRemoteName
	if hornRemoteName ~= "" then
		task.spawn(function()
			local hostRemote = ReplicatedStorage:WaitForChild(hornRemoteName, 30)
			if hostRemote and hostRemote:IsA("RemoteEvent") then
				hostRemote.OnServerEvent:Connect(function(player, action)
					if action == Config.Integration.HornAction then
						onHonk(player)
					end
				end)
			end
		end)
	end

	TrafficService.BrakeChecked.Event:Connect(function(player: Player)
		RageService.add(player, RC.FromBrakeChecked, "brakeCheck")
		Effect:FireClient(player, "BrakeChecked", {})
	end)

	Players.PlayerRemoving:Connect(function(player)
		rage[player], ready[player], ragingUntil[player], clownUntil[player] = nil, nil, nil, nil
	end)

	-- Passive rage from crawling in traffic, and slow decay otherwise.
	task.spawn(function()
		while true do
			local dt = task.wait(0.5)
			for _, player in Players:GetPlayers() do
				local track = TrafficService.getTrack(player)
				if track and math.abs(track.v) < RC.StuckSpeed then
					RageService.add(player, RC.FromStuckPerSecond * dt, "stuck")
				elseif not ready[player] and (rage[player] or 0) > 0 then
					rage[player] = math.max(0, rage[player] - RC.DecayPerSecond * dt)
				end
			end
		end
	end)
end

return RageService
````

## src/server/Services/SabotageService.luau

````lua
--[[
	SabotageService: the shop. Validates a request, charges for it (cash, token, revenge or Robux)
	and runs the effect.

	Guardrails that keep it funny instead of cruel (don't remove them - see docs/MONETIZATION.md):
	  - per-buyer cooldowns, a per-target immunity window and a per-minute cap on each target
	  - new players are protected for their first seconds in the server
	  - Insurance blocks AND reflects; every victim gets a free revenge on their attacker
	  - a Robux purchase that can't land is banked as a token, so nobody pays for nothing
]]

local DataStoreService = game:GetService("DataStoreService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Catalog = require(Shared:WaitForChild("SabotageCatalog"))
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local CommuteService = require(script.Parent:WaitForChild("CommuteService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local SC = Config.Sabotage
local NEW_PLAYER_PROTECTION = if RunService:IsStudio() then 5 else SC.NewPlayerProtection

local SabotageService = {}

local cooldowns = {} -- [Player] = { [itemId] = os.clock() time it's usable again }
local incoming = {} -- [Player] = { os.clock() times sabotages landed on them }
local joinedAt = {} -- [Player] = os.clock()
local intents = {} -- [Player] = { itemId, targetUserId, at } while the Robux prompt is open
local revenge = {} -- [Player] = { attackerUserId, attackerName, untilTime }
local grantedThisSession = {} -- [receiptKey] = true

local buyLimit = RateLimiter.new(3, 1)

local purchasesOk, purchaseStore = pcall(function()
	return DataStoreService:GetDataStore("RoadRage_Purchases_v1")
end)

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

local function toast(player: Player, text: string)
	Effect:FireClient(player, "Toast", { text = text })
end

local function announce(kind: string, text: string, extra: { [string]: any }?)
	local payload = extra or {}
	payload.kind = kind
	payload.text = text
	Announce:FireAllClients(payload)
end

--------------------------------------------------------------------------------------------------
-- Guardrails
--------------------------------------------------------------------------------------------------

local function protectionReason(target: Player, now: number): string?
	if now - (joinedAt[target] or 0) < NEW_PLAYER_PROTECTION then
		return target.DisplayName .. " just joined - they're protected for a moment"
	end
	local list = incoming[target]
	if list and #list > 0 then
		local recent, last = 0, 0
		for _, t in list do
			if now - t < 60 then
				recent += 1
			end
			last = math.max(last, t)
		end
		if now - last < SC.TargetGraceSeconds then
			return string.format("%s is still recovering (%ds)", target.DisplayName, math.ceil(SC.TargetGraceSeconds - (now - last)))
		end
		if recent >= SC.TargetMaxPerMinute then
			return target.DisplayName .. " has had enough this minute - pick someone else"
		end
	end
	return nil
end

local function markIncoming(target: Player, now: number)
	local kept = {}
	for _, t in incoming[target] or {} do
		if now - t < 60 then
			table.insert(kept, t)
		end
	end
	table.insert(kept, now)
	incoming[target] = kept
end

local function setCooldown(player: Player, item)
	cooldowns[player] = cooldowns[player] or {}
	cooldowns[player][item.id] = os.clock() + item.cooldown
end

local function anyOtherDriver(buyer: Player): Player?
	local options = {}
	for _, other in Players:GetPlayers() do
		if other ~= buyer and TrafficService.getTrack(other) then
			table.insert(options, other)
		end
	end
	if #options == 0 then
		return nil
	end
	return options[math.random(1, #options)]
end

local function resolveTarget(buyer: Player, target: any): Player?
	if typeof(target) == "number" then
		return Players:GetPlayerByUserId(target)
	elseif target == "Leader" then
		return CommuteService.getLeader(buyer) or anyOtherDriver(buyer)
	elseif target == "Ahead" then
		return CommuteService.getAhead(buyer) or anyOtherDriver(buyer)
	elseif target == "Behind" then
		return CommuteService.getBehind(buyer) or anyOtherDriver(buyer)
	end
	return nil
end

-- Returns (ok, reason, target). skipCooldown is used when Robux has already been paid.
local function validate(buyer: Player, item, rawTarget: any, skipCooldown: boolean?): (boolean, string?, Player?)
	local now = os.clock()
	if not skipCooldown then
		local readyAt = cooldowns[buyer] and cooldowns[buyer][item.id]
		if readyAt and readyAt > now then
			return false, string.format("%s is recharging (%ds)", item.name, math.ceil(readyAt - now)), nil
		end
	end
	if item.target == "Player" then
		local target = resolveTarget(buyer, rawTarget)
		if not target or not target.Parent then
			return false, "Pick a target who's on the road", nil
		end
		if target == buyer then
			return false, "You can't sabotage yourself... yet", nil
		end
		local targetTrack = TrafficService.getTrack(target)
		if not targetTrack then
			return false, target.DisplayName .. " isn't on the road right now", nil
		end
		local reason = protectionReason(target, now)
		if reason then
			return false, reason, nil
		end
		if item.effect == "swap" then
			local mine = TrafficService.getTrack(buyer)
			if not mine or mine.road ~= targetTrack.road or targetTrack.s <= mine.s then
				return false, "Car Swap only works on someone ahead of you on the road", nil
			end
		end
		return true, nil, target
	elseif item.target == "Self" then
		if item.effect ~= "insurance" and not TrafficService.getTrack(buyer) then
			return false, "Get on the road first", nil
		end
		return true, nil, buyer
	end
	return true, nil, nil
end

--------------------------------------------------------------------------------------------------
-- Effects: handler(item, attacker, victim) -> boolean (did it happen?)
-- For "Self" items attacker and victim are both the buyer.
--------------------------------------------------------------------------------------------------

local Effects = {}
SabotageService.Effects = Effects

-- Screen/physics effects that play on the victim's own client (EffectsController).
function Effects.client(item, attacker: Player, victim: Player): boolean
	local params = table.clone(item.params)
	params.from = attacker.DisplayName
	-- Server-simulated cars get the physics part here; the client then only plays the visuals.
	if params.physics then
		params.serverPhysics = VehicleService.applyServerPhysics(victim, params.physics, params)
	end
	Effect:FireClient(victim, item.params.clientEffect, params)
	return true
end

function Effects.convoy(item, _attacker: Player, victim: Player): boolean
	local p = item.params
	return TrafficService.spawnConvoy(victim, p.personality, p.count, p)
end

function Effects.construction(item, _attacker: Player, victim: Player): boolean
	return TrafficService.addConstruction(victim, item.params.length, item.params.duration)
end

function Effects.clownHorn(item, attacker: Player, victim: Player): boolean
	RageService.setClownHorn(victim, item.params.duration)
	toast(victim, "🤡 " .. attacker.DisplayName .. " gave you a clown horn. Honk proudly.")
	return true
end

function Effects.swap(_item, attacker: Player, victim: Player): boolean
	local a, b = TrafficService.getTrack(attacker), TrafficService.getTrack(victim)
	if not a or not b or a.road ~= b.road then
		return false
	end
	local cframeA = LaneMath.cframeAt(a.lane.path, a.s)
	local cframeB = LaneMath.cframeAt(b.lane.path, b.s)
	TrafficService.clearSpot(a.lane, a.s, 25)
	TrafficService.clearSpot(b.lane, b.s, 25)
	local movedA = VehicleService.placeOnLane(attacker, cframeB)
	local movedB = VehicleService.placeOnLane(victim, cframeA)
	if movedA then
		Effect:FireClient(attacker, "Swap", {})
	end
	if movedB then
		Effect:FireClient(victim, "Swap", { from = attacker.DisplayName })
	end
	return movedA and movedB
end

function Effects.siren(item, buyer: Player): boolean
	TrafficService.addSiren(buyer, item.params.duration)
	Effect:FireClient(buyer, "Siren", item.params)
	return true
end

function Effects.helicopter(item, buyer: Player): boolean
	local spot = TrafficService.findClearSpotAhead(buyer, item.params.distance)
	if not spot then
		return false
	end
	Effect:FireClient(buyer, "Helicopter", {})
	task.delay(0.5, function()
		if buyer.Parent then
			VehicleService.placeOnLane(buyer, spot)
		end
	end)
	return true
end

function Effects.insurance(_item, buyer: Player): boolean
	DataService.addShields(buyer, 1)
	return true
end

function Effects.rushHour(item, _buyer: Player): boolean
	TrafficService.setDensityMultiplier(item.params.multiplier, item.params.duration)
	return true
end

function Effects.train(item, buyer: Player): boolean
	local leader = CommuteService.getLeader(nil)
	local subject = leader or buyer
	local track = TrafficService.getTrack(subject)
	if not track then
		return false
	end
	-- If the buyer is leading, the train drops behind them and blocks the chasers.
	local s = if subject == buyer then track.s - 140 else track.s + item.params.ahead
	return TrafficService.addTrainCrossing(track.road, s, item.params.duration)
end

--------------------------------------------------------------------------------------------------
-- Running an item
--------------------------------------------------------------------------------------------------

local function execute(buyer: Player, item, target: Player?): (boolean, string)
	local handler = Effects[item.effect]
	if not handler then
		warn("[RoadRage] No effect handler named " .. tostring(item.effect))
		return false, "That item isn't wired up yet"
	end
	local now = os.clock()

	-- Insurance: block it, and bounce it back unless the attacker is insured too.
	if item.target == "Player" and target and item.blockable and DataService.useShield(target) then
		markIncoming(target, now)
		setCooldown(buyer, item)
		if item.effect == "swap" or DataService.useShield(buyer) then
			announce("blocked", string.format("🛡️ %s's Insurance blocked %s's %s!", target.DisplayName, buyer.DisplayName, item.name))
		else
			handler(item, target, buyer)
			RageService.add(buyer, Config.Rage.FromSabotaged, "reflected")
			announce("reflected", string.format("🪞 %s's Insurance REFLECTED %s's %s right back at them!", target.DisplayName, buyer.DisplayName, item.name), {
				attackerId = target.UserId,
				targetId = buyer.UserId,
			})
		end
		return true, "Blocked by Insurance!"
	end

	if not handler(item, buyer, target or buyer) then
		return false, "Couldn't do that right now - try again in a moment"
	end
	setCooldown(buyer, item)

	if item.target == "Player" and target then
		markIncoming(target, now)
		RageService.add(target, Config.Rage.FromSabotaged, "sabotaged")
		revenge[target] = { attackerUserId = buyer.UserId, attackerName = buyer.DisplayName, untilTime = now + SC.RevengeWindow }
		CommuteService.creditSabotage(buyer)
		DataService.bump(buyer, "sabotagesLanded")
		DataService.bump(target, "timesSabotaged")
		Effect:FireClient(target, "Sabotaged", { from = buyer.DisplayName, item = item.name, emoji = item.emoji })
		announce("sabotage", string.format("%s %s hit %s with %s!", item.emoji, buyer.DisplayName, target.DisplayName, item.name), {
			attackerId = buyer.UserId,
			targetId = target.UserId,
		})
	elseif item.announce then
		announce("item", string.format("%s %s used %s!", item.emoji, buyer.DisplayName, item.name))
	end
	return true, item.name .. "!"
end

local function onBuy(player: Player, itemId: any, rawTarget: any, payWith: any)
	if typeof(itemId) ~= "string" or typeof(payWith) ~= "string" then
		return { ok = false, message = "Bad request" }
	end
	if rawTarget ~= nil and typeof(rawTarget) ~= "number" and typeof(rawTarget) ~= "string" then
		return { ok = false, message = "Bad target" }
	end
	if not buyLimit:allow(player) then
		return { ok = false, message = "Slow down!" }
	end
	local item = Catalog.ById[itemId]
	if not item then
		return { ok = false, message = "Unknown item" }
	end
	if not DataService.get(player) then
		return { ok = false, message = "Still loading your save..." }
	end

	if payWith == "revenge" then
		local r = revenge[player]
		if not r or r.untilTime < os.clock() then
			return { ok = false, message = "No revenge available" }
		end
		if not item.revengeAllowed then
			return { ok = false, message = item.name .. " can't be used for revenge" }
		end
		rawTarget = r.attackerUserId
	end

	local ok, reason, target = validate(player, item, rawTarget)
	if not ok then
		return { ok = false, message = reason }
	end

	if payWith == "cash" then
		if not item.cashPrice then
			return { ok = false, message = "Robux only" }
		end
		if not DataService.spendCash(player, item.cashPrice) then
			return { ok = false, message = "Not enough cash - finish commutes to earn more" }
		end
		local done, message = execute(player, item, target)
		if not done then
			DataService.addCash(player, item.cashPrice)
		end
		return { ok = done, message = message }
	elseif payWith == "token" then
		if not DataService.useToken(player, item.id) then
			return { ok = false, message = "No tokens left" }
		end
		local done, message = execute(player, item, target)
		if not done then
			DataService.addToken(player, item.id, 1)
		end
		return { ok = done, message = message }
	elseif payWith == "revenge" then
		local done, message = execute(player, item, target)
		if done then
			revenge[player] = nil
		end
		return { ok = done, message = message }
	elseif payWith == "robux" then
		if item.productId == 0 then
			return { ok = false, message = "This Robux product isn't set up yet (see docs/MONETIZATION.md)" }
		end
		intents[player] = {
			itemId = item.id,
			targetUserId = if target and item.target == "Player" then target.UserId else nil,
			at = os.clock(),
		}
		MarketplaceService:PromptProductPurchase(player, item.productId)
		return { ok = true, message = "prompt" }
	end
	return { ok = false, message = "Bad payment type" }
end

--------------------------------------------------------------------------------------------------
-- Robux purchases
--------------------------------------------------------------------------------------------------

local function grantProduct(player: Player, item)
	local intent = intents[player]
	intents[player] = nil
	local rawTarget = nil
	if intent and intent.itemId == item.id and os.clock() - intent.at < SC.IntentTimeout then
		rawTarget = intent.targetUserId
	end
	local ok, _, target = validate(player, item, rawTarget, true)
	local canRun = ok and (item.target ~= "Player" or rawTarget ~= nil)
	local done = canRun and execute(player, item, target)
	if not done then
		-- Target left, got protected, or the road was busy: bank it so they can use it later.
		DataService.addToken(player, item.id, 1)
		toast(player, string.format("%s %s couldn't land right now - saved as a free token 🎟️", item.emoji, item.name))
	end
end

-- Exposed so games that already own MarketplaceService.ProcessReceipt can forward to it.
-- Returns NotProcessedYet for products that aren't in the catalog.
function SabotageService.processReceipt(receiptInfo)
	local item = Catalog.ByProductId[receiptInfo.ProductId]
	if not item then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local key = receiptInfo.PlayerId .. "_" .. receiptInfo.PurchaseId
	if grantedThisSession[key] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	if purchasesOk then
		local ok, alreadyGranted = pcall(function()
			return purchaseStore:GetAsync(key)
		end)
		if not ok then
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
		if alreadyGranted then
			grantedThisSession[key] = true
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end
	end
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player or not DataService.waitFor(player, 10) then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local ok, err = pcall(grantProduct, player, item)
	if not ok then
		warn("[RoadRage] Granting " .. item.id .. " failed: " .. tostring(err))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	grantedThisSession[key] = true
	if purchasesOk then
		pcall(function()
			purchaseStore:SetAsync(key, true)
		end)
	end
	DataService.saveAsync(player)
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

--------------------------------------------------------------------------------------------------
-- State for the HUD
--------------------------------------------------------------------------------------------------

function SabotageService.getRevenge(player: Player)
	local r = revenge[player]
	if not r then
		return nil
	end
	local left = r.untilTime - os.clock()
	if left <= 0 then
		revenge[player] = nil
		return nil
	end
	return { attackerUserId = r.attackerUserId, attackerName = r.attackerName, seconds = math.ceil(left) }
end

function SabotageService.getCooldowns(player: Player)
	local out = {}
	local now = os.clock()
	for id, readyAt in cooldowns[player] or {} do
		if readyAt > now then
			out[id] = math.ceil(readyAt - now)
		end
	end
	return out
end

function SabotageService.start()
	Remotes.func("BuyItem").OnServerInvoke = onBuy
	if Config.Monetization.OwnProcessReceipt then
		MarketplaceService.ProcessReceipt = SabotageService.processReceipt
	end
	local function onJoin(player: Player)
		joinedAt[player] = os.clock()
	end
	Players.PlayerAdded:Connect(onJoin)
	for _, player in Players:GetPlayers() do
		onJoin(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player], incoming[player], joinedAt[player], intents[player], revenge[player] = nil, nil, nil, nil, nil
	end)
end

return SabotageService
````

## src/server/Services/StateService.luau

````lua
--[[
	StateService: pushes each player's HUD state 4 times per second.
	One small packet is simpler than wiring a dozen events, and it self-heals if one drops.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Remotes = require(Shared:WaitForChild("Remotes"))
local CommuteService = require(script.Parent:WaitForChild("CommuteService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))

local PUSH_INTERVAL = 0.25

local StateService = {}

function StateService.start()
	local State = Remotes.event("State")
	while true do
		for _, player in Players:GetPlayers() do
			local profile = DataService.get(player)
			if profile then
				local rage = RageService.getState(player)
				State:FireClient(player, {
					cash = profile.cash,
					shields = profile.shields,
					tokens = profile.tokens,
					rage = rage.value,
					rageReady = rage.ready,
					raging = rage.raging,
					onRoad = TrafficService.getTrack(player) ~= nil,
					commute = CommuteService.getRunInfo(player),
					revenge = SabotageService.getRevenge(player),
					cooldowns = SabotageService.getCooldowns(player),
				})
			end
		end
		task.wait(PUSH_INTERVAL)
	end
end

return StateService
````

## src/server/Services/TrafficService.luau

````lua
--[[
	TrafficService: server-side NPC traffic.

	Map setup (see README): Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN, each lane a folder
	of waypoint parts named 1, 2, 3 ... sitting on the road surface. Lane1 = leftmost lane.

	How it works
	  - Every NPC car is a 1-D simulation (lane, distance s, speed v) driven by the Intelligent
	    Driver Model, so jams, phantom slowdowns and brake-check shockwaves emerge on their own.
	  - That simulation steers a physical, server-owned car through AlignPosition/AlignOrientation,
	    so clients see smooth motion and players can physically ram NPCs (rams cause "crashes").
	  - Player cars are obstacles inside the simulation: NPCs follow, tailgate, brake-check and
	    cut off real players.
	  - Cars only exist in a "traffic bubble" around drivers, so the server stays cheap.
]]

local CollectionService = game:GetService("CollectionService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local TC = Config.Traffic
local NPC_TAG = "RoadRageNPC"
local NPC_GROUP = "RoadRageNPC"

local TrafficService = {}

-- Fires with (player) when an NPC brake-checks a player who is right behind it.
TrafficService.BrakeChecked = Instance.new("BindableEvent")

local rng = Random.new()
local roads = {} -- { { name, lanes = { lane }, length } }
local roadsByName = {}
local mainRoad = nil
local cars = {} -- see spawnCar for the fields of a car
local tracks = {} -- [Player] = { player, model, road, lane, s, v, length, at }
local blockers = {} -- { { id, road, laneIndex (nil = all lanes), s, sEnd, untilTime, kind, parts } }
local sirens = {} -- [Player] = os.clock() time the siren ends
local densityMultiplier, densityUntil = 1, 0
local nextId = 0
local rootFolder: Instance = workspace
local carsFolder: Instance = workspace
local templates = {} -- optional custom NPC car models: ServerStorage.RoadRage.NpcCars

local function newId(): number
	nextId += 1
	return nextId
end

--------------------------------------------------------------------------------------------------
-- Map loading
--------------------------------------------------------------------------------------------------

-- Finds the road surface under a waypoint (so waypoints can be placed sloppily).
local function surfacePoint(inst: Instance, exclude: { Instance }): Vector3?
	local position
	if inst:IsA("BasePart") then
		position = inst.Position
	elseif inst:IsA("Attachment") then
		position = inst.WorldPosition
	else
		return nil
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	local hit = workspace:Raycast(position + Vector3.new(0, 4, 0), Vector3.new(0, -40, 0), params)
	if hit then
		return hit.Position
	end
	if inst:IsA("BasePart") then
		return position - Vector3.new(0, inst.Size.Y / 2, 0)
	end
	return position
end

local function hideWaypoint(inst: Instance)
	if inst:IsA("BasePart") then
		inst.Anchored = true
		inst.CanCollide = false
		inst.CanTouch = false
		inst.CanQuery = false
		inst.Transparency = 1
	end
end

local function loadRoads()
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local folder = root and root:FindFirstChild(Config.Map.RoadsFolderName)
	if not folder then
		warn(string.format(
			"[RoadRage] No Workspace.%s.%s folder - traffic is off. See README > Map setup.",
			Config.Map.RootFolderName,
			Config.Map.RoadsFolderName
		))
		return
	end
	for _, roadInst in folder:GetChildren() do
		local laneEntries = {}
		for _, child in roadInst:GetChildren() do
			local number = tonumber(string.match(child.Name, "^Lane(%d+)$"))
			if number then
				table.insert(laneEntries, { number = number, inst = child })
			end
		end
		table.sort(laneEntries, function(a, b)
			return a.number < b.number
		end)
		local exclude = {}
		for _, entry in laneEntries do
			table.insert(exclude, entry.inst)
		end

		local road = { name = roadInst.Name, lanes = {}, length = 0 }
		for _, entry in laneEntries do
			local waypoints = {}
			for _, waypoint in entry.inst:GetChildren() do
				local order = tonumber(waypoint.Name)
				local point = if order then surfacePoint(waypoint, exclude) else nil
				if point then
					table.insert(waypoints, { order = order, point = point })
				end
				hideWaypoint(waypoint)
			end
			table.sort(waypoints, function(a, b)
				return a.order < b.order
			end)
			if #waypoints >= 2 then
				local points = {}
				for i, w in waypoints do
					points[i] = w.point
				end
				table.insert(road.lanes, {
					road = road,
					index = #road.lanes + 1,
					name = entry.inst.Name,
					path = LaneMath.build(points),
					speedLimit = entry.inst:GetAttribute("SpeedLimit")
						or roadInst:GetAttribute("SpeedLimit")
						or Config.Map.DefaultSpeedLimit,
				})
			else
				warn(string.format("[RoadRage] %s.%s needs at least 2 waypoints named 1, 2, 3...", roadInst.Name, entry.inst.Name))
			end
		end
		if #road.lanes > 0 then
			road.length = road.lanes[1].path.length
			table.insert(roads, road)
			roadsByName[road.name] = road
		end
	end
	mainRoad = roadsByName[Config.Map.MainRoadName] or roads[1]
end

local function loadTemplates()
	local folder = ServerStorage:FindFirstChild("RoadRage")
	folder = folder and folder:FindFirstChild("NpcCars")
	if not folder then
		return
	end
	for _, model in folder:GetChildren() do
		if model:IsA("Model") and model.PrimaryPart then
			table.insert(templates, model)
		else
			warn("[RoadRage] NPC car template " .. model.Name .. " needs to be a Model with a PrimaryPart")
		end
	end
end

--------------------------------------------------------------------------------------------------
-- NPC car models
--------------------------------------------------------------------------------------------------

local BODY = {
	Compact = { length = 12, width = 6, height = 2.6, cabinHeight = 2.4, cabinLength = 0.55, wheel = 1.2 },
	Sedan = { length = 15, width = 6.6, height = 2.6, cabinHeight = 2.4, cabinLength = 0.5, wheel = 1.3 },
	Sports = { length = 15, width = 6.8, height = 2.2, cabinHeight = 1.8, cabinLength = 0.42, wheel = 1.3 },
	Truck = { length = 34, width = 8, height = 3, cabinHeight = 8, cabinLength = 0, wheel = 1.8, trailer = true },
	Bus = { length = 36, width = 8, height = 3, cabinHeight = 6.5, cabinLength = 0.96, wheel = 1.8 },
}
local PAINT = {
	Color3.fromRGB(196, 40, 28),
	Color3.fromRGB(13, 105, 172),
	Color3.fromRGB(242, 243, 243),
	Color3.fromRGB(27, 42, 53),
	Color3.fromRGB(75, 151, 75),
	Color3.fromRGB(245, 205, 48),
	Color3.fromRGB(99, 95, 98),
	Color3.fromRGB(218, 133, 65),
}
local GLASS = Color3.fromRGB(35, 45, 60)
local AMBER_DIM = Color3.fromRGB(120, 70, 0)
local RED_DIM = Color3.fromRGB(110, 15, 15)

local function addPart(model: Model, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.CanCollide = solid == true
	part.CanQuery = solid == true
	part.CanTouch = false
	part.Massless = true
	part.Parent = model
	return part
end

-- Floating name tag, e.g. "👵 Sunday Driver". Makes every annoying driver instantly readable.
local function addLabel(body: BasePart, personality, height: number)
	local gui = Instance.new("BillboardGui")
	gui.Name = "DriverLabel"
	gui.Size = UDim2.fromOffset(180, 28)
	gui.StudsOffset = Vector3.new(0, height, 0)
	gui.MaxDistance = 140
	gui.LightInfluence = 0
	local text = Instance.new("TextLabel")
	text.Size = UDim2.fromScale(1, 1)
	text.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
	text.BackgroundTransparency = 0.35
	text.TextColor3 = Color3.new(1, 1, 1)
	text.Font = Enum.Font.FredokaOne
	text.TextScaled = true
	text.Text = personality.emoji .. " " .. (personality.label or personality.displayName)
	text.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = text
	gui.Parent = body
end

-- A simple blocky car facing -Z. Returns (model, body, length, heightAboveRoad).
local function buildProceduralCar(personality)
	local spec = BODY[personality.body] or BODY.Sedan
	local paint = personality.color or PAINT[rng:NextInteger(1, #PAINT)]
	local L, W, H, r = spec.length, spec.width, spec.height, spec.wheel
	local top = H / 2
	local model = Instance.new("Model")
	model.Name = "NPC_" .. personality.id

	local body = addPart(model, "Body", Vector3.new(W, H, L), CFrame.new(), paint, nil, true)
	body.Massless = false
	body.CustomPhysicalProperties = PhysicalProperties.new(1.2, 0.3, 0.2)

	if spec.trailer then
		addPart(model, "Cab", Vector3.new(W, 5.5, 7), CFrame.new(0, top + 2.75, -L / 2 + 3.5), paint, nil, true)
		addPart(model, "Windshield", Vector3.new(W - 0.6, 2.2, 0.3), CFrame.new(0, top + 3.6, -L / 2 - 0.05), GLASS, Enum.Material.Glass)
		addPart(model, "Trailer", Vector3.new(W, spec.cabinHeight, L - 8.5), CFrame.new(0, top + spec.cabinHeight / 2, 4.25), Color3.fromRGB(230, 230, 230), nil, true)
	else
		local isBus = personality.body == "Bus"
		addPart(
			model,
			"Cabin",
			Vector3.new(W * 0.92, spec.cabinHeight, L * spec.cabinLength),
			CFrame.new(0, top + spec.cabinHeight / 2, L * 0.04),
			if isBus then paint else GLASS,
			if isBus then Enum.Material.SmoothPlastic else Enum.Material.Glass,
			true
		)
		if isBus then
			addPart(model, "Windows", Vector3.new(W * 0.94, 1.8, L * 0.86), CFrame.new(0, top + 4.2, 0), GLASS, Enum.Material.Glass)
		end
	end

	for _, zSign in { -1, 1 } do
		for _, xSign in { -1, 1 } do
			local wheel = addPart(model, "Wheel", Vector3.new(1.2, r * 2, r * 2), CFrame.new(xSign * (W / 2 - 0.45), -H / 2, zSign * (L / 2 - r - 0.8)), Color3.fromRGB(25, 25, 25))
			wheel.Shape = Enum.PartType.Cylinder
		end
	end

	-- Lights. Brake lights and blinkers are animated on clients (TrafficVisualsController).
	local front, back, lightY = -L / 2 - 0.1, L / 2 + 0.1, 0.2
	for _, side in { -1, 1 } do
		local blinkerName = if side < 0 then "BlinkerL" else "BlinkerR"
		addPart(model, "Headlight", Vector3.new(1.2, 0.6, 0.2), CFrame.new(side * (W / 2 - 1.1), lightY, front), Color3.fromRGB(255, 248, 220), Enum.Material.Neon)
		addPart(model, "BrakeLight", Vector3.new(1.2, 0.6, 0.2), CFrame.new(side * (W / 2 - 1.1), lightY, back), RED_DIM)
		addPart(model, blinkerName, Vector3.new(0.5, 0.6, 0.2), CFrame.new(side * (W / 2 - 0.25), lightY, front), AMBER_DIM)
		addPart(model, blinkerName, Vector3.new(0.5, 0.6, 0.2), CFrame.new(side * (W / 2 - 0.25), lightY, back), AMBER_DIM)
	end

	for _, part in model:GetChildren() do
		if part:IsA("BasePart") and part ~= body then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = part
			weld.Parent = part
		end
	end

	if TC.ShowDriverLabels and personality.id ~= "Commuter" then
		addLabel(body, personality, top + spec.cabinHeight + 3)
	end
	return model, body, L, top + r
end

-- Uses a designer-made car from ServerStorage.RoadRage.NpcCars if any exist.
-- Templates: a Model with a PrimaryPart whose front face points forward; optional attribute
-- Body = "Sedan"/"Truck"/... to match personalities.
local function buildFromTemplate(personality)
	if #templates == 0 then
		return nil
	end
	local pool = {}
	for _, template in templates do
		if template:GetAttribute("Body") == personality.body then
			table.insert(pool, template)
		end
	end
	if #pool == 0 then
		pool = templates
	end
	local model = pool[rng:NextInteger(1, #pool)]:Clone()
	local body = model.PrimaryPart
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = false
			if part ~= body then
				part.Massless = true
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = body
				weld.Part1 = part
				weld.Parent = part
			end
		end
	end
	local boxCFrame, boxSize = model:GetBoundingBox()
	local height = body.Position.Y - (boxCFrame.Position.Y - boxSize.Y / 2)
	if TC.ShowDriverLabels and personality.id ~= "Commuter" then
		addLabel(body, personality, boxSize.Y + 2)
	end
	return model, body, math.max(boxSize.X, boxSize.Z), height
end

local function rigCar(model: Model, body: BasePart, personality)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.CollisionGroup = NPC_GROUP
		end
	end
	local attachment = Instance.new("Attachment")
	attachment.Name = "TrafficAttachment"
	attachment.Parent = body
	local mass = body:GetMass()

	local alignPosition = Instance.new("AlignPosition")
	alignPosition.Mode = Enum.PositionAlignmentMode.OneAttachment
	alignPosition.Attachment0 = attachment
	alignPosition.MaxForce = mass * workspace.Gravity * TC.PhysicsForceFactor
	alignPosition.Responsiveness = TC.PhysicsResponsiveness
	alignPosition.ApplyAtCenterOfMass = true
	alignPosition.Parent = body

	local alignOrientation = Instance.new("AlignOrientation")
	alignOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	alignOrientation.Attachment0 = attachment
	alignOrientation.MaxTorque = mass * TC.PhysicsTorquePerMass
	alignOrientation.Responsiveness = TC.PhysicsResponsiveness
	alignOrientation.Parent = body

	model.PrimaryPart = body
	model.ModelStreamingMode = Enum.ModelStreamingMode.Atomic
	model:SetAttribute("Personality", personality.id)
	model:SetAttribute("Braking", false)
	model:SetAttribute("Blinker", 0)
	model:SetAttribute("Hazard", false)
	CollectionService:AddTag(model, NPC_TAG)
	return alignPosition, alignOrientation
end

--------------------------------------------------------------------------------------------------
-- Spawning
--------------------------------------------------------------------------------------------------

local function spawnCar(lane, s: number, personality, force: boolean?)
	if #cars >= (if force then TC.MaxCarsHard else TC.MaxCars) then
		return nil
	end
	personality = personality or DriverPersonalities.pick(rng)
	local model, body, length, height = buildFromTemplate(personality)
	if not model then
		model, body, length, height = buildProceduralCar(personality)
	end
	local alignPosition, alignOrientation = rigCar(model, body, personality)
	local cframe = LaneMath.cframeAt(lane.path, s, 0, height)
	model:PivotTo(cframe)
	alignPosition.Position = cframe.Position
	alignOrientation.CFrame = cframe
	model.Parent = carsFolder
	pcall(function()
		body:SetNetworkOwner(nil) -- the server simulates NPCs
	end)

	local now = os.clock()
	local desired = lane.speedLimit * rng:NextNumber(personality.speedFactor[1], personality.speedFactor[2])
	local car = {
		id = newId(),
		model = model,
		root = body,
		alignPos = alignPosition,
		alignOri = alignOrientation,
		personality = personality,
		length = length,
		height = height,
		lane = lane,
		s = s,
		v = desired * 0.6,
		desired = desired,
		lateral = 0,
		-- lane change
		toLane = nil,
		toOffset = 0,
		changeT = 0,
		changeDuration = TC.LaneChangeDuration,
		nextDecision = now + rng:NextNumber(TC.DecisionIntervalMin, TC.DecisionIntervalMax),
		-- behaviour timers (os.clock times)
		brakeFrom = 0,
		brakeUntil = 0,
		stallUntil = 0,
		distractedUntil = 0,
		spiteUntil = 0,
		wantsOutUntil = 0,
		zipperUntil = 0,
		noLaneChangeUntil = 0,
		crashedUntil = 0,
		sirenSlowUntil = 0,
		wobblePhase = rng:NextNumber(0, math.pi * 2),
		-- bookkeeping
		pinned = false, -- sabotage cars ignore the traffic bubble until expiresAt
		expiresAt = nil,
		flung = false,
		dead = false,
		braking = false,
		blinker = 0,
		hazard = false,
		leader = nil,
		leaderB = nil,
		follower = nil,
	}
	if personality.ghostBlinker then
		car.blinker = if rng:NextNumber() < 0.5 then -1 else 1
		model:SetAttribute("Blinker", car.blinker)
	end
	table.insert(cars, car)
	return car
end

local function despawn(car)
	if car.dead then
		return
	end
	car.dead = true
	car.model:Destroy()
end

local function compact()
	local count = 0
	for i = 1, #cars do
		local car = cars[i]
		if not car.dead then
			count += 1
			cars[count] = car
		end
	end
	for i = #cars, count + 1, -1 do
		cars[i] = nil
	end
end

local function setHazard(car, on: boolean)
	if car.hazard ~= on then
		car.hazard = on
		car.model:SetAttribute("Hazard", on)
	end
end

local function setBlinker(car, value: number)
	if car.blinker ~= value then
		car.blinker = value
		car.model:SetAttribute("Blinker", value)
	end
end

--------------------------------------------------------------------------------------------------
-- Simulation
--------------------------------------------------------------------------------------------------

-- Everything in each lane (NPCs, lane-changing NPCs, players, roadblocks), sorted by distance.
-- Also links every NPC to its leader and follower.
local function buildOccupancy(now: number)
	local occupancy = {}
	for _, road in roads do
		for _, lane in road.lanes do
			occupancy[lane] = {}
		end
	end
	for _, car in cars do
		if not car.dead and not car.flung then
			car.leader, car.leaderB, car.follower = nil, nil, nil
			table.insert(occupancy[car.lane], { s = car.s, v = car.v, length = car.length, car = car })
			if car.toLane then
				table.insert(occupancy[car.toLane], { s = car.s + car.toOffset, v = car.v, length = car.length, car = car, ghost = true })
			end
		end
	end
	for player, track in tracks do
		table.insert(occupancy[track.lane], {
			s = track.s + track.v * (now - track.at),
			v = track.v,
			length = track.length,
			player = player,
		})
	end
	for _, blocker in blockers do
		for _, lane in blocker.road.lanes do
			if blocker.laneIndex == nil or blocker.laneIndex == lane.index then
				table.insert(occupancy[lane], { s = blocker.s, v = 0, length = 2, blocker = blocker })
			end
		end
	end
	for _, list in occupancy do
		table.sort(list, function(a, b)
			return a.s < b.s
		end)
		for i, entry in list do
			local car = entry.car
			if car then
				if entry.ghost then
					car.leaderB = list[i + 1]
				else
					car.leader = list[i + 1]
					car.follower = list[i - 1]
				end
			end
		end
	end
	return occupancy
end

-- Nearest entries ahead of / behind distance s in a lane list (excluding `self`).
local function neighbours(list, s: number, self)
	local ahead, behind = nil, nil
	for _, entry in list do
		if entry.car ~= self then
			if entry.s < s then
				behind = entry
			else
				ahead = entry
				break
			end
		end
	end
	return ahead, behind
end

-- Intelligent Driver Model: acceleration given speed, wish speed, bumper gap and closing speed.
local function idm(p, v: number, desired: number, gap: number, closing: number): number
	local free = 1 - (v / math.max(desired, 0.5)) ^ 4
	if gap == math.huge then
		return p.accel * free
	end
	local wanted = p.minGap + math.max(0, v * p.headway + v * closing / (2 * math.sqrt(p.accel * p.decel)))
	return p.accel * (free - (wanted / math.max(gap, 0.5)) ^ 2)
end

local function accelBehind(car, entry, desired: number, sSelf: number): number
	if not entry then
		return idm(car.personality, car.v, desired, math.huge, 0)
	end
	local gap = entry.s - sSelf - (entry.length + car.length) / 2
	return idm(car.personality, car.v, desired, gap, car.v - entry.v)
end

local function resolveKeepLane(keep: number, laneCount: number): number
	if keep < 0 then
		return math.max(1, laneCount + 1 + keep)
	end
	return math.min(keep, laneCount)
end

local function startLaneChange(car, target, now: number)
	local sTarget = LaneMath.project(target.path, car.alignPos.Position)
	car.toLane = target
	car.toOffset = sTarget - car.s
	car.changeT = 0
	car.changeDuration = TC.LaneChangeDuration * (if car.personality.politeness < 0.2 then 0.6 else 1)
	setBlinker(car, if target.index < car.lane.index then -1 else 1)
	-- Merge Monsters sometimes cut in and then tap the brakes. Classic.
	if car.personality.cutsOffPlayers and rng:NextNumber() < 0.35 then
		car.brakeFrom = now + car.changeDuration
		car.brakeUntil = car.brakeFrom + 0.6
	end
end

local function considerLaneChange(car, occupancy, now: number)
	if car.toLane or now < car.noLaneChangeUntil or now < car.crashedUntil or now < car.stallUntil then
		return
	end
	local p = car.personality
	local lanes = car.lane.road.lanes
	if #lanes < 2 then
		return
	end
	local index = car.lane.index
	local leader = car.leader
	local blocked = leader ~= nil and leader.blocker ~= nil and (leader.s - car.s) < 150
	local forced = blocked or now < car.wantsOutUntil
	local currentAccel = accelBehind(car, leader, car.desired, car.s)
	local safeDecel = 4 + (1 - p.politeness) * 26 -- rude drivers accept making you slam the brakes
	local keep = if p.keepLane then resolveKeepLane(p.keepLane, #lanes) else nil

	local best, bestGain = nil, -math.huge
	for _, offset in { -1, 1 } do
		local target = lanes[index + offset]
		if target then
			local ahead, behind = neighbours(occupancy[target], car.s, car)
			local ok = true
			local gain = 0
			if ahead then
				local gapAhead = ahead.s - car.s - (ahead.length + car.length) / 2
				if gapAhead < p.minGap * 0.6 or (ahead.blocker and ahead.s - car.s < 150) then
					ok = false
				end
			end
			if ok and behind then
				local gapBehind = car.s - behind.s - (behind.length + car.length) / 2
				if gapBehind < p.minGap * 0.6 then
					ok = false
				elseif not behind.blocker then
					local closing = behind.v - car.v
					local brakingNeeded = if closing > 0 then (closing * closing) / (2 * math.max(gapBehind, 0.5)) else 0
					if brakingNeeded > safeDecel then
						ok = false
					elseif p.cutsOffPlayers and behind.player and gapBehind < 45 then
						gain += 4 -- a real player right there? perfect spot to cut in
					end
				end
			end
			if ok then
				gain += accelBehind(car, ahead, car.desired, car.s) - currentAccel
				if keep then
					gain += (math.abs(index - keep) - math.abs(target.index - keep)) * 3
				end
				if forced then
					gain += 10
				end
				if gain > bestGain then
					best, bestGain = target, gain
				end
			end
		end
	end
	if best and bestGain > 1.6 - p.laneChange * 1.4 then
		startLaneChange(car, best, now)
	end
end

local function playerAlongside(car, now: number): boolean
	for _, track in tracks do
		if track.road == car.lane.road and math.abs(track.lane.index - car.lane.index) == 1 then
			local ds = (track.s + track.v * (now - track.at)) - car.s
			if ds > -car.length and ds < 25 then
				return true
			end
		end
	end
	return false
end

-- behaviours: the personality quirks that make traffic infuriating.
local function behaviours(car, p, dt: number, now: number)
	if p.stallChance and now > car.stallUntil + 4 and rng:NextNumber() < p.stallChance * dt then
		car.stallUntil = now + rng:NextNumber(2, 4)
	end
	if p.distractedChance and now > car.distractedUntil + 3 and rng:NextNumber() < p.distractedChance * dt then
		car.distractedUntil = now + rng:NextNumber(2.5, 5)
	end
	local follower = car.follower
	if p.brakeCheckChance and follower and follower.player and now > car.brakeUntil + 3 then
		local gap = car.s - follower.s - (car.length + follower.length) / 2
		if gap < TC.BrakeCheckRange and follower.v > 8 and rng:NextNumber() < p.brakeCheckChance * dt then
			car.brakeFrom, car.brakeUntil = now, now + 0.9
			TrafficService.BrakeChecked:Fire(follower.player)
		end
	end
	if p.zipperJerk and now > car.zipperUntil and playerAlongside(car, now) then
		car.zipperUntil = now + 2.5
	end
end

local function applySirens(now: number)
	for player, untilTime in sirens do
		local track = tracks[player]
		if track and now < untilTime then
			local trackS = track.s + track.v * (now - track.at)
			for _, car in cars do
				if not car.dead and not car.flung and car.lane.road == track.road and (car.lane == track.lane or car.toLane == track.lane) then
					local ds = car.s - trackS
					if ds > 0 and ds < TC.SirenRange then
						car.wantsOutUntil = now + 0.5
						car.sirenSlowUntil = now + 0.5
						if car.nextDecision > now + 0.3 then
							car.nextDecision = now + rng:NextNumber(0, 0.3)
						end
					end
				end
			end
		end
	end
end

local function targetCFrame(car, now: number): CFrame
	local cframe = LaneMath.cframeAt(car.lane.path, car.s, car.lateral, car.height)
	if car.toLane then
		local other = LaneMath.cframeAt(car.toLane.path, car.s + car.toOffset, car.lateral, car.height)
		local t = math.clamp(car.changeT / car.changeDuration, 0, 1)
		local smooth = t * t * (3 - 2 * t)
		cframe = cframe:Lerp(other, smooth) * CFrame.Angles(0, math.sin(t * math.pi) * 0.12 * -car.blinker, 0)
	end
	local wobble = car.personality.wobble
	if wobble then
		cframe *= CFrame.new(math.sin(now * 0.9 + car.wobblePhase) * wobble, 0, 0)
	end
	return cframe
end

local function simStep(dt: number, now: number)
	applySirens(now)
	local occupancy = buildOccupancy(now)
	for _, car in cars do
		if car.dead or car.flung then
			continue
		end
		local p = car.personality

		-- Crash check: has a player shoved the physical car off its line?
		local deviation = (car.root.Position - car.alignPos.Position).Magnitude
		if deviation > TC.CrashDeviation * 3 then
			despawn(car)
			continue
		elseif deviation > TC.CrashDeviation and now > car.crashedUntil then
			car.crashedUntil = now + TC.CrashDuration
			car.v = 0
		end

		behaviours(car, p, dt, now)

		local desired = car.desired
		if now < car.distractedUntil then
			desired *= 0.45
		end
		if now < car.spiteUntil then
			desired *= 0.55
		end
		if now < car.zipperUntil then
			desired *= 1.35
		end
		if now < car.sirenSlowUntil then
			desired *= 0.8
		end
		local stopped = now < car.crashedUntil or now < car.stallUntil
		if stopped then
			desired = 0
		end

		local accel = accelBehind(car, car.leader, desired, car.s)
		if car.toLane then
			accel = math.min(accel, accelBehind(car, car.leaderB, desired, car.s + car.toOffset))
		end
		if now >= car.brakeFrom and now < car.brakeUntil then
			accel = -TC.HardBrakeDecel * 0.6
		end
		accel = math.clamp(accel, -TC.HardBrakeDecel, p.accel)
		car.v = math.max(0, car.v + accel * dt)
		car.s += car.v * dt

		if car.toLane then
			car.changeT += dt
			if car.changeT >= car.changeDuration then
				car.lane = car.toLane
				car.s += car.toOffset
				car.toLane = nil
				car.toOffset = 0
				if not p.ghostBlinker then
					setBlinker(car, 0)
				end
			end
		end

		setHazard(car, stopped)
		local braking = accel < -3 or car.v < 0.5
		if braking ~= car.braking then
			car.braking = braking
			car.model:SetAttribute("Braking", braking)
		end

		if car.s >= car.lane.path.length - 3 then
			despawn(car)
			continue
		end

		if now >= car.nextDecision then
			car.nextDecision = now + rng:NextNumber(TC.DecisionIntervalMin, TC.DecisionIntervalMax)
			considerLaneChange(car, occupancy, now)
		end

		-- Pull over to the right when a siren is behind and there's no lane to escape into.
		local targetLateral = if now < car.sirenSlowUntil and not car.toLane then 5 else 0
		car.lateral += math.clamp(targetLateral - car.lateral, -6 * dt, 6 * dt)

		local cframe = targetCFrame(car, now)
		car.alignPos.Position = cframe.Position
		car.alignOri.CFrame = cframe
	end
end

--------------------------------------------------------------------------------------------------
-- Players on the road
--------------------------------------------------------------------------------------------------

local function updateTracks(now: number)
	local fresh = {}
	for _, player in Players:GetPlayers() do
		local model, root = VehicleService.getVehicle(player)
		if model and root then
			local position = root.Position
			local best, bestDist = nil, Config.Map.LaneWidth * 0.75
			for _, road in roads do
				for _, lane in road.lanes do
					local s, dist = LaneMath.project(lane.path, position)
					if dist < bestDist and s > 0.5 and s < lane.path.length - 0.5 then
						best, bestDist = { road = road, lane = lane, s = s }, dist
					end
				end
			end
			if best then
				local _, forward = LaneMath.sample(best.lane.path, best.s)
				best.v = root.AssemblyLinearVelocity:Dot(forward)
				best.length = VehicleService.getLength(model)
				best.at = now
				best.player = player
				best.model = model
				fresh[player] = best
			end
		end
	end
	tracks = fresh
end

--------------------------------------------------------------------------------------------------
-- Traffic bubble: spawn and despawn around drivers
--------------------------------------------------------------------------------------------------

local function windowsFor(road, now: number)
	local windows, playerS = {}, {}
	for _, track in tracks do
		if track.road == road then
			local s = track.s + track.v * (now - track.at)
			table.insert(windows, { s - TC.BehindWindow, s + TC.AheadWindow })
			table.insert(playerS, s)
		end
	end
	if #windows == 0 and road == mainRoad then
		table.insert(windows, { 0, TC.AmbientWindow })
	end
	return { windows = windows, playerS = playerS }
end

local function countIn(lane, from: number, to: number): number
	local count = 0
	for _, car in cars do
		if not car.dead and not car.flung and car.lane == lane and car.s >= from and car.s <= to then
			count += 1
		end
	end
	return count
end

local function spotClear(lane, s: number, radius: number, now: number): boolean
	for _, car in cars do
		if not car.dead and not car.flung then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then car.s + car.toOffset else nil
			if carS and math.abs(carS - s) < radius then
				return false
			end
		end
	end
	for _, track in tracks do
		if track.lane == lane and math.abs(track.s + track.v * (now - track.at) - s) < radius then
			return false
		end
	end
	for _, blocker in blockers do
		if blocker.road == lane.road and (blocker.laneIndex == nil or blocker.laneIndex == lane.index) then
			if s > blocker.s - 40 and s < blocker.sEnd + 20 then
				return false
			end
		end
	end
	return true
end

local function pickSpawn(request, now: number): number?
	for attempt = 1, 6 do
		-- First tries: the far edge of the bubble, so cars appear out of sight.
		local from = if attempt <= 3 then math.max(request.from, request.to - 150) else request.from
		local s = rng:NextNumber(from, request.to)
		local farFromPlayers = true
		for _, playerS in request.playerS do
			if math.abs(playerS - s) < TC.MinSpawnGapToPlayer then
				farFromPlayers = false
				break
			end
		end
		if farFromPlayers and spotClear(request.lane, s, 30, now) then
			return s
		end
	end
	return nil
end

local function cleanup(now: number)
	for i = #blockers, 1, -1 do
		local blocker = blockers[i]
		if now >= blocker.untilTime then
			for _, inst in blocker.parts do
				inst:Destroy()
			end
			table.remove(blockers, i)
		end
	end
	for _, car in cars do
		if car.pinned and car.expiresAt and now >= car.expiresAt then
			local f = car.personality.speedFactor
			car.pinned = false
			car.noLaneChangeUntil = 0
			car.desired = car.lane.speedLimit * rng:NextNumber(f[1], f[2])
		end
	end
	for player, untilTime in sirens do
		if now >= untilTime or not player.Parent then
			sirens[player] = nil
		end
	end
end

local function manage(now: number)
	cleanup(now)
	local multiplier = if now < densityUntil then densityMultiplier else 1

	local bubbles = {}
	for _, road in roads do
		bubbles[road] = windowsFor(road, now)
	end

	-- 1) Despawn cars that left every bubble.
	for _, car in cars do
		if not car.dead and not car.flung and not car.pinned then
			local inside = false
			for _, w in bubbles[car.lane.road].windows do
				if car.s >= w[1] - 60 and car.s <= w[2] + 60 then
					inside = true
					break
				end
			end
			if not inside then
				despawn(car)
			end
		end
	end

	-- 2) How many cars does each stretch of lane want? Scale everything to the server cap.
	local requests, totalWanted = {}, 0
	for _, road in roads do
		local bubble = bubbles[road]
		for _, lane in road.lanes do
			for _, w in bubble.windows do
				local from = math.max(5, w[1])
				local to = math.min(lane.path.length - 30, w[2])
				if to > from then
					local wanted = (to - from) / TC.SpacingAverage * multiplier
					totalWanted += wanted
					table.insert(requests, { lane = lane, from = from, to = to, wanted = wanted, playerS = bubble.playerS })
				end
			end
		end
	end
	local scale = if totalWanted > TC.MaxCars then TC.MaxCars / totalWanted else 1

	-- 3) Top up the emptiest stretches, a few cars per pass.
	local spawned = 0
	for _, request in requests do
		if spawned >= TC.SpawnPerTick then
			break
		end
		if countIn(request.lane, request.from, request.to) < math.floor(request.wanted * scale) then
			local s = pickSpawn(request, now)
			if s and spawnCar(request.lane, s) then
				spawned += 1
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Public API (used by RageService, SabotageService, CommuteService)
--------------------------------------------------------------------------------------------------

function TrafficService.getMainRoad()
	return mainRoad
end

function TrafficService.getRoads()
	return roads
end

-- Where a player's car is on the road network, or nil if they're not driving on a lane.
-- { road, lane, s, v (speed along the lane), length, model, player, at }
function TrafficService.getTrack(player: Player)
	return tracks[player]
end

function TrafficService.isSpotClear(lane, s: number, radius: number): boolean
	return spotClear(lane, s, radius, os.clock())
end

-- Removes NPC cars near distance s in a lane (e.g. before teleporting a player there).
function TrafficService.clearSpot(lane, s: number, radius: number)
	for _, car in cars do
		if not car.dead and not car.flung then
			local carS = if car.lane == lane then car.s elseif car.toLane == lane then car.s + car.toOffset else nil
			if carS and math.abs(carS - s) < radius then
				despawn(car)
			end
		end
	end
end

-- Spawns `count` cars of a personality just ahead of the target, in their lane or every lane.
-- opts: { allLanes, distance, duration, speedFactor, noLaneChange }
function TrafficService.spawnConvoy(target: Player, personalityId: string, count: number, opts): boolean
	opts = opts or {}
	local track = tracks[target]
	if not track then
		return false
	end
	local now = os.clock()
	local personality = DriverPersonalities.ById[personalityId] or DriverPersonalities.List[1]
	local _, targetRoot = VehicleService.getVehicle(target)
	local position = if targetRoot then targetRoot.Position else LaneMath.sample(track.lane.path, track.s)
	local lanes = if opts.allLanes then track.road.lanes else { track.lane }
	local spacing = if personality.body == "Truck" or personality.body == "Bus" then 42 else 24
	local any = false
	for _, lane in lanes do
		local base = LaneMath.project(lane.path, position) + (opts.distance or 70)
		TrafficService.clearSpot(lane, base + (count - 1) * spacing / 2, count * spacing / 2 + 20)
		for i = 1, count do
			local s = base + (i - 1) * spacing
			if s < lane.path.length - 40 then
				local car = spawnCar(lane, s, personality, true)
				if car then
					any = true
					car.pinned = true
					car.expiresAt = now + (opts.duration or 30)
					if opts.speedFactor then
						car.desired = lane.speedLimit * opts.speedFactor
					end
					car.v = math.min(car.desired, math.max(0, track.v * 0.5))
					if opts.noLaneChange then
						car.noLaneChangeUntil = car.expiresAt
					end
				end
			end
		end
	end
	return any
end

local function anchoredPart(name: string, size: Vector3, cframe: CFrame, color: Color3): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	return part
end

-- Closes the target's lane with cones a little way ahead of them.
function TrafficService.addConstruction(target: Player, length: number, duration: number): boolean
	local track = tracks[target]
	if not track then
		return false
	end
	local lane = track.lane
	local s0 = track.s + 90
	if s0 + length > lane.path.length - 20 then
		return false
	end
	TrafficService.clearSpot(lane, s0 + length / 2, length / 2 + 10)
	local folder = Instance.new("Folder")
	folder.Name = "SurpriseRoadwork"
	local barrier = anchoredPart("Barrier", Vector3.new(Config.Map.LaneWidth - 2, 3, 1), LaneMath.cframeAt(lane.path, s0, 0, 1.5), Color3.fromRGB(255, 140, 0))
	barrier.Parent = folder
	for d = 12, length, 12 do
		local cone = anchoredPart("Cone", Vector3.new(3, 1.6, 1.6), LaneMath.cframeAt(lane.path, s0 + d, 0, 1.5) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(255, 120, 0))
		cone.Shape = Enum.PartType.Cylinder
		cone.Parent = folder
	end
	folder.Parent = rootFolder
	table.insert(blockers, {
		id = newId(),
		road = track.road,
		laneIndex = lane.index,
		s = s0,
		sEnd = s0 + length,
		untilTime = os.clock() + duration,
		kind = "Construction",
		parts = { folder },
	})
	return true
end

-- A freight train crosses the whole road at distance s. Everyone waits. Everyone rages.
function TrafficService.addTrainCrossing(road, s: number, duration: number): boolean
	if not road or s < 30 or s > road.length - 30 then
		return false
	end
	for _, lane in road.lanes do
		TrafficService.clearSpot(lane, s, 30)
	end
	local firstLane, lastLane = road.lanes[1], road.lanes[#road.lanes]
	local a = LaneMath.cframeAt(firstLane.path, s)
	local b = LaneMath.cframeAt(lastLane.path, (LaneMath.project(lastLane.path, a.Position)))
	local acrossVector = b.Position - a.Position
	local across = if acrossVector.Magnitude > 1 then acrossVector.Unit else a.RightVector
	local centre = a.Position:Lerp(b.Position, 0.5)
	local roadWidth = acrossVector.Magnitude + Config.Map.LaneWidth + 24
	local trainLength = 520
	local facing = CFrame.lookAt(centre, centre + across)

	local folder = Instance.new("Folder")
	folder.Name = "FreightTrain"
	local train = anchoredPart("Train", Vector3.new(10, 12, trainLength), facing * CFrame.new(0, 7, trainLength / 2 + roadWidth / 2), Color3.fromRGB(125, 45, 35))
	train.Material = Enum.Material.Metal
	train.Parent = folder

	local sign = anchoredPart("CrossingSign", Vector3.new(1, 1, 1), CFrame.new(centre + Vector3.new(0, 18, 0)), Color3.new(1, 1, 1))
	sign.Transparency = 1
	sign.CanCollide = false
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromOffset(260, 50)
	gui.MaxDistance = 400
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundColor3 = Color3.fromRGB(200, 30, 30)
	label.TextColor3 = Color3.new(1, 1, 1)
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Text = "🚂 TRAIN CROSSING"
	label.Parent = gui
	gui.Parent = sign
	sign.Parent = folder

	if Config.Sounds.TrainHorn ~= "" then
		local horn = Instance.new("Sound")
		horn.SoundId = Config.Sounds.TrainHorn
		horn.RollOffMaxDistance = 600
		horn.Parent = train
		horn:Play()
	end

	folder.Parent = rootFolder
	TweenService:Create(train, TweenInfo.new(duration, Enum.EasingStyle.Linear), {
		CFrame = facing * CFrame.new(0, 7, -(trainLength / 2 + roadWidth / 2)),
	}):Play()
	table.insert(blockers, {
		id = newId(),
		road = road,
		laneIndex = nil,
		s = s - 10,
		sEnd = s + 10,
		untilTime = os.clock() + duration,
		kind = "Train",
		parts = { folder },
	})
	return true
end

-- NPCs in the player's lane ahead of them pull over for `duration` seconds.
function TrafficService.addSiren(player: Player, duration: number)
	sirens[player] = os.clock() + duration
end

function TrafficService.setDensityMultiplier(multiplier: number, duration: number)
	densityMultiplier = multiplier
	densityUntil = os.clock() + duration
end

local function fling(car, from: Vector3)
	if car.flung or car.dead then
		return
	end
	car.flung = true
	car.pinned = false
	car.alignPos.Enabled = false
	car.alignOri.Enabled = false
	local away = car.root.Position - from
	away = Vector3.new(away.X, 0, away.Z)
	away = if away.Magnitude > 0.1 then away.Unit else car.root.CFrame.RightVector
	local mass = car.root.AssemblyMass
	car.root:ApplyImpulse((away * 80 + Vector3.new(0, 75, 0)) * mass)
	car.root:ApplyAngularImpulse(Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * mass * 120)
	task.delay(TC.FlingDespawnAfter, despawn, car)
end

-- Rage Mode: launches every NPC car within `radius` of the player. Returns how many.
function TrafficService.flingNear(player: Player, radius: number): number
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return 0
	end
	local origin = root.Position
	local count = 0
	for _, car in cars do
		if not car.dead and not car.flung and (car.root.Position - origin).Magnitude < radius then
			fling(car, origin)
			count += 1
		end
	end
	return count
end

-- NPCs react to being honked at, depending on their personality.
function TrafficService.onHonk(player: Player)
	local track = tracks[player]
	if not track then
		return
	end
	local now = os.clock()
	for _, car in cars do
		if not car.dead and not car.flung and (car.lane == track.lane or car.toLane == track.lane) then
			local gap = car.s - track.s
			if gap > 0 and gap < TC.HonkReactionRange then
				local reaction = car.personality.honkReaction
				if reaction == "yield" then
					car.wantsOutUntil = now + 2
					car.nextDecision = math.min(car.nextDecision, now + 0.2)
				elseif reaction == "spite" then
					car.spiteUntil = now + 4 -- slows down. On purpose.
				elseif reaction == "brakeCheck" and now > car.brakeUntil + 2 then
					car.brakeFrom, car.brakeUntil = now, now + 0.8
					TrafficService.BrakeChecked:Fire(player)
				end
			end
		end
	end
end

-- A free spot roughly `distance` studs ahead of the player (for Airlift). Clears one if needed.
function TrafficService.findClearSpotAhead(player: Player, distance: number): CFrame?
	local track = tracks[player]
	if not track then
		return nil
	end
	local now = os.clock()
	local _, root = VehicleService.getVehicle(player)
	local position = if root then root.Position else LaneMath.sample(track.lane.path, track.s)
	local lanes = { track.lane }
	for _, lane in track.road.lanes do
		if lane ~= track.lane then
			table.insert(lanes, lane)
		end
	end
	for step = 0, 8 do
		for _, lane in lanes do
			local s = LaneMath.project(lane.path, position) + distance + step * 20
			if s < lane.path.length - 60 and spotClear(lane, s, 28, now) then
				return LaneMath.cframeAt(lane.path, s)
			end
		end
	end
	local s = math.min(track.s + distance, track.lane.path.length - 60)
	if s <= track.s then
		return nil
	end
	TrafficService.clearSpot(track.lane, s, 30)
	return LaneMath.cframeAt(track.lane.path, s)
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function TrafficService.init()
	if not PhysicsService:IsCollisionGroupRegistered(NPC_GROUP) then
		PhysicsService:RegisterCollisionGroup(NPC_GROUP)
	end
	PhysicsService:CollisionGroupSetCollidable(NPC_GROUP, NPC_GROUP, false) -- NPCs never tangle with each other
	loadRoads()
	loadTemplates()
	rootFolder = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	local folder = Instance.new("Folder")
	folder.Name = "TrafficCars"
	folder.Parent = rootFolder
	carsFolder = folder
end

function TrafficService.start()
	if #roads == 0 then
		return
	end
	local step = 1 / TC.SimHz
	local simAcc, trackAcc, manageAcc, debugAcc = 0, 0, 0, 0
	RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		trackAcc += dt
		if trackAcc >= TC.TrackInterval then
			trackAcc = 0
			updateTracks(now)
		end
		manageAcc += dt
		if manageAcc >= TC.ManageInterval then
			manageAcc = 0
			manage(now)
		end
		simAcc = math.min(simAcc + dt, step * 3)
		while simAcc >= step do
			simAcc -= step
			simStep(step, now)
		end
		compact()
		if Config.Debug then
			debugAcc += dt
			if debugAcc >= 5 then
				debugAcc = 0
				print(string.format("[Traffic] %d cars, %d blockers", #cars, #blockers))
			end
		end
	end)
end

return TrafficService
````

## src/server/Services/VehicleService.luau

````lua
--[[
	VehicleService: finds the car a player is driving and moves cars around safely.

	Works with most Roblox car kits: the driver sits in a VehicleSeat somewhere inside the car
	Model. If your kit uses a plain Seat for the driver, see Config.Vehicle.AcceptPlainSeats.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))

local VehicleService = {}

-- The outermost Model containing `inst`, stopping below Workspace and folders.
local function carModelFor(inst: Instance): Model?
	local model = inst:FindFirstAncestorWhichIsA("Model")
	if not model then
		return nil
	end
	while model.Parent and model.Parent ~= workspace and model.Parent:IsA("Model") do
		model = model.Parent
	end
	return model
end

local function driverSeat(player: Player): BasePart?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local seat = humanoid and humanoid.SeatPart
	if not seat then
		return nil
	end
	if seat:IsA("VehicleSeat") then
		return seat
	end
	if Config.Vehicle.AcceptPlainSeats and seat:GetAttribute("RoadRageDriverSeat") then
		return seat
	end
	return nil
end

-- Returns (carModel, rootPart, seat) for the car the player is driving, or nil.
function VehicleService.getVehicle(player: Player): (Model?, BasePart?, BasePart?)
	local seat = driverSeat(player)
	if not seat then
		return nil, nil, nil
	end
	local model = carModelFor(seat)
	if not model or model == player.Character then
		return nil, nil, nil
	end
	return model, model.PrimaryPart or seat, seat
end

-- Rough bumper-to-bumper length of a car (cached on the model as an attribute).
function VehicleService.getLength(model: Model): number
	local cached = model:GetAttribute("RoadRageLength")
	if typeof(cached) == "number" then
		return cached
	end
	local _, size = model:GetBoundingBox()
	local length = math.clamp(math.max(size.X, size.Z), 8, 60)
	model:SetAttribute("RoadRageLength", length)
	return length
end

local function yaw(direction: Vector3): number
	return math.atan2(-direction.X, -direction.Z)
end

-- Teleports the player's car onto a lane CFrame (from LaneMath.cframeAt), facing down the road.
-- Works for any car rig: turns around the bounding-box centre and keeps the car upright.
function VehicleService.placeOnLane(player: Player, laneCFrame: CFrame): boolean
	local model, _, seat = VehicleService.getVehicle(player)
	if not model or not seat then
		return false
	end
	local pivot = model:GetPivot()
	local boxCFrame, boxSize = model:GetBoundingBox()
	local turn = CFrame.Angles(0, yaw(laneCFrame.LookVector) - yaw(seat.CFrame.LookVector), 0)
	local target = laneCFrame.Position + Vector3.new(0, boxSize.Y / 2 + 0.75, 0)
	local pivotFromCentre = CFrame.new(boxCFrame.Position):Inverse() * pivot
	model:PivotTo(CFrame.new(target) * turn * pivotFromCentre)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.AssemblyLinearVelocity = Vector3.zero
			part.AssemblyAngularVelocity = Vector3.zero
		end
	end
	-- If the driver's client owns the car's physics, it zeroes momentum on its side too.
	Remotes.event("Effect"):FireClient(player, "Teleported", {})
	return true
end

--------------------------------------------------------------------------------------------------
-- Server-simulated cars
-- Some games (Road_Rage_V2 included) simulate player cars on the server. Velocity changes made
-- on a client are ignored for those, so pushes, spins and speed caps have to happen here.
--------------------------------------------------------------------------------------------------

function VehicleService.isServerOwned(root: BasePart): boolean
	local ok, owner = pcall(function()
		return root:GetNetworkOwner()
	end)
	return ok and owner == nil
end

local caps = {} -- [Player] = { maxSpeed, untilTime }
local pushes = {} -- [Player] = { perSecond, untilTime }
local pauseCount = setmetatable({}, { __mode = "k" }) -- [Constraint] = active pauses
local physicsLoop = nil

-- Arcade rigs hold their speed with VectorForce/LinearVelocity and their heading with
-- AngularVelocity. Pause those briefly so a push or spin isn't instantly cancelled out.
local function pauseConstraints(model: Model, classNames: { string }, duration: number)
	local paused = {}
	for _, inst in model:GetDescendants() do
		if inst:IsA("Constraint") and table.find(classNames, inst.ClassName) and (inst.Enabled or pauseCount[inst]) then
			pauseCount[inst] = (pauseCount[inst] or 0) + 1
			inst.Enabled = false
			table.insert(paused, inst)
		end
	end
	task.delay(duration, function()
		for _, inst in paused do
			local remaining = (pauseCount[inst] or 1) - 1
			pauseCount[inst] = if remaining > 0 then remaining else nil
			if remaining <= 0 and inst.Parent then
				inst.Enabled = true
			end
		end
	end)
end

local function ensurePhysicsLoop()
	if physicsLoop then
		return
	end
	physicsLoop = RunService.Heartbeat:Connect(function(dt)
		local now = os.clock()
		for player, push in pushes do
			local _, root, seat = VehicleService.getVehicle(player)
			if now >= push.untilTime or not root or not seat then
				pushes[player] = nil
			else
				root.AssemblyLinearVelocity += seat.CFrame.LookVector * (push.perSecond * dt)
			end
		end
		for player, cap in caps do
			local _, root = VehicleService.getVehicle(player)
			if now >= cap.untilTime or not root then
				caps[player] = nil
			else
				local velocity = root.AssemblyLinearVelocity
				local flat = Vector3.new(velocity.X, 0, velocity.Z)
				if flat.Magnitude > cap.maxSpeed then
					local capped = flat.Unit * cap.maxSpeed
					root.AssemblyLinearVelocity = Vector3.new(capped.X, velocity.Y, capped.Z)
				end
			end
		end
	end)
end

-- Applies a physics effect to a server-simulated car: "spin" | "speedCap" | "push".
-- Returns false and does nothing when the driver's client owns the car (EffectsController
-- handles those cars).
function VehicleService.applyServerPhysics(player: Player, kind: string, params): boolean
	local model, root, seat = VehicleService.getVehicle(player)
	if not model or not root or not seat or not VehicleService.isServerOwned(root) then
		return false
	end
	params = params or {}
	local now = os.clock()
	if kind == "spin" then
		pauseConstraints(model, { "AngularVelocity" }, params.spinDuration or 1.2)
		root.AssemblyLinearVelocity *= 0.6
		root.AssemblyAngularVelocity = Vector3.new(0, if math.random() < 0.5 then -8 else 8, 0)
	elseif kind == "speedCap" then
		caps[player] = { maxSpeed = params.maxSpeed or 30, untilTime = now + (params.duration or 8) }
	elseif kind == "push" then
		local duration = params.duration or 1.6
		pauseConstraints(model, { "VectorForce", "LinearVelocity" }, duration)
		pushes[player] = { perSecond = (params.boost or 90) / duration, untilTime = now + duration }
	else
		return false
	end
	ensurePhysicsLoop()
	return true
end

return VehicleService
````

## src/server/Util/RateLimiter.luau

````lua
--[[
	RateLimiter: token bucket for RemoteEvents. Never trust client spam.

	local honkLimit = RateLimiter.new(4, 1) -- 4 calls per second, short bursts allowed
	if not honkLimit:allow(player) then return end

	Keys are held weakly, so Player keys clean themselves up after the player leaves.
]]

local RateLimiter = {}
RateLimiter.__index = RateLimiter

function RateLimiter.new(maxCalls: number, perSeconds: number)
	return setmetatable({
		capacity = maxCalls,
		refillPerSecond = maxCalls / perSeconds,
		buckets = setmetatable({}, { __mode = "k" }),
	}, RateLimiter)
end

function RateLimiter:allow(key: any): boolean
	local now = os.clock()
	local bucket = self.buckets[key]
	if not bucket then
		bucket = { tokens = self.capacity, last = now }
		self.buckets[key] = bucket
	end
	bucket.tokens = math.min(self.capacity, bucket.tokens + (now - bucket.last) * self.refillPerSecond)
	bucket.last = now
	if bucket.tokens >= 1 then
		bucket.tokens -= 1
		return true
	end
	return false
end

return RateLimiter
````
