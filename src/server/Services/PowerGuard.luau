--[[
	PowerGuard: the anti-grief rules every ⚡ power (Config.Powers) shares when it hits a PLAYER's
	car. A helper, not a service: LaserService and BombService require it.

	  * blockReason(victim, grace, ignoreGrace): why this player's car can't be hit right now, or nil.
	    In the lobby, carrying passengers, blasted by any power within `grace` seconds, or anything
	    SabotageService.protectionFor says (new player, just spawned, the per-target grace and
	    per-minute cap, shelter).
	  * hasPassengers(driver): someone rides in their car (RideService). Such a car is never a target,
	    and its driver can't use a power either (no untouchable shooters).
	  * hit(attacker, victim, opts): after the host blew the car up: the grace starts, the hit is
	    recorded (SabotageService.recordHit), the victim gets rage, a toast and the kill feed line,
	    and 😈 one free Laser shot back at the attacker (the sabotage revenge rule, for powers).
	  * clearLine(from, to, ignore): nothing solid in between (buildings, bridges, hills; cars,
	    characters and see-through parts don't count). The Laser's shot and the Bomb's lob use it.
	  * groundUnder(spot): the ground under a point (through cars and invisible walls), where a thrown
	    bomb or a dropped oil slick lands, or nil.
	  * shielded(player) / usingPower(player) / lastAttack(player): the 🛡️ Force Field (ShieldService).
	    A shielded car can't be hit (SabotageService.protectionFor reads the same attribute, so
	    blockReason already refuses it). Every power calls usingPower the moment it is used: that
	    drops the user's own Force Field (it takes the power slot) and starts ShieldService's lockout.
	  * revengeOf / useRevenge: that free shot (Player attributes RoadRageLaserRevenge = the attacker's
	    UserId and RoadRageLaserRevengeUntil = server time, which LaserController shows).

	The grace is shared on purpose: a car just lasered can't be bombed a second later, and the other
	way round.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PowerLoadout = require(script.Parent:WaitForChild("PowerLoadout"))

local PowerGuard = {}

local blastedAt = {} -- [Player] = os.clock() when a power last blew their car up
-- Keyed by UserId and kept through a rejoin (pruned once expired), so leaving and coming back
-- never clears the Force Field lockout while a victim still holds their shot back.
local attackedAt = {} -- [UserId] = os.clock() when they last used a power (ShieldService's lockout)
local owedUntil = {} -- [UserId] = os.clock() until which someone they hit may still shoot back
local revenge = {} -- [victim] = { attacker = UserId, untilTime = os.clock() }

function PowerGuard.hasPassengers(driver: Player): boolean
	for _, other in Players:GetPlayers() do
		if other ~= driver and VehicleService.getRideDriver(other) == driver then
			return true
		end
	end
	return false
end

function PowerGuard.blockReason(victim: Player, grace: number, ignoreGrace: boolean?): string?
	if LobbyService.isInLobby(victim) then
		return victim.DisplayName .. " is in the lobby"
	elseif PowerGuard.hasPassengers(victim) then
		return victim.DisplayName .. " has passengers aboard"
	elseif not ignoreGrace and os.clock() - (blastedAt[victim] or -math.huge) < grace then
		return victim.DisplayName .. " was just blasted - give them a moment"
	end
	return SabotageService.protectionFor(victim)
end

-- Buildings, bridges and hills block a shot; cars, characters and see-through parts (invisible walls)
-- don't. Returns true when nothing solid is between the two points.
function PowerGuard.clearLine(from: Vector3, to: Vector3, ignore: { Instance }): boolean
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
function PowerGuard.groundUnder(spot: Vector3): Vector3?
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

function PowerGuard.shielded(player: Player): boolean
	local untilTime = player:GetAttribute("RoadRageShieldUntil")
	return typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow()
end

-- A power is being used by `player` right now: their own Force Field goes (it held the slot).
function PowerGuard.usingPower(player: Player)
	attackedAt[player.UserId] = os.clock()
	PowerLoadout.used(player) -- the swap wait starts again
	if player:GetAttribute("RoadRageShieldUntil") ~= nil then
		local was = PowerGuard.shielded(player)
		player:SetAttribute("RoadRageShieldUntil", nil)
		if was then
			Remotes.event("Effect"):FireClient(player, "Toast", { text = "🛡️ Force Field off: you used a power" })
		end
	end
end

function PowerGuard.lastAttack(player: Player): number
	return attackedAt[player.UserId] or -math.huge
end

-- Seconds before `player` may turn a Force Field on (0 = now), and why not yet: "attack" for
-- Config.Powers.Shield.AttackLockout after using any power, "revenge" while someone they hit still
-- holds a free shot back at them (nobody blasts a player and hides from the payback).
function PowerGuard.shieldWait(player: Player): (number, string?)
	local now = os.clock()
	local lockout = (Config.Powers.Shield and Config.Powers.Shield.AttackLockout or 0) - (now - (attackedAt[player.UserId] or -math.huge))
	local owed = (owedUntil[player.UserId] or 0) - now
	if owed > 0 and owed >= lockout then
		return owed, "revenge"
	elseif lockout > 0 then
		return lockout, "attack"
	end
	return 0, nil
end

-- The free shot back, while it lasts (an expired one is cleared here).
function PowerGuard.revengeOf(player: Player)
	local entry = revenge[player]
	if entry and entry.untilTime <= os.clock() then
		revenge[player] = nil
		player:SetAttribute("RoadRageLaserRevenge", nil)
		return nil
	end
	return entry
end

function PowerGuard.useRevenge(player: Player)
	revenge[player] = nil
	player:SetAttribute("RoadRageLaserRevenge", nil)
end

-- opts: { rage = number, icon = "🔫", verb = "blasted", revenge = true }
function PowerGuard.hit(attacker: Player, victim: Player, opts)
	local now = os.clock()
	blastedAt[victim] = now
	SabotageService.recordHit(victim)
	RageService.add(victim, opts.rage or 0, "lasered")
	if opts.revenge ~= false and Config.Powers.Laser.Enabled then
		local window = Config.Powers.Laser.RevengeWindow or 60
		revenge[victim] = { attacker = attacker.UserId, untilTime = now + window }
		owedUntil[attacker.UserId] = math.max(owedUntil[attacker.UserId] or 0, now + window)
		victim:SetAttribute("RoadRageLaserRevenge", attacker.UserId)
		victim:SetAttribute("RoadRageLaserRevengeUntil", workspace:GetServerTimeNow() + window)
	end
	local icon, verb = opts.icon or "🔫", opts.verb or "blasted"
	Remotes.event("Effect"):FireClient(victim, "Toast", { text = string.format("%s %s %s your car!", icon, attacker.DisplayName, verb) })
	Remotes.event("Announce"):FireAllClients({ kind = "sabotage", text = string.format("%s %s %s %s", icon, attacker.DisplayName, verb, victim.DisplayName) })
end

Players.PlayerRemoving:Connect(function(player)
	blastedAt[player], revenge[player] = nil, nil
	-- attackedAt / owedUntil stay for a rejoin; drop only what has run out.
	local now = os.clock()
	local lockout = Config.Powers.Shield and Config.Powers.Shield.AttackLockout or 0
	for userId, at in attackedAt do
		if now - at > lockout then
			attackedAt[userId] = nil
		end
	end
	for userId, untilTime in owedUntil do
		if untilTime <= now then
			owedUntil[userId] = nil
		end
	end
end)

return PowerGuard
