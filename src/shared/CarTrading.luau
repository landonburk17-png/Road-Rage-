--!strict
--[[ Player trading: the rules both sides of the wire share (Config.Collection.Trading,
	docs/CAR_ECONOMY.md).

	Two players in one server swap copies, car for car. The server (GarageTrades) runs the trade and
	the save (GarageLedger) moves the copies; this module holds what the book also needs to know, so
	the screen and the server can't disagree:
	  * whether a copy may go into an offer at all (pass cars never, and a copy that arrived in a
	    trade is on hold for `RelockDays`);
	  * the warnings the confirm screen shows before a player can press CONFIRM (giving a car away
	    for nothing, giving far more than comes back, giving the last copy of a car).

	Pure: no services, no state. ]]
local Catalog = require(script.Parent.CarCatalog)
local Config = require(script.Parent.Config)
local Copies = require(script.Parent.CarCopies)

local TR = Config.Collection.Trading

-- One side's car in a trade, as it is shown: the save's own numbers, never what a client says.
export type Item = { car: string, wear: number, signature: boolean }

local Trading = {}

Trading.enabled = TR.Enabled == true and Copies.enabled
Trading.maxOffer = math.max(1, math.floor(TR.MaxOffer))

-- Cars that can change hands: everything in the collection except game-pass cars, which are never
-- copies in a save (a pass is checked live on every visit).
function Trading.accepts(carId: string): boolean
	local car = Catalog.byId[carId]
	return car ~= nil and car.passOnly ~= true
end

-- Seconds a copy is still on hold (it arrived in a trade), or 0. `hold` is the copy's hold time.
function Trading.holdLeft(hold: number?, now: number): number
	if type(hold) ~= "number" or hold ~= hold then
		return 0
	end
	return math.max(0, math.ceil(hold - now))
end

-- "2d 4h", "5h 12m", "12m": how long a hold still runs.
function Trading.spanText(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	if seconds >= 86400 then
		return string.format("%dd %dh", seconds // 86400, seconds % 86400 // 3600)
	elseif seconds >= 3600 then
		return string.format("%dh %02dm", seconds // 3600, seconds % 3600 // 60)
	end
	return string.format("%dm", math.max(1, math.ceil(seconds / 60)))
end

-- "Sun King (⭐ Factory Fresh)"
function Trading.itemText(item: Item): string
	local car = Catalog.byId[item.car]
	return string.format("%s (%s)", if car then car.label else item.car, Copies.label(item.wear, item.signature))
end

-- A rough worth, only for the warnings below: the dealership-scale value by rarity, a Signature
-- counting double. Players set their own prices; this just catches a trade that is wildly one-sided.
local function worth(items: { Item }): number
	local total = 0
	for _, item in items do
		local car = Catalog.byId[item.car]
		if car then
			total += Copies.scrapValue(car.rarity, item.signature)
		end
	end
	return total
end

--[[ What a player should read before confirming, worst first. `give` and `get` are the two sides as
	this player sees them; `lastOf` lists the cars whose every copy this player is giving away. ]]
function Trading.warnings(give: { Item }, get: { Item }, lastOf: { string }?): { string }
	local out = {}
	if #give > 0 and #get == 0 then
		table.insert(out, "You get NOTHING back. This is a gift.")
	elseif #give > 0 and worth(give) >= worth(get) * 4 then
		table.insert(out, "You're giving far more than you get.")
	end
	-- One line however many cars: the confirm screen has room for three.
	local last = lastOf or {}
	if #last > 0 then
		local names = {}
		for position, carId in last do
			if position > 2 then
				break
			end
			local car = Catalog.byId[carId]
			table.insert(names, if car then car.label else carId)
		end
		local text = table.concat(names, ", ")
		if #last > 2 then
			text ..= string.format(" +%d more", #last - 2)
		end
		table.insert(out, "Your last copy goes: " .. text .. ".")
	end
	return out
end

return Trading
