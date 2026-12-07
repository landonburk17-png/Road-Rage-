--!strict
--[[ Copies of a car: condition and the Signature edition (Config.Collection.Copies, docs/CAR_ECONOMY.md).

	A player can hold several copies of one car. Each copy has a `wear` number from 0 (perfect) to 1,
	which falls in one of the condition bands (Factory Fresh ... Beater), and may be a Signature
	edition. This module is the one place that turns random numbers into a copy and a copy into the
	words and colours the book, the plate and the odds sheet show, so the server's roll and the odds a
	player reads can't drift apart.

	Pure: no services, no state. The server draws the random numbers (GarageService) and the save
	keeps only the result (GarageLedger). ]]
local Config = require(script.Parent.Config)

local CP = Config.Collection.Copies

export type Condition = { id: string, label: string, max: number, odds: number, color: Color3 }
-- One copy as the book sees it (GarageService.snapshot sends { uid, car, wear, signature, paid, hold } rows).
-- `paid` = it came from something bought (a crate tier that is sold, the dealership, a contract that
-- held such a copy): what Roblox's paid random items rules look at.
-- `hold` = the time (os.time) until which it can't be traded: it arrived in a trade (shared CarTrading).
export type Copy = { uid: string, car: string, wear: number, signature: boolean, paid: boolean?, hold: number? }

local STEP = 10000 -- wear is kept to four decimals

local Copies = {}

Copies.enabled = CP.Enabled == true and Config.Collection.Enabled == true
Copies.conditions = CP.Conditions :: { Condition }

-- The band a wear value falls in. A wear on a band's edge belongs to the next (worse) band.
function Copies.condition(wear: number): Condition
	for _, band in Copies.conditions do
		if wear < band.max then
			return band
		end
	end
	return Copies.conditions[#Copies.conditions]
end

-- A crate copy's wear from two rolls in [0, 1): the first picks the band by its odds, the second a
-- spot inside it. Rounded down to four decimals and kept inside the band, so the band that was
-- rolled is the band that is shown.
function Copies.rollWear(bandRoll: number, spotRoll: number): number
	local target, sum, low = math.clamp(bandRoll, 0, 1) * 100, 0, 0
	local chosen = Copies.conditions[#Copies.conditions]
	local floor = if #Copies.conditions > 1 then Copies.conditions[#Copies.conditions - 1].max else 0
	for _, band in Copies.conditions do
		sum += band.odds
		if target < sum then
			chosen, floor = band, low
			break
		end
		low = band.max
	end
	local wear = floor + math.clamp(spotRoll, 0, 1) * (chosen.max - floor)
	wear = math.floor(wear * STEP) / STEP
	return math.clamp(wear, floor, chosen.max - 1 / STEP)
end

function Copies.rollSignature(roll: number): boolean
	return roll * 100 < CP.SignatureChance
end

-- A wear value as it is stored: four decimals, 0..1.
function Copies.round(wear: number): number
	if wear ~= wear then
		return CP.DealerWear
	end
	return math.clamp(math.floor(wear * STEP + 0.5) / STEP, 0, 1)
end

-- "⭐ Garage Kept" / "Garage Kept".
function Copies.label(wear: number, signature: boolean?): string
	local text = Copies.condition(wear).label
	return if signature then CP.SignatureMark .. " " .. text else text
end

-- "7.25% wear": the exact number behind the band, for the copies list.
function Copies.wearText(wear: number): string
	return string.format("%.2f%% wear", wear * 100)
end

-- Which of two copies is the better one: a Signature first, then the lower wear. The uid breaks
-- ties so every device and the server agree on a player's "best copy".
function Copies.better(a: Copy, b: Copy): boolean
	if a.signature ~= b.signature then
		return a.signature
	end
	if a.wear ~= b.wear then
		return a.wear < b.wear
	end
	return a.uid < b.uid
end

-- What scrapping a copy pays.
function Copies.scrapValue(rarity: string, signature: boolean?): number
	local base = Config.Collection.Crates.DuplicateCash[rarity] or 0
	return math.floor(base * (if signature then CP.SignatureScrap else 1) + 0.5)
end

-- The snapshot's rows ({ uid, car, wear, signature, paid }) as copies grouped by car, best first.
function Copies.group(rows: any): { [string]: { Copy } }
	local byCar: { [string]: { Copy } } = {}
	if type(rows) ~= "table" then
		return byCar
	end
	for _, row in rows do
		if type(row) == "table" and type(row[1]) == "string" and type(row[2]) == "string" and type(row[3]) == "number" then
			local list = byCar[row[2]]
			if not list then
				list = {}
				byCar[row[2]] = list
			end
			table.insert(list, { uid = row[1], car = row[2], wear = row[3], signature = row[4] == true, paid = row[5] == true,
				hold = if type(row[6]) == "number" then row[6] else nil })
		end
	end
	for _, list in byCar do
		table.sort(list, Copies.better)
	end
	return byCar
end

-- The wear range of each condition, as one line for the odds sheet: "0-7%   ·   7-15%   ·   ...".
function Copies.rangeLine(): string
	local parts, low = {}, 0
	for _, band in Copies.conditions do
		table.insert(parts, string.format("%s %.4g-%.4g%%", band.label, low * 100, band.max * 100))
		low = band.max
	end
	return table.concat(parts, "   ·   ")
end

-- The odds of each condition, as one line for the odds sheet: "Factory Fresh 10%   ·   ...".
function Copies.oddsLine(): string
	local parts = {}
	for _, band in Copies.conditions do
		table.insert(parts, string.format("%s %s%%", band.label, tostring(band.odds)))
	end
	return table.concat(parts, "   ·   ")
end

return Copies
