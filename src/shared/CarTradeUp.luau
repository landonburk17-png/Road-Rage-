--!strict
--[[ The trade-up contract's rules (Config.Collection.TradeUp, docs/CAR_ECONOMY.md).

	Hand in `Inputs` copies of one rarity and get one car of the next rarity:
	  * which car   each input gives an equal share of the chance to the cars of the next rarity in
	                ITS OWN set (evenly between them). An input whose set has no such car gives its
	                share to every car of the next rarity. Three Retro Rides cars in five is a 60%
	                chance of a Retro Rides car.
	                A limited car (CarCatalog `crate`) only comes out of a contract through an input
	                of its own set, never through that "every car" share: once its crate has
	                retired, five of the set must go in for one to come out, so there are fewer
	                with every contract.
	  * condition   the average wear of the inputs. No roll.
	  * Signature   only when every input is one.

	`plan` works that out as a list of cars with exact chances, in whole units of 0.0001% that add up
	to exactly 100 (the same rule as CarCatalog.cratePool). The book shows that list before a contract
	can be signed and the server rolls on the same list, so what a player reads is what is rolled
	(Roblox's paid random items policy). Pure: no services, no state. ]]
local Catalog = require(script.Parent.CarCatalog)
local Config = require(script.Parent.Config)
local Copies = require(script.Parent.CarCopies)

local TU = Config.Collection.TradeUp

export type Input = { car: string, wear: number, signature: boolean }
export type Outcome = { car: Catalog.Spec, chance: number } -- chance in percent
export type Plan = {
	rarity: string, -- of the inputs
	next: string, -- of the result
	wear: number,
	signature: boolean,
	outcomes: { Outcome }, -- most likely first
}

local UNITS = 10000 -- units per percent

local TradeUp = {}

TradeUp.enabled = TU.Enabled == true and Copies.enabled
TradeUp.inputs = math.max(2, math.floor(TU.Inputs))

-- Rarity names by rank, and the cars a contract can give, by rarity and by rarity + set.
local byRank: { [number]: string } = {}
for name, row in Catalog.rarities do
	byRank[row.rank] = name
end
local pool: { [string]: { Catalog.Spec } } = {}
local poolBySet: { [string]: { [string]: { Catalog.Spec } } } = {}
for _, car in Catalog.order do
	-- Game-pass exclusives are never a trade-up result (they are sold, not won).
	if not car.passOnly then
		if not car.crate then
			pool[car.rarity] = pool[car.rarity] or {}
			table.insert(pool[car.rarity], car)
		end
		poolBySet[car.rarity] = poolBySet[car.rarity] or {}
		local set = car.set or "" -- (the plain six-car garage has no sets)
		poolBySet[car.rarity][set] = poolBySet[car.rarity][set] or {}
		table.insert(poolBySet[car.rarity][set], car)
	end
end
local function byIdOrder(a: Catalog.Spec, b: Catalog.Spec): boolean
	return a.id < b.id
end
for _, list in pool do
	table.sort(list, byIdOrder)
end
for _, sets in poolBySet do
	for _, list in sets do
		table.sort(list, byIdOrder)
	end
end

-- The rarity one step up, or nil from the top one (or when no car of it can be won).
function TradeUp.nextRarity(rarity: string): string?
	local row = Catalog.rarities[rarity]
	local up = row and byRank[row.rank + 1]
	return if up and pool[up] and #pool[up] > 0 then up else nil
end

-- Whether a copy of this car can go into a contract at all.
function TradeUp.accepts(carId: string): boolean
	local car = Catalog.byId[carId]
	return car ~= nil and not car.passOnly and TradeUp.nextRarity(car.rarity) ~= nil
end

-- What a full contract gives, or nil and why not.
function TradeUp.plan(inputs: { Input }): (Plan?, string?)
	if #inputs ~= TradeUp.inputs then
		return nil, string.format("A contract takes %d cars.", TradeUp.inputs)
	end
	local rarity: string? = nil
	local wear, signature = 0, true
	for _, input in inputs do
		local car = Catalog.byId[input.car]
		if not car or car.passOnly then
			return nil, "That car can't go into a contract."
		end
		if rarity and car.rarity ~= rarity then
			return nil, "Every car in a contract must be the same rarity."
		end
		rarity = car.rarity
		wear += input.wear
		signature = signature and input.signature
	end
	local up = if rarity then TradeUp.nextRarity(rarity) else nil
	if not rarity or not up then
		return nil, "Legendary cars can't be traded up."
	end
	-- Every input hands out the same number of units. When 100% doesn't split evenly between the
	-- inputs, or an input's share between its cars, the units left over go to the first inputs and
	-- the first cars by id, so the total is always exactly 100%.
	local total = 100 * UNITS
	local share, shareExtra = total // #inputs, total % #inputs
	local units: { [string]: number } = {}
	for index, input in inputs do
		local car = Catalog.byId[input.car]
		local cars = poolBySet[up][car.set or ""]
		if not cars or #cars == 0 then
			cars = pool[up]
		end
		local mine = share + (if index <= shareExtra then 1 else 0)
		local each, extra = mine // #cars, mine % #cars
		for position, result in cars do
			units[result.id] = (units[result.id] or 0) + each + (if position <= extra then 1 else 0)
		end
	end
	local outcomes: { Outcome } = {}
	for id, amount in units do
		table.insert(outcomes, { car = Catalog.byId[id], chance = amount / UNITS })
	end
	table.sort(outcomes, function(a, b)
		if a.chance ~= b.chance then
			return a.chance > b.chance
		end
		return a.car.id < b.car.id
	end)
	return {
		rarity = rarity, next = up,
		wear = Copies.round(wear / #inputs), signature = signature,
		outcomes = outcomes,
	}, nil
end

-- The car a roll in [0, 1) lands on. The last entry also catches whatever float rounding leaves over.
function TradeUp.pick(plan: Plan, roll: number): Catalog.Spec
	local target, sum = roll * 100, 0
	for _, outcome in plan.outcomes do
		sum += outcome.chance
		if target < sum then
			return outcome.car
		end
	end
	return plan.outcomes[#plan.outcomes].car
end

return TradeUp
