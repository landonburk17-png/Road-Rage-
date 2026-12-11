--[[
	OilCannonService: the 🛢️ Oil Cannon, the fifth item (Config.Powers.OilCannon; Landon 2026-12-11:
	"an oil cannon item. I want it to be shot exactly like the bomb, but instead of blowing up it just
	puts an oil spill wherever you shoot").

	Owning it works like the others (an Epic CarCatalog row, `power = "OilCannon"`, held as copies:
	crates, the dealership's $6,000, trades, the market, trade-ups), plus the 🎒 ITEMS menu for
	CC.BoltsPrice 🔩 Bolts ("buy", a copy marked and held like the others: Config.Powers.BoltsBought).
	Everyone has it in Studio (EveryoneInStudio) and during the playtest (Powers.EveryoneForPlaytest).
	Player attributes: `RoadRageOilCannon` (may fire, display only) and `RoadRageOilCannonOwned`
	(really holds a copy: the menu's OWNED).

	Remote `OilCannon` (client -> server): ("fire", spot: Vector3). Checked exactly like a 💣 Bomb
	throw (BombService onThrow): ownership, equipped (PowerLoadout), a car of your own (no passengers
	aboard, not in the lobby), the cooldown, the spot within Range of YOUR car on the server, dropped
	onto the ground under it (PowerGuard.groundUnder; nothing to land on = no shot), and a clear lob
	over the top (PowerGuard.clearLine: no shots through a tower or under a bridge deck). Everyone gets
	("fired", { id, from, to, landAt, arc, shooter }) and each device draws the glob of oil flying
	(nothing physical is replicated). At landAt the server puts an ordinary Oil Slick puddle there
	(OilService.spill(owner, spot, "cannon")): the black middle, the slide-only film round it, the
	fling, the spot-on blow-up and every PowerGuard rule are the Oil Slick's (Config.Powers.Oil), and
	the puddle hurts players only while its owner could be hit back. One difference (SpareLandedOn):
	a player's car the shot lands right on wipes out but never blows up, since it had no warning
	(the Bomb gives its victims a 3 s fuse to floor it); lead your target and the car that drives
	into the middle does. A shooter who left before it lands still spills it: NPCs slide on it,
	players don't.

	Pillars: 1 (traffic is the villain: oil the knot of Brake Checkers three cars up), 2 (frenemies:
	lob it in front of the rival who cut you off and watch them pirouette), 4 (the clip: a glob arcs
	over the jam, splat, and the lane ahead turns into a pinball table).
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
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local OilService = require(script.Parent:WaitForChild("OilService")) -- the puddle it leaves
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))
local PowerLoadout = require(script.Parent:WaitForChild("PowerLoadout")) -- the one equipped item

local CC = Config.Powers.OilCannon
local POWER_ID = "OilCannon" -- the CarCatalog row
local NAME = "OilCannon" -- the item's code name (PowerLoadout, ItemLevels, attributes)
local IS_STUDIO = RunService:IsStudio()

local OilCannonService = {}

local remote: RemoteEvent
local fireLimit = RateLimiter.new(math.max(1, CC.FiresPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local readyAt = {} -- [Player] = os.clock() when they may fire again
local inFlight = {} -- [Player] = shots of theirs still in the air (MaxLive)
local nextId = 0

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

-- Its puddles are the Oil Slick's (OilService, OilController), so it needs both switches.
local function enabled(): boolean
	return CC.Enabled == true and Config.Powers.Oil.Enabled == true
end

local function owns(player: Player): boolean
	if (IS_STUDIO and CC.EveryoneInStudio) or Config.Powers.EveryoneForPlaytest == true then
		return true
	end
	return GarageService.owns(player, POWER_ID)
end

local function refreshOwned(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") and player.Parent then
		player:SetAttribute("RoadRageOilCannon", enabled() and owns(player))
		player:SetAttribute("RoadRageOilCannonOwned", GarageService.owns(player, POWER_ID))
	end
end

-- The shot comes down: an Oil Slick puddle where it landed, from whoever fired it.
local function land(player: Player, spot: Vector3)
	local count = inFlight[player]
	if count then
		inFlight[player] = if count > 1 then count - 1 else nil
	end
	OilService.spill(player, spot, "cannon", { spareUnder = CC.SpareLandedOn == true })
end

local function onFire(player: Player, spot: any)
	if typeof(spot) ~= "Vector3" or not fireLimit:allow(player) then
		return
	end
	if spot.X ~= spot.X or spot.Y ~= spot.Y or spot.Z ~= spot.Z or spot.Magnitude > 1e6 then
		return
	end
	if not enabled() or not owns(player) or not PowerLoadout.is(player, NAME) then
		return
	end
	local now = os.clock()
	if (readyAt[player] or 0) > now or LobbyService.isInLobby(player) then
		return -- the client shows the cooldown; a shot inside it is just ignored
	end
	local myCar, myRoot = VehicleService.getVehicle(player)
	if not myCar or not myRoot then
		toast(player, "🛢️ You need to be driving to fire the Oil Cannon")
		return
	end
	if PowerGuard.hasPassengers(player) then
		toast(player, "🛢️ Not while you have passengers aboard")
		return
	end
	if OilService.liveCount(player, "cannon") + (inFlight[player] or 0) >= CC.MaxLive then
		toast(player, "🛢️ Your last spills are still on the road")
		return
	end
	local from = myRoot.Position + Vector3.new(0, 4, 0)
	local flat = Vector3.new(spot.X - myRoot.Position.X, 0, spot.Z - myRoot.Position.Z)
	if flat.Magnitude > CC.Range then
		toast(player, "🛢️ Too far away")
		return
	end
	local landing = PowerGuard.groundUnder(spot)
	if not landing or (landing - myRoot.Position).Magnitude > CC.Range + CC.LandHeight then
		toast(player, "🛢️ Can't hit that spot")
		return
	end
	-- The lob needs a clear path over the top, as the Bomb's does (the client only aims at what the
	-- camera sees, which can be through a gap the glob wouldn't fit).
	local arc = math.max(0, CC.Arc or 18)
	local apex = from:Lerp(landing, 0.5) + Vector3.new(0, arc, 0)
	if not (PowerGuard.clearLine(from, apex, { myCar }) and PowerGuard.clearLine(apex, landing + Vector3.new(0, 1, 0), { myCar })) then
		toast(player, "🛢️ Can't hit that spot")
		return
	end
	readyAt[player] = now + ItemLevels.cooldown(player, NAME, CC.Cooldown)
	nextId += 1
	local flight = math.max(0.1, CC.FlightTime or 0.6)
	PowerGuard.usingPower(player) -- 🛡️ their own Force Field goes
	remote:FireAllClients("fired", {
		id = nextId,
		from = from,
		to = landing,
		landAt = workspace:GetServerTimeNow() + flight,
		arc = arc,
		shooter = player.UserId,
	})
	inFlight[player] = (inFlight[player] or 0) + 1
	task.delay(flight, function()
		local ok, err = pcall(land, player, landing)
		if not ok then
			warn("[RoadRage] Oil Cannon landing failed: " .. tostring(err))
		end
	end)
end

-- 🔩 The ITEMS menu's purchase, as for the other items: Garage.priceFor is the gate, the Bolts are
-- taken, Garage.purchased hands over a dealership copy, refund if not.
local function onBuy(player: Player)
	if not buyLimit:allow(player) then
		return
	end
	local price = CC.BoltsPrice
	if not enabled() or typeof(price) ~= "number" or price ~= price or price <= 0 then
		return
	end
	price = math.floor(price)
	if GarageService.owns(player, POWER_ID) then
		refreshOwned(player)
		toast(player, "🛢️ You already own the Oil Cannon")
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
		toast(player, "🛢️ The Oil Cannon is yours! Equip it here to put it on your HUD")
	else
		DataService.addBolts(player, price) -- a refund, so not earnBolts (no VIP x2)
		toast(player, "🛢️ That didn't go through. Your Bolts are back.")
	end
	refreshOwned(player)
end

function OilCannonService.init()
	remote = Remotes.event("OilCannon")
end

function OilCannonService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any, arg: any)
		if action == "fire" then
			onFire(player, arg)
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
		readyAt[player], inFlight[player] = nil, nil
		-- A shot already in the air still lands (land() runs on its own): NPCs slide on it.
	end)
end

return OilCannonService
