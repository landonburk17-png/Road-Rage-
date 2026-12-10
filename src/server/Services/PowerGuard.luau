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

local PowerGuard = {}

local blastedAt = {} -- [Player] = os.clock() when a power last blew their car up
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
		victim:SetAttribute("RoadRageLaserRevenge", attacker.UserId)
		victim:SetAttribute("RoadRageLaserRevengeUntil", workspace:GetServerTimeNow() + window)
	end
	local icon, verb = opts.icon or "🔫", opts.verb or "blasted"
	Remotes.event("Effect"):FireClient(victim, "Toast", { text = string.format("%s %s %s your car!", icon, attacker.DisplayName, verb) })
	Remotes.event("Announce"):FireAllClients({ kind = "sabotage", text = string.format("%s %s %s %s", icon, attacker.DisplayName, verb, victim.DisplayName) })
end

Players.PlayerRemoving:Connect(function(player)
	blastedAt[player], revenge[player] = nil, nil
end)

return PowerGuard
