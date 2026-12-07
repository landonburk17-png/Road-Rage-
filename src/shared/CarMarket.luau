--!strict
--[[ The Cash market: the rules both sides of the wire share (Config.Collection.Market,
	docs/CAR_ECONOMY.md stage 4).

	A player lists one copy for a fixed cash price; another player buys exactly that copy. The server
	(GarageMarket) runs it and the save (GarageLedger) moves the copy and the cash it owes; this
	module holds what the book also needs to know, so the screen and the server can't disagree:
	the price limits of a car, the fee, and what the seller is paid.

	Pure: no services, no state. ]]
local Catalog = require(script.Parent.CarCatalog)
local Config = require(script.Parent.Config)
local Copies = require(script.Parent.CarCopies)
local Trading = require(script.Parent.CarTrading)

local MK = Config.Collection.Market

local Market = {}

-- Selling a car is trading a paid item, so the market is only there when trading is.
Market.enabled = MK.Enabled == true and Copies.enabled and Trading.enabled
Market.maxListings = math.max(1, math.floor(MK.MaxListings))
Market.feePercent = math.clamp(MK.FeePercent, 0, 90)
Market.lifetime = math.max(1, MK.ListingDays) * 86400 -- seconds a listing stays up

-- Cars that can be listed: the ones that can be traded (never a game-pass car).
function Market.accepts(carId: string): boolean
	return Trading.accepts(carId)
end

-- The lowest and highest price this copy may be listed for, or nil for a car that can't be sold.
function Market.limits(carId: string, signature: boolean?): (number?, number?)
	local car = Catalog.byId[carId]
	if not car or not Market.accepts(carId) then
		return nil, nil
	end
	local low, high = MK.PriceMin[car.rarity], MK.PriceMax[car.rarity]
	if type(low) ~= "number" or type(high) ~= "number" then
		return nil, nil
	end
	if signature == true then
		high *= math.max(1, MK.SignatureMax)
	end
	low, high = math.floor(low), math.floor(high)
	return math.max(1, low), math.max(low, high)
end

-- Prices move in round steps ($10 under $1,000, then $50, $100 and $500). The book's - and +
-- buttons use them, and the server takes no other price: an odd price ($1,237) would be a way to
-- mark a listing for a friend to find, and listings are meant to be anonymous.
function Market.step(price: number): number
	return if price < 1000 then 10 elseif price < 5000 then 50 elseif price < 20000 then 100 else 500
end

-- The nearest price on a step, kept inside the limits.
function Market.snap(price: number, low: number, high: number): number
	price = math.clamp(price, low, high)
	local step = Market.step(price)
	return math.clamp(math.floor(price / step + 0.5) * step, low, high)
end

-- A price as the server takes it: a whole number on a step inside the car's limits, or nil.
function Market.price(carId: string, signature: boolean?, value: any): number?
	if type(value) ~= "number" or value ~= value then
		return nil
	end
	local low, high = Market.limits(carId, signature)
	if not low or not high then
		return nil
	end
	local price = math.floor(value)
	if price ~= value or price < low or price > high or Market.snap(price, low, high) ~= price then
		return nil
	end
	return price
end

-- What a sale at `price` costs the seller, and what they are paid. The fee is never under $1.
function Market.fee(price: number): number
	return math.clamp(math.floor(price * Market.feePercent / 100 + 0.5), 1, math.max(1, price))
end

function Market.net(price: number): number
	return math.max(0, price - Market.fee(price))
end

return Market
