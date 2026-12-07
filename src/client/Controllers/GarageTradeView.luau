--[[ The TRADE tab of the collection book: swap copies of cars with another player in this server
	(Config.Collection.Trading, shared CarTrading, server GarageTrades; docs/CAR_ECONOMY.md stage 3).

	Two screens in one page:
	  * nobody to trade with yet: the players in this server with INVITE (or ACCEPT / DECLINE for
	    an invite that came in), how trading works, the last result and the HISTORY of past trades;
	  * a trade is open: the player's copies on the left (a tap puts one in the offer or takes it
	    out), and on the right what they give, what they get, the warnings and the buttons:
	    LOCK IN, then, after both locked and a countdown, CONFIRM.

	It only sends intents ("garage", "trade", action, arg) and draws the trade state the server
	sends (`state.trade`, see GarageTrades.snapshot). Nothing here decides anything: the other side's
	offer is drawn from the server's rows, never from anything a client said.

	GarageView makes it with `TradeView.new(panel, top, request, kit)`; `kit` lends it the book's
	own label / button helpers and sizes, so both look the same. ]]
local RS = game:GetService("ReplicatedStorage")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies)
local Trading = require(RS.RoadRage.CarTrading)

local C = UI.Colors
local CP = Config.Collection.Copies
local TR = Config.Collection.Trading

local TradeView = {}

local function num(value, fallback)
	return if type(value) == "number" and value == value then value else fallback
end

-- "just now", "12m ago", "5h ago", "3d ago"
local function ago(seconds)
	seconds = math.max(0, seconds)
	if seconds < 60 then return "just now" end
	if seconds < 3600 then return string.format("%dm ago", seconds // 60) end
	if seconds < 86400 then return string.format("%dh ago", seconds // 3600) end
	return string.format("%dd ago", seconds // 86400)
end

-- A saved or sent row ({ c, w, s } or { car, wear, signature }) as a CarTrading item, or nil.
local function itemOf(row)
	if type(row) ~= "table" then return nil end
	local car, wear = row.c or row[1], row.w or row[2]
	if type(car) ~= "string" or type(wear) ~= "number" then return nil end
	return { car = car, wear = wear, signature = (row.s or row[3]) == true }
end

local function rarityRank(carId)
	local car = Catalog.byId[carId]
	return if car then Catalog.rarities[car.rarity].rank else 0
end

function TradeView.new(panel, top, request, kit)
	local label, button, fit, rarityColorOf = kit.label, kit.button, kit.fit, kit.rarityColorOf
	local LEFT_W, RIGHT_W = kit.LEFT_W, kit.RIGHT_W
	local PAGE_H = kit.H - top - 14
	local SIDE_X = kit.RIGHT_X - 14 -- the page's own coordinates start 14 px into the book
	local MAX = Trading.maxOffer
	local page = {}
	local frame = UI.new("Frame", { Name = "Trade", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(kit.PAGE_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame

	local byCar, selected = {}, nil
	local data, rev, askedAt = nil, nil, 0 -- the server's trade state, its revision, when it was last asked for
	local opensAt = 0 -- os.clock() at which CONFIRM opens
	local showLog, log, logAskedAt = false, nil, 0
	local playersKey, copiesKey, logKey = nil, nil, nil
	local copyRows = {}
	local sentAt = 0 -- one tap at a time: the host takes four actions a second

	local function send(action, arg)
		if os.clock() < sentAt then return end
		sentAt = os.clock() + 0.3
		request("garage", "trade", action, arg)
	end

	local function scroller(name)
		local list = UI.new("ScrollingFrame", { Name = name, Position = UDim2.fromOffset(0, 32), Size = UDim2.fromOffset(LEFT_W, PAGE_H - 32),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
			AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Visible = false, Parent = frame }, { UI.corner(10) })
		UI.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 10),
			PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), Parent = list })
		return list
	end
	local function clear(list)
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
	end
	local ROW_W = LEFT_W - 22

	-- Left side: a heading over one of three lists.
	local heading = fit(label(frame, 2, 0, LEFT_W - 100, 28, 14, C.Text), 14)
	local playersList, copiesList, logList = scroller("Players"), scroller("Copies"), scroller("History")
	local empty = label(frame, 14, 44, LEFT_W - 28, 60, 12, C.Muted, UI.BodyFont)
	empty.TextWrapped = true
	empty.TextYAlignment = Enum.TextYAlignment.Top
	local logButton

	-- Right side, no trade open: how it works, what is left today, the last result.
	local info = UI.new("Frame", { Name = "Info", Position = UDim2.fromOffset(SIDE_X, 0), Size = UDim2.fromOffset(RIGHT_W, PAGE_H),
		BackgroundTransparency = 1, Parent = frame })
	label(info, 0, 0, RIGHT_W, 20, 14, C.Text).Text = "HOW TRADING WORKS"
	-- A lot of words for the box: it shrinks to fit instead of running into the line below.
	local rules = fit(label(info, 0, 24, RIGHT_W, 150, 11, C.Muted, UI.BodyFont), 11)
	rules.TextWrapped = true
	rules.TextYAlignment = Enum.TextYAlignment.Top
	rules.Text = string.format(
		"1. Invite a player in this server.\n2. You both put in up to %d cars.\n3. You both LOCK IN, read the other side, then CONFIRM.\n\nCars for cars only, and nothing can be undone after CONFIRM. A car you get can't be traded again for %d days.\n\nNever trade for a promise of something outside this screen. Selling cars for Robux or real money breaks Roblox's rules. Report scams from the Roblox menu.",
		MAX, TR.RelockDays)
	local why = label(info, 0, 178, RIGHT_W, 44, 11, C.Warning, UI.BodyFont)
	why.TextWrapped = true
	why.TextYAlignment = Enum.TextYAlignment.Top
	local lastTitle = label(info, 0, 226, RIGHT_W, 16, 10, C.Muted)
	local lastText = label(info, 0, 242, RIGHT_W, 58, 11, C.Text, UI.BodyFont)
	lastText.TextWrapped = true
	lastText.TextYAlignment = Enum.TextYAlignment.Top

	-- Right side, a trade open: both offers, the warnings, the buttons.
	local deal = UI.new("Frame", { Name = "Deal", Position = UDim2.fromOffset(SIDE_X, 0), Size = UDim2.fromOffset(RIGHT_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = frame })
	local giveTitle = label(deal, 0, 0, RIGHT_W, 18, 12, C.Text)
	local getTitle = fit(label(deal, 0, 20 + MAX * 16, RIGHT_W, 18, 12, C.Text), 12)
	local giveSlots, getSlots = {}, {}
	for position = 1, MAX do
		local give = label(deal, 0, 18 + (position - 1) * 16, RIGHT_W, 15, 11, C.Muted, UI.BodyFont)
		give.TextTruncate = Enum.TextTruncate.AtEnd
		giveSlots[position] = give
		local get = label(deal, 0, 38 + MAX * 16 + (position - 1) * 16, RIGHT_W, 15, 11, C.Muted, UI.BodyFont)
		get.TextTruncate = Enum.TextTruncate.AtEnd
		getSlots[position] = get
	end
	local warnY = 40 + MAX * 32
	-- At most three short lines (CarTrading.warnings); anything longer is cut, never spilled on the buttons.
	local warning = label(deal, 0, warnY, RIGHT_W, math.max(20, PAGE_H - 66 - warnY), 10, C.Rage, UI.BodyFont)
	warning.TextWrapped = true
	warning.TextYAlignment = Enum.TextYAlignment.Top
	warning.TextTruncate = Enum.TextTruncate.AtEnd
	warning.ClipsDescendants = true
	local status = fit(label(deal, 0, PAGE_H - 62, RIGHT_W, 24, 10, C.Muted, UI.BodyFont), 10)
	status.TextWrapped = true
	local cancel, unlock, main

	local function copyByUid(uid)
		for _, copies in byCar do
			for _, copy in copies do
				if copy.uid == uid then return copy end
			end
		end
		return nil
	end
	local function live()
		return if data and type(data.live) == "table" then data.live else nil
	end
	local function mine()
		local trade = live()
		return if trade and type(trade.mine) == "table" then trade.mine else {}
	end
	local function offeredOf(carId)
		local total = 0
		for _, uid in mine() do
			local copy = copyByUid(uid)
			if copy and copy.car == carId then total += 1 end
		end
		return total
	end

	-- The player list: rebuilt only when it changed, so a state message doesn't scroll it to the top.
	local function paintPlayers()
		local players = if data and type(data.players) == "table" then data.players else {}
		local blocked = data ~= nil and data.why ~= nil
		local key = if blocked then "x" else "-"
		for _, row in players do
			key ..= string.format("|%s:%s:%s:%s", tostring(row.id), tostring(row.name), tostring(row.asked), tostring(row.can))
		end
		if key == playersKey then return #players end
		playersKey = key
		clear(playersList)
		for position, row in players do
			if type(row) == "table" and type(row.id) == "number" then
				local line = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 36), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
					LayoutOrder = position, Parent = playersList }, { UI.corner(6) })
				local name = label(line, 10, 0, 180, 36, 13, C.Text)
				name.TextTruncate = Enum.TextTruncate.AtEnd
				name.Text = tostring(row.name)
				if row.asked == "in" then
					name.TextColor3 = C.Warning
					fit(button(line, "Accept", "ACCEPT", ROW_W - 164, 4, 80, 28, C.Blue, function() send("accept", row.id) end), 12)
					fit(button(line, "Decline", "DECLINE", ROW_W - 80, 4, 74, 28, C.PanelLight, function() send("decline", row.id) end), 12)
				else
					local note = label(line, ROW_W - 176, 0, 170, 36, 11, C.Muted, UI.BodyFont)
					note.TextXAlignment = Enum.TextXAlignment.Right
					if row.asked == "out" then
						note.Text = "INVITED"
					elseif row.can == true and not blocked then
						note.Text = ""
						fit(button(line, "Invite", "INVITE", ROW_W - 96, 4, 90, 28, C.Blue, function() send("invite", row.id) end), 12)
					elseif row.can == true then
						note.Text = ""
					else
						note.Text = "Can't trade right now"
					end
				end
			end
		end
		return #players
	end

	local function paintLog()
		local rows = log or {}
		local key = tostring(#rows) .. ":" .. tostring(rows[1] and rows[1].t)
		if key == logKey then return end
		logKey = key
		clear(logList)
		local now = os.time()
		local function side(list)
			local parts = {}
			for _, row in if type(list) == "table" then list else {} do
				local item = itemOf(row)
				if item then table.insert(parts, Trading.itemText(item)) end
			end
			return if #parts > 0 then table.concat(parts, ", ") else "nothing"
		end
		for position, row in rows do
			if type(row) == "table" then
				local line = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 62), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
					LayoutOrder = position, Parent = logList }, { UI.corner(6) })
				local head = label(line, 10, 3, ROW_W - 20, 16, 12, C.Text)
				head.TextTruncate = Enum.TextTruncate.AtEnd
				head.Text = string.format("%s   ·   %s", tostring(row.n or "A player"), ago(now - num(row.t, now)))
				local gave = label(line, 10, 20, ROW_W - 20, 19, 10, C.Muted, UI.BodyFont)
				gave.TextTruncate = Enum.TextTruncate.AtEnd
				gave.Text = "You gave: " .. side(row.g)
				local got = label(line, 10, 39, ROW_W - 20, 19, 10, C.Cash, UI.BodyFont)
				got.TextTruncate = Enum.TextTruncate.AtEnd
				got.Text = "You got: " .. side(row.r)
			end
		end
	end

	-- The player's copies while a trade is open, best rarity first.
	local function paintCopies()
		local shown = {}
		for carId, copies in byCar do
			local car = Catalog.byId[carId]
			if car and Trading.accepts(carId) then
				for _, copy in copies do
					table.insert(shown, { copy = copy, car = car })
				end
			end
		end
		table.sort(shown, function(a, b)
			local ra, rb = rarityRank(a.car.id), rarityRank(b.car.id)
			if ra ~= rb then return ra > rb end
			if a.car.label ~= b.car.label then return a.car.label < b.car.label end
			return Copies.better(a.copy, b.copy)
		end)
		local key = ""
		for _, item in shown do key ..= item.copy.uid end
		if key ~= copiesKey then
			copiesKey = key
			clear(copiesList)
			table.clear(copyRows)
			for position, item in shown do
				local copy, car = item.copy, item.car
				local band = Copies.condition(copy.wear)
				local b = UI.new("TextButton", { Name = copy.uid, Text = "", AutoButtonColor = true, Size = UDim2.fromOffset(ROW_W, 30),
					BackgroundColor3 = C.Ink, BorderSizePixel = 0, LayoutOrder = position, Parent = copiesList }, { UI.corner(6) })
				local stroke = UI.stroke(C.Cash, 2)
				stroke.Enabled = false
				stroke.Parent = b
				local name = label(b, 10, 0, 128, 30, 12, rarityColorOf(car.rarity))
				name.TextTruncate = Enum.TextTruncate.AtEnd
				name.Text = car.label
				local condition = label(b, 142, 0, 126, 30, 11, if copy.signature then CP.SignatureColor else band.color, UI.BodyFont)
				condition.TextTruncate = Enum.TextTruncate.AtEnd
				condition.Text = Copies.label(copy.wear, copy.signature) .. string.format("  %.0f%%", copy.wear * 100)
				local tag = label(b, 270, 0, 96, 30, 10, C.Cash)
				tag.TextXAlignment = Enum.TextXAlignment.Right
				local row = { frame = b, stroke = stroke, name = name, tag = tag, copy = copy }
				b.Activated:Connect(function()
					local trade = live()
					if not trade or trade.running then return end
					send(if table.find(mine(), copy.uid) then "remove" else "add", copy.uid)
				end)
				table.insert(copyRows, row)
			end
		end
		local offer, now = mine(), os.time()
		for _, row in copyRows do
			local copy = row.copy
			local picked = table.find(offer, copy.uid) ~= nil
			local hold = Trading.holdLeft(copy.hold, now)
			local driving = not picked and copy.car == selected and #(byCar[copy.car] or {}) - offeredOf(copy.car) <= 1
			row.frame.BackgroundColor3 = if picked then C.PanelLight else C.Ink
			row.stroke.Enabled = picked
			row.tag.Text = if picked then "IN OFFER" elseif hold > 0 then "ON HOLD " .. Trading.spanText(hold)
				elseif driving then "DRIVING" else ""
			row.tag.TextColor3 = if picked then C.Cash else C.Muted
			row.name.TextTransparency = if not picked and (hold > 0 or driving) then 0.5 else 0
		end
		return #shown
	end

	local function paintDeal()
		local trade = live()
		if not trade then return end
		local other = if type(trade.with) == "table" then tostring(trade.with.name) else "them"
		-- While the swap runs the copies are already leaving the list: both sides stay as they were.
		if trade.running then
			page.ready = false
			main.Text, main.BackgroundColor3, main.TextColor3 = "TRADING…", C.PanelLight, C.Muted
			status.Text, status.TextColor3 = "Swapping the cars. Don't leave.", C.Muted
			cancel.Visible, unlock.Visible = false, false
			main.Position = UDim2.fromOffset(0, PAGE_H - 34)
			main.Size = UDim2.fromOffset(RIGHT_W, 34)
			return
		end
		local give, get, lastOf, counted = {}, {}, {}, {}
		for _, uid in mine() do
			local copy = copyByUid(uid)
			if copy then
				table.insert(give, { car = copy.car, wear = copy.wear, signature = copy.signature })
				counted[copy.car] = (counted[copy.car] or 0) + 1
			end
		end
		for carId, amount in counted do
			if #(byCar[carId] or {}) - amount < 1 then table.insert(lastOf, carId) end
		end
		table.sort(lastOf)
		for _, row in if type(trade.theirs) == "table" then trade.theirs else {} do
			local item = itemOf(row)
			if item then table.insert(get, item) end
		end
		giveTitle.Text = string.format("YOU GIVE   %d / %d", #give, MAX)
		getTitle.Text = string.format("YOU GET FROM %s   %d / %d", string.upper(other), #get, MAX)
		for position = 1, MAX do
			for _, pair in { { giveSlots, give }, { getSlots, get } } do
				local slot, item = pair[1][position], pair[2][position]
				if item then
					local car = Catalog.byId[item.car]
					slot.Text = Trading.itemText(item) .. string.format("  %.0f%%", item.wear * 100)
					slot.TextColor3 = if car then rarityColorOf(car.rarity) else C.Text
				else
					slot.Text = "empty"
					slot.TextColor3 = C.Muted
				end
			end
		end
		warning.Text = table.concat(Trading.warnings(give, get, lastOf), "\n")
		-- The buttons follow the trade's stage.
		local both = trade.lockedMe == true and trade.lockedThem == true
		local left = math.ceil(opensAt - os.clock())
		local caption, color, ready = "LOCK IN", C.Blue, true
		status.TextColor3 = C.Muted
		if not trade.lockedMe then
			status.Text = if trade.lockedThem then other .. " has locked in. Read their side, then lock in."
				elseif #give + #get == 0 then "Tap your cars on the left to put them in."
				else "Lock in when your side is right. Any change unlocks you both."
			ready = #give + #get > 0
			if not ready then color = C.PanelLight end
		elseif not both then
			caption, color, ready = "LOCKED IN", C.PanelLight, false
			status.Text = "Waiting for " .. other .. " to lock in."
		elseif trade.confirmedMe then
			caption, color, ready = "CONFIRMED", C.PanelLight, false
			status.Text = "Waiting for " .. other .. " to confirm."
		elseif left > 0 then
			caption, color, ready = string.format("CONFIRM IN %d", left), C.PanelLight, false
			status.Text = "Read both sides. A trade can't be undone."
			status.TextColor3 = C.Warning
		else
			caption, color = "CONFIRM TRADE", C.Cash
			status.Text = if trade.confirmedThem then other .. " has confirmed. A trade can't be undone."
				else "Read both sides. A trade can't be undone."
			status.TextColor3 = C.Warning
		end
		page.ready = ready
		main.Text = caption
		main.BackgroundColor3 = color
		main.TextColor3 = if ready then (if color == C.Cash then C.Ink else C.Text) else C.Muted
		local locked = trade.lockedMe == true or trade.lockedThem == true
		cancel.Visible = true
		unlock.Visible = locked
		local x = if locked then 132 else 66
		main.Position = UDim2.fromOffset(x, PAGE_H - 34)
		main.Size = UDim2.fromOffset(RIGHT_W - x, 34)
	end

	local function paint()
		local trade = live()
		info.Visible = trade == nil
		deal.Visible = trade ~= nil
		playersList.Visible = trade == nil and not showLog
		logList.Visible = trade == nil and showLog
		copiesList.Visible = trade ~= nil
		logButton.Visible = trade == nil
		logButton.Text = if showLog then "PLAYERS" else "HISTORY"
		empty.Text = ""
		if trade then
			heading.Text = "YOUR CARS   ·   TAP TO OFFER"
			if paintCopies() == 0 then empty.Text = "You have no cars to trade yet. Open a crate first." end
			paintDeal()
			return
		end
		if showLog then
			heading.Text = "YOUR LAST TRADES"
			paintLog()
			if not log then
				empty.Text = "Loading…"
			elseif #log == 0 then
				empty.Text = "No trades yet."
			end
		else
			heading.Text = "PLAYERS IN THIS SERVER"
			if not data then
				empty.Text = "Loading…"
			elseif paintPlayers() == 0 then
				empty.Text = "Nobody else is here yet. Trading needs another player in this server."
			end
		end
		why.Text = if not data then "" elseif data.why then tostring(data.why)
			else string.format("%d trade%s left today.", num(data.left, 0), if num(data.left, 0) == 1 then "" else "s")
		why.TextColor3 = if data and data.why then C.Warning else C.Muted
		local last = data and data.last
		if type(last) == "table" and type(last.text) == "string" then
			lastTitle.Text = if last.ok == true then "LAST TRADE" else "LAST TRY"
			lastText.Text = last.text
			lastText.TextColor3 = if last.ok == true then C.Cash else C.Text
		else
			lastTitle.Text, lastText.Text = "", ""
		end
	end

	logButton = button(frame, "History", "HISTORY", LEFT_W - 92, 0, 92, 26, C.Panel, function()
		showLog = not showLog
		-- The history is only sent when asked for.
		if showLog and os.clock() >= logAskedAt then
			logAskedAt = os.clock() + 5
			request("garage", "trade", "log")
		end
		paint()
	end)
	fit(logButton, 11)
	cancel = button(deal, "Cancel", "CANCEL", 0, PAGE_H - 34, 60, 34, C.PanelLight, function() send("cancel") end)
	fit(cancel, 11)
	unlock = button(deal, "Unlock", "CHANGE", 66, PAGE_H - 34, 60, 34, C.PanelLight, function() send("unlock") end)
	fit(unlock, 11)
	main = button(deal, "Main", "LOCK IN", 66, PAGE_H - 34, RIGHT_W - 66, 34, C.Blue, function()
		local trade = live()
		if not trade or not page.ready then return end
		-- With the revision of the offers on screen: the server refuses if they changed meanwhile.
		send(if trade.lockedMe then "confirm" else "lock", trade.rev)
	end)
	fit(main, 14)

	-- Every state message passes through here, open tab or not: the trade state rides along only
	-- when it changed, and a revision without it means this view missed one, so it asks.
	function page.take(state)
		if type(state) ~= "table" then return end
		local sent = num(state.tradeRev, nil)
		if type(state.trade) == "table" then
			local before = data and type(data.last) == "table" and data.last.seq
			data, rev = state.trade, sent
			local trade = live()
			if trade and type(trade.confirmIn) == "number" then opensAt = os.clock() + trade.confirmIn end
			if type(data.log) == "table" then
				log, logKey = data.log, nil
			elseif type(data.last) == "table" and data.last.seq ~= before and log then
				-- A trade just ended: the history on screen is one short. Ask for it again.
				log, logAskedAt = nil, os.clock() + 5
				request("garage", "trade", "log")
			end
		elseif sent and sent ~= rev and os.clock() >= askedAt then
			askedAt = os.clock() + 3
			request("garage", "trade", "state")
		end
	end

	-- `copies` by car id, best first; `equipped` = the car being driven.
	function page.refresh(copies, equipped)
		byCar, selected = copies, equipped
		if frame.Visible then paint() end
	end

	-- The tab was opened: who can trade changes with time (playtime, the day), so ask afresh.
	function page.opened()
		if os.clock() >= askedAt then
			askedAt = os.clock() + 3
			request("garage", "trade", "state")
		end
		paint()
	end

	-- Whether the tab should catch the eye: an invite is waiting, or a trade is open.
	function page.calling()
		if not data then return false end
		if live() then return true end
		for _, row in if type(data.players) == "table" then data.players else {} do
			if type(row) == "table" and row.asked == "in" then return true end
		end
		return false
	end

	local lastWait = nil
	function page.tick()
		if not frame.Visible then return end
		local trade = live()
		if not trade then
			-- Who can trade changes with time and nobody is told: look again now and then.
			if os.clock() >= askedAt + 17 then
				askedAt = os.clock() + 3
				request("garage", "trade", "state")
			end
			return
		end
		-- The countdown on CONFIRM, without rebuilding anything else.
		local left = math.ceil(opensAt - os.clock())
		if left ~= lastWait then
			lastWait = left
			paintDeal()
		end
	end

	return page
end

return TradeView
