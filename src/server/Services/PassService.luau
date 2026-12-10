--[[
	PassService: the game passes and the one-time Starter Pack (Config.Passes; design in
	docs/MONETIZATION.md, Landon 2026-12-04).

	  VIP        x2 🔩 Bolts earned by playing (DataService.earnBolts, never refunds), one free
	             Commuter crate per UTC day (GarageService.grantDaily, once per day across servers),
	             and a gold 👑 plate over your car.
	  ProPaint   unlocks buying the Customize options marked `pass = "ProPaint"` (chrome and gold
	             finishes, rainbow underglow). CustomizeService asks PassService.has.
	  StarterPack  a Developer Product: cash + Bolts once (granted by SabotageService.processReceipt,
	             the game's one ProcessReceipt, through PassService.processReceipt).
	The Showroom exclusive cars are passes too, handled by GarageService (CarCatalog passId).

	  CityPass   unlocks the cities (CityPassService closes them to everyone else).
	While Config.Passes.Only names one pass, every other pass and the Starter Pack count as id 0.

	A pass with id 0 isn't created yet: it is never offered and has() is false. Ownership is asked
	with GetPassOwnershipAsync (Owned = bought, Active = a free trial; both give access) on join and
	after a purchase prompt finishes; the answer sits in a Player attribute `Pass_<key>` so client
	panels can show it (they never decide anything with it).

	Pillar: none directly; it funds the game. Fairness: VIP speeds up the item currency only, and
	every pass-only look is cosmetic. Paid randomness: none (the VIP crate is a free tier's daily gift).
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))

local PS = Config.Passes
local PassService = {}

local owned = {} -- [Player] = { [key] = true }
local known = {} -- [Player] = { [key] = true }: Roblox has answered for this pass at least once
local IS_STUDIO = RunService:IsStudio()
local boughtHere = {} -- [Player] = { [key] = true }: bought in this Studio session (test purchases)

-- In Studio the creator owns every pass of their own game, so Config.Passes.StudioNotOwned passes
-- count as not owned until a test purchase in this session; live servers never hide anything.
local function studioHides(player: Player, key: string): boolean
	local list = PS.StudioNotOwned
	return IS_STUDIO and type(list) == "table" and list[key] == true and not (boughtHere[player] and boughtHere[player][key])
end

local function passId(key: string): number
	-- Config.Passes.Only: while set, that is the one pass on offer (the playtest's City Pass).
	if type(PS.Only) == "string" and key ~= PS.Only then
		return 0
	end
	local pass = PS[key]
	return if type(pass) == "table" and type(pass.id) == "number" then pass.id else 0
end

local function setOwned(player: Player, key: string, has: boolean)
	owned[player] = owned[player] or {}
	local was = owned[player][key] == true
	owned[player][key] = has or nil
	player:SetAttribute("Pass_" .. key, has)
	if key == "VIP" and has ~= was then
		player:SetAttribute("RoadRageVIP", has)
		task.spawn(GarageService.refreshPlate, player) -- the gold plate now, not at the next respawn
	end
	return has and not was
end

-- Asks Roblox, with a couple of retries. Returns (checked, has access).
local function ask(player: Player, id: number): (boolean, boolean)
	for attempt = 1, 3 do
		local ok, ownership = pcall(function()
			return MarketplaceService:GetPassOwnershipAsync(player, id)
		end)
		if ok then
			return true, type(ownership) == "table" and (ownership.Owned == true or ownership.Active == true)
		end
		task.wait(attempt)
	end
	return false, false
end

local function giveVipCrate(player: Player)
	local tier = PS.VIP.DailyCrate
	if type(tier) ~= "string" then
		return
	end
	local granted, gave = false, nil
	for attempt = 1, 3 do
		granted, gave = GarageService.grantDaily(player, "vip", tier)
		if granted or not player.Parent or not PassService.has(player, "VIP") then break end
		task.wait(attempt * 5) -- false is also "already given today": a few cheap retries cover a failed write
	end
	if granted then
		tier = if type(gave) == "string" then gave else tier -- a retired tier's stand-in
		local label = Config.Collection.Crates.Tiers[tier] and Config.Collection.Crates.Tiers[tier].label or "crate"
		Remotes.event("Effect"):FireClient(player, "Toast", { text = "👑 VIP daily gift: a free " .. label .. "! Open it in the GARAGE." })
	end
end

local check
function check(player: Player, key: string)
	local id = passId(key)
	if id <= 0 or not player.Parent then
		return
	end
	local checked, has = ask(player, id)
	if not player.Parent then
		return
	end
	if not checked then
		-- Roblox didn't answer: ask again later (the City Pass decides where a player may drive, so a
		-- buyer must not stay locked out for the session over one failed call).
		task.delay(30, function()
			if player.Parent and not PassService.has(player, key) then
				check(player, key)
			end
		end)
		return
	end
	known[player] = known[player] or {}
	known[player][key] = true
	has = has and not studioHides(player, key)
	setOwned(player, key, has)
	if key == "VIP" and has then
		task.spawn(giveVipCrate, player)
	end
end

-- True when the player has this pass (bought or on a free trial). False for a pass not created yet.
function PassService.has(player: Player, key: string): boolean
	return passId(key) > 0 and owned[player] ~= nil and owned[player][key] == true
end

-- Whether Roblox has answered for this player and pass yet (false while unknown: callers that
-- punish a missing pass, like the City Pass patrol, wait for an answer).
function PassService.isKnown(player: Player, key: string): boolean
	return known[player] ~= nil and known[player][key] == true or PassService.has(player, key)
end

-- Whether a pass is live (has an id), so Customize knows to gate its options.
function PassService.isLive(key: string): boolean
	return passId(key) > 0
end

function PassService.passId(key: string): number
	return passId(key)
end

-- The Starter Pack's developer product id, or 0.
function PassService.starterProductId(): number
	local sp = PS.StarterPack
	if type(PS.Only) == "string" and PS.Only ~= "StarterPack" then
		return 0 -- (Config.Passes.Only: one offer at a time)
	end
	return if type(sp) == "table" and type(sp.productId) == "number" then sp.productId else 0
end

function PassService.init()
	DataService.setBoltsMultiplier(function(player)
		return if PassService.has(player, "VIP") then PS.VIP.BoltsMultiplier or 1 else 1
	end)
end

function PassService.start()
	local function joined(player: Player)
		task.spawn(function()
			local profile = DataService.waitFor(player, 20)
			if profile and player.Parent then
				player:SetAttribute("StarterPackBought", profile.starterPack == true)
			end
		end)
		for key in PS do
			if key ~= "StarterPack" then
				task.spawn(check, player, key)
			end
		end
	end
	Players.PlayerAdded:Connect(joined)
	for _, player in Players:GetPlayers() do
		joined(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		owned[player] = nil
		known[player] = nil
		boughtHere[player] = nil
	end)
	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, id, purchased)
		if not purchased then
			return
		end
		for key in PS do
			if key ~= "StarterPack" and passId(key) == id then
				-- This signal comes from Roblox on the server, not from the client: give access now (a
				-- paying player shouldn't wait on another web call), then ask what they really have.
				if IS_STUDIO then
					boughtHere[player] = boughtHere[player] or {}
					boughtHere[player][key] = true
				end
				if setOwned(player, key, true) and key == "VIP" then
					task.spawn(giveVipCrate, player)
				end
				task.spawn(check, player, key) -- also fires for a trial: ask what they really have
			end
		end
	end)
	-- A day rolling over while a VIP plays: the next day's crate.
	task.spawn(function()
		local day = os.time() // 86400
		while true do
			task.wait(30)
			local now = os.time() // 86400
			if now ~= day then
				day = now
				for _, player in Players:GetPlayers() do
					if PassService.has(player, "VIP") then
						task.spawn(giveVipCrate, player)
					end
				end
			end
		end
	end)
end

return PassService
