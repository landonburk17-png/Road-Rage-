--[[
	LaserService: the 🔫 Laser Blaster, the first power (Config.Powers.Laser; Landon 2026-12-10).

	A power is owned for good and used over and over on a cooldown, and it hits NPC cars and player
	cars alike. The Laser Blaster blows up the car you point at:
	  * an NPC car is thrown up in a cartoon blast and cleared (TrafficService.blowUp); the traffic
	    refills behind it like after a Rage Mode fling
	  * a player's car explodes through the host game's own destroyCar (HostBridge), the same path as
	    a crash or a RESET, so they respawn the usual way

	Owning it: the Laser Blaster is a CarCatalog row (`power = "Laser"`, Legendary), so it is a copy in
	the garage like a car: it drops from crates, is sold at the dealership for 💵 cash, and is traded,
	sold on the market and traded up like any car (Landon 2026-12-10). The ⚡ POWERS shop sells it
	for 🔩 Bolts (LC.BoltsPrice, 500,000; Landon 2026-12-10), the one collection item with a Bolts
	price: ("buy") below takes the Bolts, then hands over a dealership copy (Garage.purchased). You can use it while
	GarageService.owns says you have one. Everyone has it in Studio (EveryoneInStudio).
	The Player attribute `RoadRageLaser` tells the client whether to show the blaster (display only).

	Remote `Laser` (client -> server): ("buy") buys one for LC.BoltsPrice Bolts; ("fire", model). The server
	re-checks everything: ownership, a car of your own, the cooldown, the range from YOUR car on the
	server, a clear line (buildings and hills block a shot; other cars don't), never another player's
	wall right in front of or behind them (TrafficService.blowUp), and for player targets the
	sabotage guardrails (SabotageService.protectionFor: lobby, new player, just spawned, the per-target
	grace and per-minute cap; a hit is recorded with recordHit), never a car with passengers (and you
	can't shoot while carrying any: no untouchable shooters), and a target just blasted is safe for
	PlayerTargetGrace seconds from everyone. 😈 Revenge: a blasted player may fire one free shot at
	whoever blasted them within RevengeWindow, owner or not (attributes RoadRageLaserRevenge = their
	UserId, RoadRageLaserRevengeUntil = server time). (Server -> client): ("shot", { from, to,
	shooter }) to everyone for the beam.

	Pillars: 1 (traffic is the villain: zap the Sunday Driver), 2 (frenemies: a rival's car goes up,
	they get rage back), 4 (the clip: a red outline, a beam, a car cartwheeling out of the jam).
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
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local DataService = require(script.Parent:WaitForChild("DataService"))

local LC = Config.Powers.Laser
local POWER_ID = "LaserBlaster"
local IS_STUDIO = RunService:IsStudio()

local LaserService = {}

local remote: RemoteEvent
local fireLimit = RateLimiter.new(math.max(1, LC.ShotsPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local readyAt = {} -- [Player] = os.clock() when they may shoot again
local blastedAt = {} -- [Player] = os.clock() when their car was last blasted (PlayerTargetGrace)
local revenge = {} -- [victim] = { attacker = UserId, untilTime = os.clock() }

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function owns(player: Player): boolean
	if IS_STUDIO and LC.EveryoneInStudio then
		return true
	end
	return GarageService.owns(player, POWER_ID)
end

local function refreshOwned(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") and player.Parent then
		player:SetAttribute("RoadRageLaser", LC.Enabled == true and owns(player))
		-- Really holds a copy (not Studio's everyone-has-it): the POWERS shop's OWNED.
		player:SetAttribute("RoadRageLaserOwned", GarageService.owns(player, POWER_ID))
	end
end

-- 🔩 The POWERS shop's purchase: LC.BoltsPrice Bolts for one copy, the same copy the dealership
-- gives (fixed wear, never a Signature, so nothing about it is random). Garage.priceFor is the gate,
-- so everything the dealership refuses is refused here too: already owned, a garage that didn't
-- load, a full garage. Nothing here yields between the check, the spend and the grant.
local function onBuy(player: Player)
	if not buyLimit:allow(player) then
		return
	end
	local price = LC.BoltsPrice
	if not LC.Enabled or typeof(price) ~= "number" or price ~= price or price <= 0 then
		return
	end
	price = math.floor(price)
	if GarageService.owns(player, POWER_ID) then
		refreshOwned(player)
		toast(player, "🔫 You already own the Laser Blaster")
		return
	end
	if GarageService.priceFor(player, POWER_ID) == nil then
		toast(player, "🔫 Can't buy it right now. Is your garage full?")
		return
	end
	if not DataService.spendBolts(player, price) then
		toast(player, "🔩 Not enough Bolts yet")
		return
	end
	GarageService.purchased(player, POWER_ID)
	if GarageService.owns(player, POWER_ID) then
		DataService.saveAsync(player) -- the Bolts are gone; GarageService already saves the copy
		toast(player, "🔫 The Laser Blaster is yours! Press " .. LC.Key.Name .. " or LASER on the road")
	else
		DataService.addBolts(player, price) -- a refund, so not earnBolts (no VIP x2)
		toast(player, "🔫 That didn't go through. Your Bolts are back.")
	end
	refreshOwned(player)
end

-- The NPC car model a part belongs to (a direct child of TrafficCars), or nil.
local function npcModel(target: Instance): Model?
	local folder = target.Parent
	if target:IsA("Model") and folder and folder.Name == "TrafficCars" and folder:IsA("Folder") then
		return target
	end
	return nil
end

-- The player who drives this host car (workspace.RageCars, attribute DriverId), or nil.
local function carDriver(target: Instance): Player?
	local rageCars = workspace:FindFirstChild("RageCars")
	if not rageCars or target.Parent ~= rageCars or not target:IsA("Model") then
		return nil
	end
	local id = target:GetAttribute("DriverId")
	return if typeof(id) == "number" then Players:GetPlayerByUserId(id) else nil
end

local function centreOf(model: Model): Vector3
	local root = model.PrimaryPart
	return if root then root.Position else model:GetPivot().Position
end

-- Buildings, bridges and hills block a shot; cars, characters and see-through parts (invisible walls)
-- don't. Returns true when nothing solid is between the two points.
local function clearLine(from: Vector3, to: Vector3, ignore: { Instance }): boolean
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local list = table.clone(ignore)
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
	params.FilterDescendantsInstances = list
	params.IgnoreWater = true
	local origin = from
	for _ = 1, 6 do
		local direction = to - origin
		if direction.Magnitude < 1 then
			return true
		end
		local hit = workspace:Raycast(origin, direction, params)
		if not hit then
			return true
		end
		local part = hit.Instance
		if part.Transparency < 0.95 and part.CanCollide then
			return false
		end
		params:AddToFilter(part) -- an invisible wall or a decoration: look past it
		origin = hit.Position
	end
	return false -- too many things in the way: no shot (fail closed)
end

-- Someone rides in this player's car (RideService): their car isn't a target.
local function hasPassengers(driver: Player): boolean
	for _, other in Players:GetPlayers() do
		if other ~= driver and VehicleService.getRideDriver(other) == driver then
			return true
		end
	end
	return false
end

local function onFire(player: Player, target: any)
	if typeof(target) ~= "Instance" or not fireLimit:allow(player) then
		return
	end
	if not LC.Enabled then
		return
	end
	local now = os.clock()
	local isOwner = owns(player)
	local payback = revenge[player]
	if payback and payback.untilTime <= now then
		payback = nil
		revenge[player] = nil
		player:SetAttribute("RoadRageLaserRevenge", nil)
	end
	if not isOwner and not payback then
		return
	end
	if isOwner and (readyAt[player] or 0) > now and not payback then
		return -- the client shows the cooldown; a shot inside it is just ignored
	end
	if LobbyService.isInLobby(player) then
		return
	end
	local myCar, myRoot = VehicleService.getVehicle(player)
	if not myCar or not myRoot then
		toast(player, "🔫 You need to be driving to use the Laser Blaster")
		return
	end
	if target == myCar or target:IsDescendantOf(myCar) then
		return
	end
	if hasPassengers(player) then
		toast(player, "🔫 Not while you have passengers aboard")
		return
	end

	local npc = npcModel(target)
	local victim = if npc then nil else carDriver(target)
	if not npc and not victim then
		return
	end
	-- A revenge shot (not an owner, or an owner on cooldown) only goes at whoever blasted you.
	local usingRevenge = payback ~= nil and (not isOwner or (readyAt[player] or 0) > now)
	if usingRevenge and (not victim or victim.UserId ~= payback.attacker) then
		if not isOwner then
			toast(player, "😈 Your free shot is only for whoever blasted you")
		end
		return
	end
	local model = target :: Model
	local aim = centreOf(model)
	if (aim - myRoot.Position).Magnitude > LC.Range then
		toast(player, "🔫 Too far away")
		return
	end
	local from = myRoot.Position + Vector3.new(0, 3, 0)
	if not clearLine(from, aim, { myCar, model }) then
		toast(player, "🔫 No clear shot")
		return
	end

	if victim then
		if victim == player then
			return
		end
		local vCar = VehicleService.getVehicle(victim)
		if vCar ~= model then
			return
		end
		local reason = nil
		if LobbyService.isInLobby(victim) then
			reason = victim.DisplayName .. " is in the lobby"
		elseif hasPassengers(victim) then
			reason = victim.DisplayName .. " has passengers aboard"
		elseif not usingRevenge and now - (blastedAt[victim] or -math.huge) < LC.PlayerTargetGrace then
			reason = victim.DisplayName .. " was just blasted - give them a moment"
		else
			reason = SabotageService.protectionFor(victim)
		end
		if reason then
			toast(player, "🛡️ " .. reason)
			return
		end
		local destroyCar = HostBridge.getHook("destroyCar")
		if not destroyCar then
			return
		end
		if usingRevenge then
			revenge[player] = nil
			player:SetAttribute("RoadRageLaserRevenge", nil)
		else
			readyAt[player] = now + LC.Cooldown
		end
		remote:FireAllClients("shot", { from = from, to = aim, shooter = player.UserId })
		local ok, result = pcall(destroyCar, victim)
		if not ok then
			warn("[RoadRage] Laser destroyCar failed: " .. tostring(result))
			return
		end
		if result ~= false then
			blastedAt[victim] = now
			SabotageService.recordHit(victim)
			RageService.add(victim, LC.RageForVictim or 0, "lasered")
			-- 😈 One free shot back (not for a revenge shot itself: that would never end).
			if not usingRevenge then
				local window = LC.RevengeWindow or 60
				revenge[victim] = { attacker = player.UserId, untilTime = now + window }
				victim:SetAttribute("RoadRageLaserRevenge", player.UserId)
				victim:SetAttribute("RoadRageLaserRevengeUntil", workspace:GetServerTimeNow() + window)
			end
			toast(victim, "🔫 " .. player.DisplayName .. " blasted your car!")
			Remotes.event("Announce"):FireAllClients({ kind = "sabotage", text = string.format("🔫 %s blasted %s", player.DisplayName, victim.DisplayName) })
		end
		return
	end

	-- An NPC car (owners only). The shot only counts when it really blew up.
	if not isOwner then
		return
	end
	local blown, why = TrafficService.blowUp(model, myRoot.Position, LC.NpcRespawnDelay or 0.95, player)
	if blown then
		readyAt[player] = now + LC.Cooldown
		remote:FireAllClients("shot", { from = from, to = aim, shooter = player.UserId })
	elseif why == "wall" then
		toast(player, "🔫 That car is boxing another driver in")
	end
end

function LaserService.init()
	remote = Remotes.event("Laser")
end

function LaserService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any, arg: any)
		if action == "fire" then
			onFire(player, arg)
		elseif action == "buy" then
			onBuy(player)
		end
	end)
	local function joined(player: Player)
		refreshOwned(player)
	end
	Players.PlayerAdded:Connect(joined)
	for _, player in Players:GetPlayers() do
		joined(player)
	end
	-- The garage changes (a crate, a buy, a trade, a sale): is the blaster still yours?
	GarageService.Changed:Connect(refreshOwned)
	Players.PlayerRemoving:Connect(function(player)
		readyAt[player], blastedAt[player], revenge[player] = nil, nil, nil
	end)
end

return LaserService
