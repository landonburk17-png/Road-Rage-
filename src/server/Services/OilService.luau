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
	Everyone gets ("dropped", { id, at, radius, slick, untilTime, owner }) and draws it: the black
	middle (Radius) and a thin film round it out to SlickRadius, where a car only slides and drives
	on (slideNpc, slickPlayer; Landon: "the extended parts the non-lethal"). It stays Lifetime
	seconds. Ten times a second the server looks for cars on each puddle (within Radius, Height).
	A car on the oil WIPES OUT (Landon 2026-12-10: "lose control and like crash around and
	potentially blow up if they hit the oil spill spot on ... crash around before blowing up, just
	make it funny"):
	  * an NPC car is FLUNG (flingNpc, OC.Npc.Fling; Landon: "fling them across the road
	    uncontrollably as well as spinning them ... crash into something else and then blow up"):
	    TrafficService.skid lets it go as a loose, feather-light wreck that leaves at an angle with
	    a hop and a wild spin, bounces off cars and walls (too light to shove a player's car) and
	    blows up just after its first crash (TrafficService.detonate), or after Fling.MaxTime.
	    Never any car of another player's wall; your own are fair game. Each NPC car the wreck
	    lands on is knocked into a scripted wipeout along its lane (TrafficService.spinOut: spins,
	    a zigzag, hops, then wrecked with its hazards on): the pile-up.
	  * a player's car loses all grip and its engine for OC.Player.Time seconds, gets shoved
	    sideways with a hop and spins the whole way, so it pinballs off the traffic round it
	    (VehicleService "wipeout" -> CarRig.wipeout; EffectsController "Spinout" for the shake and
	    the toast), unless PowerGuard.blockReason says no (lobby, passengers, Force Field, new
	    player, just spawned, the per-target caps) or oil spun them within PlayerTargetGrace. A slide
	    gives them rage but is NOT a recorded sabotage hit (that would shield them from Laser and
	    Bomb hits) and earns no revenge shot.
	  * SPOT ON, players only (the car's path runs within DirectHit studs of the middle): after
	    crashing around, the car blows up, through the
	    host's destroyCar, only if every PowerGuard rule still says yes at that moment (BlowUpGrace
	    is the shared just-blasted grace; a Force Field raised mid-slide saves you), and that one
	    is a real hit: PowerGuard.hit, rage, the free 😈 shot back.
	A puddle hurts players only while its owner could be hit back (here, not in the lobby, no
	passengers, no Force Field of their own); NPCs slide regardless. Each car slides at most once
	per puddle, and never the owner's own car. Everyone gets ("slip", { id, at, car, time, blow })
	and draws the smoke, the splash and the screech.

	🛢️ The Oil Cannon (OilCannonService) lands its shot here too: OilService.spill(owner, spot,
	"cannon") puts down the same puddle, so every rule above holds for it. A puddle's `kind`
	("drop" | "cannon") keeps each item's MaxLive apart and rides along in "dropped", so a device
	starts the right button's cooldown.

	Pillars: 1 (traffic is the villain: the tailgater behind you finally gets his), 2 (frenemies: the
	rival chasing you hits your slick), 4 (the clip: look back with 👀 and watch three cars pirouette).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels")) -- ⬆️ the cooldown grows below the top level
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))
local PowerLoadout = require(script.Parent:WaitForChild("PowerLoadout")) -- the one equipped power
local HostBridge = require(script.Parent.Parent:WaitForChild("HostBridge"))

local OC = Config.Powers.Oil
local NPC = OC.Npc
local PLAYER = OC.Player
local POWER_ID = "OilSlick"
local IS_STUDIO = RunService:IsStudio()
local CHECK_EVERY = 0.1

local OilService = {}

local remote: RemoteEvent
local dropLimit = RateLimiter.new(math.max(1, OC.DropsPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local readyAt = {} -- [Player] = os.clock() when they may drop again
local slickAt = {} -- [Player] = os.clock() when an edge slid them (OC.Slick.PlayerGrace)
local spunAt = {} -- [Player] = os.clock() when oil last spun their car (PlayerTargetGrace)
local puddles = {} -- [id] = { id, owner, at, untilTime (os.clock), hit = { [Model] = true } }
local nextId = 0

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function owns(player: Player): boolean
	if (IS_STUDIO and OC.EveryoneInStudio) or Config.Powers.EveryoneForPlaytest == true then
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

-- Where on the puddle a car is: "core" (the deadly middle, Radius), "slick" (the slide-only edge,
-- out to SlickRadius) or nil (not on it).
local function onPuddle(puddle, position: Vector3): string?
	local offset = position - puddle.at
	if math.abs(offset.Y) > OC.Height then
		return nil
	end
	local flat = Vector3.new(offset.X, 0, offset.Z).Magnitude
	if flat <= OC.Radius then
		return "core"
	elseif flat <= (OC.SlickRadius or OC.Radius) then
		return "slick"
	end
	return nil
end

-- How many of `player`'s puddles of one kind ("drop" | "cannon") are on the road.
local function liveCount(player: Player, kind: string): number
	local count = 0
	for _, puddle in puddles do
		if puddle.owner == player and puddle.kind == kind then
			count += 1
		end
	end
	return count
end
OilService.liveCount = liveCount

-- Puts a puddle down at `spot` (already on the ground: PowerGuard.groundUnder) for `owner`. The Oil
-- Slick's own drop and the 🛢️ Oil Cannon's shot (OilCannonService) both land here, so a puddle is
-- the same whichever item made it. Checks nothing: the caller already did. Returns its id.
-- opts.spareUnder: the player cars whose middle it lands right on (within Radius) still wipe out but
-- never blow up: a car that was already there never "hit it spot on", it had it dropped on it with
-- no warning and no way out (the Oil Cannon). A car that drives into the middle later still can.
function OilService.spill(owner: Player, spot: Vector3, kind: string, opts: { spareUnder: boolean? }?): number
	nextId += 1
	local puddle = { id = nextId, owner = owner, kind = kind, at = spot, untilTime = os.clock() + OC.Lifetime, hit = {}, slid = {}, under = {} }
	if opts and opts.spareUnder then
		local rageCars = workspace:FindFirstChild("RageCars")
		for _, car in if rageCars then rageCars:GetChildren() else {} do
			if car:IsA("Model") and onPuddle(puddle, centreOf(car)) == "core" then
				puddle.under[car] = true
			end
		end
	end
	puddles[puddle.id] = puddle
	remote:FireAllClients("dropped", {
		id = puddle.id,
		at = spot,
		radius = OC.Radius,
		slick = OC.SlickRadius,
		untilTime = workspace:GetServerTimeNow() + OC.Lifetime,
		owner = owner.UserId,
		kind = kind,
	})
	return puddle.id
end

local function onDrop(player: Player)
	if not dropLimit:allow(player) or not OC.Enabled or not owns(player) or not PowerLoadout.is(player, "Oil") then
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
	if liveCount(player, "drop") >= OC.MaxLive then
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
	readyAt[player] = now + ItemLevels.cooldown(player, "Oil", OC.Cooldown)
	PowerGuard.usingPower(player) -- 🛡️ their own Force Field goes
	OilService.spill(player, spot, "drop")
end

-- Spot on? A car "hits the oil spot on" when the line it is driving along runs within DirectHit
-- studs of the puddle's centre (it is first seen at the puddle's edge, so where it is now says
-- little). A car that is barely moving, or already past the middle, goes by where it is.
local function spotOn(puddle, position: Vector3, velocity: Vector3, heading: Vector3): boolean
	local direct = OC.DirectHit or 0
	if direct <= 0 then
		return false
	end
	local to = Vector3.new(puddle.at.X - position.X, 0, puddle.at.Z - position.Z)
	local flat = Vector3.new(velocity.X, 0, velocity.Z)
	if flat.Magnitude < 2 then
		-- Crawling in the jam: the way it points is the way it is going.
		flat = Vector3.new(heading.X, 0, heading.Z)
		if flat.Magnitude < 0.01 then
			return to.Magnitude <= direct
		end
	end
	local along = to:Dot(flat.Unit)
	if along <= 0 then
		return to.Magnitude <= direct
	end
	return (to - flat.Unit * along).Magnitude <= direct
end

local function motionOf(model: Model): (Vector3, Vector3)
	local root = model.PrimaryPart
	if root then
		return root.AssemblyLinearVelocity, root.CFrame.LookVector
	end
	return Vector3.zero, Vector3.zero
end

-- May this puddle still hurt player cars? Not once its owner is gone, in the lobby, carrying
-- passengers or inside their own Force Field: nobody hurts others from somewhere they can't be hit
-- (the Bomb's `present` rule). NPCs still slide.
local function armed(owner: Player): boolean
	return owner.Parent ~= nil
		and VehicleService.getVehicle(owner) ~= nil -- still driving (a passenger has no car of their own)
		and not PowerGuard.shielded(owner)
		and not LobbyService.isInLobby(owner)
		and not PowerGuard.hasPassengers(owner)
end

-- 💥 The end of a spot-on wipeout: the car that crashed around blows up.
local function blowNpc(car: Model, owner: Player)
	if car.Parent then
		-- (From its own middle: it goes straight up.)
		TrafficService.blowUp(car, centreOf(car), Config.Powers.Laser.NpcRespawnDelay or 0.95, if owner.Parent then owner else nil)
	end
end

-- Every rule is asked again now, at the end of the slide: a victim who got a Force Field up in
-- time, went to the lobby or already lost that car is spared, and so is everyone once the owner
-- can no longer be hit back.
local function blowPlayer(owner: Player, victim: Player, car: Model)
	if not victim.Parent or not armed(owner) or VehicleService.getVehicle(victim) ~= car then
		return
	end
	if PowerGuard.blockReason(victim, OC.BlowUpGrace) then
		return
	end
	local destroyCar = HostBridge.getHook("destroyCar")
	if not destroyCar then
		return
	end
	local ok, result = pcall(destroyCar, victim)
	if not ok then
		warn("[RoadRage] Oil destroyCar failed: " .. tostring(result))
	elseif result ~= false then
		PowerGuard.hit(owner, victim, { rage = OC.RageForBlownUp, icon = "🛢️", verb = "wiped out" })
	end
end

-- A player's car slid into a puddle. Returns true if it did (false: protected or spun just now).
local function slidePlayer(puddle, victim: Player, car: Model): boolean
	local owner = puddle.owner
	if os.clock() - (spunAt[victim] or -math.huge) < OC.PlayerTargetGrace then
		return false
	end
	-- Grace 0: the Laser / Bomb "just blasted" grace is theirs; oil keeps its own (spunAt).
	if PowerGuard.blockReason(victim, 0) then
		return false
	end
	spunAt[victim] = os.clock()
	-- Spot on, and nothing shields them from a blow-up (the shared just-blasted grace counts here)?
	local velocity, heading = motionOf(car)
	local doomed = not puddle.under[car] -- (it landed right on them: a wipeout, never a blow-up)
		and spotOn(puddle, centreOf(car), velocity, heading)
		and not PowerGuard.blockReason(victim, OC.BlowUpGrace)
	local serverPhysics = VehicleService.applyServerPhysics(victim, "wipeout", {
		duration = PLAYER.Time,
		kick = PLAYER.Kick,
		forward = PLAYER.Forward,
		hop = PLAYER.Hop,
		drag = PLAYER.Drag,
		wobble = PLAYER.YawWobble,
	})
	local name = if owner.Parent then owner.DisplayName else "someone"
	Remotes.event("Effect"):FireClient(victim, "Spinout", { from = name, serverPhysics = serverPhysics, duration = PLAYER.Time, blow = doomed })
	-- Not SabotageService.recordHit: that would make the victim "still recovering" from Laser and
	-- Bomb hits too, so driving through puddles (even a friend's) would buy immunity and dodge the
	-- free shot back. Oil keeps its own per-victim grace (spunAt), as water balloons do.
	RageService.add(victim, OC.RageForVictim or 0, "oiled")
	if owner.Parent then
		toast(owner, if doomed then "🛢️ " .. victim.DisplayName .. " hit your oil dead centre!" else "🛢️ " .. victim.DisplayName .. " slid on your oil!")
	end
	remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car), car = car, time = PLAYER.Time, blow = doomed })
	if doomed then
		task.delay(PLAYER.Time, function()
			local ok, err = pcall(blowPlayer, owner, victim, car)
			if not ok then
				warn("[RoadRage] Oil blow-up failed: " .. tostring(err))
			end
		end)
	end
	return true
end

-- An NPC car wipes out on a puddle: the big one (`scale` 1) or a knocked-on smaller one.
-- Returns what TrafficService.spinOut returns.
local function wipeNpc(puddle, car: Model, scale: number, blow: boolean): (boolean, string?)
	local owner = puddle.owner
	local turns = NPC.Turns
	local time = NPC.Time * scale
	local spun, why = TrafficService.spinOut(car, time, if owner.Parent then owner else nil, {
		turns = if scale < 1 then 1 else math.random(turns[1], turns[2]),
		slide = NPC.Slide * scale,
		hop = NPC.Hop * scale,
		roll = NPC.Roll * scale,
		wreck = if blow then 0 else NPC.Wreck * scale,
	})
	if spun then
		puddle.hit[car] = true
		remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car), car = car, time = time, blow = blow })
		if blow then
			task.delay(math.max(0.2, time - 0.1), function()
				local ok, err = pcall(blowNpc, car, owner)
				if not ok then
					warn("[RoadRage] Oil NPC blow-up failed: " .. tostring(err))
				end
			end)
		end
	end
	return spun, why
end

-- The slick edge (OC.SlickRadius, Landon 2026-12-10: "the extended parts the non-lethal, you just
-- slide around then continue without blowing up"): an NPC car spins round once and fishtails while
-- it keeps driving, then carries on. It can still reach the middle afterwards.
local function slideNpc(puddle, car: Model): (boolean, string?)
	local S = OC.Slick
	local owner = puddle.owner
	local spun, why = TrafficService.spinOut(car, S.NpcTime, if owner.Parent then owner else nil, {
		turns = 1,
		slide = S.NpcSlide,
		hop = 0.4,
		roll = S.NpcRoll,
		coast = true,
	})
	if spun then
		remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car), car = car, time = S.NpcTime, blow = false })
	end
	return spun, why
end

-- The same for a player's car: a short slide with no grip, never a blow-up, and its own grace
-- (PlayerGrace), so an edge slide never uses up the middle's 25 s grace. Every PowerGuard rule
-- still applies. Returns true if it slid.
local function slickPlayer(puddle, victim: Player, car: Model): boolean
	local S = OC.Slick
	if os.clock() - (slickAt[victim] or -math.huge) < S.PlayerGrace then
		return false
	end
	if os.clock() - (spunAt[victim] or -math.huge) < math.max(S.PlayerTime, PLAYER.Time) then
		return false -- wiping out from the middle right now: leave that alone
	end
	if PowerGuard.blockReason(victim, 0) then
		return false
	end
	slickAt[victim] = os.clock()
	local serverPhysics = VehicleService.applyServerPhysics(victim, "wipeout", {
		duration = S.PlayerTime,
		kick = S.PlayerKick,
		forward = 0,
		hop = S.PlayerHop,
		drag = 0.8,
		wobble = 4,
	})
	local owner = puddle.owner
	local name = if owner.Parent then owner.DisplayName else "someone"
	Remotes.event("Effect"):FireClient(victim, "Spinout", { from = name, serverPhysics = serverPhysics, duration = S.PlayerTime })
	remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car), car = car, time = S.PlayerTime, blow = false })
	return true
end

-- 🚀 An NPC car on the oil is FLUNG (Landon 2026-12-10: "drive uncontrollably in a certain direction
-- and crash into something else and then blow up ... fling them across the road uncontrollably as
-- well as spinning them"). TrafficService.skid lets it go as a loose, feather-light wreck: it leaves
-- at an angle off its heading with a hop and a wild spin, bounces off whatever it meets, and Fuse
-- seconds after its first crash (a car, or a wall that stops it) it blows up. Every NPC car it
-- lands on is knocked into a scripted wipeout of its own (up to MaxKnock): the pile-up.
local function flingNpc(puddle, car: Model): (boolean, string?)
	local F = NPC.Fling
	local owner = puddle.owner
	local root = car.PrimaryPart
	if not root then
		return false, nil
	end
	local look = root.CFrame.LookVector
	local forward = Vector3.new(look.X, 0, look.Z)
	forward = if forward.Magnitude > 0.01 then forward.Unit else Vector3.new(0, 0, -1)
	local side = if math.random() < 0.5 then -1 else 1
	local angle = math.rad(F.Angle[1] + math.random() * (F.Angle[2] - F.Angle[1])) * side
	local dir = CFrame.Angles(0, angle, 0):VectorToWorldSpace(forward)
	local speed = F.Speed[1] + math.random() * (F.Speed[2] - F.Speed[1])
	local hop = F.Hop[1] + math.random() * (F.Hop[2] - F.Hop[1])
	local spin = Vector3.new((math.random() - 0.5) * F.Tumble, side * F.Spin, (math.random() - 0.5) * F.Tumble)
	local flung, why = TrafficService.skid(car, if owner.Parent then owner else nil, dir * speed + Vector3.yAxis * hop, spin, F.MaxTime + 2)
	if not flung then
		return false, why
	end
	puddle.hit[car] = true
	-- It pops up over the roofs first: in a jam the cars beside it are a stud or two away, and it
	-- would stop dead against them before it had gone anywhere.
	local origin = root.Position
	root.CFrame += Vector3.new(0, F.Lift, 0)
	local started = os.clock()
	local crashedAt: number? = nil
	local knocked = 0
	local done = false
	local touches: { RBXScriptConnection } = {}
	local function boom()
		if done then
			return
		end
		done = true
		for _, connection in touches do
			connection:Disconnect()
		end
		if car.Parent then
			TrafficService.detonate(car)
			remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car) })
		end
	end
	local function crash()
		if not crashedAt then
			crashedAt = os.clock()
			task.delay(F.Fuse, boom)
		end
	end
	local traffic = car.Parent
	local rageCars = workspace:FindFirstChild("RageCars")
	local function onTouch(hit: BasePart)
		if done or os.clock() - started < F.MinAir then
			return -- still leaving its own lane: the cars it started between don't count
		end
		if rageCars and hit:IsDescendantOf(rageCars) then
			crash() -- bounced off a player's car: a wreck this light can't move or hurt it
			return
		end
		local other = if traffic then hit:FindFirstAncestorOfClass("Model") else nil
		while other and other.Parent ~= traffic do
			other = other:FindFirstAncestorOfClass("Model")
		end
		if other and other ~= car then
			crash()
			if knocked < F.MaxKnock and not puddle.hit[other] then
				puddle.hit[other] = true
				local ok, spun, why = pcall(wipeNpc, puddle, other, F.KnockScale, false)
				if ok and not spun and why == "spinning" then
					puddle.hit[other] = nil -- sliding on the edge already: the middle may still get it
				end
				if not ok then
					warn("[RoadRage] Oil pile-up failed: " .. tostring(spun))
				elseif spun then
					knocked += 1 -- (a car that can't be taken, such as another player's wall car, costs nothing)
				end
			end
		end
	end
	-- The wreck tumbles, so either of its solid boxes may be the one that hits.
	table.insert(touches, root.Touched:Connect(onTouch))
	local cabin = car:FindFirstChild("Cabin")
	if cabin and cabin:IsA("BasePart") then
		table.insert(touches, cabin.Touched:Connect(onTouch))
	end
	-- A wall, a rail or a building stops it dead: that is a crash too. And nothing flies for ever.
	task.spawn(function()
		while not done and car.Parent and os.clock() - started < F.MaxTime do
			task.wait(0.1)
			local v = root.AssemblyLinearVelocity
			-- Stopped, and it did get somewhere first: something solid was in the way.
			if os.clock() - started >= F.MinAir and Vector3.new(v.X, 0, v.Z).Magnitude < speed * 0.3
				and (root.Position - origin).Magnitude > 10 then
				crash()
			end
		end
		boom()
	end)
	remote:FireAllClients("slip", { id = puddle.id, at = centreOf(car), car = car, time = F.MaxTime, blow = true })
	return true, nil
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
		local at, r = puddle.at, math.max(OC.Radius, OC.SlickRadius or 0)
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


local function check()
	local now = os.clock()
	local live = {}
	local armedOf = {} -- [owner] = armed(owner), asked once per check (it loops over every player)
	for id, puddle in puddles do
		if now >= puddle.untilTime then
			puddles[id] = nil
		else
			local owner = puddle.owner
			if armedOf[owner] == nil then
				armedOf[owner] = armed(owner)
			end
			puddle.armed = armedOf[owner]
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
						local zone = if puddle.hit[car] then nil else onPuddle(puddle, position)
						if zone == "core" then
							local spun, why = flingNpc(puddle, car)
							if spun then
								break -- one puddle is enough
							elseif why ~= "spinning" then
								puddle.hit[car] = true -- another player's wall car (or gone): leave it be
							end
						elseif zone == "slick" and not puddle.slid[car] then
							local spun, why = slideNpc(puddle, car)
							if spun or why ~= "spinning" then
								puddle.slid[car] = true
							end
							if spun then
								break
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
						local zone = if puddle.armed and car ~= puddle.ownCar and not puddle.hit[car] then onPuddle(puddle, position) else nil
						if zone == "slick" then
							if not puddle.slid[car] then
								local driverId = car:GetAttribute("DriverId")
								local victim = if typeof(driverId) == "number" then Players:GetPlayerByUserId(driverId) else nil
								if not victim or victim == owner or VehicleService.getVehicle(victim) ~= car then
									puddle.slid[car] = true
								else
									local ok, slid = pcall(slickPlayer, puddle, victim, car)
									if not ok then
										puddle.slid[car] = true
										warn("[RoadRage] Oil edge slide failed: " .. tostring(slid))
									elseif slid then
										puddle.slid[car] = true
										break
									end
								end
							end
						elseif zone == "core" then
							local driverId = car:GetAttribute("DriverId")
							local victim = if typeof(driverId) == "number" then Players:GetPlayerByUserId(driverId) else nil
							if not victim or victim == owner or VehicleService.getVehicle(victim) ~= car then
								puddle.hit[car] = true -- not a car someone is driving
							else
								-- Marked only once it really slid: a car that was protected a moment ago
								-- (just spawned, oil grace) can still slide on this puddle later.
								local ok, slid = pcall(slidePlayer, puddle, victim, car)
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
		toast(player, "🛢️ The Oil Slick is yours! Equip it here to put it on your HUD")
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
		readyAt[player], spunAt[player], slickAt[player] = nil, nil, nil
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
