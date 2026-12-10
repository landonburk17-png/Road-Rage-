--[[
	CityPassService: the cities (Downtown, Uptown) are for City Pass owners (Landon 2026-12-10, for
	the playtest: "block the cities off with impossible to get through traffic, that removes if you
	buy the gamepass"). The pass is Config.Passes.CityPass (100 R$); PassService asks Roblox who owns
	it. Numbers are in Config.CityPass. Nothing here runs until the pass has an id.

	City entries. Only roads that touch the main loop (TrafficService.getMainRoad()) are entries,
	never "anything that isn't a jam road": on Maps.CityRing the Uptown Loop is a jam road inside the
	city. So:
	  - an exit is a ramp or street whose start runs beside a main-road lane (it leaves the loop);
	  - an on-ramp is one whose lane links into the main road (it joins the loop).
	Roads behind those (streets, Uptown's ring and its ramps) need no lock: the only ways in are these.

	The lock. Each exit gets a wall across all its lanes just past where it leaves the loop's
	shoulder (road.spawnFromS, the same spot where NPCs start appearing; the shoulder before it is the
	traffic wall's asphalt), and behind the wall a pile of stopped cars PileLength long. Each on-ramp
	gets a wall where it stops running beside the loop, so nobody drives up it the wrong way. The walls
	are invisible parts in the RoadRageCityBlock collision group, which collides with Default (players'
	cars) and nothing else that matters: not RoadRageNPC (traffic drives through), not
	RoadRageCityPass. Pass owners' car parts are moved into RoadRageCityPass, so their cars go through
	too, and every player's character is in it as well (a character sits inside a car; only the car
	decides). The pile is drawn by each device (CityPassController) from the spots this service
	publishes on ReplicatedStorage.RoadRageCityPass (attribute Spots, JSON), and only for players
	without the pass, so owners see an open road and nothing on the server can be hit by it.

	So that no NPC drives through a pile, while the lock is on NPCs on the loop don't turn off into
	the cities (Config.City.ExitChance is set to 0) and an exit's NPCs only appear past its pile
	(road.spawnFromS is moved there). City streets keep their own traffic round each driver.

	Patrol. Walls can't cover everything (a launch, a squeeze, a placement that went wrong), so once a
	second the server looks for players without the pass on a city road (past an exit's wall, before an
	on-ramp's, or on any road that isn't the main road and isn't an entry) and puts them back on the
	loop where they last were, with a toast.

	Pillars: none directly; it funds the game. Fairness: the jam, the core game, is free; the pass is
	a supporter pass that opens more road. Nothing random, nothing sold through ProcessReceipt.
]]

local HttpService = game:GetService("HttpService")
local PhysicsService = game:GetService("PhysicsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local PassService = require(script.Parent:WaitForChild("PassService"))

local CFG = Config.CityPass
local PASS_KEY = "CityPass"
local BLOCK_GROUP = "RoadRageCityBlock"
local PASS_GROUP = "RoadRageCityPass"
local NPC_GROUP = "RoadRageNPC" -- TrafficService's group for NPC cars
local DEFAULT_GROUP = "Default"
local LANE_WIDTH = Config.Map.LaneWidth
local BESIDE = LANE_WIDTH * 3 -- an exit's first lane point this close to a main lane: it leaves the loop
local OFF_SIDE = LANE_WIDTH * 2.5 -- ...and has left the loop's side once this far from it
local STEP = 4 -- studs per step when walking along a ramp
local RETURN_STEP = 20
local LOCKED_TOAST = "🔒 The cities need the City Pass! Back into the jam 🚗"

local CityPassService = {}

local live = false
local main = nil
local entries = {} -- [road] = { kind = "exit" | "onramp", s = wall distance, pileTo? }
local lastMain = {} -- [Player] = { lane, s, at }
local sentBackAt = {} -- [Player] = os.clock()
local carOf = {} -- [Player] = the car model last put in the pass group
local carConn = {} -- [Player] = DescendantAdded connection on that car
local Effect = Remotes.event("Effect")

local function owns(player: Player): boolean
	return PassService.has(player, PASS_KEY)
end

-- The main-road lane nearest a point: (lane, s, distance).
local function nearestMain(point: Vector3)
	local bestLane, bestS, bestDistance = nil, 0, math.huge
	for _, lane in main.lanes do
		local s, distance = LaneMath.project(lane.path, point)
		if distance < bestDistance then
			bestLane, bestS, bestDistance = lane, s, distance
		end
	end
	return bestLane, bestS, bestDistance
end

-- Every road that links into the main road (on-ramps) or starts beside it (exits).
local function findEntries()
	for _, road in RoadNetwork.getRoads() do
		if road == main or road.kind == "highway" then
			continue
		end
		local joins = false
		for _, lane in road.lanes do
			for _, link in lane.links do
				if link.lane.road == main then
					joins = true
				end
			end
		end
		local feed = road.lanes[road.exitLane or 1]
		if joins then
			-- Walk back from its end while it runs beside the loop; the wall goes a little further back.
			local path = feed.path
			local from = path.length
			while from > 0 do
				local _, _, distance = nearestMain((LaneMath.sample(path, math.max(0, from - STEP))))
				if distance >= OFF_SIDE then
					break
				end
				from = math.max(0, from - STEP)
			end
			entries[road] = { kind = "onramp", s = math.max(2, from - 8) }
			continue
		end
		local beside = false
		for _, lane in road.lanes do
			local _, _, distance = nearestMain((LaneMath.sample(lane.path, 0)))
			if distance < BESIDE then
				beside = true
			end
		end
		if beside then
			-- Where it leaves the loop's shoulder: the map's SpawnFrom, else walked.
			local s = road.spawnFromS
			if not s then
				s = 0
				while s < road.length and select(3, nearestMain((LaneMath.sample(feed.path, s)))) < OFF_SIDE do
					s += STEP
				end
			end
			local pileTo = s + CFG.PileLength
			if pileTo > road.length - 10 then
				warn(string.format("[RoadRage] City Pass: %s is too short for a pile; it gets the wall only", road.name))
				pileTo = s
			end
			entries[road] = { kind = "exit", s = s, pileTo = pileTo }
		end
	end
end

-- Positions and heading of each lane of a road at distance s, the centre, and the half width.
local function across(road, s: number)
	local points, centre, forward = {}, Vector3.zero, nil
	for _, lane in road.lanes do
		local frame = LaneMath.cframeAt(lane.path, math.clamp(s, 0, lane.path.length))
		table.insert(points, frame)
		centre += frame.Position
		forward = forward or frame.LookVector
	end
	centre /= #points
	local flat = Vector3.new(forward.X, 0, forward.Z)
	flat = if flat.Magnitude > 1e-3 then flat.Unit else Vector3.zAxis
	local right = flat:Cross(Vector3.yAxis)
	local half = 0
	for _, frame in points do
		half = math.max(half, math.abs((frame.Position - centre):Dot(right)))
	end
	return points, centre, flat, half + LANE_WIDTH / 2 + 3
end

local function registerGroups()
	for _, name in { BLOCK_GROUP, PASS_GROUP, NPC_GROUP } do
		if not PhysicsService:IsCollisionGroupRegistered(name) then
			PhysicsService:RegisterCollisionGroup(name)
		end
	end
	PhysicsService:CollisionGroupSetCollidable(BLOCK_GROUP, NPC_GROUP, false)
	PhysicsService:CollisionGroupSetCollidable(BLOCK_GROUP, PASS_GROUP, false)
	PhysicsService:CollisionGroupSetCollidable(BLOCK_GROUP, BLOCK_GROUP, false)
end

local function buildWalls(): { any }
	local root = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	local folder = Instance.new("Folder")
	folder.Name = "CityPassWalls"
	local published = {}
	for road, entry in entries do
		local _, centre, flat, half = across(road, entry.s)
		-- Never up into a deck above (a bridge, an overpass, the loop crossing over): it would stop
		-- players up there. Capped a few studs under the first thing straight up.
		local height = CFG.WallHeight
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { folder }
		local hit = workspace:Raycast(centre + Vector3.new(0, 3, 0), Vector3.new(0, CFG.WallHeight, 0), params)
		if hit then
			height = math.max(8, hit.Distance - 2)
		end
		local wall = Instance.new("Part")
		wall.Name = road.name .. "_CityPassWall"
		wall.Anchored = true
		wall.CanCollide = true
		wall.CanQuery = false
		wall.CanTouch = false
		wall.Transparency = 1
		wall.CastShadow = false
		wall.CollisionGroup = BLOCK_GROUP
		wall.Size = Vector3.new(half * 2, height, CFG.WallThickness)
		wall.CFrame = CFrame.lookAt(centre, centre + flat) + Vector3.new(0, height / 2 - 2, 0)
		wall.Parent = folder
		local item = { kind = entry.kind, wall = { centre.X, centre.Y, centre.Z, flat.X, flat.Z, half }, cars = {} }
		if entry.kind == "exit" then
			-- One car per lane per row, a little crooked, as a real pile-up stands.
			local rng = Random.new(#road.name * 7919 + math.floor(entry.s))
			local s = entry.s + CFG.RowGap * 0.6
			while s <= entry.pileTo do
				for _, lane in road.lanes do
					local frame = LaneMath.cframeAt(lane.path, math.clamp(s, 0, lane.path.length), rng:NextNumber(-1, 1))
					local look = frame.LookVector
					local yaw = math.atan2(-look.X, -look.Z) + math.rad(rng:NextNumber(-9, 9))
					local p = frame.Position
					table.insert(item.cars, { p.X, p.Y, p.Z, yaw, rng:NextInteger(1, 1000) })
				end
				s += CFG.RowGap
			end
			-- From now on NPCs on this exit only appear past the pile, so none drives through it.
			if CFG.StopNpcExits then
				road.spawnFromS = math.max(road.spawnFromS or 0, entry.pileTo + 20)
			end
		end
		table.insert(published, item)
	end
	folder.Parent = root
	return published
end

--------------------------------------------------------------------------------------------------
-- Pass owners' cars and every character go through the walls
--------------------------------------------------------------------------------------------------

local function setGroup(model: Instance, group: string)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") and (part.CollisionGroup == DEFAULT_GROUP or part.CollisionGroup == PASS_GROUP) then
			part.CollisionGroup = group
		end
	end
end

local function releaseCar(player: Player)
	if carConn[player] then
		carConn[player]:Disconnect()
		carConn[player] = nil
	end
	local car = carOf[player]
	carOf[player] = nil
	if car and car.Parent then
		setGroup(car, DEFAULT_GROUP)
	end
end

-- Keeps the pass owner's current car in the pass group (a new car after a respawn or a car swap is
-- caught on the next patrol tick).
local function refreshCar(player: Player)
	local car = if owns(player) then VehicleService.getVehicle(player) else nil
	if car == carOf[player] then
		return
	end
	releaseCar(player)
	if car then
		carOf[player] = car
		setGroup(car, PASS_GROUP)
		carConn[player] = car.DescendantAdded:Connect(function(part)
			if part:IsA("BasePart") and part.CollisionGroup == DEFAULT_GROUP then
				part.CollisionGroup = PASS_GROUP
			end
		end)
	end
end

local function watchCharacter(character: Model)
	setGroup(character, PASS_GROUP)
	character.DescendantAdded:Connect(function(part)
		if part:IsA("BasePart") and part.CollisionGroup == DEFAULT_GROUP then
			part.CollisionGroup = PASS_GROUP
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Patrol
--------------------------------------------------------------------------------------------------

-- Is this track somewhere only pass owners may be?
local function inCity(track): boolean
	local road = track.road
	if road == main then
		return false
	end
	local entry = entries[road]
	if not entry then
		return true -- a street, Uptown's ring or one of its ramps: behind the entries
	end
	if entry.kind == "exit" then
		return track.s > entry.s + 3
	end
	return track.s < entry.s - 3
end

local RETURN_PLAYER_GAP = 24 -- studs: never put a car back this close to another player's car in that lane
local justPlaced = {} -- { { lane, s, at } }: spots players were just put on (their tracks lag a moment)

-- Is another player's car in this lane within RETURN_PLAYER_GAP of s? (canPlaceAt and clearSpot only
-- know about NPCs.) The same test as CityService's send-back.
local function playerNear(lane, s: number, exclude: Player, now: number): boolean
	for _, spot in justPlaced do
		if spot.lane == lane and now - spot.at < 2 and math.abs(LaneMath.delta(lane.path, spot.s, s)) < RETURN_PLAYER_GAP then
			return true
		end
	end
	for _, other in Players:GetPlayers() do
		if other ~= exclude then
			local track = TrafficService.getTrack(other)
			if track and track.lane == lane and math.abs(LaneMath.delta(lane.path, s, track.s + track.v * (now - track.at))) < RETURN_PLAYER_GAP then
				return true
			end
		end
	end
	return false
end

local function sendBack(player: Player, track, now: number)
	if now - (sentBackAt[player] or -math.huge) < CFG.SendBackEvery then
		return
	end
	local first, s
	local last = lastMain[player]
	if last and now - last.at < CFG.ReturnMemorySeconds then
		first, s = last.lane, last.s
	else
		local _, root = VehicleService.getVehicle(player)
		local point = if root then root.Position else (LaneMath.sample(track.lane.path, track.s))
		first, s = nearestMain(point)
	end
	if not first then
		return
	end
	local lanes = { first } -- their own lane first; every lane of the loop shares one distance axis
	for _, lane in main.lanes do
		if lane ~= first then
			table.insert(lanes, lane)
		end
	end
	local path = first.path
	s = if path.loop then LaneMath.wrap(path, s) else math.clamp(s, 30, math.max(30, path.length - 60))
	-- Step back (never ahead: no shortcut through here), at most a lap on a loop.
	local back, maxBack = 0, if path.loop then path.length - RETURN_STEP else math.huge
	while true do
		for _, lane in lanes do
			if TrafficService.canPlaceAt(lane, s, RETURN_STEP) and not playerNear(lane, s, player, now) then
				TrafficService.clearSpot(lane, s, RETURN_STEP)
				if VehicleService.placeOnLane(player, LaneMath.cframeAt(lane.path, s)) then
					sentBackAt[player] = now
					for i = #justPlaced, 1, -1 do
						if now - justPlaced[i].at >= 2 then
							table.remove(justPlaced, i)
						end
					end
					table.insert(justPlaced, { lane = lane, s = s, at = now })
					Effect:FireClient(player, "Toast", { text = LOCKED_TOAST })
				end
				return
			end
		end
		if (not path.loop and s <= 30) or back >= maxBack then
			return -- nowhere free: try again on the next check
		end
		back += RETURN_STEP
		s = if path.loop then LaneMath.wrap(path, s - RETURN_STEP) else math.max(30, s - RETURN_STEP)
	end
end

local function patrol()
	while true do
		task.wait(CFG.PatrolSeconds)
		local now = os.clock()
		for _, player in Players:GetPlayers() do
			local ok, err = pcall(function()
				refreshCar(player)
				local track = TrafficService.getTrack(player)
				if not track then
					return
				end
				if track.road == main then
					lastMain[player] = { lane = track.lane, s = track.s, at = now }
				elseif not owns(player) and PassService.isKnown(player, PASS_KEY) and inCity(track) then
					-- (Until Roblox has answered for their pass, nobody is sent back.)
					sendBack(player, track, now)
				end
			end)
			if not ok then
				warn("[RoadRage] City Pass patrol: " .. tostring(err))
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

-- True while the cities are locked to pass owners on this server.
function CityPassService.isLive(): boolean
	return live
end

-- May this player be in the cities? (Everyone may when the lock is off.)
function CityPassService.canEnter(player: Player): boolean
	return not live or owns(player)
end

function CityPassService.init()
	local pass = Config.Passes.CityPass
	local id = if type(pass) == "table" and type(pass.id) == "number" then pass.id else 0
	local only = Config.Passes.Only
	if not CFG.Enabled or id <= 0 or (type(only) == "string" and only ~= PASS_KEY) then
		return
	end
	main = RoadNetwork.getMainRoad()
	if not main then
		return
	end
	findEntries()
	if next(entries) == nil then
		return -- a map without cities
	end
	live = true
	if CFG.StopNpcExits then
		Config.City.ExitChance = 0 -- (CityFlow reads it on every roll)
	end
	registerGroups()
	local published = buildWalls()
	local info = Instance.new("Folder")
	info.Name = "RoadRageCityPass"
	info:SetAttribute("PassId", id)
	info:SetAttribute("Spots", HttpService:JSONEncode(published))
	info.Parent = ReplicatedStorage
end

function CityPassService.start()
	if not live then
		return
	end
	local function joined(player: Player)
		player.CharacterAdded:Connect(watchCharacter)
		if player.Character then
			watchCharacter(player.Character)
		end
		player:GetAttributeChangedSignal("Pass_" .. PASS_KEY):Connect(function()
			refreshCar(player)
		end)
	end
	-- A pass owner's new car (a respawn, a car swap) joins the pass group at once, not on the next tick.
	task.spawn(function()
		local cars = workspace:WaitForChild("RageCars", 60)
		if cars then
			cars.ChildAdded:Connect(function(child)
				task.delay(0.3, function()
					local id = child:GetAttribute("DriverId")
					local driver = if type(id) == "number" then Players:GetPlayerByUserId(id) else nil
					if driver then
						refreshCar(driver)
					end
				end)
			end)
		end
	end)
	Players.PlayerAdded:Connect(joined)
	for _, player in Players:GetPlayers() do
		joined(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		releaseCar(player)
		lastMain[player] = nil
		justPlaced = {}
		sentBackAt[player] = nil
	end)
	task.spawn(patrol)
end

return CityPassService
