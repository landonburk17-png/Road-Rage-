--!strict
--[[
	ItemLevels: the shared rules of item and boost upgrade levels (Config.ItemLevels; Landon
	2026-12-11: "the max level for all will be 4. Right now the current cooldowns are for the max
	level. Add 15 seconds for every level degraded").

	Used by both sides, so the server's cooldown and the number a device shows are always the same:
	  * ItemLevels.level(player, name): 1..Max, read from the server-set Player attribute
	    RoadRageLevel<Name> (ItemUpgrades keeps it in step with the save). Missing = its start level, so a
	    player whose save hasn't loaded yet gets the longer cooldown, never a free shorter one.
	  * ItemLevels.cooldown(player, name, base): base is the item's own Config number (the top
	    level's); each level below Max adds StepSeconds.
	  * ItemLevels.price(name, toLevel, currency): the cost of reaching toLevel ("bolts" | "cash"),
	    or nil when it isn't sold that way.

	Names: the code names of items ("Shield", "Laser", "Bomb", "Oil", "OilCannon") and boosts ("Siren").
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local IL = Config.ItemLevels

local ItemLevels = {}

ItemLevels.NAMES = { "Shield", "Laser", "Bomb", "Oil", "OilCannon", "Siren" }

function ItemLevels.enabled(): boolean
	return IL ~= nil and IL.Enabled == true
end

function ItemLevels.max(): number
	return if IL then math.max(1, math.floor(IL.Max)) else 1
end

function ItemLevels.known(name: any): boolean
	return type(name) == "string" and table.find(ItemLevels.NAMES, name) ~= nil
end

function ItemLevels.attr(name: string): string
	return "RoadRageLevel" .. name
end

-- The level everyone starts at: the item's own StartAt (the Force Field: 3), else Start.
function ItemLevels.start(name: string?): number
	local top = ItemLevels.max()
	if not IL then
		return top
	end
	local own = if name and IL.StartAt then IL.StartAt[name] else nil
	return math.clamp(math.floor(own or IL.Start or 1), 1, top)
end

-- A saved or attribute value made safe: a whole number from the start level to Max, else the start
-- level (a start level is a floor, so raising one later lifts everyone below it).
function ItemLevels.clamp(value: any, name: string?): number
	local top = ItemLevels.max()
	local start = ItemLevels.start(name)
	if type(value) ~= "number" or value ~= value then
		return start
	end
	return math.clamp(math.floor(value), start, top)
end

-- ⚠️ The playtest switch (Config.ItemLevels.MaxForPlaytest): everyone at max, saves untouched.
function ItemLevels.playtestMax(): boolean
	return IL ~= nil and IL.MaxForPlaytest == true
end

function ItemLevels.level(player: Player, name: string): number
	if not ItemLevels.enabled() or ItemLevels.playtestMax() then
		return ItemLevels.max()
	end
	return ItemLevels.clamp(player:GetAttribute(ItemLevels.attr(name)), name)
end

-- The cooldown in seconds at a given level, from the item's own (top level) number.
function ItemLevels.cooldownAt(level: number, base: number): number
	if not ItemLevels.enabled() then
		return base
	end
	return base + (ItemLevels.max() - ItemLevels.clamp(level)) * math.max(0, IL.StepSeconds or 15)
end

function ItemLevels.cooldown(player: Player, name: string, base: number): number
	return ItemLevels.cooldownAt(ItemLevels.level(player, name), base)
end

-- What reaching `toLevel` costs in "bolts" or "cash", or nil (not sold that way, or no such level).
function ItemLevels.price(name: string, toLevel: number, currency: string): number?
	if not ItemLevels.enabled() or toLevel < 2 or toLevel > ItemLevels.max() then
		return nil
	end
	local row = IL.Prices[name]
	if not row then
		return nil
	end
	local list = if currency == "bolts" then row.Bolts elseif currency == "cash" then row.Cash else nil
	local price = list and list[toLevel - 1]
	if type(price) ~= "number" or price ~= price or price <= 0 then
		return nil
	end
	return math.floor(price)
end

return ItemLevels
