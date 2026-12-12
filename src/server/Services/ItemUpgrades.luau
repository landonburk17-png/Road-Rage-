--[[
	ItemUpgrades: buying item and boost levels (Config.ItemLevels, shared ItemLevels; Landon
	2026-12-11: "an upgrade system to the items, it will effect the cooldown of it. It will cost bolts
	or cash, and the max level for all will be 4").

	The server decides. Each player's levels live in the save as `profile.itemLevels` ([name] = 2..4;
	a missing name is its start level: Start, or StartAt for the Force Field's 3) and are mirrored to the server-set Player attributes RoadRageLevel<Name>,
	which every power service, JamService's Siren and the client read through ItemLevels.cooldown.
	The table is not in DataService's defaultProfile on purpose: reconcile keeps unknown keys as
	they were saved, so it rides along untouched; this module cleans it on load.

	Remote `ItemUpgrade` (client -> server): (name, currency), currency "bolts" or "cash", from the
	🎒 ITEMS menu's UPGRADE panel. Always one level at a time, to the next level, for the price in
	Config (never a client number). Refused unless: levels are on, the name is known, the player may
	use it (an item: its service's RoadRage<Name> attribute, so the playtest's borrowed items too; a
	boost: Free or RoadRageBoost<Name>Owned), it is below Max, the save loaded from the store (a
	temporary profile would forget the level and keep nothing of the payment), and the wallet pays.
	Cash comes from the merged wallet only (Config.Economy.Unified): with the economies split, cash
	upgrades are off and Bolts still work.

	Pillar 3 (rage is a resource: so is time, and a shorter cooldown is the thing you grind for) and
	the fairness rules: Bolts always work, cash is only faster, and nothing is random.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))

local IL = Config.ItemLevels
local BOOSTS = Config.Boosts or { Order = {} }
local LABELS = { Shield = "🛡️ Force Field", Laser = "🔫 Laser Blaster", Bomb = "💣 Bomb", Oil = "🛢️ Oil Slick", OilCannon = "🛢️ Oil Cannon", Siren = "🚨 Used Police Siren" }

local ItemUpgrades = {}

local remote: RemoteEvent
local limit = RateLimiter.new(math.max(1, (IL and IL.UpgradesPerSecond) or 1), 2)
local busy = {} -- [Player] = true while an upgrade is being paid for

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function commas(n: number): string
	local text = tostring(math.floor(n))
	local changed = 1
	while changed > 0 do
		text, changed = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
	end
	return text
end

local function isBoost(name: string): boolean
	return table.find(BOOSTS.Order or {}, name) ~= nil
end

local function mayUse(player: Player, name: string): boolean
	if isBoost(name) then
		local entry = BOOSTS[name]
		return type(entry) == "table" and (entry.Free == true or player:GetAttribute("RoadRageBoost" .. name .. "Owned") == true)
	end
	return player:GetAttribute("RoadRage" .. name) == true
end

-- The save's levels, cleaned: only known names, whole numbers 1..Max.
local function levelsOf(profile): { [string]: number }
	if type(profile.itemLevels) ~= "table" then
		profile.itemLevels = {}
	end
	local clean = {}
	for name, value in profile.itemLevels do
		if ItemLevels.known(name) and type(value) == "number" and value == value then
			clean[name] = ItemLevels.clamp(value, name)
		end
	end
	profile.itemLevels = clean
	return clean
end

local function publish(player: Player)
	local profile = DataService.get(player)
	if not profile or not player.Parent then
		return
	end
	local levels = levelsOf(profile)
	for _, name in ItemLevels.NAMES do
		player:SetAttribute(ItemLevels.attr(name), ItemLevels.clamp(levels[name], name))
	end
end

local function onUpgrade(player: Player, name: any, currency: any)
	if not limit:allow(player) or busy[player] then
		return
	end
	if not ItemLevels.enabled() or not ItemLevels.known(name) or (currency ~= "bolts" and currency ~= "cash") then
		return
	end
	local label = LABELS[name] or name
	if ItemLevels.playtestMax() then
		toast(player, "⬆️ Everything is max level for the playtest")
		return
	end
	if not mayUse(player, name) then
		toast(player, "⬆️ You don't have " .. label .. " yet")
		return
	end
	local profile = DataService.get(player)
	-- (Studio without DataStore access has no saveable profiles: let upgrades be tried there.)
	if not profile or not (DataService.isSaveable(player) or RunService:IsStudio()) then
		toast(player, "⬆️ Upgrades are paused: your save didn't load. Rejoin to try again.")
		return
	end
	local levels = levelsOf(profile)
	local now = ItemLevels.clamp(levels[name], name)
	if now >= ItemLevels.max() then
		toast(player, label .. " is already max level")
		publish(player)
		return
	end
	local nextLevel = now + 1
	local price = ItemLevels.price(name, nextLevel, currency)
	if not price then
		return
	end
	if currency == "cash" and Config.Economy.Unified ~= true then
		toast(player, "⬆️ Use 🔩 Bolts for upgrades for now")
		return
	end
	busy[player] = true
	local paid = if currency == "bolts" then DataService.spendBolts(player, price) else DataService.spendCash(player, price)
	if not paid then
		busy[player] = nil
		toast(player, if currency == "bolts" then "🔩 Not enough Bolts yet" else "💵 Not enough cash yet")
		return
	end
	levels[name] = nextLevel
	profile.itemLevels = levels
	publish(player)
	busy[player] = nil
	DataService.saveAsync(player)
	local base = 0
	if name == "Siren" then
		base = Config.Jam.EscapeCooldown or 0
	elseif name == "Shield" then
		base = Config.Powers.Shield.Recharge or 0
	elseif Config.Powers[name] then
		base = Config.Powers[name].Cooldown or 0
	end
	local seconds = ItemLevels.cooldownAt(nextLevel, base)
	toast(player, string.format("⬆️ %s is level %d! %s %d s (%s %s)", label, nextLevel,
		if name == "Shield" then "Recharge" else "Cooldown", math.floor(seconds + 0.5),
		if currency == "bolts" then "🔩" else "$", commas(price)))
end

function ItemUpgrades.init()
	remote = Remotes.event("ItemUpgrade")
end

function ItemUpgrades.start()
	remote.OnServerEvent:Connect(function(player: Player, name: any, currency: any)
		onUpgrade(player, name, currency)
	end)
	local function watch(player: Player)
		task.spawn(function()
			local profile = DataService.waitFor(player, 30)
			if profile and player.Parent then
				publish(player)
			end
		end)
	end
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		busy[player] = nil
	end)
end

return ItemUpgrades
