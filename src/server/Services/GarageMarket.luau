--[[ The Cash market: players list copies of cars for a fixed cash price, and any player on any
	server can buy one (Config.Collection.Market, shared CarMarket, docs/CAR_ECONOMY.md stage 4).
	GarageService owns the sessions and the saves; this module runs the market on top of them and is
	handed what it needs with `Market.init`, the way GarageTrades is.

	Where things live:
	  * The listed copy waits in its SELLER's save (GarageLedger `listings`). That save is the one
	    truth about a listing: whether it is still for sale, and who bought it.
	  * The INDEX is one MemoryStoreSortedMap for the whole game: listing id -> { seller, car, wear,
	    edition, runs out }, sorted by price. It only tells servers what to show. It may be late or
	    wrong, so nothing is decided from it: a purchase always asks the seller's save. Entries
	    expire by themselves when the listing runs out. (In Studio, when MemoryStore can't be
	    reached, a table in this server stands in, so the flow can be play-tested.)
	  * Recent sale prices per car are a small DataStore list, written after a sale. Display only.

	A purchase (GarageLedger "The Cash market"): the buyer's cash is taken, their save notes the
	purchase, ONE write to the seller's save decides it, then the buyer's save takes the copy and
	the seller's note is cleared. If a step can't be confirmed nothing is guessed: the seller's
	save is asked (`settle`) and the buyer gets the copy or their cash, whichever it says. A server
	that dies in the middle leaves the buyer's note; whichever server loads that save next settles it.

	Rules it keeps:
	  * Roblox: cars are paid items, so listing and buying need PolicyService
	    IsPaidItemTradingAllowed (GarageService's `s.tradeOk`; unknown = no). Buying is a fixed
	    price for an exact copy, so nothing here is random. Listings are anonymous and carry no
	    text a player wrote. Cash only ever buys things inside the game: there is no cash-out.
	  * Guards: trading's account age and playtime, a price floor and ceiling per rarity, a fee, a
	    cap on listings, a daily cap on purchases, and a hold on a bought copy (Trading.RelockDays).
	  * A copy in a live trade offer, on hold, or the last copy of the car being driven can't be listed. ]]
local DataStoreService = game:GetService("DataStoreService")
local MemoryStoreService = game:GetService("MemoryStoreService")
local RS = game:GetService("ReplicatedStorage")
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies)
local Rules = require(RS.RoadRage.CarMarket)
local Trading = require(RS.RoadRage.CarTrading)
local Ledger = require(script.Parent.GarageLedger)

local CC = Config.Collection
local MK = CC.Market
local TR = CC.Trading
local CP = CC.Copies
local DAY = 86400
local MAX_PENDING = math.max(1, MK.MaxPending) -- purchases one save may have in flight
local REINDEX_SECONDS = 600 -- how often a session puts its listings on the index again, in case a row was lost
local PAGE = 200 -- the most MemoryStore hands over in one range read

local Market = {}
--[[ What GarageService hands over:
	sessions            [Player] = session
	write(player, s, operation) -> saved, record, result    the one way a session's save is written
	update(userId, fn) -> ok, value     a write to ANY save: fn(record) returns (changed, value)
	usable(s), seconds(s)               the save loaded; total active playtime
	changed(player)                     resend the player's garage state
	notify(player, text)                a toast
	uid()                               a new id
	copyCount(s, carId?)                copies the session holds
	offered(player, uid)                the copy is in the player's live trade offer
	spend(player, amount) -> bool, refund(player, amount)   the host's cash wallet
	money(amount)                       "$1,200"
	studio                              running in Studio ]]
local ctx = nil

local map = nil -- the index, or nil when MemoryStore can't be reached
local localRows = {} -- [listing id] = row: Studio's stand-in for the index
-- What this server last read of the index: [listing id] = { lid, car, price, wear, sig, seller, x }.
local board = { at = -math.huge, rows = {}, reading = false }
local sales = {} -- [car id] = { at = os.clock(), rows = { { t, p, w, s } } }: recent sale prices
local salesStore = nil
local active = {} -- [purchase id] = true while this server is running that purchase
local settling = {} -- [purchase id] = true while it is being settled
local running = 0 -- purchases and give-backs in flight here (Market.busy)

local function today()
	return os.time() // DAY
end

local function retry(fn)
	for attempt = 1, 2 do
		local worked, a, b = pcall(fn)
		if worked then return true, a, b end
		if attempt < 2 then task.wait(0.5) end
	end
	return false, nil, nil
end

local function buysToday(s)
	local t = s.market
	return if t.buyDay >= today() then t.buyDayCount else 0
end

-- Bumps the player's market state and has the host resend it. `view` = true also sends the front
-- page and the car they are looking at again, from what this server knows now (after their own
-- listing, cancel or purchase changed it).
local function touch(player, view)
	local s = ctx.sessions[player]
	if s and s.market and not s.leftAt then
		local t = s.market
		if view then
			t.sendBoard = true
			t.sendBrowse = t.viewing
		end
		t.rev += 1
		ctx.changed(player)
	end
end

-- Why this player can't use the market right now, in words for them, or nil. The same gates as
-- trading: selling a car to another player is trading a paid item.
local function blocked(player, s)
	if not ctx.usable(s) then
		return "Your garage didn't load this visit, so the market is off. Rejoin to try again."
	end
	if not s.policyKnown then return "Checking whether the market is available for your account…" end
	if s.tradeOk ~= true then return "The market isn't available for your account." end
	if not (ctx.studio and TR.StudioSkipGuards) then
		if player.AccountAge < TR.MinAccountAgeDays then
			return string.format("The market opens when your Roblox account is %d days old.", TR.MinAccountAgeDays)
		end
		local left = TR.MinPlayMinutes * 60 - ctx.seconds(s)
		if left > 0 then
			local minutes = math.ceil(left / 60)
			return string.format("Play %d more minute%s to unlock the market.", minutes, if minutes == 1 then "" else "s")
		end
	end
	return nil
end

local function carLabel(carId)
	local car = Catalog.byId[carId]
	return if car then car.label else "car"
end

--------------------------------------------------------------------------------------------------
-- The index
--------------------------------------------------------------------------------------------------

-- One index entry as a row, or nil when it isn't one (or has run out).
local function rowOf(lid, value, price)
	if type(lid) ~= "string" or type(value) ~= "table" or type(price) ~= "number" then return nil end
	local seller, carId, wear, sig, expires = value[1], value[2], value[3], value[4], value[5]
	if type(seller) ~= "number" or type(carId) ~= "string" or type(wear) ~= "number" or type(expires) ~= "number" then return nil end
	if expires <= os.time() or not Catalog.byId[carId] then return nil end
	return { lid = lid, car = carId, price = price, wear = wear, sig = sig == 1, seller = seller, x = expires }
end

local function indexPut(row)
	local ttl = math.max(1, row.x - os.time())
	local stored = false
	if map then
		stored = retry(function()
			-- Four decimals of wear are plenty for the screen (the save keeps the real number), and
			-- every byte counts against the game's MemoryStore quota.
			map:SetAsync(row.lid, { row.seller, row.car, math.floor(row.wear * 10000 + 0.5) / 10000, if row.sig then 1 else 0, row.x }, ttl, row.price)
			return true
		end)
	end
	if not stored and ctx.studio then
		localRows[row.lid] = row
		stored = true
	end
	if stored then board.rows[row.lid] = row end
	return stored
end

local function indexRemove(lid)
	localRows[lid] = nil
	board.rows[lid] = nil
	if map then
		pcall(function() map:RemoveAsync(lid) end)
	end
end

-- The entry for one listing: (row or nil, whether the index could be read).
local function indexGet(lid)
	local here = localRows[lid]
	if here then
		return if here.x > os.time() then here else nil, true
	end
	if not map then return nil, ctx.studio end
	local worked, value, price = retry(function()
		return map:GetAsync(lid)
	end)
	if not worked then return nil, false end
	return rowOf(lid, value, price), true
end

-- Reads the whole index again when what this server has is older than BoardSeconds. Yields.
local function readBoard()
	local waited = 0
	while board.reading and waited < 5 do waited += task.wait(0.1) end
	if board.reading or os.clock() - board.at < MK.BoardSeconds then return end
	board.reading = true
	local rows, complete = {}, true
	local ran, err = pcall(function()
		if map then
			local bound, read = nil, 0
			-- Every listing read costs a request unit, so never more than the market can hold.
			while read < MK.BoardMax do
				local want = math.min(PAGE, MK.BoardMax - read)
				local worked, items = retry(function()
					return map:GetRangeAsync(Enum.SortDirection.Ascending, want, bound)
				end)
				if not worked or type(items) ~= "table" then
					complete = false
					break
				end
				for _, item in items do
					local row = rowOf(item.key, item.value, item.sortKey)
					if row then rows[row.lid] = row end
				end
				read += #items
				if #items < want then break end
				local last = items[#items]
				bound = { key = last.key, sortKey = last.sortKey }
			end
		end
		local now = os.time()
		for lid, row in localRows do
			if row.x > now then rows[lid] = row else localRows[lid] = nil end
		end
	end)
	if ran and complete then
		board.rows, board.at = rows, os.clock()
	else
		-- Keep what there was and look again in ten seconds.
		board.at = os.clock() - MK.BoardSeconds + 10
		if not ran then warn("[RoadRage] Market: reading the listings failed: " .. tostring(err)) end
	end
	board.reading = false
end

-- The front page: for every car with a listing, the lowest price and how many there are.
local function boardRows()
	local byCar, now = {}, os.time()
	for _, row in board.rows do
		if row.x > now then
			local entry = byCar[row.car]
			if not entry then
				entry = { row.car, row.price, 0 }
				byCar[row.car] = entry
			end
			entry[2] = math.min(entry[2], row.price)
			entry[3] += 1
		end
	end
	local list = {}
	for _, entry in byCar do table.insert(list, entry) end
	table.sort(list, function(a, b) return a[1] < b[1] end)
	return list
end

-- One car's cheapest listings as the book shows them: { lid, price, wear, Signature, mine }.
-- Never who is selling.
local function browseRows(player, carId)
	local list, now = {}, os.time()
	for _, row in board.rows do
		if row.car == carId and row.x > now then table.insert(list, row) end
	end
	table.sort(list, function(a, b)
		if a.price ~= b.price then return a.price < b.price end
		return a.lid < b.lid
	end)
	local out = {}
	for position, row in list do
		if position > MK.BrowseRows then break end
		table.insert(out, { row.lid, row.price, row.wear, row.sig, row.seller == player.UserId })
	end
	return out, #list
end

--------------------------------------------------------------------------------------------------
-- Recent sale prices (display only)
--------------------------------------------------------------------------------------------------

local function freshSales(list, now)
	local out = {}
	if type(list) == "table" then
		for _, row in list do
			if #out >= MK.SalesKept then break end
			if type(row) == "table" and type(row.t) == "number" and type(row.p) == "number" and row.t >= now - MK.SalesDays * DAY then
				table.insert(out, { t = row.t, p = row.p, w = if type(row.w) == "number" then row.w else 0, s = row.s == true })
			end
		end
	end
	return out
end

-- Reads a car's recent sales (cached a minute). Yields.
local function readSales(carId)
	local cached = sales[carId]
	if cached and os.clock() - cached.at < MK.SalesSeconds then return end
	sales[carId] = { at = os.clock(), rows = if cached then cached.rows else {} }
	if not salesStore then return end
	local worked, list = pcall(function()
		return salesStore:GetAsync(carId)
	end)
	if worked then sales[carId] = { at = os.clock(), rows = freshSales(list, os.time()) } end
end

local function recordSale(carId, price, wear, signature)
	local row, now = { t = os.time(), p = price, w = wear, s = signature == true or nil }, os.time()
	local cached = sales[carId]
	if cached then
		table.insert(cached.rows, 1, { t = row.t, p = price, w = wear, s = signature == true })
		cached.rows = freshSales(cached.rows, now)
	end
	if not salesStore then return end
	local worked, err = pcall(function()
		salesStore:UpdateAsync(carId, function(old)
			local list = { row }
			for _, kept in freshSales(old, now) do
				if #list >= MK.SalesKept then break end
				table.insert(list, { t = kept.t, p = kept.p, w = kept.w, s = kept.s or nil })
			end
			return list
		end)
	end)
	if not worked then warn("[RoadRage] Market: a sale price wasn't recorded: " .. tostring(err)) end
end

--------------------------------------------------------------------------------------------------
-- Listing and cancelling
--------------------------------------------------------------------------------------------------

local LIST_REFUSALS = {
	gone = "That car changed or left your garage.",
	hold = "That car is still on hold.",
	bound = "That car was a gift from the game and stays in your garage: it can't be traded, sold or scrapped.",
	driving = "You're driving your only copy of that car. Switch cars first.",
	max = "You have too many cars listed. Take one down first.",
}

local function list(player, s, uid, wanted)
	local t = s.market
	local item = s.items[uid]
	if not item then
		return if s.mints[uid] then "That car is still being delivered. Try again in a moment." else "You don't have that copy any more."
	end
	local label = carLabel(item.c)
	if not Rules.accepts(item.c) then return "That car can't be sold." end
	if item.b then return "That car was a gift from the game and stays in your garage: it can't be traded, sold or scrapped." end -- the owner's free copies (OwnerGrant)
	local now = os.time()
	local hold = Trading.holdLeft(item.h, now)
	if hold > 0 then
		if item.o == "bolts" then
			return string.format("That %s is on hold for %s more. Powers bought with Bolts can be sold a week after you buy them.", label, Trading.spanText(hold))
		end
		return string.format("That %s is on hold for %s more. It arrived in a trade or from the market.", label, Trading.spanText(hold))
	end
	if ctx.offered(player, uid) then return "That car is in your trade offer. Take it out first." end
	if s.selected == item.c and ctx.copyCount(s, item.c) <= 1 then
		return string.format("You're driving your only %s. Switch cars first.", label)
	end
	local price = Rules.price(item.c, item.s == true, wanted)
	if not price then
		local low, high = Rules.limits(item.c, item.s == true)
		if not low then return "That car can't be sold." end
		return string.format("Price it between %s and %s.", ctx.money(low), ctx.money(high))
	end
	-- 🔩 A power bought with Bolts asks at most its dealership price (Config.Powers.BoltsBought), so
	-- Bolts never turn into more cash than the car costs.
	if item.o == "bolts" then
		local car = Catalog.byId[item.c]
		local share = (Config.Powers and Config.Powers.BoltsBought and Config.Powers.BoltsBought.MaxPriceShare) or 1
		local dealer = car and (car.price or Config.Collection.Dealership.Price[car.rarity])
		local cap = dealer and math.floor(dealer * share)
		if cap and price > cap then
			return string.format("Powers bought with Bolts sell for at most %s.", ctx.money(cap))
		end
	end
	if #t.mine >= Rules.maxListings then
		return string.format("You have %d cars listed. Take one down first.", #t.mine)
	end
	-- The index has room for only so many listings in the whole game (Config: BoardMax). This
	-- server's count can be a few minutes old, which is close enough.
	readBoard()
	local live = 0
	for _, row in board.rows do
		if row.x > now then live += 1 end
	end
	if live >= MK.BoardMax then return "The market is full right now. Try again later." end
	local lid, expires = ctx.uid(), now + Rules.lifetime
	local expected = { c = item.c, w = item.w, s = item.s == true }
	-- Garage.equip refuses this car until the write is back. A trade swap may hold the same flag:
	-- only the one that set it clears it.
	local flagged = not s.leaving[item.c]
	if flagged then s.leaving[item.c] = true end
	-- Market.sync runs inside the write and would put the new listing on the index by itself, a
	-- second time and maybe after it has sold: this call does it, below.
	t.indexed[lid] = true
	local ran, saved, _, out = pcall(ctx.write, player, s, function(record)
		return Ledger.marketList(record, lid, uid, expected, { price = price, now = now, expires = expires, max = Rules.maxListings })
	end)
	if flagged then s.leaving[item.c] = nil end
	if not ran then
		t.indexed[lid] = nil
		error(saved, 0)
	end
	if not saved or type(out) ~= "table" then
		t.indexed[lid] = nil -- if the write did land, the next sync puts it on the index
		return "Couldn't list that car. Try again."
	end
	if not out.ok then
		t.indexed[lid] = nil
		ctx.changed(player)
		return LIST_REFUSALS[out.why] or "That car can't be listed right now."
	end
	local row = { lid = lid, car = item.c, price = price, wear = item.w, sig = item.s == true, seller = player.UserId, x = expires }
	if not indexPut(row) then
		-- Nobody could see it: take it down again. If even that fails it stays listed in the save
		-- and Market.sync puts it on the index later.
		t.indexed[lid] = nil
		local back = ctx.write(player, s, function(record)
			return Ledger.marketCancel(record, lid)
		end)
		touch(player, true)
		return if back then "The market is busy right now. Your car is back in your garage."
			else "The market is busy right now. Your car will show up there in a minute."
	end
	touch(player, true)
	return string.format("💰 %s listed for %s. You get %s when it sells.", label, ctx.money(price), ctx.money(Rules.net(price)))
end

local function cancel(player, s, lid)
	-- Only the player's own listings, as their save last showed them. Listing ids are on every
	-- buyer's screen: without this, anyone could take anyone's listing off the index (and spend a
	-- save write doing it).
	local own = false
	for _, row in s.market.mine do
		if row.lid == lid then own = true end
	end
	if not own then
		touch(player, true)
		return "That listing isn't up any more."
	end
	local saved, _, out = ctx.write(player, s, function(record)
		return Ledger.marketCancel(record, lid)
	end)
	if not saved or type(out) ~= "table" then return "Couldn't take that listing down. Try again." end
	if out.ok or out.gone then indexRemove(lid) end
	touch(player, true)
	if out.gone then return "That listing isn't up any more." end
	if not out.ok then return "That listing can't be taken down right now." end
	return string.format("%s is back in your garage.", carLabel(out.c))
end

--------------------------------------------------------------------------------------------------
-- Buying
--------------------------------------------------------------------------------------------------

-- Step 3 and the ack: the copy the seller's save handed over arrives in the buyer's. Returns the
-- ledger's answer when the buyer's save is known to have let go of the purchase, else nil.
local function take(player, s, bid, lid, sellerId, copy)
	local uid = ctx.uid()
	local options = { now = os.time(), relock = TR.RelockDays * DAY, logSize = MK.LogSize }
	local saved, _, out = ctx.write(player, s, function(record)
		return Ledger.marketBuyTake(record, bid, copy, uid, options)
	end)
	if saved and type(out) == "table" and (out.ok or out.gone) then
		-- This save has the car: the seller's note has nothing left to say.
		ctx.update(sellerId, function(record)
			return Ledger.marketAck(record, lid, bid), nil
		end)
		return out
	end
	return nil
end

-- The purchase is void: the cash comes back through the save (`owed`, paid by the write itself).
local function refund(player, s, bid)
	local now = os.time()
	local saved, _, out = ctx.write(player, s, function(record)
		return Ledger.marketBuyRefund(record, bid, now)
	end)
	return saved and type(out) == "table" and (out.ok or out.gone)
end

--[[ The cash of a purchase that never reached the seller's save goes back through the BUYER's save
	(`owed`), exactly once, whether or not the purchase's note was written (Ledger.marketBuyBack).
	Never straight to the wallet when the note's fate isn't known: a note that did land would pay it
	a second time on the next server. Keeps trying for a while, also after the player has left
	(then with a plain write to their save: the cash is theirs on their next visit). Yields. ]]
local function giveBack(player, s, bid, price)
	local now = os.time()
	for attempt = 1, 5 do
		local done = false
		if ctx.sessions[player] == s then
			local saved, _, out = ctx.write(player, s, function(record)
				return Ledger.marketBuyBack(record, bid, price, now)
			end)
			done = saved and type(out) == "table" and out.ok == true
		else
			local worked, out = ctx.update(player.UserId, function(record)
				local result = Ledger.marketBuyBack(record, bid, price, now)
				return result.ok == true and not result.again, result
			end)
			done = worked and type(out) == "table" and out.ok == true
		end
		if done then return true end
		task.wait(attempt * 2)
	end
	warn(string.format("[RoadRage] Market: purchase %s by %d never began, and its %d cash couldn't be put back in their save.",
		bid, player.UserId, price))
	return false
end

-- Runs giveBack on its own thread, counted so a closing server waits for it (Market.busy).
local function giveBackSoon(player, s, bid, price)
	local t = s.market
	t.unsure[bid] = true
	running += 1
	task.spawn(function()
		local ran, back = pcall(giveBack, player, s, bid, price)
		running -= 1
		t.unsure[bid] = nil
		if not ran then warn("[RoadRage] Market: giving back purchase " .. bid .. " failed: " .. tostring(back)) end
		if ran and back then touch(player, true) end
	end)
end

--[[ Brings one buyer's save in line with what the seller's save says about purchase `bid`:
	done -> the copy arrives and the seller's note is cleared; void -> the cash is owed back;
	wait -> the listing is still up and the purchase is young: nothing yet.
	The only place a purchase that wasn't finished by the server that began it is ever ended.
	Returns the verdict ("wait" on any doubt). ]]
local function settle(player, s, bid, note)
	if settling[bid] or active[bid] then return "wait" end
	settling[bid] = true
	local verdict = "wait"
	local ran, err = pcall(function()
		if type(note.lid) ~= "string" or type(note.s) ~= "number" then return end
		local now = os.time()
		local read, value = ctx.update(note.s, function(record)
			local said, changed, copy = Ledger.marketVerdict(record, note.lid, bid, now, note.t, MK.StaleSeconds)
			return changed, { said = said, copy = copy }
		end)
		if not read or type(value) ~= "table" then return end
		if value.said == "done" then
			local out = take(player, s, bid, note.lid, note.s, value.copy)
			if out and out.ok and not s.leftAt then
				ctx.notify(player, string.format("💰 Your %s from the market has arrived.", carLabel(out.c)))
			end
			verdict = if out then "done" else "wait"
		elseif value.said == "void" then
			verdict = if refund(player, s, bid) then "void" else "wait"
			if verdict == "void" and not s.leftAt then
				ctx.notify(player, string.format("That %s was gone before your purchase went through. Your cash is back.", carLabel(note.c)))
			end
		end
	end)
	settling[bid] = nil
	if not ran then warn("[RoadRage] Market: settling purchase " .. bid .. " failed: " .. tostring(err)) end
	return verdict
end

local BUY_REFUSALS = {
	pending = "Your last purchase is still being finished. Try again in a moment.",
	daily = "You've bought all you can today. Come back tomorrow.",
	full = "Your garage is full. Scrap or sell a car first.",
}

-- Everything after the cash was taken. Returns the message for the buyer.
local function purchase(player, s, row, bid, progress)
	local note = { lid = row.lid, s = row.seller, p = row.price, c = row.car, t = os.time() }
	local limits = { day = today(), daily = MK.DailyBuys, cap = CP.MaxCopies, pending = MAX_PENDING }
	-- Step 1: the buyer's save notes the purchase.
	local noted = nil
	for attempt = 1, 3 do
		local saved, _, out = ctx.write(player, s, function(record)
			return Ledger.marketBuyNote(record, bid, note, limits)
		end)
		if saved and type(out) == "table" then
			noted = out
			break
		end
		if attempt < 3 then task.wait(attempt) end
	end
	if not noted then
		-- Whether the note landed isn't known: the cash comes back through the save, once.
		progress.back = true
		giveBackSoon(player, s, bid, row.price)
		return "Couldn't reach your garage. Your cash will be back in a moment."
	end
	if not noted.ok then
		-- Refused, so there is no note. The wallet takes the cash back at once, unless the player
		-- has left and it may already be saved: then it waits for them in their garage's save.
		progress.back = true
		if ctx.sessions[player] == s and not s.leftAt then
			ctx.refund(player, row.price)
		else
			giveBackSoon(player, s, bid, row.price)
		end
		return BUY_REFUSALS[noted.why] or "That purchase can't be made right now. Your cash was refunded."
	end
	progress.noted = true
	-- Step 2: the seller's save decides.
	local fee, now = Rules.fee(row.price), os.time()
	local worked, sale = ctx.update(row.seller, function(record)
		local result = Ledger.marketSell(record, row.lid, bid, {
			buyer = player.UserId, price = row.price, fee = fee, now = now, logSize = MK.LogSize,
		})
		return result.ok == true and not result.again, result
	end)
	if not worked or type(sale) ~= "table" then
		-- Not known. The seller's save will say: have this save written soon, and Market.sync asks.
		s.dirty = true
		return "Your purchase is being finished. The car, or your cash, will be with you in a moment."
	end
	if not sale.ok then
		-- Sold, taken down or run out: the row is stale. (A price the save disagrees with means a
		-- wrong row too; the seller's session puts the right one back within ten minutes.)
		if sale.why ~= "void" then indexRemove(row.lid) end
		local back = refund(player, s, bid)
		touch(player, true)
		if not back then
			s.dirty = true
			return "That car was gone before your purchase went through. Your cash will be back in a moment."
		end
		return "That car was gone before your purchase went through. Your cash is back."
	end
	indexRemove(row.lid)
	-- Step 3: the copy arrives.
	local out = take(player, s, bid, row.lid, row.seller, sale.copy)
	task.spawn(recordSale, row.car, row.price, sale.copy.w, sale.copy.s == true)
	-- A seller in this server sees it at once: their next write pays them and says so.
	for other, so in ctx.sessions do
		if other.UserId == row.seller and not so.leftAt then so.dirty = true end
	end
	touch(player, true)
	if not out then
		s.dirty = true
		return "Bought! Your car is on its way to your garage."
	end
	return string.format("💰 Bought %s (%s) for %s. It's in your garage.", carLabel(row.car),
		Copies.label(sale.copy.w, sale.copy.s == true), ctx.money(row.price))
end

local function buy(player, s, lid, shown)
	local t = s.market
	if t.pending >= MAX_PENDING then return BUY_REFUSALS.pending end
	if buysToday(s) >= MK.DailyBuys then return BUY_REFUSALS.daily end
	if ctx.copyCount(s) + t.pending + 1 > CP.MaxCopies then return BUY_REFUSALS.full end
	local row, known = indexGet(lid)
	if not known then return "The market is busy right now. Try again." end
	if not row then
		board.rows[lid] = nil
		touch(player, true)
		return "That listing is gone."
	end
	if row.seller == player.UserId then return "That's your own listing." end
	-- The buyer pays the price they were shown for the copy they were shown, or nothing.
	if row.price ~= shown or not Rules.price(row.car, row.sig, row.price) then
		board.rows[lid] = row
		touch(player, true)
		return "That listing changed. Look at it again."
	end
	if ctx.sessions[player] ~= s or s.leftAt then return nil end
	if not ctx.spend(player, row.price) then return "Not enough cash for that car." end
	local bid = ctx.uid()
	active[bid] = true
	running += 1
	local progress = {}
	local ran, message = pcall(purchase, player, s, row, bid, progress)
	active[bid] = nil
	running -= 1
	if not ran then
		warn("[RoadRage] Market: purchase " .. bid .. " failed: " .. tostring(message))
		if progress.noted then
			-- The buyer's note settles through the seller's save.
			s.dirty = true
		elseif not progress.back then
			-- It stopped before the seller's save was asked: the cash comes back through the save.
			giveBackSoon(player, s, bid, row.price)
		end
		return "Something went wrong. If your cash was taken, the car or the cash will be with you shortly."
	end
	return message
end

--------------------------------------------------------------------------------------------------
-- Requests from the book
--------------------------------------------------------------------------------------------------

local function plainId(value)
	return type(value) == "string" and #value >= 1 and #value <= 40
end

-- Garage.request("market", action, arg). Returns a message for the player, or nil.
--   "state"                 send the market state again
--   "board"                 read the front page (every car's lowest price) and send it
--   "browse", carId         one car's cheapest listings and its recent sale prices
--   "log"                   the player's own recent sales and purchases
--   "list", { uid, price }  put that copy up for sale
--   "cancel", listingId     take a listing down
--   "buy", { listingId, price }   buy that listing at the price shown
function Market.request(player, s, action, arg)
	local t = s.market
	if not Rules.enabled or not t or type(action) ~= "string" then return nil end
	local clock = os.clock()
	if action == "state" then
		if clock < t.stateAfter then return nil end
		t.stateAfter = clock + 1
		t.sent = nil
		ctx.changed(player)
		return nil
	elseif action == "log" then
		if clock < t.stateAfter then return nil end
		t.stateAfter = clock + 1
		t.sendLog, t.wantsLog = true, true -- and again whenever it changes (Market.sync)
		touch(player)
		return nil
	elseif action == "board" or action == "browse" then
		if clock < t.readAfter then return nil end
		t.readAfter = clock + 0.5
		if action == "browse" and not (plainId(arg) and Catalog.byId[arg] ~= nil) then return nil end
		readBoard()
		if action == "browse" then
			readSales(arg)
			t.viewing, t.sendBrowse = arg, arg
		else
			t.sendBoard = true
		end
		touch(player)
		return nil
	end
	if action ~= "list" and action ~= "cancel" and action ~= "buy" then return nil end
	-- Taking a listing down must work for an account that has since lost the right to trade.
	if action == "cancel" then
		if not plainId(arg) then return nil end
		if not ctx.usable(s) then return "Your garage didn't load this visit. Rejoin to try again." end
	else
		if type(arg) ~= "table" then return nil end
		local id, price = rawget(arg, 1), rawget(arg, 2)
		if not plainId(id) or type(price) ~= "number" or price ~= price or rawget(arg, 3) ~= nil then return nil end
		local why = blocked(player, s)
		if why then return why end
	end
	if t.busy or clock < t.actAfter then return nil end
	t.busy = true
	local ran, message
	if action == "cancel" then
		ran, message = pcall(cancel, player, s, arg)
	elseif action == "list" then
		ran, message = pcall(list, player, s, rawget(arg, 1), rawget(arg, 2))
	else
		ran, message = pcall(buy, player, s, rawget(arg, 1), rawget(arg, 2))
	end
	t.busy = nil
	t.actAfter = os.clock() + MK.Cooldown
	if not ran then
		warn("[RoadRage] Market request " .. action .. " failed: " .. tostring(message))
		return "Something went wrong. Try again."
	end
	return message
end

--------------------------------------------------------------------------------------------------
-- Sessions
--------------------------------------------------------------------------------------------------

function Market.init(context)
	ctx = context
	local found, result = pcall(function()
		return MemoryStoreService:GetSortedMap("RoadRage_Market_v1")
	end)
	if found then map = result end
	local opened, store = pcall(function()
		return DataStoreService:GetDataStore(if ctx.studio then "RoadRage_MarketSales_Studio_v1" else "RoadRage_MarketSales_v1")
	end)
	if opened then salesStore = store end
end

-- A new session's market state, from the record it loaded. Also starts settling a purchase a dead
-- server left half done.
function Market.attach(player, s, record)
	s.market = {
		rev = 1, sent = nil, mine = {}, log = {}, pending = 0, buyDay = 0, buyDayCount = 0,
		stateAfter = 0, readAfter = 0, actAfter = 0,
		indexed = {}, -- [listing id] = true once this session has seen it onto the index
		indexAt = 0, -- when listings that aren't on the index are next tried again
		unsure = {}, -- [purchase id] = true while its cash is being given back through the save (giveBack)
		lookAt = {}, -- [purchase id] = when a half-done purchase is next looked at (Market.sync)
		seenSale = os.time(), -- sales after this are announced to the seller
	}
	Market.sync(player, s, record)
end

--[[ After every successful write of a session's save: the player's listings, their log and the
	day's purchases, and anything the record holds that needs finishing:
	  a purchase note this server isn't running  asks the seller's save and does what it says
	                                             (settle), again later if that save hasn't decided;
	  a listing that isn't on the index          is put there (a server died after the save and
	                                             before the index, or the index was unreachable).
	Returns whether the book needs new state. ]]
function Market.sync(player, s, record)
	local t = s.market
	if not t or type(record) ~= "table" then return false end
	local now = os.time()
	local mine, signature = {}, {}
	for lid, entry in record.listings or {} do
		if type(lid) == "string" and type(entry) == "table" and type(entry.c) == "table" and type(entry.c.c) == "string" then
			table.insert(mine, {
				lid = lid, car = entry.c.c, wear = entry.c.w, sig = entry.c.s == true,
				price = entry.p, x = if type(entry.x) == "number" then entry.x else 0,
			})
		end
	end
	table.sort(mine, function(a, b) return a.lid < b.lid end)
	for _, row in mine do table.insert(signature, row.lid) end
	local log = if type(record.marketLog) == "table" then record.marketLog else {}
	local pending = 0
	for bid, note in record.buys or {} do
		if type(bid) ~= "string" or type(note) ~= "table" then continue end
		pending += 1
		-- A note whose purchase never began is being taken out again with its cash (giveBack).
		if t.unsure[bid] then continue end
		if active[bid] or os.clock() < (t.lookAt[bid] or 0) then continue end
		-- One look per purchase every half minute, however often the save is written.
		t.lookAt[bid] = os.clock() + 30
		task.spawn(function()
			local verdict = settle(player, s, bid, note)
			if verdict == "wait" then
				task.delay(30, function()
					if not s.leftAt then s.dirty = true end
				end)
			end
		end)
	end
	local logChanged = #log ~= #t.log or (log[1] and log[1].t) ~= (t.log[1] and t.log[1].t)
	if logChanged and t.wantsLog then t.sendLog = true end -- the book has it open: send the new one
	local changed = table.concat(signature, ",") ~= t.listed or logChanged
		or pending ~= t.pending or record.buyDay ~= t.buyDay or record.buyDayCount ~= t.buyDayCount
	t.mine, t.listed, t.log, t.pending = mine, table.concat(signature, ","), log, pending
	t.buyDay, t.buyDayCount = record.buyDay or 0, record.buyDayCount or 0
	-- A sale since the last look: tell the seller (the cash itself is paid by the write).
	local newest = t.seenSale
	for _, row in log do
		if type(row) == "table" and row.k == "sold" and type(row.t) == "number" and row.t > t.seenSale then
			newest = math.max(newest, row.t)
			if not s.leftAt then
				ctx.notify(player, string.format("💰 Your %s sold for %s. You keep %s after the fee.", carLabel(row.c),
					ctx.money(row.p or 0), ctx.money(row.n or 0)))
			end
		end
	end
	t.seenSale = newest
	-- An account that Roblox says may not trade paid items keeps nothing on the market: its
	-- listings come down (fail closed, like the rest of trading). Once per write at most.
	-- The same when the market itself is switched off (Config.Collection.Market.Enabled): every
	-- listing goes back to its owner the next time their save is written.
	if ((s.policyKnown and s.tradeOk ~= true) or not Rules.enabled) and #mine > 0 and not t.pulling then
		t.pulling = true
		task.spawn(function()
			for _, row in mine do
				local saved, _, out = ctx.write(player, s, function(rec)
					return Ledger.marketCancel(rec, row.lid)
				end)
				if saved and type(out) == "table" and (out.ok or out.gone) then indexRemove(row.lid) end
			end
			t.pulling = nil
		end)
	end
	-- Listings the index doesn't have yet (as far as this session knows), at most once a minute,
	-- and only for an account that is known to be allowed to trade. Every ten minutes all of them
	-- count as missing again, so a row that was lost or removed by mistake comes back.
	if os.clock() >= (t.reindexAt or 0) then
		t.reindexAt = os.clock() + REINDEX_SECONDS
		table.clear(t.indexed)
	end
	if Rules.enabled and #mine > 0 and os.clock() >= t.indexAt and s.policyKnown and s.tradeOk == true then
		local missing = {}
		for _, row in mine do
			if not t.indexed[row.lid] and row.x > now then table.insert(missing, row) end
		end
		if #missing > 0 then
			t.indexAt = os.clock() + 60
			task.spawn(function()
				-- Still this player's listing, as their save last showed it?
				local function up(lid)
					for _, kept in t.mine do
						if kept.lid == lid then return true end
					end
					return false
				end
				for _, row in missing do
					if s.leftAt or not up(row.lid) then continue end
					local put = indexPut({ lid = row.lid, car = row.car, price = row.price, wear = row.wear, sig = row.sig,
						seller = player.UserId, x = row.x })
					if put then t.indexed[row.lid] = true end
					-- It sold or came down while the row was on its way: no phantom listing.
					if put and not up(row.lid) then indexRemove(row.lid) end
				end
			end)
		end
	end
	if changed then t.rev += 1 end
	return changed
end

--[[ Adds the market state to the garage snapshot. `marketRev` always goes; the state itself only
	when it changed since it was last sent (the book asks again with "state" when it is behind).
	Must not yield: the front page and a car's listings ride along only after a "board" or "browse"
	request has read them. ]]
function Market.snapshot(player, s, snapshot)
	local t = s.market
	if not Rules.enabled or not t then return end
	snapshot.marketRev = t.rev
	if t.sent == t.rev then return end
	t.sent = t.rev
	local now = os.time()
	local mine = {}
	for _, row in t.mine do
		table.insert(mine, { row.lid, row.car, row.wear, row.sig, row.price, math.max(0, row.x - now) })
	end
	local data = {
		why = blocked(player, s), mine = mine, max = Rules.maxListings, pending = t.pending,
		buysLeft = math.max(0, MK.DailyBuys - buysToday(s)),
	}
	if t.sendBoard then
		t.sendBoard = nil
		data.board = boardRows()
	end
	if t.sendBrowse then
		local carId = t.sendBrowse
		t.sendBrowse = nil
		local rows, total = browseRows(player, carId)
		local recent = {}
		for _, row in (sales[carId] and sales[carId].rows) or {} do
			table.insert(recent, { row.p, row.w, row.s, math.max(0, now - row.t) })
		end
		data.browse = { car = carId, rows = rows, total = total, sales = recent }
	end
	if t.sendLog then
		t.sendLog = nil
		local rows = {}
		for position, row in t.log do
			if position > MK.LogSize then break end
			if type(row) == "table" and type(row.c) == "string" then
				-- No nil in the middle: a list with a hole loses its tail on the way to the client.
				table.insert(rows, { row.k == "sold", row.c, row.w or 0, row.s == true, row.p or 0, row.n or 0, math.max(0, now - (row.t or now)) })
			end
		end
		data.log = rows
	end
	snapshot.market = data
end

-- True while a purchase is running on this server (the server waits for it before shutting down).
function Market.busy()
	return running > 0
end

return Market
