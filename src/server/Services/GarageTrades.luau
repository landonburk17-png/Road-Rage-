--[[ Player trading: two players in this server swap copies of cars (Config.Collection.Trading,
	shared CarTrading, docs/CAR_ECONOMY.md stage 3). GarageService owns the sessions and the save;
	this module runs the trade on top of them and is handed what it needs with `Trades.init`.

	The flow, all decided here (the book only sends intents through Garage.request "trade"):
	  invite -> accept -> both put copies in -> both LOCK IN -> a countdown -> both CONFIRM -> swap.
	  Any change to an offer unlocks both sides, so nobody confirms a trade they didn't read.

	The swap is two saves, so it is GarageLedger's handoff under one trade id: hold on the lead's
	save, hold on the follower's, commit on the lead's (the decision), commit on the follower's, ack.
	If a step can't be confirmed, nothing is guessed: the lead's save is read (`settle`) and the
	follower does what it says. A server that dies in the middle leaves a held entry in one or both
	saves; whichever server loads either save next finishes or undoes it (`Trades.sync`).

	Rules it keeps:
	  * Roblox: cars are paid items, so both players must be allowed to trade them
	    (PolicyService IsPaidItemTradingAllowed, kept by GarageService as `s.tradeOk`; unknown = no).
	    Another player is never told WHY someone can't trade: that would give away their age or
	    region. No cash, nothing random, no typed text, nothing that leaves the game.
	  * Guards: account age and playtime before a save may trade, a daily limit, a pause between
	    trades, received copies on hold, invites that expire, and DECLINE mutes that inviter.
	  * A copy in a live offer can't be scrapped or put in a contract (`Trades.offered`). ]]
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UserService = game:GetService("UserService")
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Trading = require(RS.RoadRage.CarTrading)
local Ledger = require(script.Parent.GarageLedger)

local CC = Config.Collection
local TR = CC.Trading
local CP = CC.Copies
local DAY = 86400

local Trades = {}
--[[ What GarageService hands over:
	sessions            [Player] = session
	write(player, s, operation) -> saved, record, result    the one way a session's save is written
	update(userId, fn) -> ok, value     a write to ANY save: fn(record) returns (changed, value)
	usable(s), seconds(s)               the save loaded; total active playtime
	tradeAllowed(player, s)             the policy check (may yield)
	changed(player)                     resend the player's garage state
	notify(player, text)                a toast
	uid()                               a new copy uid
	copyCount(s, carId?)                copies the session holds
	studio                              running in Studio ]]
local ctx = nil

local live = {} -- [Player] = trade: both players of a trade point at the same table
local invites = {} -- [target Player] = { [from Player] = when it runs out (os.clock) }
local muted = {} -- [Player] = { [inviter's user id] = until (os.clock) }: set by DECLINE
local active = {} -- [trade id] = true while this server is running that swap
local settling = {} -- ["<user id>:<trade id>"] = true while that save's side is being settled
-- [user id] = display name, for the history. The save keeps user ids only: a name is looked up when
-- the history is shown, so one that was changed or moderated since doesn't live on in a save.
local names = {}

local function today()
	return os.time() // DAY
end

local function tradesToday(s)
	local t = s.trade
	return if t.day >= today() then t.dayCount else 0
end

-- Bumps the player's trade state and has the host resend it.
local function touch(player)
	local s = ctx.sessions[player]
	if s and s.trade and not s.leftAt then
		s.trade.rev += 1
		ctx.changed(player)
	end
end

local function alive(player, s)
	return s ~= nil and ctx.sessions[player] == s and s.ready == true and not s.leftAt and s.trade ~= nil
end

-- Why this player can't trade right now, in words for THEM (never shown to anyone else), or nil.
local function blocked(player, s)
	if not ctx.usable(s) then
		return "Your garage didn't load this visit, so trading is off. Rejoin to try again."
	end
	if not s.policyKnown then return "Checking whether trading is available for your account…" end
	if s.tradeOk ~= true then return "Trading isn't available for your account." end
	if not (ctx.studio and TR.StudioSkipGuards) then
		if player.AccountAge < TR.MinAccountAgeDays then
			return string.format("Trading opens when your Roblox account is %d days old.", TR.MinAccountAgeDays)
		end
		local left = TR.MinPlayMinutes * 60 - ctx.seconds(s)
		if left > 0 then
			local minutes = math.ceil(left / 60)
			return string.format("Play %d more minute%s to unlock trading.", minutes, if minutes == 1 then "" else "s")
		end
	end
	if tradesToday(s) >= TR.DailyLimit then
		return string.format("You've made %d trades today. Come back tomorrow.", TR.DailyLimit)
	end
	if s.trade.pending then return "Your last trade is still being finished. Try again in a moment." end
	return nil
end

local function otherOf(trade, player)
	return if trade.a == player then trade.b else trade.a
end

local function resetLocks(trade)
	trade.locked, trade.confirmed, trade.confirmAt = {}, {}, nil
end

-- An offer changed: both sides unlock, and the trade gets a new revision. LOCK IN and CONFIRM name
-- the revision the player was looking at, so nobody locks or confirms an offer they haven't seen.
local function offerChanged(trade)
	trade.rev += 1
	resetLocks(trade)
end

-- Drops offered copies that have left their save since. Returns whether anything went.
local function prune(trade)
	local changed = false
	for _, player in { trade.a, trade.b } do
		local s, offer = ctx.sessions[player], trade.offers[player]
		for position = #offer, 1, -1 do
			if not (s and s.items[offer[position]]) then
				table.remove(offer, position)
				changed = true
			end
		end
	end
	if changed then offerChanged(trade) end
	return changed
end

local function touchBoth(trade)
	touch(trade.a)
	touch(trade.b)
end

local function clearInvites(player)
	local touched = {}
	local mine = invites[player]
	invites[player] = nil
	for from in mine or {} do touched[from] = true end
	for target, list in invites do
		if list[player] then
			list[player] = nil
			touched[target] = true
		end
	end
	return touched
end

-- Ends a trade that hasn't started its swap. `by` cancelled it (nil: nobody, e.g. someone left).
local function close(trade, by, text)
	if live[trade.a] == trade then live[trade.a] = nil end
	if live[trade.b] == trade then live[trade.b] = nil end
	for _, player in { trade.a, trade.b } do
		if player ~= by and text and player.Parent == Players then ctx.notify(player, text) end
		touch(player)
	end
end

-- How many copies of one car a player has put in their offer.
local function offeredOf(trade, player, s, carId)
	local total = 0
	for _, uid in trade.offers[player] do
		local item = s.items[uid]
		if item and item.c == carId then total += 1 end
	end
	return total
end

-- "Sun King (⭐ Factory Fresh), Road Bully (Beater) +2 more"
local function listText(items)
	local parts = {}
	for position, item in items do
		if position > 2 then break end
		table.insert(parts, Trading.itemText({ car = item.c, wear = item.w, signature = item.s == true }))
	end
	local text = table.concat(parts, ", ")
	if #items > 2 then text ..= string.format(" +%d more", #items - 2) end
	return text
end

local REFUSALS = {
	gone = "%s's offer changed.",
	hold = "One of %s's cars is still on hold from an earlier trade.",
	bound = "One of %s's cars can't be traded.",
	driving = "%s is driving the only copy of a car in the trade.",
	full = "%s's garage is full.",
	daily = "%s has no trades left today.",
	pending = "%s's last trade is still being finished.",
	playtime = "%s can't trade yet.",
	empty = "There is nothing in the trade.",
}
local function refusal(why, player)
	return string.format(REFUSALS[why] or "The trade was refused for %s.", player.DisplayName) .. " Nothing was traded."
end

local function commitOptions()
	return { now = os.time(), day = today(), relock = TR.RelockDays * DAY, logSize = TR.LogSize, logAge = TR.LogDays * DAY }
end

--[[ Brings one FOLLOWER's save in line with what the lead's save says about trade `id`:
	done -> it commits too, then the lead's note is cleared; void -> its copies come back;
	wait -> not decided and not old enough to undo: nothing yet.
	Also the only place a follower's side is ever undone. Returns the verdict ("wait" on any doubt). ]]
local function settle(player, s, id, leadId)
	local key = player.UserId .. ":" .. id
	if settling[key] then return "wait" end
	settling[key] = true
	local verdict = "wait"
	local ran, err = pcall(function()
		local now = os.time()
		local read, value = ctx.update(leadId, function(record)
			local said, changed = Ledger.tradeVerdict(record, id, now, TR.StaleSeconds)
			return changed, said
		end)
		if not read or (value ~= "done" and value ~= "void") then return end
		if value == "done" then
			local options = commitOptions()
			local saved, _, out = ctx.write(player, s, function(record)
				return Ledger.tradeCommit(record, id, options)
			end)
			if saved and type(out) == "table" and (out.ok or out.gone) then
				-- This save has let go of its side: the lead's note has nothing left to say.
				ctx.update(leadId, function(record)
					return Ledger.tradeAck(record, id), nil
				end)
			end
		else
			ctx.write(player, s, function(record)
				return Ledger.tradeVoid(record, id)
			end)
		end
		verdict = value
	end)
	settling[key] = nil
	if not ran then warn("[RoadRage] Settling trade " .. id .. " failed: " .. tostring(err)) end
	return verdict
end

--[[ The swap itself. Returns (done, text): done = true (both saves hold it, or will), false (nothing
	was traded) or nil (the lead's save couldn't be read: it settles by itself within minutes). ]]
local function swap(trade, A, sA, B, sB)
	local nothing = "This trade can't go through right now. Nothing was traded."
	if not alive(A, sA) or not alive(B, sB) then return false, "The other player left. Nothing was traded." end
	-- Roblox's trading rule, for both. (Asks PolicyService again if the check at load failed.)
	if not ctx.tradeAllowed(A, sA) or not ctx.tradeAllowed(B, sB) then return false, nothing end
	if not alive(A, sA) or not alive(B, sB) then return false, "The other player left. Nothing was traded." end
	if blocked(A, sA) or blocked(B, sB) then return false, nothing end
	if sA.busy or sB.busy then return false, "One of you is busy in the garage. Nothing was traded. Try again." end

	-- Each side as its session sees it. The saves check it again on their own copies.
	local function side(s, uids)
		local give, arrive, perCar = {}, {}, {}
		for _, uid in uids do
			local item = s.items[uid]
			if not item or not Trading.accepts(item.c) then return nil end
			give[uid] = { c = item.c, w = item.w, s = item.s == true, p = item.p == true }
			-- A new uid on the other side: uids like "L-<car>" exist in every migrated save.
			arrive[ctx.uid()] = { c = item.c, w = item.w, s = item.s, p = item.p }
			perCar[item.c] = (perCar[item.c] or 0) + 1
		end
		return give, arrive, perCar
	end
	local giveA, toB, carsA = side(sA, trade.offers[A])
	local giveB, toA, carsB = side(sB, trade.offers[B])
	if not giveA or not giveB then return false, "An offer changed. Nothing was traded." end
	if next(giveA) == nil and next(giveB) == nil then return false, refusal("empty", A) end

	local id, now, day = HttpService:GenerateGUID(false), os.time(), today()
	local limits = {
		cap = CP.MaxCopies, daily = TR.DailyLimit,
		minSeconds = if ctx.studio and TR.StudioSkipGuards then nil else TR.MinPlayMinutes * 60,
	}
	-- Nothing else in either garage while the swap runs, and a car whose every copy is going
	-- can't be equipped in the meantime.
	sA.busy, sB.busy = true, true
	local held = {}
	for _, pair in { { sA, carsA }, { sB, carsB } } do
		for carId, amount in pair[2] do
			if ctx.copyCount(pair[1], carId) - amount < 1 and not pair[1].leaving[carId] then
				pair[1].leaving[carId] = true
				table.insert(held, { pair[1], carId })
			end
		end
	end
	active[id] = true

	local function hold(player, s, role, other, give, get)
		local saved, _, out = ctx.write(player, s, function(record)
			return Ledger.tradeHold(record, id, {
				role = role, with = other.UserId, t = now, day = day,
				give = give, get = get, limits = limits,
			})
		end)
		return saved and type(out) == "table", out
	end
	local function voidLead()
		local saved, _, out = ctx.write(A, sA, function(record)
			return Ledger.tradeVoid(record, id)
		end)
		return saved and type(out) == "table", out
	end

	local function steps()
		-- 1. The lead's save sets its copies aside.
		local saved, out = hold(A, sA, "lead", B, giveA, toA)
		if not saved then
			-- It may have landed all the same: take it back. If that fails too, the save undoes it
			-- by itself once it is stale (Ledger.tradeSweep).
			voidLead()
			return false, "The trade couldn't be saved. Nothing was traded."
		end
		if not out.ok then return false, refusal(out.why, A) end
		-- 2. The follower's save does the same.
		saved, out = hold(B, sB, "follow", A, giveB, toB)
		if not saved or not out.ok then
			voidLead()
			-- A write that landed but reported a failure leaves B's side held: it follows A's save.
			if not saved then settle(B, sB, id, A.UserId) end
			return false, if saved then refusal(out.why, B) else "The trade couldn't be saved. Nothing was traded."
		end
		-- 3. The decision: the lead's save lets its copies go and takes the others.
		local options = commitOptions()
		local commitSaved, _, commitOut = ctx.write(A, sA, function(record)
			return Ledger.tradeCommit(record, id, options)
		end)
		local decided = commitSaved and type(commitOut) == "table" and commitOut.ok == true
		if not decided then
			-- Refused or unknown. Undoing it on A's save settles it at once, because undo and commit
			-- are both one write on that record: if the undo takes, the commit can never land; if
			-- the save answers "done", the commit had landed after all.
			local undone, out = voidLead()
			if undone and out.done then
				decided = true
			else
				-- B follows whatever A's save now says (gone = undone, unless another server finished it).
				local verdict = settle(B, sB, id, A.UserId)
				if verdict == "done" then return true, nil end
				if verdict == "void" then return false, "The trade didn't go through. Nothing was traded." end
				return nil, "The trade is still being finished. Check your garage in a few minutes."
			end
		end
		-- 4. The follower's save follows, and the lead's note is cleared.
		local followSaved, _, followOut = ctx.write(B, sB, function(record)
			return Ledger.tradeCommit(record, id, options)
		end)
		if followSaved and type(followOut) == "table" and (followOut.ok or followOut.gone) then
			ctx.update(A.UserId, function(record)
				return Ledger.tradeAck(record, id), nil
			end)
		else
			settle(B, sB, id, A.UserId)
		end
		return true, nil
	end

	local ran, done, text = pcall(steps)
	active[id] = nil
	sA.busy, sB.busy = nil, nil
	for _, pair in held do pair[1].leaving[pair[2]] = nil end
	-- Anything but a clean finish: whatever the saves hold settles by itself, so ask for a write soon.
	if not ran or done ~= true then sA.dirty, sB.dirty = true, true end
	if not ran then
		warn("[RoadRage] Trade " .. id .. " failed: " .. tostring(done))
		return nil, "Something went wrong. Check your garage in a few minutes."
	end
	if done then
		-- What each side got, for the result and the toast.
		trade.got = {
			[A] = toA, [B] = toB,
		}
	end
	return done, text
end

local function run(trade)
	local A, B = trade.a, trade.b
	local sA, sB = ctx.sessions[A], ctx.sessions[B]
	local ran, done, text = pcall(swap, trade, A, sA, B, sB)
	if not ran then
		warn("[RoadRage] Trade failed: " .. tostring(done))
		done, text = nil, "Something went wrong. Check your garage in a few minutes."
	end
	if live[A] == trade then live[A] = nil end
	if live[B] == trade then live[B] = nil end
	for _, pair in { { A, sA, B }, { B, sB, A } } do
		local player, s, other = pair[1], pair[2], pair[3]
		if s and s.trade then
			local got = {}
			for _, item in (trade.got and trade.got[player]) or {} do
				table.insert(got, { item.c, item.w, item.s == true })
			end
			local message = text
			if done then
				local received = {}
				for _, item in (trade.got and trade.got[player]) or {} do table.insert(received, item) end
				table.sort(received, function(x, y)
					local rx = Catalog.byId[x.c] and Catalog.rarities[Catalog.byId[x.c].rarity].rank or 0
					local ry = Catalog.byId[y.c] and Catalog.rarities[Catalog.byId[y.c].rarity].rank or 0
					if rx ~= ry then return rx > ry end
					return x.w < y.w
				end)
				message = if #received > 0
					then string.format("🤝 Trade with %s done. You got %s.", other.DisplayName, listText(received))
					else string.format("🤝 Trade with %s done.", other.DisplayName)
			end
			s.trade.seq += 1
			s.trade.last = { seq = s.trade.seq, ok = done == true, text = message, with = other.DisplayName, got = got }
			s.trade.cooldown = os.clock() + TR.Cooldown
			if alive(player, s) then
				if message then ctx.notify(player, message) end
				touch(player)
			end
		end
	end
end

-- The trade actions. Each gets (player, s, arg) with `arg` straight from the client.
local ACTIONS = {}

function ACTIONS.state(player, s)
	if os.clock() >= s.trade.stateAfter then
		s.trade.stateAfter = os.clock() + 1.5
		s.trade.sent = nil
		ctx.changed(player)
	end
	return nil
end

-- The history. Names are looked up now (the save holds user ids), then it rides on the next state.
function ACTIONS.log(player, s)
	if os.clock() < s.trade.logAfter then return nil end
	s.trade.logAfter = os.clock() + 3
	task.spawn(function()
		local missing, asked = {}, {}
		for position, row in s.trade.log do
			if position > TR.LogSize then break end
			local id = type(row) == "table" and row.w
			if type(id) == "number" and not asked[id] then
				asked[id] = true
				local here = Players:GetPlayerByUserId(id)
				if here then
					names[id] = here.DisplayName
				elseif not names[id] then
					table.insert(missing, id)
				end
			end
		end
		if #missing > 0 then
			local found, infos = pcall(function()
				return UserService:GetUserInfosByUserIdsAsync(missing)
			end)
			if found and type(infos) == "table" then
				for _, info in infos do
					if type(info) == "table" and type(info.Id) == "number" and type(info.DisplayName) == "string" then
						names[info.Id] = info.DisplayName
					end
				end
			end
		end
		if alive(player, s) then
			s.trade.sendLog, s.trade.sent = true, nil
			ctx.changed(player)
		end
	end)
	return nil
end

local function accept(player, s, from)
	local list = invites[player]
	local expires = list and list[from]
	local so = ctx.sessions[from]
	if not expires or os.clock() > expires or not alive(from, so) then
		if list then list[from] = nil end
		touch(player)
		return "That invite has run out."
	end
	local why = blocked(player, s)
	if why then return why end
	if live[player] then return "Finish or cancel your current trade first." end
	if os.clock() < s.trade.cooldown then return "Wait a few seconds between trades." end
	if live[from] or blocked(from, so) then
		return from.DisplayName .. " can't trade right now."
	end
	local touched = clearInvites(player)
	for other in clearInvites(from) do touched[other] = true end
	local trade = { a = from, b = player, offers = { [from] = {}, [player] = {} }, locked = {}, confirmed = {}, running = false, rev = 1 }
	live[from], live[player] = trade, trade
	touched[from], touched[player] = true, true
	for other in touched do touch(other) end
	ctx.notify(from, string.format("🤝 %s accepted. Open GARAGE, then TRADE.", player.DisplayName))
	return nil
end

function ACTIONS.invite(player, s, arg)
	if type(arg) ~= "number" or arg ~= arg then return nil end
	local target = Players:GetPlayerByUserId(arg)
	if not target or target == player then return nil end
	local so = ctx.sessions[target]
	local why = blocked(player, s)
	if why then return why end
	if live[player] then return "Finish or cancel your current trade first." end
	if os.clock() < s.trade.cooldown then return "Wait a few seconds between trades." end
	-- They asked first: this is a yes.
	if invites[player] and invites[player][target] then return accept(player, s, target) end
	local name = target.DisplayName
	-- An invite is one toast on their screen, not a way to pester: one at a time, and not the same
	-- player again until well after it has run out.
	local standing = invites[target] and invites[target][player]
	if standing and os.clock() < standing then return string.format("You've already invited %s.", name) end
	if os.clock() < s.trade.inviteAfter then return nil end
	if os.clock() < (s.trade.askedAt[target.UserId] or 0) then
		return string.format("You invited %s a moment ago. Try again shortly.", name)
	end
	s.trade.inviteAfter = os.clock() + TR.InviteCooldown
	-- One answer for every reason, so nothing about the other account is given away.
	local mute = muted[target] and muted[target][player.UserId]
	if not alive(target, so) or blocked(target, so) or live[target] or (mute and os.clock() < mute) then
		return name .. " can't trade right now."
	end
	-- One invite out at a time: a new one replaces the old.
	local touched = {}
	for other, list in invites do
		if list[player] then
			list[player] = nil
			touched[other] = true
		end
	end
	invites[target] = invites[target] or {}
	local expires = os.clock() + TR.InviteSeconds
	invites[target][player] = expires
	s.trade.askedAt[target.UserId] = os.clock() + TR.InviteSeconds * 2
	touched[target], touched[player] = true, true
	for other in touched do touch(other) end
	ctx.notify(target, string.format("🤝 %s wants to trade cars. Open GARAGE, then TRADE.", player.DisplayName))
	task.delay(TR.InviteSeconds + 0.5, function()
		local list = invites[target]
		if list and list[player] == expires then
			list[player] = nil
			touch(target)
			touch(player)
		end
	end)
	return string.format("Trade invite sent to %s.", name)
end

function ACTIONS.accept(player, s, arg)
	if type(arg) ~= "number" or arg ~= arg then return nil end
	local from = Players:GetPlayerByUserId(arg)
	if not from or from == player then return nil end
	return accept(player, s, from)
end

function ACTIONS.decline(player, _s, arg)
	if type(arg) ~= "number" or arg ~= arg then return nil end
	local from = Players:GetPlayerByUserId(arg)
	local list = invites[player]
	if not from or not list or not list[from] then return nil end
	list[from] = nil
	-- That player's invites stay away for a while: an invite must not become a way to pester.
	muted[player] = muted[player] or {}
	muted[player][from.UserId] = os.clock() + TR.DeclineMuteSeconds
	touch(player)
	touch(from)
	return nil
end

-- The player's trade, if it can still be changed.
local function open(player)
	local trade = live[player]
	return if trade and not trade.running then trade else nil
end

function ACTIONS.add(player, s, arg)
	local trade = open(player)
	if not trade or type(arg) ~= "string" or #arg > 40 then return nil end
	local offer = trade.offers[player]
	if table.find(offer, arg) then return nil end
	local item = s.items[arg]
	if not item then
		return if s.mints[arg] then "That car is still being delivered. Try again in a moment." else "You don't have that copy any more."
	end
	if not Trading.accepts(item.c) then return "That car can't be traded." end
	if item.b then return "That car was a gift from the game and stays in your garage: it can't be traded, sold or scrapped." end -- the owner's free copies (OwnerGrant)
	if #offer >= Trading.maxOffer then return string.format("An offer holds at most %d cars.", Trading.maxOffer) end
	local left = Trading.holdLeft(item.h, os.time())
	if left > 0 then
		return string.format("That car arrived in a trade: it can be traded again in %s.", Trading.spanText(left))
	end
	if s.selected == item.c and ctx.copyCount(s, item.c) - offeredOf(trade, player, s, item.c) <= 1 then
		local car = Catalog.byId[item.c]
		return string.format("You're driving your only %s. Switch cars first.", if car then car.label else "copy")
	end
	table.insert(offer, arg)
	offerChanged(trade)
	touchBoth(trade)
	return nil
end

function ACTIONS.remove(player, _s, arg)
	local trade = open(player)
	if not trade or type(arg) ~= "string" then return nil end
	local at = table.find(trade.offers[player], arg)
	if not at then return nil end
	table.remove(trade.offers[player], at)
	offerChanged(trade)
	touchBoth(trade)
	return nil
end

function ACTIONS.lock(player, s, arg)
	local trade = open(player)
	if not trade or trade.locked[player] then return nil end
	-- `arg` is the offer revision the player was looking at.
	if prune(trade) or arg ~= trade.rev then
		touchBoth(trade)
		return "An offer changed. Look again before you lock in."
	end
	local other = otherOf(trade, player)
	local mine, theirs = #trade.offers[player], #trade.offers[other]
	if mine + theirs < 1 then return "Put at least one car in the trade." end
	if ctx.copyCount(s) - mine + theirs > CP.MaxCopies then
		return string.format("Your garage would be over %d cars. Scrap a copy first.", CP.MaxCopies)
	end
	trade.locked[player] = true
	if trade.locked[other] then
		trade.confirmAt = os.clock() + TR.ConfirmSeconds
	end
	touchBoth(trade)
	return nil
end

function ACTIONS.unlock(player)
	local trade = open(player)
	if not trade or not (trade.locked[player] or trade.locked[otherOf(trade, player)]) then return nil end
	resetLocks(trade)
	touchBoth(trade)
	return nil
end

function ACTIONS.confirm(player, _s, arg)
	local trade = open(player)
	if not trade or trade.confirmed[player] then return nil end
	local other = otherOf(trade, player)
	if not (trade.locked[player] and trade.locked[other]) or not trade.confirmAt or os.clock() < trade.confirmAt then
		return nil
	end
	if prune(trade) or arg ~= trade.rev then
		touchBoth(trade)
		return "An offer changed. Look again before you confirm."
	end
	trade.confirmed[player] = true
	if trade.confirmed[other] then
		trade.running = true
		touchBoth(trade)
		task.spawn(run, trade)
	else
		touchBoth(trade)
	end
	return nil
end

function ACTIONS.cancel(player)
	local trade = open(player)
	if not trade then return nil end
	close(trade, player, string.format("%s cancelled the trade.", player.DisplayName))
	return nil
end

function Trades.init(context)
	ctx = context
end

-- A new session's trade state, from the record it loaded. Also starts settling a half-done trade.
function Trades.attach(player, s, record)
	s.trade = {
		rev = 1, sent = nil, seq = 0, last = nil, day = 0, dayCount = 0, log = {}, pending = false,
		cooldown = 0, inviteAfter = 0, stateAfter = 0, logAfter = 0,
		askedAt = {}, -- [user id] = when that player may be invited again
		lookAt = {}, -- [trade id] = when a half-done trade is next looked at (Trades.sync)
	}
	Trades.sync(player, s, record)
end

--[[ After every successful write of a session's save: the day's count and the history, and any
	half-done trade the record holds that this server isn't running right now.
	  a trade it FOLLOWS  asks the lead's save and does what it says (settle), again later if that
	                      save hasn't decided;
	  a trade it LEADS    was left by a server that died: the checkpoint undoes it once it is stale
	                      (Ledger.tradeSweep), so a write is asked for at that time.
	Returns whether the book needs new state. ]]
function Trades.sync(player, s, record)
	local t = s.trade
	if not t or type(record) ~= "table" then return false end
	local changed = t.day ~= record.tradeDay or t.dayCount ~= record.tradeDayCount
	t.day, t.dayCount = record.tradeDay or 0, record.tradeDayCount or 0
	t.log = if type(record.tradeLog) == "table" then record.tradeLog else {}
	local pending = false
	for id, entry in record.trades or {} do
		if type(entry) == "table" and entry.st == "held" and not active[id] then
			pending = true
			-- One look per trade every half minute, however often the save is written.
			if os.clock() < (t.lookAt[id] or 0) then continue end
			t.lookAt[id] = os.clock() + 30
			if entry.role == "follow" and type(entry.with) == "number" then
				task.spawn(function()
					local verdict = settle(player, s, id, entry.with)
					if verdict == "wait" then
						task.delay(30, function()
							if not s.leftAt then s.dirty = true end
						end)
					end
				end)
			else
				local age = os.time() - (if type(entry.t) == "number" then entry.t else 0)
				task.delay(math.clamp(TR.StaleSeconds - age, 0, TR.StaleSeconds) + 1, function()
					if not s.leftAt then s.dirty = true end
				end)
			end
		end
	end
	changed = changed or pending ~= t.pending
	t.pending = pending
	-- A live offer loses the copies that have left the save.
	local trade = live[player]
	if trade and not trade.running and prune(trade) then
		touch(otherOf(trade, player))
		changed = true
	end
	if changed then t.rev += 1 end
	return changed
end

-- Garage.request("trade", action, arg). Returns a message for the player, or nil.
function Trades.request(player, s, action, arg)
	if not Trading.enabled or not s.trade or type(action) ~= "string" then return nil end
	local handler = ACTIONS[action]
	if not handler then return nil end
	return handler(player, s, arg)
end

-- Whether a copy is in the player's live offer: it can't be scrapped or put in a contract meanwhile.
function Trades.offered(player, uid)
	local trade = live[player]
	return trade ~= nil and table.find(trade.offers[player], uid) ~= nil
end

-- Whether equipping this car would leave the player driving a car whose every copy is in their offer.
function Trades.offersAll(player, s, carId)
	local trade = live[player]
	if not trade then return false end
	local offered = offeredOf(trade, player, s, carId)
	return offered > 0 and ctx.copyCount(s, carId) - offered < 1
end

--[[ Adds the trade state to the garage snapshot. `tradeRev` always goes; the state itself only when
	it has changed since it was last sent (the host resends the snapshot on every bump), and a book
	that is behind asks again ("trade", "state").
	trade = {
		why          why this player can't trade, or nil
		left         trades left today
		players      { { id, name, can, asked = "in" | "out" } }   the others, when no trade is open
		live         { with = { id, name }, rev, mine = { uid }, theirs = { { car, wear, signature } },
		               lockedMe, lockedThem, confirmedMe, confirmedThem, confirmIn, running }
		             rev = the offers' revision: LOCK IN and CONFIRM send it back
		last         { seq, ok, text, with, got = { { car, wear, signature } } }   the last result
		log          the history, when asked for: { { t, n, g = { {c,w,s} }, r = { {c,w,s} } } }
	} ]]
function Trades.snapshot(player, s, snapshot)
	local t = s.trade
	if not Trading.enabled or not t then return end
	snapshot.tradeRev = t.rev
	if t.sent == t.rev then return end
	t.sent = t.rev
	local data = {
		why = blocked(player, s), left = math.max(0, TR.DailyLimit - tradesToday(s)), last = t.last,
		max = Trading.maxOffer,
	}
	local trade = live[player]
	if trade then
		local other = otherOf(trade, player)
		local so = ctx.sessions[other]
		local theirs = {}
		for _, uid in trade.offers[other] do
			local item = so and so.items[uid]
			if item then table.insert(theirs, { item.c, item.w, item.s == true }) end
		end
		data.live = {
			with = { id = other.UserId, name = other.DisplayName }, rev = trade.rev,
			mine = table.clone(trade.offers[player]), theirs = theirs,
			lockedMe = trade.locked[player] == true, lockedThem = trade.locked[other] == true,
			confirmedMe = trade.confirmed[player] == true, confirmedThem = trade.confirmed[other] == true,
			confirmIn = if trade.confirmAt then math.max(0, trade.confirmAt - os.clock()) else nil,
			running = trade.running == true,
		}
	else
		local list = {}
		for other, so in ctx.sessions do
			if other ~= player and alive(other, so) then
				local asked = nil
				if invites[player] and invites[player][other] then
					asked = "in"
				elseif invites[other] and invites[other][player] then
					asked = "out"
				end
				-- `can` says only yes or no: the reason is the other player's business.
				table.insert(list, {
					id = other.UserId, name = other.DisplayName, asked = asked,
					can = blocked(other, so) == nil and live[other] == nil,
				})
			end
		end
		table.sort(list, function(x, y)
			if (x.asked == "in") ~= (y.asked == "in") then return x.asked == "in" end
			return string.lower(x.name) < string.lower(y.name)
		end)
		data.players = list
	end
	if t.sendLog then
		t.sendLog = nil
		local rows, oldest = {}, os.time() - TR.LogDays * DAY
		for position, row in t.log do
			if position > TR.LogSize then break end
			if type(row) == "table" and type(row.t) == "number" and row.t >= oldest then
				table.insert(rows, { t = row.t, n = names[row.w] or "A player", g = row.g, r = row.r })
			end
		end
		data.log = rows
	end
	snapshot.trade = data
end

-- Whether a swap is running on this server right now (the server's shutdown waits for it a moment).
function Trades.busy()
	return next(active) ~= nil
end

-- Someone joined (their garage has loaded) or left: the lists of players change.
function Trades.roster()
	for player, s in ctx.sessions do
		if s.trade and not live[player] then touch(player) end
	end
end

-- The player is leaving. A swap that is already running goes on without them: it only needs the saves.
function Trades.left(player)
	local trade = live[player]
	if trade and not trade.running then
		close(trade, player, string.format("%s left. The trade was cancelled.", player.DisplayName))
	end
	local touched = clearInvites(player)
	muted[player] = nil
	for other in touched do
		if other ~= player then touch(other) end
	end
end

return Trades
