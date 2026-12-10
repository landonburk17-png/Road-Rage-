--!strict
--[[ Limited crates and when they retire (Config.Collection.Crates, docs/CAR_ECONOMY.md, stage 5).

	A crate tier can be limited in two ways, both written on the tier in Config:
	  exclusive = true        it gives its own cars and nothing else (CarCatalog rows with
	                          `crate = "<tier>"`), and no other tier gives them
	  retires = "YYYY-MM-DD"  from 00:00 UTC that day it is retired

	A retired tier is never sold and never handed out again; crates players still hold can be opened.
	The cars of a retired exclusive tier leave the dealership, so the number of them in the game can
	only go down: by scrapping, and five at a time through trade-ups inside their set. That is what
	gives them a value in a trade.

	Everything here is a pure function of the time it is given, so the server (os.time()) and the book
	(workspace:GetServerTimeNow()) agree, and a server that is running when the day comes changes over
	by itself. Nothing is saved: a crate or a copy is "retired" because of its tier, not a flag. ]]
local Catalog = require(script.Parent.CarCatalog)
local Config = require(script.Parent.Config)

local TIERS = Config.Collection.Crates.Tiers

local Seasons = {}

-- "2027-03-01" -> the second that UTC day starts, or nil when it isn't a date.
local function dayStart(text: any): number?
	if type(text) ~= "string" then
		return nil
	end
	local year, month, day = string.match(text, "^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
	if not year then
		return nil
	end
	local y, m, d = tonumber(year) :: number, tonumber(month) :: number, tonumber(day) :: number
	local read, stamp = pcall(function()
		local at = DateTime.fromUniversalTime(y, m, d)
		-- A day that doesn't exist (02-30) must not quietly become another one.
		local back = at:ToUniversalTime()
		return if back.Year == y and back.Month == m and back.Day == d then at.UnixTimestamp else nil
	end)
	return if read and type(stamp) == "number" then stamp else nil
end

local retiresAt: { [string]: number } = {}
for tierId, tier in TIERS do
	if tier.retires ~= nil then
		local at = dayStart(tier.retires)
		if at then
			retiresAt[tierId] = at
		else
			-- Unreadable means "no date": a typo must not retire a crate players are still earning.
			warn(string.format("[RoadRage] Crate %s: retires = %s is not a YYYY-MM-DD date, so it never retires.", tierId, tostring(tier.retires)))
		end
	end
end

-- Whether a tier has cars of its own (an exclusive tier).
function Seasons.limited(tierId: string): boolean
	local tier = TIERS[tierId]
	return tier ~= nil and tier.exclusive == true
end

-- Whether a tier is switched off for now (`paused = true` in Config): hidden from the CRATES tab,
-- never sold, opened or handed out, its exclusive cars off the dealership. Held crates stay saved.
function Seasons.paused(tierId: string): boolean
	local tier = TIERS[tierId]
	return tier ~= nil and tier.paused == true
end

-- The second a tier retires, or nil when it has no end date.
function Seasons.retiresAt(tierId: string): number?
	return retiresAt[tierId]
end

function Seasons.retired(tierId: string, now: number): boolean
	local at = retiresAt[tierId]
	return at ~= nil and now >= at
end

-- Seconds until a tier retires: nil without an end date, and nil once it has retired.
function Seasons.left(tierId: string, now: number): number?
	local at = retiresAt[tierId]
	return if at and now < at then at - now else nil
end

-- The tier a reward that names `tierId` hands out right now: the tier itself, its `retiredGives`
-- once it has retired, or nil when it has retired and names no live stand-in (the reward is then
-- given without a crate). A paused tier hands out its stand-in the same way.
function Seasons.grants(tierId: string?, now: number): string?
	local id = tierId
	for _ = 1, 8 do -- a stand-in can retire too; 8 hops also ends a loop written by mistake
		local tier = if id then TIERS[id] else nil
		if not id or not tier then
			return nil
		end
		if not Seasons.retired(id, now) and not Seasons.paused(id) then
			return id
		end
		id = tier.retiredGives
	end
	return nil
end

-- The exclusive tier a car belongs to, or nil for a regular car.
function Seasons.tierOf(carId: string): string?
	local car = Catalog.byId[carId]
	return if car then car.crate else nil
end

-- Whether a car is retired: a limited car whose crate has retired (or is paused for now). It is
-- no longer sold.
function Seasons.carRetired(carId: string, now: number): boolean
	local tierId = Seasons.tierOf(carId)
	return tierId ~= nil and (Seasons.retired(tierId, now) or Seasons.paused(tierId))
end

-- "12d 4h", "4h 10m", "9m": how long a limited crate has left, for the book.
function Seasons.leftText(seconds: number): string
	local minutes = math.max(1, math.ceil(seconds / 60))
	if minutes >= 2 * 24 * 60 then
		return string.format("%dd %dh", minutes // 1440, (minutes % 1440) // 60)
	elseif minutes >= 60 then
		return string.format("%dh %dm", minutes // 60, minutes % 60)
	end
	return string.format("%dm", minutes)
end

return Seasons
