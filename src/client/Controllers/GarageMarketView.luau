--[[ The MARKET tab of the collection book: sell copies of cars to other players for cash, and buy
	theirs (Config.Collection.Market, shared CarMarket, server GarageMarket; docs/CAR_ECONOMY.md
	stage 4).

	Two screens in one page, switched by the BUY / SELL buttons at the top:
	  * BUY: on the left every car that has a listing, with its lowest price; on the right the
	    cheapest listings of the car that was picked (condition, wear and price of each exact copy),
	    what it sold for lately, and one BUY button that has to be tapped twice.
	  * SELL: on the left the player's own copies; on the right the price of the picked copy (set
	    with - and + buttons, never typed), what the seller is paid after the fee, LIST, and the
	    player's listings with TAKE DOWN.

	It only sends intents ("garage", "market", action, arg) and draws what the server sends
	(`state.market`, see GarageMarket.snapshot). Nothing here decides anything: a price is checked
	again by the server, a listing is drawn from the server's rows, and who is selling is never sent.
	No text a player wrote appears anywhere on this page.

	GarageView makes it with `MarketView.new(panel, top, request, kit)`; `kit` lends it the book's
	own label / button / car thumbnail helpers and sizes, so both look the same. ]]
local RS = game:GetService("ReplicatedStorage")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies)
local Rules = require(RS.RoadRage.CarMarket)
local Sfx = require(RS.RoadRage:WaitForChild("Sfx")) -- sounds play in the player's SOUND groups
local Trading = require(RS.RoadRage.CarTrading)

local C = UI.Colors
local MK = Config.Collection.Market
local ARM_SECONDS = 4 -- how long BUY stays armed after the first tap

local MarketView = {}

local function num(value, fallback)
	return if type(value) == "number" and value == value then value else fallback
end

local function money(amount)
	local text = tostring(math.floor(amount))
	local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return "$" .. (out:gsub("^,", ""))
end

-- "just now", "12m ago", "5h ago", "3d ago"
local function ago(seconds)
	seconds = math.max(0, seconds)
	if seconds < 60 then return "just now" end
	if seconds < 3600 then return string.format("%dm ago", seconds // 60) end
	if seconds < 86400 then return string.format("%dh ago", seconds // 3600) end
	return string.format("%dd ago", seconds // 86400)
end

local function rarityRank(carId)
	local car = Catalog.byId[carId]
	return if car then Catalog.rarities[car.rarity].rank else 0
end

-- "⭐ Factory Fresh · 3.2% wear"
local function conditionText(wear, signature)
	return string.format("%s  ·  %.1f%% wear", Copies.label(wear, signature), wear * 100)
end

local function centered(object)
	object.TextXAlignment = Enum.TextXAlignment.Center
	return object
end

local function sound(key, pitch)
	pcall(Sfx.play, key, nil, { pitch = pitch, lifetime = 6 })
end

-- Prices move in round steps, so two taps on + are worth something at every price. The steps are
-- the server's rule too (CarMarket.step): it takes no price that isn't on one.
local stepOf, snap = Rules.step, Rules.snap

function MarketView.new(panel, top, request, kit)
	local label, button, fit, rarityColorOf, thumb = kit.label, kit.button, kit.fit, kit.rarityColorOf, kit.thumb
	local PAGE_W, LEFT_W, RIGHT_W = kit.PAGE_W, kit.LEFT_W, kit.RIGHT_W
	local PAGE_H = kit.H - top - 14
	local SIDE_X = kit.RIGHT_X - 14 -- the page's own coordinates start 14 px into the book
	local LIST_Y = 32
	local LIST_H = PAGE_H - LIST_Y
	local page = {}
	local frame = UI.new("Frame", { Name = "Market", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(PAGE_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame

	local mode = "buy"
	local data, rev, askedAt, receivedAt = nil, nil, 0, 0 -- the server's market state, its revision, when it was asked for and when it came
	local board, boardAskedAt, boardKey = nil, -math.huge, nil -- the front page: { { car id, lowest price, how many } }
	local browse, viewing, browseKey = nil, nil, nil -- one car's listings, and the car being looked at
	local browseAskedAt = 0 -- when that car's listings were last asked for (asked again if no answer comes)
	local picked = nil -- the listing that BUY would buy: { lid, price, wear, sig, mine }
	local armed, armedUntil = nil, 0 -- the listing id BUY was tapped once for
	local log, logAskedAt, logKey = nil, 0, nil
	local byCar, selected = {}, nil -- the player's copies by car id, and the car they are driving
	local copiesFrom, copiesKey = nil, nil
	local sellUid, sellPrice = nil, nil -- the copy being priced, and its price
	local mineKey = nil
	local sentAt = 0 -- one tap at a time: the host takes four actions a second
	local boardRows, copyRows = {}, {}
	local paint -- defined at the end

	local function send(action, arg)
		if os.clock() < sentAt then return false end
		sentAt = os.clock() + 0.3
		request("garage", "market", action, arg)
		return true
	end

	local function clear(list)
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
	end

	local function scroller(parent, name, x, y, w, h)
		local list = UI.new("ScrollingFrame", { Name = name, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
			AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = parent }, { UI.corner(10) })
		UI.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 10),
			PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), Parent = list })
		return list
	end

	-- A row of a list: a dark button with one outline that turns white when it is the picked one.
	local function row(list, name, order, width, height)
		local b = UI.new("TextButton", { Name = name, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Ink,
			BorderSizePixel = 0, Size = UDim2.fromOffset(width, height), LayoutOrder = order, Parent = list }, { UI.corner(7) })
		local stroke = UI.stroke(C.PanelLight, 2, 0.4)
		stroke.Parent = b
		return b, stroke
	end

	------------------------------------------------------------------------------------------------
	-- The top bar
	------------------------------------------------------------------------------------------------
	local buyTab = button(frame, "Buy", "🛒 BUY", 0, 0, 96, 26, C.Blue, function()
		mode = "buy"
		paint()
	end)
	local sellTab = button(frame, "Sell", "💰 SELL", 102, 0, 124, 26, C.Panel, function()
		mode = "sell"
		paint()
	end)
	fit(buyTab, 13)
	fit(sellTab, 13)
	-- Why the market is shut for this player, or the one line of rules.
	local status = label(frame, 236, 0, PAGE_W - 236, 26, 11, C.Muted, UI.BodyFont)
	status.TextTruncate = Enum.TextTruncate.AtEnd
	status.TextXAlignment = Enum.TextXAlignment.Right

	------------------------------------------------------------------------------------------------
	-- BUY: the front page and one car's listings
	------------------------------------------------------------------------------------------------
	local buyPage = UI.new("Frame", { Name = "BuyPage", Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundTransparency = 1, Parent = frame })
	local boardList = scroller(buyPage, "Board", 0, LIST_Y, LEFT_W, LIST_H)
	local BOARD_W = LEFT_W - 22
	local boardEmpty = label(buyPage, 20, LIST_Y + 60, LEFT_W - 40, 60, 13, C.Muted, UI.BodyFont)
	boardEmpty.TextWrapped = true
	centered(boardEmpty)

	local detail = UI.new("Frame", { Name = "Detail", Position = UDim2.fromOffset(SIDE_X, LIST_Y), Size = UDim2.fromOffset(RIGHT_W, LIST_H),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = buyPage }, { UI.corner(10) })
	local INNER = RIGHT_W - 20
	local carName = fit(label(detail, 10, 8, INNER, 20, 16, C.Text), 16)
	local carLine = label(detail, 10, 28, INNER, 14, 10, C.Muted)
	carLine.TextTruncate = Enum.TextTruncate.AtEnd
	local salesLine = label(detail, 10, 44, INNER, 26, 10, C.Muted, UI.BodyFont)
	salesLine.TextWrapped = true
	salesLine.TextYAlignment = Enum.TextYAlignment.Top
	local listings = scroller(detail, "Listings", 6, 74, RIGHT_W - 12, LIST_H - 74 - 62)
	listings.BackgroundColor3 = C.Ink
	local LISTING_W = RIGHT_W - 12 - 22
	local pickLine = label(detail, 10, LIST_H - 56, INNER, 14, 10, C.Muted, UI.BodyFont)
	pickLine.TextTruncate = Enum.TextTruncate.AtEnd
	local buyButton
	buyButton = button(detail, "BuyNow", "BUY", 10, LIST_H - 40, INNER, 32, C.Good, function()
		if not picked or not data then return end
		if data.why then return end
		if picked.mine then return end
		if armed == picked.lid and os.clock() < armedUntil then
			-- The second tap: the listing and the price that were on screen, nothing else.
			if send("buy", { picked.lid, picked.price }) then
				armed = nil
				sound("Click", 1.1)
				paint()
			end
			return
		end
		armed, armedUntil = picked.lid, os.clock() + ARM_SECONDS
		sound("Click")
		paint()
	end)
	fit(buyButton, 14)

	-- What the right side shows before a car is picked: the rules, and the player's own recent
	-- sales and purchases.
	local help = UI.new("Frame", { Name = "Help", Position = UDim2.fromOffset(SIDE_X, LIST_Y), Size = UDim2.fromOffset(RIGHT_W, LIST_H),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = buyPage }, { UI.corner(10) })
	fit(label(help, 10, 8, INNER, 20, 15, C.Accent), 15).Text = "THE CASH MARKET"
	local rules = label(help, 10, 30, INNER, 92, 11, C.Text, UI.BodyFont)
	rules.TextWrapped = true
	rules.TextYAlignment = Enum.TextYAlignment.Top
	rules.Text = string.format(
		"Buy the exact car you see: its condition and wear are shown, nothing is random. Selling costs a %d%% fee. A car you buy can't be sold or traded for %d days.\n\nCash only buys things in this game. Selling cars or cash for Robux or real money breaks Roblox's rules: report scams from the Roblox menu.",
		Rules.feePercent, Config.Collection.Trading.RelockDays)
	rules.Size = UDim2.fromOffset(INNER, 118)
	fit(rules, 11) -- seven lines at full size; smaller if a font draws wider
	rules.TextWrapped = true
	label(help, 10, 152, INNER, 16, 11, C.Muted).Text = "YOUR RECENT SALES AND BUYS"
	local logList = scroller(help, "Log", 6, 170, RIGHT_W - 12, LIST_H - 170 - 6)
	logList.BackgroundColor3 = C.Ink

	------------------------------------------------------------------------------------------------
	-- SELL: the player's copies, the price of one, and their listings
	------------------------------------------------------------------------------------------------
	local sellPage = UI.new("Frame", { Name = "SellPage", Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundTransparency = 1, Visible = false, Parent = frame })
	local copiesList = scroller(sellPage, "Copies", 0, LIST_Y, LEFT_W, LIST_H)
	local COPY_W = LEFT_W - 22
	local copiesEmpty = label(sellPage, 20, LIST_Y + 60, LEFT_W - 40, 60, 13, C.Muted, UI.BodyFont)
	copiesEmpty.TextWrapped = true
	centered(copiesEmpty)
	copiesEmpty.Text = "No cars to sell yet. Cars come out of crates and from the dealership."

	local PRICE_H = 170
	local pricing = UI.new("Frame", { Name = "Pricing", Position = UDim2.fromOffset(SIDE_X, LIST_Y), Size = UDim2.fromOffset(RIGHT_W, PRICE_H),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = sellPage }, { UI.corner(10) })
	local sellName = fit(label(pricing, 10, 8, INNER, 18, 14, C.Text), 14)
	local sellLine = label(pricing, 10, 26, INNER, 14, 10, C.Muted, UI.BodyFont)
	sellLine.TextTruncate = Enum.TextTruncate.AtEnd
	local sellHint = fit(label(pricing, 10, 40, INNER, 14, 10, C.Muted, UI.BodyFont), 10) -- long with a Legendary's limits
	local priceText = centered(fit(label(pricing, 62, 58, RIGHT_W - 124, 30, 22, C.Cash, UI.DisplayFont), 22))
	local sellPrompt = label(pricing, 16, 50, RIGHT_W - 32, 70, 12, C.Muted, UI.BodyFont)
	sellPrompt.TextWrapped = true
	centered(sellPrompt)
	sellPrompt.Text = "Pick one of your cars on the left to put it on the market."
	local netLine = centered(label(pricing, 10, 118, INNER, 14, 10, C.Muted, UI.BodyFont))
	local controls = {}

	-- The copy being priced, from the copies the book last handed over.
	local function sellCopy()
		if not sellUid then return nil end
		for _, copies in byCar do
			for _, copy in copies do
				if copy.uid == sellUid then return copy end
			end
		end
		return nil
	end

	local function lowestOf(carId)
		for _, entry in board or {} do
			if type(entry) == "table" and entry[1] == carId then return num(entry[2], nil) end
		end
		return nil
	end

	local function setPrice(value)
		local copy = sellCopy()
		if not copy then return end
		local low, high = Rules.limits(copy.car, copy.signature)
		if not low or not high then return end
		sellPrice = snap(value, low, high)
		paint()
	end
	local function nudge(steps)
		if sellPrice then setPrice(sellPrice + steps * stepOf(sellPrice)) end
	end
	for _, spec in { { "Less10", "--", 10, -10 }, { "Less", "-", 36, -1 }, { "More", "+", RIGHT_W - 60, 1 }, { "More10", "++", RIGHT_W - 34, 10 } } do
		local b = button(pricing, spec[1], spec[2], spec[3], 58, 24, 30, C.PanelLight, function()
			sound("Click")
			nudge(spec[4])
		end)
		fit(b, 14)
		table.insert(controls, b)
	end
	local presetW = (INNER - 12) / 3
	for position, spec in { { "Min", "LOWEST ALLOWED" }, { "Match", "MATCH LOWEST" }, { "Max", "HIGHEST" } } do
		local b = button(pricing, spec[1], spec[2], 10 + (position - 1) * (presetW + 6), 94, presetW, 20, C.PanelLight, function()
			local copy = sellCopy()
			if not copy then return end
			local low, high = Rules.limits(copy.car, copy.signature)
			if not low or not high then return end
			sound("Click")
			if spec[1] == "Min" then
				setPrice(low)
			elseif spec[1] == "Max" then
				setPrice(high)
			else
				setPrice(lowestOf(copy.car) or sellPrice or low)
			end
		end)
		fit(b, 9)
		table.insert(controls, b)
	end
	local listButton = button(pricing, "List", "LIST IT", 10, PRICE_H - 34, INNER, 28, C.Good, function()
		local copy = sellCopy()
		if not copy or not sellPrice or not data or data.why then return end
		if send("list", { copy.uid, sellPrice }) then
			sound("Click", 1.1)
			sellUid, sellPrice = nil, nil
			paint()
		end
	end)
	fit(listButton, 13)

	local mineTitle = label(sellPage, SIDE_X + 4, LIST_Y + PRICE_H + 6, RIGHT_W - 8, 16, 11, C.Muted)
	local mineList = scroller(sellPage, "Mine", SIDE_X, LIST_Y + PRICE_H + 24, RIGHT_W, LIST_H - PRICE_H - 24)
	local MINE_W = RIGHT_W - 22
	local mineRows = {}

	------------------------------------------------------------------------------------------------
	-- Painting
	------------------------------------------------------------------------------------------------
	local function paintBoard()
		local rows = {}
		for _, entry in board or {} do
			local car = type(entry) == "table" and Catalog.byId[entry[1]]
			local low, count = type(entry) == "table" and num(entry[2], nil), type(entry) == "table" and num(entry[3], nil)
			if car and low and count and count > 0 then table.insert(rows, { car = car, low = low, count = count }) end
		end
		table.sort(rows, function(a, b)
			local ra, rb = rarityRank(a.car.id), rarityRank(b.car.id)
			if ra ~= rb then return ra > rb end
			return a.car.label < b.car.label
		end)
		local ids = table.create(#rows)
		for position, entry in rows do ids[position] = entry.car.id end
		local key = table.concat(ids, "|")
		if key ~= boardKey then
			boardKey = key
			clear(boardList)
			table.clear(boardRows)
			for position, entry in rows do
				local car = entry.car
				local b, stroke = row(boardList, car.id, position, BOARD_W, 46)
				thumb(b, 4, 3, 62, 40, car.id)
				local name = fit(label(b, 72, 5, BOARD_W - 72 - 112, 18, 13, rarityColorOf(car.rarity)), 13)
				name.Text = car.label
				local count = label(b, 72, 24, BOARD_W - 72 - 112, 14, 10, C.Muted, UI.BodyFont)
				local price = fit(label(b, BOARD_W - 108, 6, 100, 20, 15, C.Cash), 15)
				price.TextXAlignment = Enum.TextXAlignment.Right
				local from = label(b, BOARD_W - 108, 26, 100, 12, 9, C.Muted, UI.BodyFont)
				from.TextXAlignment = Enum.TextXAlignment.Right
				from.Text = "lowest price"
				boardRows[car.id] = { stroke = stroke, count = count, price = price }
				b.Activated:Connect(function()
					sound("Click")
					viewing, browse, browseKey, picked, armed = car.id, nil, nil, nil, nil
					-- If this one is dropped (two taps in a row), page.tick asks again.
					browseAskedAt = os.clock()
					send("browse", car.id)
					paint()
				end)
			end
		end
		for _, entry in rows do
			local made = boardRows[entry.car.id]
			if made then
				made.count.Text = string.format("%s  ·  %d for sale", string.upper(entry.car.rarity), entry.count)
				made.price.Text = money(entry.low)
				made.stroke.Color = if viewing == entry.car.id then C.Text else C.PanelLight
				made.stroke.Transparency = if viewing == entry.car.id then 0 else 0.4
			end
		end
		boardEmpty.Visible = #rows == 0
		boardEmpty.Text = if board then "Nothing is for sale right now. Be the first: tap SELL." else "Reading the market…"
	end

	local function paintDetail()
		local car = viewing and Catalog.byId[viewing]
		detail.Visible, help.Visible = car ~= nil, car == nil
		if not car then return end
		carName.Text, carName.TextColor3 = car.label, rarityColorOf(car.rarity)
		carLine.Text = string.upper(car.rarity) .. (if car.price then "   ·   dealership " .. money(car.price) else "   ·   not at the dealership")
		local rows = {}
		if browse and browse.car == car.id and type(browse.rows) == "table" then
			for _, entry in browse.rows do
				if type(entry) == "table" and type(entry[1]) == "string" and num(entry[2], nil) and num(entry[3], nil) then
					table.insert(rows, { lid = entry[1], price = entry[2], wear = entry[3], sig = entry[4] == true, mine = entry[5] == true })
				end
			end
			local parts = {}
			for position, sale in if type(browse.sales) == "table" then browse.sales else {} do
				if position > 4 then break end
				if type(sale) == "table" and num(sale[1], nil) then table.insert(parts, money(sale[1])) end
			end
			salesLine.Text = if #parts > 0 then "Sold lately for " .. table.concat(parts, ", ")
				else string.format("No sales in the last %d days.", MK.SalesDays)
		else
			salesLine.Text = "Reading the listings…"
		end
		local ids = table.create(#rows)
		for position, entry in rows do ids[position] = entry.lid end
		local key = car.id .. ":" .. table.concat(ids, "|")
		-- The picked listing must still be there.
		local still = nil
		for _, entry in rows do
			if picked and entry.lid == picked.lid then still = entry end
		end
		picked = still or rows[1]
		if key ~= browseKey then
			browseKey = key
			clear(listings)
			for position, entry in rows do
				local b, stroke = row(listings, entry.lid, position, LISTING_W, 34)
				local band = Copies.condition(entry.wear)
				local name = fit(label(b, 8, 3, LISTING_W - 102, 15, 11, if entry.sig then Config.Collection.Copies.SignatureColor else band.color), 11)
				name.Text = Copies.label(entry.wear, entry.sig)
				local wear = label(b, 8, 18, LISTING_W - 102, 12, 9, C.Muted, UI.BodyFont)
				wear.Text = string.format("%.1f%% wear", entry.wear * 100) .. (if entry.mine then "  ·  YOURS" else "")
				local price = fit(label(b, LISTING_W - 90, 7, 82, 20, 14, C.Cash), 14)
				price.TextXAlignment = Enum.TextXAlignment.Right
				price.Text = money(entry.price)
				b:SetAttribute("Listing", entry.lid)
				b.Activated:Connect(function()
					sound("Click")
					picked, armed = entry, nil
					paint()
				end)
				b:SetAttribute("Row", position)
				stroke.Name = "Pick"
			end
		end
		for _, child in listings:GetChildren() do
			local stroke = child:FindFirstChild("Pick")
			if stroke then
				local on = picked ~= nil and child:GetAttribute("Listing") == picked.lid
				stroke.Color = if on then C.Text else C.PanelLight
				stroke.Transparency = if on then 0 else 0.4
			end
		end
		if not picked then
			pickLine.Text = if browse and browse.car == car.id then "None for sale right now." else ""
			buyButton.Text, buyButton.BackgroundColor3 = "NOTHING TO BUY", C.PanelLight
			return
		end
		local isArmed = armed == picked.lid and os.clock() < armedUntil
		-- At the moment of paying: what the buyer can't do with it afterwards.
		pickLine.Text = if isArmed and not picked.mine
			then string.format("You can't sell or trade it for %d days.", Config.Collection.Trading.RelockDays)
			else conditionText(picked.wear, picked.sig)
		pickLine.TextColor3 = if isArmed and not picked.mine then C.Warning else C.Muted
		if picked.mine then
			buyButton.Text, buyButton.BackgroundColor3 = "YOUR LISTING", C.PanelLight
		elseif data and data.why then
			buyButton.Text, buyButton.BackgroundColor3 = "MARKET LOCKED", C.PanelLight
		elseif isArmed then
			buyButton.Text, buyButton.BackgroundColor3 = "TAP AGAIN: PAY " .. money(picked.price), C.Accent
		else
			buyButton.Text, buyButton.BackgroundColor3 = "BUY FOR " .. money(picked.price), C.Good
		end
	end

	local function paintLog()
		local rows = if type(log) == "table" then log else {}
		local key = tostring(#rows) .. ":" .. tostring(rows[1] and rows[1][7])
		if key == logKey then return end
		logKey = key
		clear(logList)
		local width = RIGHT_W - 12 - 22
		if #rows == 0 then
			local none = label(logList, 0, 0, width, 30, 10, C.Muted, UI.BodyFont)
			none.Size = UDim2.fromOffset(width, 30)
			none.TextWrapped = true
			none.Text = if log then "Nothing yet." else "…"
			return
		end
		for position, entry in rows do
			if type(entry) == "table" and type(entry[2]) == "string" then
				local car = Catalog.byId[entry[2]]
				local sold = entry[1] == true
				local line = UI.new("Frame", { Size = UDim2.fromOffset(width, 30), BackgroundTransparency = 1, LayoutOrder = position, Parent = logList })
				local name = fit(label(line, 2, 0, width - 80, 15, 11, if car then rarityColorOf(car.rarity) else C.Text), 11)
				name.Text = (if sold then "SOLD  " else "BOUGHT  ") .. (if car then car.label else entry[2])
				local what = label(line, 2, 15, width - 4, 12, 9, C.Muted, UI.BodyFont)
				what.TextTruncate = Enum.TextTruncate.AtEnd
				what.Text = string.format("%s  ·  %s", Copies.label(num(entry[3], 0), entry[4] == true), ago(num(entry[7], 0)))
				local cash = label(line, width - 78, 0, 76, 15, 11, if sold then C.Cash else C.Text)
				cash.TextXAlignment = Enum.TextXAlignment.Right
				cash.Text = if sold then "+" .. money(num(entry[6], 0)) else "-" .. money(num(entry[5], 0))
			end
		end
	end

	local function paintCopies()
		local shown = nil
		if byCar ~= copiesFrom then
			copiesFrom = byCar
			shown = {}
			for carId, copies in byCar do
				local car = Catalog.byId[carId]
				if car and Rules.accepts(carId) then
					for _, copy in copies do table.insert(shown, { copy = copy, car = car }) end
				end
			end
			table.sort(shown, function(a, b)
				local ra, rb = rarityRank(a.car.id), rarityRank(b.car.id)
				if ra ~= rb then return ra > rb end
				if a.car.label ~= b.car.label then return a.car.label < b.car.label end
				return Copies.better(a.copy, b.copy)
			end)
			local uids = table.create(#shown)
			for position, item in shown do uids[position] = item.copy.uid end
			local key = table.concat(uids, "|")
			if key == copiesKey then
				for position, item in shown do
					if copyRows[position] then copyRows[position].copy = item.copy end
				end
				shown = nil
			else
				copiesKey = key
			end
		end
		if shown then
			clear(copiesList)
			table.clear(copyRows)
			for position, item in shown do
				local copy, car = item.copy, item.car
				local b, stroke = row(copiesList, copy.uid, position, COPY_W, 30)
				local name = fit(label(b, 8, 6, 150, 18, 12, rarityColorOf(car.rarity)), 12)
				name.Text = car.label
				local band = Copies.condition(copy.wear)
				local cond = fit(label(b, 164, 6, 114, 18, 11, if copy.signature then Config.Collection.Copies.SignatureColor else band.color), 11)
				cond.Text = Copies.label(copy.wear, copy.signature)
				local state = label(b, COPY_W - 92, 6, 84, 18, 10, C.Muted, UI.BodyFont)
				state.TextXAlignment = Enum.TextXAlignment.Right
				local made = { copy = copy, car = car, stroke = stroke, state = state, button = b }
				copyRows[position] = made
				b.Activated:Connect(function()
					local now = workspace:GetServerTimeNow()
					if Trading.holdLeft(made.copy.hold, now) > 0 then return end
					sound("Click")
					sellUid = made.copy.uid
					local low, high = Rules.limits(made.car.id, made.copy.signature)
					if low and high then
						-- A first price: the lowest listing there is, else half the dealership's.
						sellPrice = snap(lowestOf(made.car.id) or (if made.car.price then made.car.price * 0.5 else low * 3), low, high)
					end
					paint()
				end)
			end
		end
		local now = workspace:GetServerTimeNow()
		for _, made in copyRows do
			local copy = made.copy
			local hold = Trading.holdLeft(copy.hold, now)
			local only = selected == copy.car and #(byCar[copy.car] or {}) <= 1
			made.state.Text = if hold > 0 then "on hold " .. Trading.spanText(hold) elseif only then "driving" else string.format("%.1f%%", copy.wear * 100)
			made.button.BackgroundTransparency = if hold > 0 then 0.5 else 0
			local on = sellUid == copy.uid
			made.stroke.Color = if on then C.Text else C.PanelLight
			made.stroke.Transparency = if on then 0 else 0.4
		end
		copiesEmpty.Visible = #copyRows == 0
	end

	local function paintPricing()
		local copy = sellCopy()
		if sellUid and not copy then sellUid, sellPrice = nil, nil end -- it left the garage
		local car = copy and Catalog.byId[copy.car]
		local low, high = nil, nil
		if copy and car then low, high = Rules.limits(copy.car, copy.signature) end
		local ready = copy ~= nil and car ~= nil and low ~= nil and sellPrice ~= nil
		sellPrompt.Visible = not ready
		for _, control in controls do control.Visible = ready end
		sellName.Visible, sellLine.Visible, sellHint.Visible = ready, ready, ready
		priceText.Visible, netLine.Visible, listButton.Visible = ready, ready, ready
		if not ready then return end
		sellName.Text, sellName.TextColor3 = car.label, rarityColorOf(car.rarity)
		sellLine.Text = conditionText(copy.wear, copy.signature)
		local lowest = lowestOf(copy.car)
		sellHint.Text = string.format("%s  ·  %s to %s", if lowest then "lowest listed " .. money(lowest) else "none listed yet", money(low), money(high))
		priceText.Text = money(sellPrice)
		netLine.Text = string.format("You get %s after the %d%% fee", money(Rules.net(sellPrice)), Rules.feePercent)
		local full = data ~= nil and type(data.mine) == "table" and #data.mine >= num(data.max, Rules.maxListings)
		if data and data.why then
			listButton.Text, listButton.BackgroundColor3 = "MARKET LOCKED", C.PanelLight
		elseif full then
			listButton.Text, listButton.BackgroundColor3 = "ALL YOUR SLOTS ARE USED", C.PanelLight
		else
			listButton.Text, listButton.BackgroundColor3 = string.format("LIST FOR %d DAYS", MK.ListingDays), C.Good
		end
	end

	local function paintMine()
		local rows = {}
		for _, entry in if data and type(data.mine) == "table" then data.mine else {} do
			if type(entry) == "table" and type(entry[1]) == "string" and type(entry[2]) == "string" then
				table.insert(rows, { lid = entry[1], car = entry[2], wear = num(entry[3], 0), sig = entry[4] == true,
					price = num(entry[5], 0), left = num(entry[6], 0) })
			end
		end
		mineTitle.Text = string.format("MY LISTINGS   %d / %d", #rows, num(data and data.max, Rules.maxListings))
		sellTab.Text = if #rows > 0 then string.format("💰 SELL (%d)", #rows) else "💰 SELL"
		local ids = table.create(#rows)
		for position, entry in rows do ids[position] = entry.lid end
		local key = table.concat(ids, "|")
		if key ~= mineKey then
			mineKey = key
			clear(mineList)
			table.clear(mineRows)
			for position, entry in rows do
				local car = Catalog.byId[entry.car]
				local line = UI.new("Frame", { Name = entry.lid, Size = UDim2.fromOffset(MINE_W, 32), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
					LayoutOrder = position, Parent = mineList }, { UI.corner(7) })
				local name = fit(label(line, 8, 2, MINE_W - 86, 15, 11, if car then rarityColorOf(car.rarity) else C.Text), 11)
				name.Text = string.format("%s  %s", if car then car.label else entry.car, money(entry.price))
				local timer = label(line, 8, 17, MINE_W - 86, 12, 9, C.Muted, UI.BodyFont)
				timer.TextTruncate = Enum.TextTruncate.AtEnd
				local down = button(line, "Down", "TAKE DOWN", MINE_W - 76, 5, 70, 22, C.PanelLight, function()
					if send("cancel", entry.lid) then sound("Click") end
				end)
				fit(down, 9)
				mineRows[position] = { timer = timer, entry = entry }
			end
			if #rows == 0 then
				local none = label(mineList, 0, 0, MINE_W, 40, 10, C.Muted, UI.BodyFont)
				none.Size = UDim2.fromOffset(MINE_W, 40)
				none.TextWrapped = true
				none.Text = string.format("Nothing listed. A listing stays up for %d days, then the car comes back.", MK.ListingDays)
			end
		end
		-- The rows keep what they were built from: give them this packet's numbers (same order),
		-- or the timers would jump back to the old ones each time the server sends state.
		for position, entry in rows do
			if mineRows[position] then mineRows[position].entry = entry end
		end
		local elapsed = os.clock() - receivedAt
		for _, made in mineRows do
			made.timer.Text = string.format("%s  ·  %s left", Copies.label(made.entry.wear, made.entry.sig),
				Trading.spanText(math.max(0, made.entry.left - elapsed)))
		end
	end

	function paint()
		buyPage.Visible, sellPage.Visible = mode == "buy", mode == "sell"
		buyTab.BackgroundColor3 = if mode == "buy" then C.Blue else C.Panel
		sellTab.BackgroundColor3 = if mode == "sell" then C.Blue else C.Panel
		if data and data.why then
			status.Text, status.TextColor3 = tostring(data.why), C.Warning
		elseif data and num(data.pending, 0) > 0 then
			status.Text, status.TextColor3 = "A purchase is still being finished…", C.Warning
		else
			status.Text, status.TextColor3 = string.format("Fixed prices  ·  %d%% fee  ·  no cash-out", Rules.feePercent), C.Muted
		end
		paintMine()
		if mode == "buy" then
			paintBoard()
			paintDetail()
			if help.Visible then paintLog() end
		else
			paintCopies()
			paintPricing()
		end
	end

	------------------------------------------------------------------------------------------------
	-- What GarageView calls
	------------------------------------------------------------------------------------------------
	function page.take(state)
		if type(state) ~= "table" then return end
		local sent = num(state.marketRev, nil)
		if type(state.market) == "table" then
			data, rev, receivedAt = state.market, sent, os.clock()
			if type(data.board) == "table" then board = data.board end
			if type(data.browse) == "table" and data.browse.car == viewing then browse = data.browse end
			if type(data.log) == "table" then log, logKey = data.log, nil end
			if frame.Visible then paint() end
		elseif sent and sent ~= rev and os.clock() >= askedAt then
			askedAt = os.clock() + 3
			request("garage", "market", "state")
		end
	end

	-- `copies` by car id, best first; `equipped` = the car being driven.
	function page.refresh(copies, equipped)
		byCar, selected = copies, equipped
		if frame.Visible then paint() end
	end

	-- The tab was opened: read the market afresh.
	function page.opened()
		if os.clock() >= boardAskedAt + 5 then
			boardAskedAt = os.clock()
			request("garage", "market", "board")
		end
		if not log and os.clock() >= logAskedAt then
			logAskedAt = os.clock() + 10
			task.delay(0.6, function()
				if frame.Visible then request("garage", "market", "log") end
			end)
		end
		paint()
	end

	local lastSecond = 0
	function page.tick()
		if not frame.Visible then return end
		-- Other players list and buy all the time, and nobody is told: read again now and then.
		if os.clock() >= boardAskedAt + MK.BoardSeconds then
			boardAskedAt = os.clock()
			request("garage", "market", "board")
			if viewing then
				task.delay(0.7, function()
					if frame.Visible and viewing then request("garage", "market", "browse", viewing) end
				end)
			end
		end
		-- A car's listings that never came (the request was dropped for coming too fast): ask again.
		if mode == "buy" and viewing and not (browse and browse.car == viewing) and os.clock() >= browseAskedAt + 1.5 then
			browseAskedAt = os.clock()
			request("garage", "market", "browse", viewing)
		end
		-- BUY goes back to its first state by itself, and the timers move once a second.
		local second = math.floor(os.clock())
		if second ~= lastSecond then
			lastSecond = second
			if armed and os.clock() >= armedUntil then armed = nil end
			paint()
		end
	end

	return page
end

return MarketView
