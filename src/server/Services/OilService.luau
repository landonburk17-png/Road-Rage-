--[[
	OilService: the 🛢️ Oil Slick, the third power (Config.Powers.Oil; Landon 2026-12-10: "an oil slip
	power, this one will just go behind the player and it should make NPC and regular cars spin out").

	Owning it works like the Laser and the Bomb (a Rare CarCatalog row, `power = "Oil"`, held as
	copies: crates, the dealership's Rare cash price, trades, the market, trade-ups), plus the
	⚡ POWERS shop for OC.BoltsPrice 🔩 Bolts ("buy", a copy marked and held like the others:
	Config.Powers.BoltsBought). Everyone has it in Studio (EveryoneInStudio). Player attributes:
	`RoadRageOil` (may drop, display only) and `RoadRageOilOwned` (really holds a copy).

	Remote `Oil` (client -> server): ("drop"). No aiming: the server puts the puddle DropBehind studs
	behind YOUR car on the server, on the ground there (PowerGuard.groundUnder), after checking
	ownership, a car of your own (not in the lobby, no passengers aboard), the cooldown and MaxLive.
	Everyone gets ("dropped", { id, at, radius, untilTime, owner }) and draws it; it stays Lifetime
	seconds. Ten times a second the server looks for cars on each puddle (within Radius, Height):
	  * an NPC car spins round once and stops (TrafficService.spinOut, which never takes another
	    player's front or rear wall car; your own are fair game: they're the cars right behind you)
	  * a player's car spins (VehicleService "spin" for the host's server-run cars, EffectsController
	    "Spinout" for the shake, the toast and a client-owned car), unless PowerGuard.blockReason says
	    no (lobby, passengers, Force Field, new player, just spawned, the per-target caps) or oil spun
	    them within PlayerTargetGrace. A slide gives them rage but is NOT a recorded sabotage hit
	    (that would shield them from Laser and Bomb hits), and earns no free revenge shot: it is a
	    nuisance, not a kill. A puddle spins players only while its owner could be hit back (here,
	    not in the lobby, no passengers, no Force Field of their own); NPCs slide regardless.
	Each car slides at most once per puddle, and never the owner's own car. Everyone gets ("slip",
	{ id, at }) for a splash.

	Pillars: 1 (traffic is the villain: the tailgater behind you finally gets his), 2 (frenemies: the
	rival chasing you hits your slick), 4 (the clip: look back with 👀 and watch three cars pirouette).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))

local OC = Config.Powers.Oil
local POWER_ID = "OilSlick"
local IS_STUDIO = RunService:IsStudio()
local CHECK_EVERY = 0.1

local OilService = {}

local remote: RemoteEvent
local dropLimit = RateLimiter.new(math.max(1, OC.DropsPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local readyAt = {} -- [Player] = os.clock() when they may drop again
local spunAt = {} -- [Player] = os.clock() when oil last spun their car (PlayerTargetGrace)
local puddles = {} -- [id] = { id, owner, at, untilTime (os.clock), hit = { [Model] = true } }
local nextId = 0

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function owns(player: Player): boolean
	if IS_STUDIO and OC.EveryoneInStudio then
		return true
	end
	return GarageService.owns(player, POWER_ID)
end

local function refreshOwned(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") and player.Parent then
		player:SetAttribute("RoadRageOil", OC.Enabled == true and owns(player))
		player:SetAttribute("RoadRageOilOwned", GarageService.owns(player, POWER_ID))
	end
end

local function centreOf(model: Model): Vector3
	local root = model.PrimaryPart
	return if root then root.Position else model:GetPivot().Position
end

local function onPuddle(puddle, position: Vector3): boolean
	local offset = position - puddle.at
	return math.abs(offset.Y) <= OC.Height and Vector3.new(offset.X, 0, offset.Z).Magnitude <= OC.Radius
end

local function liveCount(player: Player): number
	local count = 0
	for _, puddle in puddles do
		if puddle.owner == player then
			count += 1
		end
	end
	return count
end

local function onDrop(player: Player)
	if not dropLimit:allow(player) or not OC.Enabled or not owns(player) then
		return
	end
	local now = os.clock()
	if (readyAt[player] or 0) > now or LobbyService.isInLobby(player) then
		return -- the client shows the cooldown
	end
	local _, myRoot = VehicleService.getVehicle(player)
	if not myRoot then
		toast(player, "🛢️ You need to be driving to drop oil")
		return
	end
	if PowerGuard.hasPassengers(player) then
		toast(player, "🛢️ Not while you have passengers aboard")
		return
	end
	if liveCount(player) >= OC.MaxLive then
		return
	end
	local back = myRoot.CFrame.LookVector
	back = Vector3.new(back.X, 0, back.Z)
	back = if back.Magnitude > 0.01 then back.Unit else Vector3.new(0, 0, -1)
	local spot = PowerGuard.groundUnder(myRoot.Position - back * OC.DropBehind)
	if not spot or math.abs(spot.Y - myRoot.Position.Y) > 12 then
		toast(player, "🛢️ No road to spill it on here")
		return
	end
	readyAt[player] = now + OC.Cooldown
	PowerGuard.usingPower(player) -- 🛡️ their own Force Field goes
	nextId += 1
	local puddle = { id = nextId, owner = player, at = spot, untilTime = now + OC.Lifetime, hit = {} }
	puddles[puddle.id] = puddle
	remote:FireAllClients("dropped", {
		id = puddle.id,
		at = spot,
		radius = OC.Radius,
		untilTime = workspace:GetServerTimeNow() + OC.Lifetime,
		owner = player.UserId,
	})
end

-- A player's car slid into a puddle. Returns true if it did (false: protected or spun just now).
local function slidePlayer(puddle, victim: Player): boolean
	local owner = puddle.owner
	if os.clock() - (spunAt[victim] or -math.huge) < OC.PlayerTargetGrace then
		return false
	end
	-- Grace 0: the Laser / Bomb "just blasted" grace is theirs; oil keeps its own (spunAt).
	if PowerGuard.blockReason(victim, 0) then
		return false
	end
	spunAt[victim] = os.clock()
	local serverPhysics = VehicleService.applyServerPhysics(victim, "spin", { spinDuration = OC.SpinDuration })
	local name = if owner.Parent then owner.DisplayName else "someone"
	Remotes.event("Effect"):FireClient(victim, "Spinout", { from = name, serverPhysics = serverPhysics })
	-- Not SabotageService.recordHit: that would make the victim "still recovering" from Laser and
	-- Bomb hits too, so driving through puddles (even a friend's) would buy immunity and dodge the
	-- free shot back. Oil keeps its own per-victim grace (spunAt), as water balloons do.
	RageService.add(victim, OC.RageForVictim or 0, "oiled")
	if owner.Parent then
		toast(owner, "🛢️ " .. victim.DisplayName .. " slid on your oil!")
	end
	local car = VehicleService.getVehicle(victim)
	remote:FireAllClients("slip", { id = puddle.id, at = if car then centreOf(car) else puddle.at })
	return true
end

-- Puddles are filed in a grid of CELL-stud squares (every square a puddle's circle touches), so each
-- car looks only at the puddles of its own square: cheap with hundreds of NPCs and dozens of puddles.
local CELL = 32

local function cellKey(x: number, z: number): number
	return math.floor(x / CELL) * 65536 + math.floor(z / CELL)
end

local function fileByCell(live): { [number]: { any } }
	local cells = {}
	for _, puddle in live do
		local at, r = puddle.at, OC.Radius
		for cx = math.floor((at.X - r) / CELL), math.floor((at.X + r) / CELL) do
			for cz = math.floor((at.Z - r) / CELL), math.floor((at.Z + r) / CELL) do
				local key = cx * 65536 + cz
				local list = cells[key]
				if not list then
					list = {}
					cells[key] = list
				end
				table.insert(list, puddle)
			end
		end
	end
	return cells
end

-- May this puddle still spin player cars? Not once its owner is gone, in the lobby, carrying
-- passengers or inside their own Force Field: nobody hurts others from somewhere they can't be hit
-- (the Bomb's `present` rule). NPCs still slide.
local function armed(owner: Player): boolean
	return owner.Parent ~= nil
		and not PowerGuard.shielded(owner)
		and not LobbyService.isInLobby(owner)
		and not PowerGuard.hasPassengers(owner)
end

local function check()
	local now = os.clock()
	local live = {}
	for id, puddle in puddles do
		if now >= puddle.untilTime then
			puddles[id] = nil
		else
			puddle.armed = armed(puddle.owner)
			puddle.ownCar = if puddle.owner.Parent then VehicleService.getVehicle(puddle.owner) else nil
			table.insert(live, puddle)
		end
	end
	if #live == 0 then
		return
	end
	local cells = fileByCell(live)
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local npcs = root and root:FindFirstChild("TrafficCars")
	if npcs then
		for _, car in npcs:GetChildren() do
			if car:IsA("Model") then
				local position = centreOf(car)
				local list = cells[cellKey(position.X, position.Z)]
				if list then
					for _, puddle in list do
						if not puddle.hit[car] and onPuddle(puddle, position) then
							local owner = puddle.owner
							local spun, why = TrafficService.spinOut(car, OC.NpcSpinTime, if owner.Parent then owner else nil)
							if spun then
								puddle.hit[car] = true
								remote:FireAllClients("slip", { id = puddle.id, at = position })
								break -- one spin at a time
							elseif why ~= "spinning" then
								puddle.hit[car] = true -- another player's wall car (or gone): leave it be
							end
						end
					end
				end
			end
		end
	end
	local rageCars = workspace:FindFirstChild("RageCars")
	if rageCars then
		for _, car in rageCars:GetChildren() do
			if car:IsA("Model") then
				local position = centreOf(car)
				local list = cells[cellKey(position.X, position.Z)]
				if list then
					for _, puddle in list do
						local owner = puddle.owner
						if puddle.armed and car ~= puddle.ownCar and not puddle.hit[car] and onPuddle(puddle, position) then
							local driverId = car:GetAttribute("DriverId")
							local victim = if typeof(driverId) == "number" then Players:GetPlayerByUserId(driverId) else nil
							if not victim or victim == owner or VehicleService.getVehicle(victim) ~= car then
								puddle.hit[car] = true -- not a car someone is driving
							else
								-- Marked only once it really slid: a car that was protected a moment ago
								-- (just spawned, oil grace) can still slide on this puddle later.
								local ok, slid = pcall(slidePlayer, puddle, victim)
								if not ok then
									puddle.hit[car] = true
									warn("[RoadRage] Oil slide failed: " .. tostring(slid))
								elseif slid then
									puddle.hit[car] = true
									break
								end
							end
						end
					end
				end
			end
		end
	end
end

-- 🔩 The POWERS shop's purchase, as for the Laser and the Bomb.
local function onBuy(player: Player)
	if not buyLimit:allow(player) then
		return
	end
	local price = OC.BoltsPrice
	if not OC.Enabled or typeof(price) ~= "number" or price ~= price or price <= 0 then
		return
	end
	price = math.floor(price)
	if GarageService.owns(player, POWER_ID) then
		refreshOwned(player)
		toast(player, "🛢️ You already own the Oil Slick")
		return
	end
	if GarageService.priceFor(player, POWER_ID) == nil then
		toast(player, "🛢️ Can't buy it right now. Is your garage full?")
		return
	end
	if not DataService.spendBolts(player, price) then
		toast(player, "🔩 Not enough Bolts yet")
		return
	end
	GarageService.purchased(player, POWER_ID, "bolts") -- on hold for a while (Config.Powers.BoltsBought)
	if GarageService.owns(player, POWER_ID) then
		DataService.saveAsync(player)
		toast(player, "🛢️ The Oil Slick is yours! Press " .. OC.Key.Name .. " or OIL on the road")
	else
		DataService.addBolts(player, price) -- a refund, so not earnBolts (no VIP x2)
		toast(player, "🛢️ That didn't go through. Your Bolts are back.")
	end
	refreshOwned(player)
end

function OilService.init()
	remote = Remotes.event("Oil")
end

function OilService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any)
		if action == "drop" then
			onDrop(player)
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
		readyAt[player], spunAt[player] = nil, nil
		-- Their puddles stay until they run out (Lifetime), as every device still draws them.
	end)
	task.spawn(function()
		while true do
			task.wait(CHECK_EVERY)
			if next(puddles) ~= nil then
				local ok, err = pcall(check)
				if not ok then
					warn("[RoadRage] Oil check failed: " .. tostring(err))
				end
			end
		end
	end)
end

return OilService
