--[[
	BombService: the 💣 Bomb, the second power (Config.Powers.Bomb; Landon 2026-12-10: "an epic bomb
	you throw wherever you click, it will do the traditional bomb thing of ticking and maybe flashing
	red for a few seconds then it will blow up any player or NPC car near").

	Owning it works like the Laser Blaster (an Epic CarCatalog row, `power = "Bomb"`, held as copies:
	crates, the dealership's Epic cash price, trades, the market, trade-ups), plus the ⚡ POWERS shop
	for BC.BoltsPrice 🔩 Bolts ("buy"). Everyone has it in Studio (EveryoneInStudio). Player
	attributes: `RoadRageBomb` (may throw, display only) and `RoadRageBombOwned` (really holds a copy:
	the shop's OWNED).

	Remote `Bomb` (client -> server): ("throw", spot: Vector3). The server checks ownership, a car of
	your own (no passengers aboard, not in the lobby), the cooldown and that the spot is within Range
	of YOUR car on the server, then drops the spot onto the ground under it (a ray down; nothing to
	land on = no throw). Everyone gets ("thrown", { id, from, to, landAt, boomAt, radius, thrower })
	and each device draws the arc, the ticking, flashing bomb and its blast ring on the road (nothing
	physical is replicated). At boomAt the server blows up every car within Radius and Height of the
	spot, except the thrower's own:
	  * NPC cars, nearest first, at most MaxNpcCars, through TrafficService.blowUp (which never takes
	    another player's front or rear wall car)
	  * player cars through the host's destroyCar, unless PowerGuard.blockReason says no (lobby,
	    passengers, just blasted by any power, new player, just spawned, per-target caps); a hit goes
	    through PowerGuard.hit (rage, toast, kill feed, a free 😈 Laser shot back at the thrower).
	    A thrower who left before the boom hits NPCs only.
	Then everyone gets ("boom", { id, at }) for the big cartoon blast.

	Pillars: 1 (traffic is the villain: clear a knot of Sunday Drivers), 2 (frenemies: the bomb lands
	by a rival, they see the ring and floor it, or don't), 4 (the clip: three seconds of beeping, then
	half the jam cartwheels).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local HostBridge = require(script.Parent.Parent:WaitForChild("HostBridge"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))

local BC = Config.Powers.Bomb
local POWER_ID = "Bomb"
local IS_STUDIO = RunService:IsStudio()

local BombService = {}

local remote: RemoteEvent
local throwLimit = RateLimiter.new(math.max(1, BC.ThrowsPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local readyAt = {} -- [Player] = os.clock() when they may throw again
local nextId = 0

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function owns(player: Player): boolean
	if IS_STUDIO and BC.EveryoneInStudio then
		return true
	end
	return GarageService.owns(player, POWER_ID)
end

local function refreshOwned(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") and player.Parent then
		player:SetAttribute("RoadRageBomb", BC.Enabled == true and owns(player))
		player:SetAttribute("RoadRageBombOwned", GarageService.owns(player, POWER_ID))
	end
end

local function centreOf(model: Model): Vector3
	local root = model.PrimaryPart
	return if root then root.Position else model:GetPivot().Position
end

-- Everything a ray looking for the ground should look through: cars, characters, see-through parts.
local function groundParams(): RaycastParams
	local list = {}
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		table.insert(list, rageCars)
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local npcs = root and root:FindFirstChild("TrafficCars")
	if npcs then
		table.insert(list, npcs)
	end
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(list, player.Character)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = list
	params.IgnoreWater = false -- a bomb thrown at the river lands on the water and blows there
	return params
end

-- The ground under the spot the client asked for: a ray down from a little above it. Looks past
-- invisible walls and decorations (a few tries), never through a solid floor.
local function groundUnder(spot: Vector3): Vector3?
	local params = groundParams()
	local origin = spot + Vector3.new(0, 12, 0)
	for _ = 1, 5 do
		local hit = workspace:Raycast(origin, Vector3.new(0, -60, 0), params)
		if not hit then
			return nil
		end
		local part = hit.Instance
		if part:IsA("Terrain") or (part.Transparency < 0.95 and part.CanCollide) then
			return hit.Position
		end
		params:AddToFilter(part)
		origin = hit.Position
	end
	return nil
end

local function near(spot: Vector3, position: Vector3): number?
	local offset = position - spot
	if math.abs(offset.Y) > BC.Height then
		return nil
	end
	local distance = Vector3.new(offset.X, 0, offset.Z).Magnitude
	return if distance <= BC.Radius then distance else nil
end

-- NPC cars inside the blast, nearest first, at most MaxNpcCars. An absent thrower has no wall of
-- their own, so every wall car is left alone then (TrafficService.blowUp's otherWall).
local function blastNpcs(thrower: Player, spot: Vector3, present: boolean)
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local npcs = root and root:FindFirstChild("TrafficCars")
	if not npcs then
		return
	end
	local inside = {}
	for _, car in npcs:GetChildren() do
		if car:IsA("Model") then
			local distance = near(spot, centreOf(car))
			if distance then
				table.insert(inside, { car = car, distance = distance })
			end
		end
	end
	table.sort(inside, function(a, b)
		return a.distance < b.distance
	end)
	local taken = 0
	for _, entry in inside do
		if taken >= BC.MaxNpcCars then
			break
		end
		if TrafficService.blowUp(entry.car, spot, Config.Powers.Laser.NpcRespawnDelay or 0.95, if present then thrower else nil) then
			taken += 1
		end
	end
end

-- Player cars inside the blast, never the thrower's own, each through the PowerGuard rules.
local function blastPlayers(thrower: Player, spot: Vector3)
	local rageCars = workspace:FindFirstChild("RageCars")
	local destroyCar = HostBridge.getHook("destroyCar")
	if not rageCars or not destroyCar then
		return
	end
	local ownCar = VehicleService.getVehicle(thrower)
	for _, car in rageCars:GetChildren() do
		local driverId = car:GetAttribute("DriverId")
		local victim = if typeof(driverId) == "number" then Players:GetPlayerByUserId(driverId) else nil
		if victim and victim ~= thrower and car ~= ownCar and car:IsA("Model") and near(spot, centreOf(car))
			and VehicleService.getVehicle(victim) == car then
			local reason = PowerGuard.blockReason(victim, BC.PlayerTargetGrace)
			if reason then
				toast(thrower, "🛡️ " .. reason)
			else
				local ok, result = pcall(destroyCar, victim)
				if not ok then
					warn("[RoadRage] Bomb destroyCar failed: " .. tostring(result))
				elseif result ~= false then
					PowerGuard.hit(thrower, victim, { rage = BC.RageForVictim, icon = "💣", verb = "bombed" })
				end
			end
		end
	end
end

local function explode(thrower: Player, spot: Vector3, id: number)
	-- A thrower who left, went back to the lobby or took passengers aboard since the throw is no
	-- longer someone players could hit back: their bomb takes NPC cars only.
	local present = thrower.Parent ~= nil and not LobbyService.isInLobby(thrower) and not PowerGuard.hasPassengers(thrower)
	-- Each half on its own: an error in one never skips the other or the "boom" everyone waits for.
	local okNpc, npcErr = pcall(blastNpcs, thrower, spot, present)
	if not okNpc then
		warn("[RoadRage] Bomb NPC blast failed: " .. tostring(npcErr))
	end
	if present then
		local okPlayers, playersErr = pcall(blastPlayers, thrower, spot)
		if not okPlayers then
			warn("[RoadRage] Bomb player blast failed: " .. tostring(playersErr))
		end
	end
	remote:FireAllClients("boom", { id = id, at = spot })
end

local function onThrow(player: Player, spot: any)
	if typeof(spot) ~= "Vector3" or not throwLimit:allow(player) then
		return
	end
	if spot.X ~= spot.X or spot.Y ~= spot.Y or spot.Z ~= spot.Z or spot.Magnitude > 1e6 then
		return
	end
	if not BC.Enabled or not owns(player) then
		return
	end
	local now = os.clock()
	if (readyAt[player] or 0) > now or LobbyService.isInLobby(player) then
		return -- the client shows the cooldown; a throw inside it is just ignored
	end
	local myCar, myRoot = VehicleService.getVehicle(player)
	if not myCar or not myRoot then
		toast(player, "💣 You need to be driving to throw a bomb")
		return
	end
	if PowerGuard.hasPassengers(player) then
		toast(player, "💣 Not while you have passengers aboard")
		return
	end
	local from = myRoot.Position + Vector3.new(0, 4, 0)
	local flat = Vector3.new(spot.X - myRoot.Position.X, 0, spot.Z - myRoot.Position.Z)
	if flat.Magnitude > BC.Range then
		toast(player, "💣 Too far away")
		return
	end
	local landing = groundUnder(spot)
	if not landing or (landing - myRoot.Position).Magnitude > BC.Range + BC.Height then
		toast(player, "💣 Can't throw it there")
		return
	end
	-- The lob needs a clear path, over the top: no bombs through a tower, into a tunnel from above
	-- or under a bridge deck from beside it (the client only aims at what the camera sees).
	local apex = from:Lerp(landing, 0.5) + Vector3.new(0, 18, 0)
	if not (PowerGuard.clearLine(from, apex, { myCar }) and PowerGuard.clearLine(apex, landing + Vector3.new(0, 1, 0), { myCar })) then
		toast(player, "💣 Can't throw it there")
		return
	end
	readyAt[player] = now + BC.Cooldown
	nextId += 1
	local id = nextId
	local serverNow = workspace:GetServerTimeNow()
	local flight = math.max(0.1, BC.FlightTime or 0.6)
	local fuse = math.max(0.5, BC.FuseTime or 3)
	remote:FireAllClients("thrown", {
		id = id,
		from = from,
		to = landing,
		landAt = serverNow + flight,
		boomAt = serverNow + flight + fuse,
		radius = BC.Radius,
		thrower = player.UserId,
	})
	task.delay(flight + fuse, explode, player, landing, id)
end

-- 🔩 The POWERS shop's purchase, the same way as the Laser's (LaserService onBuy): Garage.priceFor
-- is the gate, the Bolts are taken, Garage.purchased hands over a dealership copy, refund if not.
local function onBuy(player: Player)
	if not buyLimit:allow(player) then
		return
	end
	local price = BC.BoltsPrice
	if not BC.Enabled or typeof(price) ~= "number" or price ~= price or price <= 0 then
		return
	end
	price = math.floor(price)
	if GarageService.owns(player, POWER_ID) then
		refreshOwned(player)
		toast(player, "💣 You already own the Bomb")
		return
	end
	if GarageService.priceFor(player, POWER_ID) == nil then
		toast(player, "💣 Can't buy it right now. Is your garage full?")
		return
	end
	if not DataService.spendBolts(player, price) then
		toast(player, "🔩 Not enough Bolts yet")
		return
	end
	GarageService.purchased(player, POWER_ID, "bolts") -- on hold for a while (Config.Powers.BoltsBought)
	if GarageService.owns(player, POWER_ID) then
		DataService.saveAsync(player)
		toast(player, "💣 The Bomb is yours! Press " .. BC.Key.Name .. " or BOMB on the road")
	else
		DataService.addBolts(player, price) -- a refund, so not earnBolts (no VIP x2)
		toast(player, "💣 That didn't go through. Your Bolts are back.")
	end
	refreshOwned(player)
end

function BombService.init()
	remote = Remotes.event("Bomb")
end

function BombService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any, arg: any)
		if action == "throw" then
			onThrow(player, arg)
		elseif action == "buy" then
			onBuy(player)
		end
	end)
	Players.PlayerAdded:Connect(refreshOwned)
	for _, player in Players:GetPlayers() do
		refreshOwned(player)
	end
	GarageService.Changed:Connect(refreshOwned)
	Players.PlayerRemoving:Connect(function(player)
		readyAt[player] = nil
	end)
end

return BombService
