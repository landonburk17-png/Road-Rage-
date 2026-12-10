--[[
	SabotageService: the shop. Validates a request, charges for it (cash, token, revenge or Robux)
	and runs the effect.

	Guardrails that keep it funny instead of cruel (don't remove them - see docs/MONETIZATION.md):
	  - per-buyer cooldowns, a per-target immunity window and a per-minute cap on each target
	  - new players are protected for their first seconds in the server
	  - Insurance blocks AND reflects; every victim gets a free revenge on their attacker
	  - a Robux purchase that can't land is banked as a token, so nobody pays for nothing

	With Config.Economy.Unified on, this also runs the ported CHAOS abilities (EMP, Launch, Explode,
	Nuke) under the same guardrails, and processReceipt grants Robux cash packs (Config.Economy.CashPacks).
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
local DataService = require(script.Parent:WaitForChild("DataService"))
local GarageService = require(script.Parent:WaitForChild("GarageService")) -- collection stats (car unlocks)
local RageService = require(script.Parent:WaitForChild("RageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local HostBridge = require(script.Parent.Parent:WaitForChild("HostBridge"))

local SC = Config.Sabotage
local EC = Config.Economy
local NEW_PLAYER_PROTECTION = if RunService:IsStudio() then 5 else SC.NewPlayerProtection

local SabotageService = {}
-- Fires with (attacker, victim, itemId) when a sabotage lands on a player. PhoneService offers both a post.
SabotageService.Landed = Instance.new("BindableEvent")

local cooldowns = {} -- [Player] = { [itemId] = os.clock() time it's usable again }
local incoming = {} -- [Player] = { os.clock() times sabotages landed on them }
local joinedAt = {} -- [Player] = os.clock()
local intents = {} -- [Player] = { itemId, targetUserId, at } while the Robux prompt is open
local revenge = {} -- [Player] = { attackerUserId, attackerName, untilTime }
local grantedThisSession = {} -- [receiptKey] = true
local receiptsInFlight = {} -- [receiptKey] = true while a receipt (cash pack or sabotage) is being granted
local serverReadyAt = {} -- [itemId] = os.clock() time anyone can use it again (serverCooldown)

local buyLimit = RateLimiter.new(3, 1)

local purchasesOk, purchaseStore = pcall(function()
	return DataStoreService:GetDataStore("RoadRage_Purchases_v1")
end)

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

local bundleFor -- defined with the shop below; declared here so every function can see it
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

-- Players somewhere sabotage can't reach (the party lobby). LobbyService registers its check here;
-- SabotageService can't require LobbyService (it requires JamService, which requires us).
local shelter: ((Player) -> boolean)? = nil
function SabotageService.setShelter(check: (Player) -> boolean)
	shelter = check
end

local function protectionReason(target: Player, now: number): string?
	-- 🛡️ A Force Field (ShieldService, Config.Powers.Shield): immune to every power and sabotage
	-- while the server-set attribute runs. It is server time, so it is compared with server time.
	local shieldUntil = target:GetAttribute("RoadRageShieldUntil")
	if typeof(shieldUntil) == "number" and shieldUntil > workspace:GetServerTimeNow() then
		return target.DisplayName .. " has a Force Field"
	end
	if shelter and shelter(target) then
		return target.DisplayName .. " is in the garage lobby"
	end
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

-- Drivers in the jam, furthest along first: { { player, road, s } }. Measured along the jam road
-- (TrafficService.jamSpot: every lane of a road shares one distance axis, and a ramp lane beside the
-- jam counts as the spot level with it), never by world position, because roads curve and cross.
-- This is what "Leader / Ahead / Behind" targeting means now that there's no commute race.
-- On a loop main road distance starts again at the lap line (s = 0), so the order is "furthest
-- round this lap": the Leader is whoever is closest to finishing the lap, and the title passes
-- to the next driver the moment the leader crosses the line.
local function jamOrder()
	local list = {}
	for _, player in Players:GetPlayers() do
		local road, s = TrafficService.jamSpot(TrafficService.getTrack(player))
		if road and s then
			table.insert(list, { player = player, road = road, s = s })
		end
	end
	-- Distances on two roads can't be compared (a city's own ring, Maps.CityRing, is a jam road
	-- too): drivers on the main loop come first, each road furthest along first.
	local main = TrafficService.getMainRoad()
	table.sort(list, function(a, b)
		local aMain, bMain = a.road == main, b.road == main
		if aMain ~= bMain then
			return aMain
		end
		return a.s > b.s
	end)
	return list
end

-- The driver furthest along the jam (not `exclude`).
local function jamLeader(exclude: Player?): Player?
	for _, entry in jamOrder() do
		if entry.player ~= exclude then
			return entry.player
		end
	end
	return nil
end

-- The nearest driver ahead of (direction 1) or behind (-1) `player` on the same jam road. A buyer who
-- isn't in the jam gets the leader for "Ahead" and nobody for "Behind", as the old race standings did.
-- On a loop everyone is both ahead and behind: Ahead is the first driver met going forward round the
-- ring (across the lap line if need be), Behind the first going backward. Two drivers alone on a loop
-- are each other's Ahead and Behind.
local function jamNeighbour(player: Player, direction: number): Player?
	local list = jamOrder()
	local mine = nil
	for _, entry in list do
		if entry.player == player then
			mine = entry
			break
		end
	end
	if not mine then
		return if direction > 0 then jamLeader(player) else nil
	end
	local best, bestGap = nil, math.huge
	for _, entry in list do
		if entry.player ~= player and entry.road == mine.road then
			-- (ahead, not delta: the nearest driver forward may be more than half a lap away)
			local gap = if direction > 0
				then LaneMath.ahead(mine.road, mine.s, entry.s)
				else LaneMath.ahead(mine.road, entry.s, mine.s)
			if gap >= 0 and gap < bestGap then
				best, bestGap = entry.player, gap
			end
		end
	end
	return best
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

-- Distance between two players' cars, or nil if either isn't driving.
local function carDistance(a: Player, b: Player): number?
	local _, rootA = VehicleService.getVehicle(a)
	local _, rootB = VehicleService.getVehicle(b)
	if not rootA or not rootB then
		return nil
	end
	return (rootA.Position - rootB.Position).Magnitude
end

-- Host cars that just (re)spawned can't be exploded or nuked, so nobody gets spawn-killed.
local function justSpawned(player: Player): boolean
	local carAge = HostBridge.getHook("carAge")
	if not carAge then
		return false
	end
	local ok, age = pcall(carAge, player)
	return ok and typeof(age) == "number" and age < EC.SpawnProtection
end

-- For ranged items (maxRange): the closest other driver within range who can be hit.
local function nearestDriver(buyer: Player, range: number): Player?
	local best, bestDistance = nil, range
	local now = os.clock()
	for _, other in Players:GetPlayers() do
		if other ~= buyer and not protectionReason(other, now) and not justSpawned(other) then
			local distance = carDistance(buyer, other)
			if distance and distance <= bestDistance then
				best, bestDistance = other, distance
			end
		end
	end
	return best
end

-- A whole-number UserId. Live ids are positive, but Studio's multi-client test players are -1, -2...
-- Rejects NaN, infinities and fractions before they reach GetPlayerByUserId.
local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value ~= 0 and math.abs(value) < 2 ^ 53
end

local function resolveTarget(buyer: Player, target: any): Player?
	if typeof(target) == "number" then
		if not isUserId(target) then
			return nil
		end
		return Players:GetPlayerByUserId(target)
	elseif target == "Leader" then
		return jamLeader(buyer) or anyOtherDriver(buyer)
	elseif target == "Ahead" then
		return jamNeighbour(buyer, 1) or anyOtherDriver(buyer)
	elseif target == "Behind" then
		return jamNeighbour(buyer, -1) or anyOtherDriver(buyer)
	end
	return nil
end

-- Returns (ok, reason, target). skipCooldown is used when Robux has already been paid.
local function validate(buyer: Player, item, rawTarget: any, skipCooldown: boolean?): (boolean, string?, Player?)
	local now = os.clock()
	if item.mergedOnly and not EC.Unified then
		return false, item.name .. " isn't in this version of the game", nil
	end
	if item.needsHost and not HostBridge.getHook(item.needsHost) then
		return false, item.name .. " isn't hooked up yet", nil
	end
	local serverReady = serverReadyAt[item.id]
	if serverReady and serverReady > now then
		return false, string.format("%s was just used - the server needs %ds to recover", item.name, math.ceil(serverReady - now)), nil
	end
	if not skipCooldown then
		local readyAt = cooldowns[buyer] and cooldowns[buyer][item.id]
		if readyAt and readyAt > now then
			return false, string.format("%s is recharging (%ds)", item.name, math.ceil(readyAt - now)), nil
		end
	end
	if item.target == "Player" and not item.requiresRoad then
		-- Ported CHAOS items: work anywhere both players are driving, within maxRange.
		local range = item.maxRange or math.huge
		local target = if typeof(rawTarget) == "number" then Players:GetPlayerByUserId(rawTarget) else nearestDriver(buyer, range)
		if not target or not target.Parent then
			return false, string.format("Nobody you can hit is driving within %d studs", range), nil
		end
		if target == buyer then
			return false, "You can't sabotage yourself... yet", nil
		end
		local distance = carDistance(buyer, target)
		if not distance then
			return false, "You both need to be driving", nil
		end
		if distance > range then
			return false, string.format("%s is too far away (%d studs, max %d)", target.DisplayName, math.floor(distance), range), nil
		end
		local reason = protectionReason(target, now)
		if reason then
			return false, reason, nil
		end
		if justSpawned(target) then
			return false, target.DisplayName .. " just respawned - give them a second", nil
		end
		return true, nil, target
	elseif item.target == "Player" then
		local target = resolveTarget(buyer, rawTarget)
		if not target or not target.Parent then
			-- Alone in the server, "pick a target" reads like a broken shop: say what's really missing.
			if #Players:GetPlayers() <= 1 then
				return false, "Nobody else is on the road yet. Invite a friend to sabotage 😈", nil
			end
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
			-- (delta: on a loop "ahead" is by the short way round, so it holds across the lap line)
			if not mine or mine.road ~= targetTrack.road or LaneMath.delta(mine.lane.path, mine.s, targetTrack.s) <= 0 then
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
	-- A bought speed boost (Nitro) opens the buyer's traffic wall for the boost, so it isn't swallowed
	-- by the cars boxing them in. (It still doesn't part the lane: that's what Siren and Drive Away do.)
	if item.kind == "Boost" and attacker == victim and params.physics == "push" then
		TrafficService.openWall(victim, (tonumber(params.duration) or 1) + Config.Wall.BoostOpenExtra)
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
	-- Ahead of whoever is furthest along the jam. If that's the buyer, it drops behind them instead.
	local subject = jamLeader(nil) or buyer
	local road, jamS = TrafficService.jamSpot(TrafficService.getTrack(subject))
	if not road or not jamS then
		return false
	end
	local s = if subject == buyer then jamS - 140 else jamS + item.params.ahead
	if road.loop then
		-- On a loop someone is always "ahead" of the leader (just past the lap line): never drop the
		-- crossing on a driver. Refused, so the purchase comes back as a token.
		for _, entry in jamOrder() do
			if entry.road == road and math.abs(LaneMath.delta(road, entry.s, s)) < 30 then
				return false
			end
		end
	end
	return TrafficService.addTrainCrossing(road, s, item.params.duration)
end

-- Ported CHAOS: blows up the victim's car through the host game's own destroyCar.
function Effects.explode(_item, _attacker: Player, victim: Player): boolean
	local destroyCar = HostBridge.getHook("destroyCar")
	if not destroyCar or not VehicleService.getVehicle(victim) then
		return false
	end
	local ok, result = pcall(destroyCar, victim)
	if not ok then
		warn("[RoadRage] Host destroyCar failed: " .. tostring(result))
	end
	return ok and result ~= false
end

-- Ported CHAOS: a countdown, then every car explodes. Same guardrails as any sabotage: anyone
-- protected (just joined, just hit, hit 4 times this minute) is spared, Insurance absorbs it,
-- and every victim gets a free revenge on the nuker.
function Effects.nuke(item, buyer: Player): boolean
	local destroyCar = HostBridge.getHook("destroyCar")
	if not destroyCar then
		return false
	end
	local warning = item.params.warning or 5
	Effect:FireAllClients("NukeWarning", { seconds = warning, from = buyer.DisplayName })
	task.delay(warning, function()
		local now = os.clock()
		local hit, saved = 0, 0
		for _, victim in Players:GetPlayers() do
			if VehicleService.getVehicle(victim) then
				if protectionReason(victim, now) or justSpawned(victim) then
					saved += 1
					toast(victim, "☢️ You were protected from the Nuke")
				elseif DataService.useShield(victim) then
					saved += 1
					toast(victim, "🛡️ Your Insurance survived the Nuke!")
				else
					local ok, result = pcall(destroyCar, victim)
					if ok and result ~= false then
						hit += 1
						markIncoming(victim, now)
						if victim ~= buyer then
							RageService.add(victim, Config.Rage.FromSabotaged, "sabotaged")
							revenge[victim] = { attackerUserId = buyer.UserId, attackerName = buyer.DisplayName, untilTime = now + SC.RevengeWindow }
							DataService.bump(victim, "timesSabotaged")
						end
					end
				end
			end
		end
		announce("nuke", string.format("☢️ %s's Nuke wrecked %d car%s (%d survived)", buyer.DisplayName, hit, if hit == 1 then "" else "s", saved))
	end)
	return true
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
		-- The reflection only gets announced if it actually landed (e.g. a convoy needs the buyer
		-- to be on the road); otherwise it counts as a plain block.
		if item.effect == "swap" or DataService.useShield(buyer) or not handler(item, target, buyer) then
			announce("blocked", string.format("🛡️ %s's Insurance blocked %s's %s!", target.DisplayName, buyer.DisplayName, item.name))
		else
			RageService.add(buyer, Config.Rage.FromSabotaged, "reflected")
			announce("reflected", string.format("↩️ %s's Insurance REFLECTED %s's %s right back at them!", target.DisplayName, buyer.DisplayName, item.name), {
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
	if item.serverCooldown then
		serverReadyAt[item.id] = now + item.serverCooldown
	end

	if item.target == "Player" and target then
		markIncoming(target, now)
		RageService.add(target, Config.Rage.FromSabotaged, "sabotaged")
		revenge[target] = { attackerUserId = buyer.UserId, attackerName = buyer.DisplayName, untilTime = now + SC.RevengeWindow }
		DataService.bump(buyer, "sabotagesLanded")
		GarageService.addStat(buyer, "sabotages", 1)
		DataService.bump(target, "timesSabotaged")
		Effect:FireClient(target, "Sabotaged", { from = buyer.DisplayName, item = item.name, emoji = item.emoji })
		SabotageService.Landed:Fire(buyer, target, item.id)
		announce("sabotage", string.format("%s %s hit %s with %s!", item.emoji, buyer.DisplayName, target.DisplayName, item.name), {
			attackerId = buyer.UserId,
			targetId = target.UserId,
		})
	elseif item.announce then
		announce("item", string.format("%s %s used %s!", item.emoji, buyer.DisplayName, item.name))
	end
	return true, item.name .. "!"
end

-- The Robux bundle for an item (Config.Sabotage.Bundles), or nil while its product isn't created.
local bundleByProduct = {} -- [productId] = item id
for id, bundle in SC.Bundles or {} do
	if Catalog.ById[id] and type(bundle.productId) == "number" and bundle.productId > 0 then
		bundleByProduct[bundle.productId] = id
	end
end
bundleFor = function(itemId: string)
	local bundle = SC.Bundles and SC.Bundles[itemId]
	if bundle and type(bundle.productId) == "number" and bundle.productId > 0 and Catalog.ById[itemId] then
		return bundle
	end
	return nil
end

-- Gives `count` of an item for free: Insurance goes straight onto the shield count (it stacks, and a
-- bought bundle should protect at once), anything else becomes 🎟️ tokens to use from the shop.
local function giveItem(player: Player, item, count: number)
	if item.effect == "insurance" then
		DataService.addShields(player, count)
	else
		DataService.addToken(player, item.id, count)
	end
end

-- Day 1 of the daily reward calendar gives a free Insurance (Config.Collection.Streak.Items).
-- Registered as soon as this module loads: the host loads the garage (and pays the streak) before
-- the add-on boots, so GarageService holds items until a handler is there.
GarageService.setStreakItemHandler(function(player: Player, itemId: string, count: number)
	local item = Catalog.ById[itemId]
	if not item then
		warn("[RoadRage] Config.Collection.Streak.Items names an unknown shop item: " .. tostring(itemId))
		return
	end
	if DataService.waitFor(player, 15) and player.Parent then
		giveItem(player, item, math.clamp(math.floor(count), 1, 10))
	end
end)

local function onBuy(player: Player, itemId: any, rawTarget: any, payWith: any)
	if typeof(itemId) ~= "string" or typeof(payWith) ~= "string" then
		return { ok = false, message = "Bad request" }
	end
	if rawTarget ~= nil and not isUserId(rawTarget) and rawTarget ~= "Leader" and rawTarget ~= "Ahead" and rawTarget ~= "Behind" then
		return { ok = false, message = "Bad target" }
	end
	if not buyLimit:allow(player) then
		return { ok = false, message = "Slow down!" }
	end
	-- The items are off until powers replace them (Config.Sabotage.ItemsEnabled): no shop to buy from,
	-- and an old client or an exploit can't use a token or Bolts on one either.
	if not SC.ItemsEnabled then
		return { ok = false, message = "The shop is closed" }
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
		-- `cashPrice` is the earned price: 🔩 Bolts once the two currencies are on (cash before).
		if not DataService.spendBolts(player, item.cashPrice) then
			return { ok = false, message = if DataService.hasBolts(player)
				then "Not enough Bolts - jam pay adds more every minute you play"
				else "Not enough cash - jam pay adds more every minute you play" }
		end
		local done, message = execute(player, item, target)
		if not done then
			DataService.addBolts(player, item.cashPrice)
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
	elseif payWith == "bundle" then
		-- Several at once for Robux (Config.Sabotage.Bundles). Nothing to aim, so no intent.
		local bundle = bundleFor(item.id)
		if not bundle then
			return { ok = false, message = "This Robux bundle isn't set up yet (see docs/MONETIZATION.md)" }
		end
		MarketplaceService:PromptProductPurchase(player, bundle.productId)
		return { ok = true, message = "prompt" }
	end
	return { ok = false, message = "Bad payment type" }
end

--------------------------------------------------------------------------------------------------
-- Robux purchases
--------------------------------------------------------------------------------------------------

-- Returns false when nothing was granted and Roblox should deliver the receipt again later.
local function grantProduct(player: Player, item): boolean
	local intent = intents[player]
	intents[player] = nil
	local rawTarget = nil
	if intent and intent.itemId == item.id and os.clock() - intent.at < SC.IntentTimeout then
		rawTarget = intent.targetUserId
	end
	local ok, _, target = validate(player, item, rawTarget, true)
	local canRun = ok and (item.target ~= "Player" or rawTarget ~= nil)
	local done = false
	local halfRan = false
	if canRun then
		-- pcall so an error halfway through an effect can't bubble up and make the receipt retry
		-- (which would grant the purchase twice). A failed run is banked as a token instead.
		local ran, result = pcall(execute, player, item, target)
		done = ran and result == true
		halfRan = not ran
		if not ran then
			warn("[RoadRage] " .. item.id .. " effect failed: " .. tostring(result))
		end
	end
	if not done then
		if not halfRan and purchasesOk and not DataService.isSaveable(player) then
			-- Their data didn't load, so a token would sit in a profile that is never saved and vanish
			-- when they leave. Nothing ran, so it's safe to let Roblox deliver this receipt again
			-- (on their next join at the latest). Without DataStores (Studio) tokens are never saved
			-- anyway, so test purchases still bank one. Told once, on the delivery right after the prompt.
			if intent and intent.itemId == item.id then
				toast(player, string.format("%s %s is safe with Roblox and will arrive after a rejoin (your save didn't load)", item.emoji, item.name))
			end
			return false
		end
		-- Target left, got protected, or the road was busy: bank it so they can use it later.
		DataService.addToken(player, item.id, 1)
		toast(player, string.format("%s %s couldn't land right now - saved as a free token 🎟️", item.emoji, item.name))
	end
	return true
end

-- Robux purchases that are saved inside the player's profile (cash packs, the Starter Pack, item
-- bundles). The purchase id is saved together with what it gave, and we only say PurchaseGranted
-- once that save succeeds, so one of these can never be granted twice or lost. `give` adds it to
-- the profile, `take` undoes exactly that if the save fails, `thanks` runs after success.
local function grantSaved(receiptInfo, give: (Player, any) -> (), take: (Player, any) -> (), thanks: (Player) -> ())
	local key = receiptInfo.PlayerId .. "_" .. receiptInfo.PurchaseId
	if grantedThisSession[key] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	if receiptsInFlight[key] then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player or not DataService.waitFor(player, 10) or not DataService.isSaveable(player) or not DataService.isMigrated(player) then
		-- Temporary (unsaved) data can't record the receipt, and until the old save is merged we can't
		-- see its receipts. Roblox retries later (on their next join at the latest).
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	-- waitFor yielded: another delivery of this receipt may have started meanwhile, and its receipt
	-- id isn't saved yet, so it must not count as granted below.
	if receiptsInFlight[key] then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local purchaseId = tostring(receiptInfo.PurchaseId)
	if DataService.hasReceipt(player, purchaseId) then
		grantedThisSession[key] = true
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	receiptsInFlight[key] = true
	DataService.setSpendLock(player, true)
	local profile = DataService.get(player)
	local gave = false
	local ok, saved = pcall(function()
		give(player, profile)
		gave = true
		DataService.addReceipt(player, purchaseId)
		return DataService.saveNow(player)
	end)
	if not ok then
		warn("[RoadRage] Receipt " .. key .. " failed: " .. tostring(saved))
	end
	if not (ok and saved) then
		if gave then
			pcall(take, player, profile)
		end
		DataService.removeReceipt(player, purchaseId)
	end
	-- Unlocked only after an undo, so nothing given can be spent before it is taken back.
	DataService.setSpendLock(player, false)
	receiptsInFlight[key] = nil
	if not (ok and saved) then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	grantedThisSession[key] = true
	thanks(player)
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

-- Robux cash packs (merged economy) and the one-time Starter Pack.
local function grantCashPack(receiptInfo, amount: number, bolts: number?, starter: boolean?)
	local wasStarter = nil
	return grantSaved(receiptInfo, function(player, profile)
		wasStarter = profile and profile.starterPack
		DataService.addCash(player, amount)
		if bolts and bolts > 0 then
			DataService.addBolts(player, bolts)
		end
		if starter and profile then
			profile.starterPack = true
		end
	end, function(player, profile)
		DataService.addCash(player, -amount)
		if bolts and bolts > 0 then
			DataService.addBolts(player, -bolts)
		end
		if starter and profile then
			profile.starterPack = wasStarter
		end
	end, function(player)
		if starter then
			player:SetAttribute("StarterPackBought", true)
			toast(player, string.format("🎁 Starter Pack: +$%d and +%d Bolts. Thanks!", amount, bolts or 0))
		else
			toast(player, string.format("💵 +$%d added to your wallet. Thanks!", amount))
		end
	end)
end

-- A Robux item bundle (Config.Sabotage.Bundles): several of one item, nothing random.
local function grantBundle(receiptInfo, item, count: number)
	return grantSaved(receiptInfo, function(player)
		giveItem(player, item, count)
	end, function(player, profile)
		if not profile then
			return
		end
		if item.effect == "insurance" then
			profile.shields = math.max(0, profile.shields - count)
		else
			profile.tokens[item.id] = math.max(0, (profile.tokens[item.id] or 0) - count)
		end
	end, function(player)
		toast(player, string.format("%s +%d %s%s. Thanks!", item.emoji, count, item.name,
			if item.effect == "insurance" then " (already protecting you)" else " tokens 🎟️ in the SHOP"))
	end)
end

-- Grants one catalog (sabotage) receipt. Runs inside processReceipt's in-flight lock.
local function grantCatalogReceipt(receiptInfo, item, key: string)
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
	local ok, granted = pcall(grantProduct, player, item)
	if not ok then
		warn("[RoadRage] Granting " .. item.id .. " failed: " .. tostring(granted))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	if granted == false then
		return Enum.ProductPurchaseDecision.NotProcessedYet -- nothing granted: Roblox retries later
	end
	grantedThisSession[key] = true
	if purchasesOk then
		-- Remember the receipt across servers. Retried, because a lost write means another server
		-- could grant the same purchase again after a crash.
		for attempt = 1, 3 do
			local saved, saveErr = pcall(function()
				purchaseStore:SetAsync(key, true)
			end)
			if saved then
				break
			end
			warn("[RoadRage] Couldn't record receipt " .. key .. ": " .. tostring(saveErr))
			task.wait(attempt)
		end
	end
	DataService.saveAsync(player)
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

-- The game's ProcessReceipt once Config.Monetization.OwnProcessReceipt is true. Games that own
-- ProcessReceipt themselves can forward to it instead. Returns NotProcessedYet for unknown products.
-- (There must be only ONE definition of this function: a second one would silently replace it.)
function SabotageService.processReceipt(receiptInfo)
	-- Crates (the Robux tiers of Config.Collection.Crates) live in the garage's save, which grants
	-- them itself. Both ways into this function pass here: the host's handler forwards everything
	-- that isn't one of its cash packs, and when the add-on owns ProcessReceipt this IS the handler.
	if GarageService.crateProduct(receiptInfo.ProductId) then
		return GarageService.processReceipt(receiptInfo)
	end
	-- The one-time Starter Pack (Config.Passes.StarterPack): cash + Bolts, nothing random.
	local starter = Config.Passes and Config.Passes.StarterPack
	if EC.Unified and starter and type(starter.productId) == "number" and starter.productId > 0 and receiptInfo.ProductId == starter.productId then
		return grantCashPack(receiptInfo, math.floor(starter.Cash or 0), math.floor(starter.Bolts or 0), true)
	end
	-- Item bundles (Config.Sabotage.Bundles), e.g. 5 Insurance for Robux.
	local bundleItem = bundleByProduct[receiptInfo.ProductId]
	if bundleItem then
		local bundle = SC.Bundles[bundleItem]
		return grantBundle(receiptInfo, Catalog.ById[bundleItem], math.max(1, math.floor(bundle.Count or 1)))
	end
	local packAmount = if EC.Unified then EC.CashPacks[receiptInfo.ProductId] else nil
	if typeof(packAmount) == "number" and packAmount > 0 then
		return grantCashPack(receiptInfo, math.floor(packAmount))
	end
	local item = Catalog.ByProductId[receiptInfo.ProductId]
	if not item then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local key = receiptInfo.PlayerId .. "_" .. receiptInfo.PurchaseId
	if grantedThisSession[key] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end
	-- Roblox can call again for the same receipt while the first call is still yielding on the
	-- DataStore. Without this lock both calls would grant the item. (Same table as cash packs:
	-- a receipt is one or the other, never both.)
	if receiptsInFlight[key] then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	receiptsInFlight[key] = true
	local ok, decision = pcall(grantCatalogReceipt, receiptInfo, item, key)
	receiptsInFlight[key] = nil
	if not ok then
		warn("[RoadRage] Receipt " .. key .. " failed: " .. tostring(decision))
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	return decision
end

--------------------------------------------------------------------------------------------------
-- State for the HUD
--------------------------------------------------------------------------------------------------

-- New-player and spawn protection only, without the sabotage hit counters. For jam pranks (water
-- balloons) that keep their own counters, so a prank never makes anyone immune to real sabotage.
-- Returns a reason the target can't be hit right now, or nil.
function SabotageService.isProtected(target: Player): string?
	if os.clock() - (joinedAt[target] or 0) < NEW_PLAYER_PROTECTION then
		return target.DisplayName .. " just joined - they're protected for a moment"
	end
	if justSpawned(target) then
		return target.DisplayName .. " just spawned - give them a second"
	end
	return nil
end

-- ⚡ Powers (LaserService) use the same guardrails as sabotage: the full reason a player can't be hit
-- right now (new player, just spawned, sheltered in the lobby, just hit, hit too often this minute),
-- or nil...
function SabotageService.protectionFor(target: Player): string?
	return protectionReason(target, os.clock()) or (if justSpawned(target) then target.DisplayName .. " just spawned - give them a second" else nil)
end

-- ...and a power's hit counts toward them (the per-target cap and grace, and isInTheLine, so the
-- victim can't be dodged into a friend's car either).
function SabotageService.recordHit(victim: Player)
	markIncoming(victim, os.clock())
	DataService.bump(victim, "timesSabotaged")
end

-- Ride along (RideService): can't hop into a friend's car to dodge sabotage. True while a sabotage
-- landed on this player in the last `seconds`, or someone still holds a revenge window on them.
function SabotageService.isInTheLine(player: Player, seconds: number): boolean
	local now = os.clock()
	for _, at in incoming[player] or {} do
		if now - at < seconds then
			return true
		end
	end
	for _, r in revenge do
		if r.attackerUserId == player.UserId and r.untilTime > now then
			return true
		end
	end
	return false
end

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
	-- One owner per mode: merged (or OwnProcessReceipt) = this handler; the host script skips its own
	-- in both cases. Otherwise the host's handler owns it and forwards non-cash-pack products here.
	if Config.Monetization.OwnProcessReceipt or EC.Unified then
		MarketplaceService.ProcessReceipt = SabotageService.processReceipt
	end
	if EC.Unified then
		-- Host cash packs that weren't copied into CashPacks would be charged and never granted.
		local hostConfig = ReplicatedStorage:FindFirstChild("RoadRageConfig")
		local ok, host = pcall(function()
			return if hostConfig and hostConfig:IsA("ModuleScript") then require(hostConfig) else nil
		end)
		if ok and type(host) == "table" and type(host.Products) == "table" then
			for productId in host.Products do
				if not EC.CashPacks[productId] then
					warn("[RoadRage] Cash pack " .. tostring(productId) .. " is in RoadRageConfig.Products but not Config.Economy.CashPacks - copy it over or it can't be granted.")
				end
			end
		end
	end
	for productId, id in bundleByProduct do
		if Catalog.ByProductId[productId] or EC.CashPacks[productId] or GarageService.crateProduct(productId) then
			warn("[RoadRage] Config.Sabotage.Bundles." .. id .. " uses product " .. productId .. ", which another product already uses.")
		end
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
