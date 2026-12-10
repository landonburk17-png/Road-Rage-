--[[
	RideService: ride along in a friend's car.

	A party can share one car in the jam: the driver drives, up to three friends ride along as
	passengers. It's the "everybody pile into one car" road trip: one car, one horn, one rage meter
	everybody screams into.

	How it works with the host game (Road_Rage_V2's ServerScriptService.RoadRage):
	  - Every player normally drives their own host car. To ride, we set the Player attribute
	    `RideIn` = the driver's UserId. The host script sees it and puts the passenger's own car away
	    (no explosion, no respawn). When we clear it, the host gives them a fresh car, and we place
	    it beside the driver (JamService.placeBeside, or JamService.join if that can't be done).
	    The host announces that support with the attribute `RideSupport` on RoadRageEvent.
	  - The passenger's (invisible) character sits in a plain Seat we weld inside the driver's car,
	    so their proximity voice comes from the car. A plain Seat is not a VehicleSeat, so
	    VehicleService.getVehicle(passenger) stays nil: passengers can't drive, Drive Away, Auto Drive,
	    get matched, be placed, or be a sabotage target. The car is one car: the driver does all that.
	  - The host camera follows the car the player rides in (host client reads `RideIn`).

	What passengers can do: honk (the car's horn, one shared limit per car), quick chat (the bubble
	sits on the car), emoji reactions over the car, talk by voice, and fill the driver's rage
	meter by honking and yelling (Config.Ride.RageShare, capped per passenger per minute).
	Hop out any time: your own car comes back beside the driver.

	Getting in: the party lobby's DRIVE TOGETHER (LobbyService.setRideHandler: members who picked
	"Ride in <leader>'s car"), or a driver's invite to a friend / party member in the server.

	Rewards: passengers aren't "in a car" for JamPayService, so they get a carpool drip of the same
	size instead (Config.Ride.PayPerTick, capped at MaxCashPerMinute) while the car
	moves in the jam with its driver at the wheel, for passengers the server saw playing lately
	(honks, yelling, reactions), plus a small bonus for the driver. Playtime crates count session
	time, so riding counts there with no extra code.

	Not a way out: someone already in the jam can only hop into a car close by along the road
	(Config.Ride.InviteMaxGap, no paid obstacle between), never right after being sabotaged or while
	someone holds revenge on them.

	Pillars: 2 (your frenemies are in your back seat), 3 (the whole car fills one rage meter),
	4 (four friends screaming as one car hits RAGE MODE), 5 (honks, reactions and quick chat
	work without voice).
	Server authoritative: clients only send intents (RideAction), all type-checked and rate-limited.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local LaneMath = require(Shared:WaitForChild("LaneMath")) -- "close by" on a loop road is the short way round
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local CarBody = require(Shared:WaitForChild("CarBody")) -- tagHeight: where the labels over a car sit
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local AutoDriveService = require(script.Parent:WaitForChild("AutoDriveService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local RC = Config.Ride
local ATTRIBUTE = "RideIn"
local SEAT_FOLDER = "RoadRageRideSeats"
local TAG_NAME = "RoadRageRiders"

local RideService = {}

local rides = {} -- [Player driver] = { car = Model, root = BasePart, seats = { [Player] = Seat }, order = { Player }, lostAt = number? }
local rideOf = {} -- [Player passenger] = Player driver
local starting = {} -- [Player passenger] = Player driver while their own car is being put away
local invites = {} -- [Player invitee] = { from = Player, untilTime = number }
local lastActive = {} -- [Player] = os.clock() the server last saw them play (honk, yell, react, ride intent)
local earned = {} -- [Player] = { start, amount } ride cash this minute (Config.Ride.MaxCashPerMinute)
local inviteLists = {} -- [Player driver] = { at = os.clock(), list } cached + PASSENGER list
local friendChecks = 0 -- IsFriendsWith calls running right now (capped: MAX_FRIEND_CHECKS)
local MAX_FRIEND_CHECKS = 4
local INVITE_LIST_SECONDS = 3
local rehopAt = {} -- [Player] = os.clock() when they may ride again
local emoteReadyAt = {} -- [Player] = os.clock()
local friends = {} -- ["lowId:highId"] = { ok = boolean, untilTime = number } cached IsFriendsWith
local friendChecking = {} -- same keys, true while a check runs
local inviteAt = {} -- [Player driver] = os.clock() of their last invite
local payAt = 0

local actionLimit = RateLimiter.new(4, 1)

local RideEvent = Remotes.event("RideEvent")
local Lobby = nil -- LobbyService (the party lobby), if this place has it
local warnedUnsupported = false

local function toast(player: Player, text: string)
	RideEvent:FireClient(player, "Toast", { text = text })
end

local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value > 0 and value % 1 == 0 and value < 2 ^ 53
end

-- The host script put RideIn support in (it sets RideSupport on RoadRageEvent when it loads).
local function hostSupportsRides(): boolean
	local remote = ReplicatedStorage:FindFirstChild("RoadRageEvent")
	local ok = remote ~= nil and remote:GetAttribute("RideSupport") == true
	if not ok and not warnedUnsupported then
		warnedUnsupported = true
		warn("[RoadRage] Ride along needs the host script's RideIn support (host/RoadRage.server.luau). Passengers drive their own cars until then.")
	end
	return ok
end

local function partyOf(player: Player): { Player }
	if Lobby and Lobby.getParty then
		local ok, members = pcall(Lobby.getParty, player)
		if ok and typeof(members) == "table" then
			return members
		end
	end
	return {}
end

local function sameParty(a: Player, b: Player): boolean
	return table.find(partyOf(a), b) ~= nil
end

local function inLobby(player: Player): boolean
	if Lobby and Lobby.isInLobby then
		local ok, result = pcall(Lobby.isInLobby, player)
		return ok and result == true
	end
	return false
end

local function friendKey(a: Player, b: Player): string
	local low, high = math.min(a.UserId, b.UserId), math.max(a.UserId, b.UserId)
	return low .. ":" .. high
end

-- Cached Roblox friendship. Never yields: nil = still asking Roblox.
local function areFriends(a: Player, b: Player): boolean?
	local key = friendKey(a, b)
	local known = friends[key]
	if known and os.clock() < known.untilTime then
		return known.ok
	end
	if not friendChecking[key] and friendChecks < MAX_FRIEND_CHECKS then
		friendChecking[key] = true
		friendChecks += 1
		task.spawn(function()
			local ok, result = false, false
			for attempt = 1, 2 do
				ok, result = pcall(a.IsFriendsWith, a, b.UserId)
				if ok then
					break
				end
				task.wait(attempt)
			end
			friends[key] = { ok = ok and result == true, untilTime = os.clock() + (if ok then 300 else 30) }
			friendChecking[key] = nil
			friendChecks -= 1
		end)
	end
	return if known then known.ok else nil
end

local function mayRideTogether(driver: Player, passenger: Player): boolean
	if not RC.FriendsOnly or sameParty(driver, passenger) then
		return true
	end
	return areFriends(driver, passenger) == true
end

--------------------------------------------------------------------------------------------------
-- Seats
--------------------------------------------------------------------------------------------------

-- Seats in this car, driver included (Config.Ride: by CarCatalog body, by original CarId, default).
local function seatsFor(car: Model): number
	local carId = car:GetAttribute("CarId")
	local seats = RC.DefaultSeats
	if typeof(carId) == "string" then
		local spec = CarCatalog.byId[carId]
		if spec and RC.SeatsByBody[spec.body] then
			seats = RC.SeatsByBody[spec.body]
		elseif RC.SeatsByCar[carId] then
			seats = RC.SeatsByCar[carId]
		end
	end
	return math.clamp(seats, 1, RC.MaxSeats)
end

-- Where passenger seat `index` (1 = front passenger, 2 = rear left, 3 = rear right) sits, relative
-- to the chassis. The host's driver seat is at the chassis centre; everyone is invisible anyway, so
-- this only spreads the voices a little inside the car.
local function seatOffset(root: BasePart, index: number): CFrame
	local width, length = root.Size.X, root.Size.Z
	if index == 1 then
		return CFrame.new(width * 0.25, 0.3, -length * 0.05)
	elseif index == 2 then
		return CFrame.new(-width * 0.25, 0.3, length * 0.22)
	end
	return CFrame.new(width * 0.25, 0.3, length * 0.22)
end

local function freeSeatIndex(ride): number?
	local used = {}
	for _, seat in ride.seats do
		used[seat:GetAttribute("RideSeat")] = true
	end
	for index = 1, seatsFor(ride.car) - 1 do
		if not used[index] then
			return index
		end
	end
	return nil
end

local function makeSeat(ride, index: number): Seat
	local folder = ride.car:FindFirstChild(SEAT_FOLDER)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = SEAT_FOLDER
		folder.Parent = ride.car
	end
	local seat = Instance.new("Seat")
	seat.Name = "Passenger" .. index
	seat.Size = Vector3.new(2, 0.5, 2)
	seat.Transparency = 1
	seat.CanCollide = false
	seat.CanTouch = false -- nobody sits by bumping into the car: only RideService seats people
	seat.CanQuery = false
	seat.CastShadow = false
	seat.Massless = true
	seat.CFrame = ride.root.CFrame * seatOffset(ride.root, index)
	seat:SetAttribute("RideSeat", index)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = ride.root
	weld.Part1 = seat
	weld.Parent = seat
	seat.Parent = folder
	return seat
end

-- The server keeps simulating the car only while its chassis stays server-owned. Seating a
-- character joins it to the car's assembly, so say it again (pcall: anchored parts can't be set).
local function keepServerOwned(root: BasePart)
	pcall(function()
		root:SetNetworkOwner(nil)
	end)
	task.defer(function()
		if root.Parent then
			pcall(function()
				root:SetNetworkOwner(nil)
			end)
		end
	end)
end

-- "+ Ben, Cy" under the driver's name tag, so everyone can see who's in the car.
local function refreshTag(ride)
	local tag = ride.root:FindFirstChild(TAG_NAME)
	if #ride.order == 0 then
		if tag then
			tag:Destroy()
		end
		return
	end
	if not tag then
		tag = Instance.new("BillboardGui")
		tag.Name = TAG_NAME
		-- Anchored where the driver's name tag is (which rises over tall bodies) and stacked in pixels:
		-- the name, the collection plate's line 26 px above it, then this line 46 px above it. A gap
		-- in studs shrinks with distance while text doesn't, so the lines would run into each other.
		local carId = ride.car:GetAttribute("CarId")
		tag.Size = UDim2.fromOffset(200, 114)
		tag.StudsOffset = Vector3.new(0, CarBody.tagHeight(if typeof(carId) == "string" then CarCatalog.byId[carId] else nil), 0)
		tag.MaxDistance = 65
		tag.LightInfluence = 0
		local label = Instance.new("TextLabel")
		label.Name = "Names"
		label.Size = UDim2.new(1, 0, 0, 22)
		label.BackgroundTransparency = 1
		label.TextColor3 = Color3.fromRGB(255, 230, 140)
		label.TextStrokeTransparency = 0.35
		label.Font = Enum.Font.GothamBold
		label.TextSize = 13
		label.Parent = tag
		tag.Parent = ride.root
	end
	local names = {}
	for _, passenger in ride.order do
		table.insert(names, passenger.DisplayName)
	end
	(tag:FindFirstChild("Names") :: TextLabel).Text = "🚗 + " .. table.concat(names, ", ")
end

--------------------------------------------------------------------------------------------------
-- Getting out
--------------------------------------------------------------------------------------------------

-- Once the passenger's own car is back, put it beside the driver (in the jam), or into the jam.
local function bringOwnCarBack(passenger: Player, driver: Player?)
	task.spawn(function()
		local deadline = os.clock() + 12
		while passenger.Parent and not VehicleService.getVehicle(passenger) and os.clock() < deadline do
			task.wait(0.25)
		end
		if not passenger.Parent or not VehicleService.getVehicle(passenger) or rideOf[passenger] then
			return
		end
		task.wait(0.3) -- let the host finish spawning the car (network owner, seat weld)
		if driver and driver.Parent and JamService.placeBeside(passenger, driver) then
			return
		end
		JamService.join(passenger, true)
	end)
end

-- Ends a passenger's ride and gets their own car back beside the driver.
local function endRide(passenger: Player, reason: string)
	local driver = rideOf[passenger] or starting[passenger]
	rideOf[passenger] = nil
	starting[passenger] = nil
	if driver then
		local ride = rides[driver]
		if ride then
			local seat = ride.seats[passenger]
			ride.seats[passenger] = nil
			local index = table.find(ride.order, passenger)
			if index then
				table.remove(ride.order, index)
			end
			if seat then
				seat:Destroy()
			end
			if #ride.order == 0 then
				rides[driver] = nil
			end
			refreshTag(ride)
		end
	end
	if not passenger.Parent then
		return
	end
	if reason ~= "failed" then
		rehopAt[passenger] = os.clock() + RC.RehopCooldown
	end
	-- The host gives them their own car back (if a garage swap hasn't already).
	passenger:SetAttribute(ATTRIBUTE, nil)
	if reason == "hop" and driver then
		toast(driver, "🚗 " .. passenger.DisplayName .. " hopped out")
	elseif reason == "drop" then
		toast(passenger, "🚗 " .. (if driver then driver.DisplayName else "The driver") .. " dropped you off")
	elseif reason == "car" or reason == "left" then
		toast(passenger, "🚗 The ride's over. Here's your own car back")
	end
	bringOwnCarBack(passenger, driver)
end

local function endAllRides(driver: Player, reason: string)
	local ride = rides[driver]
	if not ride then
		return
	end
	for _, passenger in table.clone(ride.order) do
		endRide(passenger, reason)
	end
	rides[driver] = nil
end

--------------------------------------------------------------------------------------------------
-- Getting in
--------------------------------------------------------------------------------------------------

-- Why `passenger` can't ride with `driver` right now (a short toast), or nil if they can.
local function whyNot(driver: Player, passenger: Player): string?
	if not RC.Enabled then
		return "Riding along is off"
	end
	if driver == passenger or not driver.Parent or not passenger.Parent then
		return "That doesn't work"
	end
	if not hostSupportsRides() then
		return "Riding along needs a game update"
	end
	if rideOf[driver] or starting[driver] then
		return driver.DisplayName .. " is riding with someone else"
	end
	local model = VehicleService.getVehicle(driver)
	if not model then
		return driver.DisplayName .. " isn't in their car"
	end
	if rideOf[passenger] or starting[passenger] then
		return passenger.DisplayName .. " is already riding"
	end
	if os.clock() < (rehopAt[passenger] or 0) then
		return "🚗 " .. passenger.DisplayName .. " just hopped out. Try again in a moment"
	end
	if not VehicleService.getVehicle(passenger) then
		return "🚗 " .. passenger.DisplayName .. " needs to be in their own car first"
	end
	if SabotageService.isInTheLine(passenger, RC.SabotageLockSeconds) then
		return "🚗 " .. passenger.DisplayName .. " can't hop in with sabotage flying at them"
	end
	-- Already in the jam? Only into a car close by, with nothing paid for in between: riding is
	-- for travelling together, not a free way past your traffic wall or a roadblock.
	local mine = TrafficService.getTrack(passenger)
	if mine then
		local road, s = TrafficService.jamSpot(mine)
		local driverRoad, driverS = TrafficService.jamSpot(TrafficService.getTrack(driver))
		-- (delta: on a loop two cars either side of the seam are beside each other, not a lap apart.)
		local d = if road and road == driverRoad and s and driverS then LaneMath.delta(road, s, driverS) else nil
		if road and (d == nil or math.abs(d) > RC.InviteMaxGap) then
			return "🚗 " .. driver.DisplayName .. " is too far away. Pull up beside each other first"
		end
		if road and s and driverS and TrafficService.paidObstacleBetween(road, math.min(s, driverS), math.max(s, driverS)) then
			return "🚗 There's a roadblock between you"
		end
	end
	local own = rides[passenger]
	if own and #own.order > 0 then
		return passenger.DisplayName .. " has passengers of their own"
	end
	if inLobby(passenger) or inLobby(driver) then
		return "Finish up in the garage first"
	end
	local ride = rides[driver]
	if ride and ride.car == model and not freeSeatIndex(ride) then
		return "🚗 No free seats in " .. driver.DisplayName .. "'s car"
	elseif not ride and seatsFor(model) < 2 then
		return "🚗 That car has no passenger seat"
	end
	return nil
end

-- Seats `passenger` in `driver`'s car. Yields while the host puts the passenger's own car away.
local function startRide(driver: Player, passenger: Player): boolean
	local problem = whyNot(driver, passenger)
	if problem then
		toast(passenger, problem)
		return false
	end
	local model, root = VehicleService.getVehicle(driver)
	if not model or not root then
		return false
	end
	local ride = rides[driver]
	if not ride or ride.car ~= model then
		if ride then
			endAllRides(driver, "car")
		end
		ride = { car = model, root = root, seats = {}, order = {} }
		rides[driver] = ride
	end
	local index = freeSeatIndex(ride)
	if not index then
		if #ride.order == 0 then
			rides[driver] = nil
		end
		toast(passenger, "🚗 No free seats in " .. driver.DisplayName .. "'s car")
		return false
	end
	invites[passenger] = nil
	starting[passenger] = driver
	-- Hold the seat while the host puts the passenger's own car away.
	local seat = makeSeat(ride, index)
	ride.seats[passenger] = seat
	table.insert(ride.order, passenger)
	passenger:SetAttribute(ATTRIBUTE, driver.UserId)
	local deadline = os.clock() + 3
	while VehicleService.getVehicle(passenger) and os.clock() < deadline and passenger.Parent do
		task.wait(0.1)
	end
	local character = passenger.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local stillWanted = starting[passenger] == driver and rides[driver] == ride and seat.Parent ~= nil
	if not stillWanted or not humanoid or VehicleService.getVehicle(passenger) or not driver.Parent then
		-- The host didn't put their car away (old host script), they left, or the car is gone.
		if starting[passenger] == driver then
			endRide(passenger, "failed") -- tidies the seat and the attribute
			toast(passenger, "🚗 Couldn't get you into " .. driver.DisplayName .. "'s car. Try again in a moment")
		end
		return false
	end
	starting[passenger] = nil
	rideOf[passenger] = driver
	seat:Sit(humanoid)
	keepServerOwned(root)
	-- Straight back into the seat if they get out (the passenger's client owns its humanoid, so a
	-- jump would otherwise leave a loose invisible character, and its voice, wandering off).
	local seatWatch
	seatWatch = humanoid:GetPropertyChangedSignal("SeatPart"):Connect(function()
		if rideOf[passenger] ~= driver or not seat.Parent or humanoid.Parent ~= passenger.Character then
			seatWatch:Disconnect()
		elseif humanoid.SeatPart ~= seat then
			task.defer(function()
				if rideOf[passenger] == driver and seat.Parent and humanoid.SeatPart ~= seat then
					seat:Sit(humanoid)
					keepServerOwned(root)
				end
			end)
		end
	end)
	lastActive[passenger] = os.clock()
	refreshTag(ride)
	toast(passenger, "🚗 You're riding with " .. driver.DisplayName .. ". Honk, react and yell to fill their rage!")
	toast(driver, "🚗 " .. passenger.DisplayName .. " hopped in")
	return true
end

--------------------------------------------------------------------------------------------------
-- Intents (RideAction)
--------------------------------------------------------------------------------------------------

local function invite(driver: Player, userId: any)
	if not isUserId(userId) then
		return
	end
	local target = Players:GetPlayerByUserId(userId)
	if not target then
		return
	end
	local now = os.clock()
	if now - (inviteAt[driver] or -math.huge) < RC.InviteCooldown then
		return
	end
	inviteAt[driver] = now
	if not TrafficService.getTrack(driver) then
		toast(driver, "🚗 Get on the road first, then invite passengers")
		return
	end
	if not mayRideTogether(driver, target) then
		toast(driver, "🚗 You can invite friends and your party")
		return
	end
	local problem = whyNot(driver, target)
	if problem then
		toast(driver, problem)
		return
	end
	invites[target] = { from = driver, untilTime = now + RC.InviteSeconds }
	RideEvent:FireClient(target, "Invite", { userId = driver.UserId, name = driver.DisplayName, seconds = RC.InviteSeconds })
	toast(driver, "🚗 Invited " .. target.DisplayName .. " to ride with you")
end

local function accept(passenger: Player, userId: any)
	local pending = invites[passenger]
	if not pending or not isUserId(userId) or pending.from.UserId ~= userId then
		return
	end
	invites[passenger] = nil
	if os.clock() > pending.untilTime then
		toast(passenger, "🚗 That invite ran out")
		return
	end
	startRide(pending.from, passenger)
end

local function decline(passenger: Player)
	local pending = invites[passenger]
	invites[passenger] = nil
	if pending and pending.from.Parent then
		toast(pending.from, "🚗 " .. passenger.DisplayName .. " is driving themselves")
	end
end

local function dropOff(driver: Player, userId: any)
	if not isUserId(userId) then
		return
	end
	local passenger = Players:GetPlayerByUserId(userId)
	if passenger and rideOf[passenger] == driver then
		endRide(passenger, "drop")
	end
end

local function emote(player: Player, index: any)
	if typeof(index) ~= "number" or index ~= index or index % 1 ~= 0 then
		return
	end
	local emoji = RC.Emotes[index]
	local now = os.clock()
	if not emoji or now < (emoteReadyAt[player] or 0) then
		return
	end
	-- Reactions are for a shared car: its passengers and its driver.
	local driver = rideOf[player] or (if rides[player] then player else nil)
	local root = nil -- (an if-expression keeps only the first return value of getVehicle)
	if driver then
		local _, carRoot = VehicleService.getVehicle(driver)
		root = carRoot
	end
	if not root then
		return
	end
	emoteReadyAt[player] = now + RC.EmoteCooldown
	local payload = { userId = player.UserId, name = player.DisplayName, emoji = emoji, adornee = root, seconds = RC.EmoteSeconds }
	for _, other in Players:GetPlayers() do
		if other == player or not JamService.isTunedOut(other, player) then
			local _, otherRoot = VehicleService.getPresence(other)
			if otherRoot and (otherRoot.Position - root.Position).Magnitude <= Config.Jam.BubbleRange then
				RideEvent:FireClient(other, "Emote", payload)
			end
		end
	end
end

local function onAction(player: Player, action: any, arg: any)
	if typeof(action) ~= "string" or not actionLimit:allow(player) or not RC.Enabled then
		return
	end
	lastActive[player] = os.clock()
	if action == "invite" then
		invite(player, arg)
	elseif action == "accept" then
		accept(player, arg)
	elseif action == "decline" then
		decline(player)
	elseif action == "leave" then
		if rideOf[player] then
			endRide(player, "hop")
		end
	elseif action == "drop" then
		dropOff(player, arg)
	elseif action == "emote" then
		emote(player, arg)
	end
end

--------------------------------------------------------------------------------------------------
-- The party lobby's DRIVE TOGETHER
--------------------------------------------------------------------------------------------------

-- LobbyService calls this when the party drives out: `driver`'s car is already in the jam, and
-- `riders` picked "Ride in <driver>'s car". Seats as many as fit; the rest get their own cars
-- placed beside the driver. Returns false only when nobody could be seated (the lobby then
-- places everyone's own car itself).
function RideService.seatParty(driver: Player, riders: { Player }): boolean
	if not RC.Enabled or typeof(riders) ~= "table" or not hostSupportsRides() then
		return false
	end
	local seated = 0
	local leftOver = {}
	for _, rider in riders do
		if typeof(rider) == "Instance" and rider:IsA("Player") and rider ~= driver then
			if startRide(driver, rider) then
				seated += 1
			else
				table.insert(leftOver, rider)
			end
		end
	end
	if seated == 0 then
		return false
	end
	for _, rider in leftOver do
		if not rideOf[rider] then
			JamService.placeBeside(rider, driver)
		end
	end
	return true
end

--------------------------------------------------------------------------------------------------
-- Upkeep: seats, lost cars, pay
--------------------------------------------------------------------------------------------------

-- Ride cash, capped per player per minute (Config.Ride.MaxCashPerMinute).
local function pay(player: Player, amount: number, now: number)
	local window = earned[player]
	if not window or now - window.start >= 60 then
		window = { start = now, amount = 0 }
		earned[player] = window
	end
	local give = math.min(amount, RC.MaxCashPerMinute - window.amount)
	if give > 0 then
		window.amount += give
		DataService.earnBolts(player, give) -- the carpool drip is play money: 🔩 Bolts
	end
end

-- Warns each different error once per server: a tick that fails for one player every second
-- would otherwise flood the log. The playtest monitor records [RoadRage] warnings.
local warnedErrors: { [string]: boolean } = {}
local function warnOnce(prefix: string, err: any)
	local message = prefix .. tostring(err)
	if not warnedErrors[message] then
		warnedErrors[message] = true
		warn(message)
	end
end

-- One ride's check. Run per driver in a pcall by `tick`, so one broken ride (a seat destroyed
-- mid-respawn) can't stop every other ride, invite expiry and ride pay.
local function checkRide(driver: Player, ride, now: number)
	do
		local model = VehicleService.getVehicle(driver)
		if model ~= ride.car or not ride.root.Parent then
			-- Exploded, swapped in the garage, reset or left: everyone gets their own car back.
			ride.lostAt = ride.lostAt or now
			if now - ride.lostAt >= RC.CarLostGrace or not ride.car.Parent then
				endAllRides(driver, "car")
			end
		else
			ride.lostAt = nil
			local ok, owner = pcall(ride.root.GetNetworkOwner, ride.root)
			if ok and owner ~= nil then
				keepServerOwned(ride.root) -- the server must keep simulating the host car
			end
			for passenger, seat in ride.seats do
				if rideOf[passenger] == driver then
					local humanoid = passenger.Character and passenger.Character:FindFirstChildOfClass("Humanoid")
					if not humanoid then
						endRide(passenger, "car")
					elseif humanoid.SeatPart ~= seat then
						seat:Sit(humanoid) -- same as the host does for drivers: you stay in your seat
						keepServerOwned(ride.root)
					end
				end
			end
		end
	end
end

local function tick(now: number)
	for driver, ride in rides do
		local ok, err = pcall(checkRide, driver, ride, now)
		if not ok then
			warnOnce("[RoadRage] RideService: ride check failed: ", err)
		end
	end
	for invitee, pending in invites do
		if now > pending.untilTime or not pending.from.Parent then
			invites[invitee] = nil
		end
	end
	if now >= payAt then
		payAt = now + RC.PayEvery
		for driver, ride in rides do
			local track = TrafficService.getTrack(driver)
			local speed = ride.root.AssemblyLinearVelocity * Vector3.new(1, 0, 1)
			local driving = not ride.lostAt
				and track ~= nil
				and TrafficService.isJamRoad(track.road)
				and not AutoDriveService.isOn(driver)
				and speed.Magnitude > RC.PayMinSpeed
			if driving then
				local active = 0
				for _, passenger in ride.order do
					if rideOf[passenger] == driver and now - (lastActive[passenger] or 0) <= RC.IdleSeconds then
						active += 1
						pay(passenger, RC.PayPerTick, now)
					end
				end
				if active > 0 then
					pay(driver, RC.DriverBonusPerRider * active, now)
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- HUD state (StateService adds it to the State packet as `ride`)
--------------------------------------------------------------------------------------------------

local function buildInviteList(driver: Player): { { userId: number, name: string } }
	local list = {}
	if not VehicleService.getVehicle(driver) or rideOf[driver] then
		return list
	end
	for _, other in Players:GetPlayers() do
		if #list >= RC.MaxInviteList then
			break
		end
		if other ~= driver and not rideOf[other] and not starting[other] and not (rides[other] and #rides[other].order > 0) then
			if mayRideTogether(driver, other) then
				table.insert(list, { userId = other.UserId, name = other.DisplayName })
			end
		end
	end
	return list
end

-- Rebuilt every few seconds, not on every State packet (friend checks are web calls).
local function inviteList(driver: Player)
	local now = os.clock()
	local cached = inviteLists[driver]
	if not cached or now - cached.at >= INVITE_LIST_SECONDS then
		cached = { at = now, list = buildInviteList(driver) }
		inviteLists[driver] = cached
	end
	return cached.list
end

local function carList(ride, exclude: Player?)
	local list = {}
	for _, passenger in ride.order do
		if passenger ~= exclude then
			table.insert(list, { userId = passenger.UserId, name = passenger.DisplayName })
		end
	end
	return list
end

function RideService.getState(player: Player)
	if not RC.Enabled then
		return nil
	end
	local now = os.clock()
	local pending = invites[player]
	local inviteInfo = if pending and now <= pending.untilTime
		then { userId = pending.from.UserId, name = pending.from.DisplayName, expiresIn = math.ceil(pending.untilTime - now) }
		else nil
	local emoteIn = math.max(0, math.ceil((emoteReadyAt[player] or 0) - now))
	local driver = rideOf[player]
	if driver then
		local ride = rides[driver]
		local rage = RageService.getState(driver)
		return {
			role = "passenger",
			driver = { userId = driver.UserId, name = driver.DisplayName },
			others = if ride then carList(ride, player) else {},
			seats = if ride then seatsFor(ride.car) else 0,
			driverRage = math.floor(rage.value / Config.Rage.Max * 100 + 0.5), -- percent
			emoteIn = emoteIn,
			invite = inviteInfo,
		}
	end
	local model = VehicleService.getVehicle(player)
	local ride = rides[player]
	return {
		role = if ride and #ride.order > 0 then "driver" else nil,
		passengers = if ride then carList(ride) else {},
		seats = if model then seatsFor(model) else 0,
		canInvite = if model and TrafficService.getTrack(player) then inviteList(player) else {},
		emoteIn = emoteIn,
		invite = inviteInfo,
	}
end

-- True while this passenger rides and the server saw them play lately (honk, yell, react, ride
-- intent) within Config.Ride.IdleSeconds. JamPayService uses it so riding counts as playtime.
function RideService.isPassengerActive(player: Player): boolean
	return rideOf[player] ~= nil and os.clock() - (lastActive[player] or 0) <= RC.IdleSeconds
end

-- The driver this player rides with, or nil (VehicleService.getRideDriver asks here).
function RideService.getDriver(player: Player): Player?
	return rideOf[player]
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function RideService.init()
	VehicleService.setRideResolver(function(player: Player): Player?
		return rideOf[player]
	end)
end

function RideService.start()
	if not RC.Enabled then
		return
	end
	Remotes.event("RideAction").OnServerEvent:Connect(onAction)

	RageService.PassengerActive.Event:Connect(function(passenger: Player)
		lastActive[passenger] = os.clock()
	end)

	-- The party lobby (if this place has it): DRIVE TOGETHER seats the members who chose to ride.
	local lobbyModule = script.Parent:FindFirstChild("LobbyService")
	if lobbyModule then
		local ok, module = pcall(require, lobbyModule)
		if ok and typeof(module) == "table" then
			Lobby = module
			if module.setRideHandler then
				module.setRideHandler(function(driver: Player, riders: { Player }): boolean
					return RideService.seatParty(driver, riders)
				end)
			end
		end
	end

	local function watch(player: Player)
		-- A new character while riding = the host gave them their own car back (garage swap, reset):
		-- the ride is over. (Our own endRide clears rideOf first, so this skips those.)
		player.CharacterAdded:Connect(function()
			if rideOf[player] then
				endRide(player, "respawn")
			end
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		if rides[player] then
			endAllRides(player, "left")
		end
		if rideOf[player] or starting[player] then
			endRide(player, "gone")
		end
		for invitee, pending in invites do
			if pending.from == player then
				invites[invitee] = nil
			end
		end
		invites[player], lastActive[player], rehopAt[player], emoteReadyAt[player], inviteAt[player] = nil, nil, nil, nil, nil
		earned[player], inviteLists[player] = nil, nil
		local id = tostring(player.UserId)
		for key in friends do
			local low, high = string.match(key, "^(%d+):(%d+)$")
			if low == id or high == id then
				friends[key] = nil
			end
		end
	end)

	while true do
		tick(os.clock())
		task.wait(0.5)
	end
end

return RideService
