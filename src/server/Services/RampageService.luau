--[[
	RampageService: what 🤬 RAGE MODE does to the cars around you (Config.Rage.Rampage).

	Landon 2026-12-10: "the actual rage itself should last longer and like blow up cars and send
	others spinning out." A Rage Mode now takes about 25 minutes to earn (RageService), so it has
	to be worth it. For as long as it lasts (RageService.isRaging), a few times a second:

	  * every NPC car within BlowRadius of the raging car (the ones it is hitting) blows up
	    (TrafficService.blowUp, the Laser's blast: looks only, the wreck stops colliding at once);
	  * NPC cars out to SpinRadius wipe out along their own lane (TrafficService.spinOut, the Oil
	    Slick's scripted wipeout: non-solid while they spin, so the raging car ploughs through);
	  * another PLAYER's car within PlayerRadius spins out with no grip for a moment (CarRig
	    "wipeout" through VehicleService). Never blown up: a spin-out costs them seconds, not a car.

	Rules it keeps:
	  * blowUp and spinOut refuse another player's wall cars and a traffic room's walls, as for
	    every power: Rage Mode opens your own way (TrafficService.openEscape), nobody else's box.
	  * Player cars only through PowerGuard.blockReason (lobby, passengers aboard, new player, just
	    spawned, sheltered, 🛡️ Force Field) and a per-victim grace of their own (PlayerGrace), and
	    never while the raging driver could not be hit back (in the lobby, carrying passengers).
	  * Going into Rage Mode is an attack: it drops your own Force Field (PowerGuard.usingPower).
	  * A spin-out is not a SabotageService.recordHit (as the oil's): it must not buy the victim
	    immunity from the Laser, or hand out a free revenge shot for a nudge.

	Pillars: 3 (rage is a resource, and this is what it buys) and 4. The 10-second clip: twelve
	seconds of cars exploding in front of one screaming driver while their neighbours pirouette.

	RageService can't require PowerGuard (PowerGuard requires RageService), which is why this is
	its own service: it listens to RageService.RageMode.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local RP = Config.Rage.Rampage

local RampageService = {}

local spunAt = {} -- [Player victim] = os.clock() of their last Rage Mode spin-out (anyone's)
local warned: { [string]: boolean } = {}

local function warnOnce(message: string)
	if not warned[message] then
		warned[message] = true
		warn(message)
	end
end

-- May this driver's Rage Mode still touch other players' cars? Not from somewhere they can't be
-- hit back (the Oil Slick's and the Bomb's rule). NPC cars are fair game either way.
local function armed(player: Player): boolean
	return not LobbyService.isInLobby(player) and not PowerGuard.hasPassengers(player) and not PowerGuard.shielded(player)
end

-- NPC cars: the nearest blow up, the rest spin out. Returns how many blew up.
local function hitTraffic(player: Player, origin: Vector3, blowsLeft: number): number
	local blown = 0
	for _, near in TrafficService.carsNear(origin, math.max(RP.BlowRadius, RP.SpinRadius)) do
		if near.distance <= RP.BlowRadius and blown < blowsLeft then
			-- (strict: never a car of someone else's wall, side columns included.)
			if TrafficService.blowUp(near.model, origin, RP.BlowClearAfter, player, true) then
				blown += 1
			end
		elseif near.distance <= RP.SpinRadius then
			-- (Refused for a car that is spinning already, or one in someone else's wall.)
			TrafficService.spinOut(near.model, RP.NpcTime, player, {
				turns = math.random(RP.NpcTurns[1], RP.NpcTurns[2]),
				slide = RP.NpcSlide,
				hop = RP.NpcHop,
				roll = RP.NpcRoll,
				wreck = RP.NpcWreck,
			})
		end
	end
	return blown
end

-- Other players' cars near the raging one spin out.
local function hitPlayers(player: Player, origin: Vector3)
	if not armed(player) then
		return
	end
	local now = os.clock()
	for _, victim in Players:GetPlayers() do
		if victim == player or now - (spunAt[victim] or -math.huge) < RP.PlayerGrace then
			continue
		end
		local _, root = VehicleService.getVehicle(victim)
		if not root then
			continue
		end
		local offset = root.Position - origin
		if offset.Magnitude > RP.PlayerRadius or math.abs(offset.Y) > Config.Jam.NeighborMaxHeightGap then
			continue
		end
		-- Two raging drivers don't spin each other, and every shared protection applies (grace 0:
		-- the "just blasted" grace belongs to blow-ups; this keeps its own, spunAt).
		if RageService.isRaging(victim) or PowerGuard.blockReason(victim, 0) then
			continue
		end
		spunAt[victim] = now
		local serverPhysics = VehicleService.applyServerPhysics(victim, "wipeout", {
			duration = RP.PlayerTime,
			kick = RP.PlayerKick,
			forward = RP.PlayerForward,
			hop = RP.PlayerHop,
			drag = RP.PlayerDrag,
			wobble = RP.PlayerWobble,
		})
		Remotes.event("Effect"):FireClient(victim, "Spinout", {
			from = player.DisplayName,
			serverPhysics = serverPhysics,
			duration = RP.PlayerTime,
			rage = true, -- the toast says Rage Mode, not oil
		})
		RageService.add(victim, RP.RageForVictim, "rampaged")
	end
end

local function rampage(player: Player)
	PowerGuard.usingPower(player) -- 🛡️ nobody rampages from inside a Force Field
	local blowsLeft = RP.MaxBlowUps
	while player.Parent and RageService.isRaging(player) do
		local _, root = VehicleService.getVehicle(player)
		if root then
			local ok, err = pcall(function()
				blowsLeft -= hitTraffic(player, root.Position, blowsLeft)
				hitPlayers(player, root.Position)
			end)
			if not ok then
				warnOnce("[RoadRage] Rampage: a tick failed: " .. tostring(err))
			end
		end
		task.wait(RP.TickSeconds)
	end
end

function RampageService.start()
	if not RP.Enabled then
		return -- RageService runs the old launch-everything instead
	end
	RageService.RageMode.Event:Connect(function(player: Player)
		task.spawn(rampage, player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		spunAt[player] = nil
	end)
end

return RampageService
