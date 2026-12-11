--[[ The collection book behind the host's GARAGE button (design: docs/GARAGE.md).

	Three tabs along the top:
	  CARS        every car as a card, grouped by set, with today's dealership deals on top. On the
	              right the selected car turns in 3D with its dealership price, the crates that hold
	              it and the DRIVE / BUY button.
	  CRATES      one card per crate tier: how many you have, its odds by rarity, OPEN, and DETAILS.
	  CHALLENGES  today's and this week's challenges with their progress and reward.
	With copies on (Config.Collection.Copies) a car can be held several times over, each copy with
	its own condition and maybe a Signature edition: the car's COPIES button lists them, best first,
	with SCRAP. The server sends the list only when it changes (`copies`, with `copiesRev` on every
	state), and the view asks again when it has fallen behind.
	With trade-ups on (Config.Collection.TradeUp) a fourth tab, TRADE UP, builds a contract: pick five
	copies of one rarity on the left; the right side lists every car the contract can give with its
	exact percent (worked out by CarTradeUp, the module the server rolls with), the condition and the
	edition of the result, and only then offers SIGN CONTRACT (two taps).
	With trading on (Config.Collection.Trading) a fifth tab, TRADE, swaps copies with another player
	in the server. It is its own module, GarageTradeView; this view hands it the copies and every
	state message.
	Two overlays sit over the tabs: the odds sheet (every car a crate can give, with its percent) and
	the crate reveal that plays when the server reports an opened crate. A Robux crate can only be
	bought from inside its odds sheet, so nobody pays without the odds on screen (Roblox's paid random
	items policy). A "NEW CAR" popup still shows over the game for dealership and game-pass cars.

	Everything shown comes from the host's `state` message (cash, owned originals, equipped id, and
	GarageService.snapshot) plus Config and CarCatalog. This view only sends intents ("buyCar" /
	"carPass" with a car id, "garage" with "open" or "buy" and a crate tier); the server decides what
	a car costs, what a crate gives and what a challenge pays. Every snapshot field is read as
	possibly missing: the first state may not have arrived, or the server may be older than this view.

	With Config.Collection.Enabled = false the book is the plain six-car playtime garage: no tabs,
	no crates, and each car says how many minutes of play unlock it.

	A car with no cash price (a game-pass exclusive) that you neither own nor have spotted on the
	road is a dark silhouette named "???": seeing one beside you in the jam fills it in.

	Limited crates (shared CrateSeasons): a tier with an end date counts down on its card, and once it
	has retired the card and its odds sheet say so and offer no purchase. A retired tier's cars say
	RETIRED where the price was. The server's clock decides (workspace:GetServerTimeNow()); the
	server refuses a late purchase whatever this view shows. ]]
local MarketplaceService = game:GetService("MarketplaceService")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Body = require(RS.RoadRage.CarBody)
local Copies = require(RS.RoadRage.CarCopies) -- several copies of a car, each with a condition
local TradeUp = require(RS.RoadRage.CarTradeUp) -- the trade-up contract's rules and exact odds
local Trading = require(RS.RoadRage.CarTrading) -- player trading: what may be offered, the warnings
local Seasons = require(RS.RoadRage.CrateSeasons) -- limited crates and when they retire
local TradeView = require(script.Parent.GarageTradeView) -- the TRADE tab
local Market = require(RS.RoadRage.CarMarket) -- the Cash market's rules (is it on, price limits)
local MarketView = require(script.Parent.GarageMarketView) -- the MARKET tab
local CarReveal = require(script.Parent.CarReveal) -- the full-screen delivery for one new car
local CrateArt = require(script.Parent.GarageCrateArt) -- each crate tier's own 3D crate
local CarFilter = require(script.Parent.GarageCarFilter) -- the CARS tab's search, sort and filters
local InventoryView = require(script.Parent.GarageInventoryView) -- the INVENTORY tab: every copy as an item
local Customize = require(script.Parent.CustomizeController) -- the paint shop, opened from an owned car
local C = UI.Colors
local CC = Config.Collection
local CRATES = CC.Crates
local TIERS = CRATES.Tiers
local CP = CC.Copies
local COPIES = Copies.enabled
local GarageView = {}

local W, H = 680, 430
local LEFT_W = 396
local RIGHT_X, RIGHT_W = 422, 244
local PAGE_W = W - 28 -- the tabs' content area, 14 px in from each side of the book
local MYSTERY = Color3.fromRGB(10, 14, 26) -- ViewportFrame tint that turns a car into a silhouette
local MYSTERY_BACK = Color3.fromRGB(70, 100, 170) -- backdrop behind a silhouette: the tint can only darken, so contrast comes from behind
local LOCKED = Color3.fromRGB(170, 176, 190)
local ORIGINAL_COLOR = Color3.fromRGB(204, 220, 255)
local MAX_DEAL_BUTTONS = 3 -- what fits in the deals bar
-- The book grows with the screen up to this: on a desktop it fills about three quarters of the
-- window instead of sitting small in the middle (it was 1.1, which left everything tiny).
local MAX_SCALE = 1.5
-- What each tab says. The icons are Emoji 5.0 or older, which Roblox draws.
local TAB_LABELS = { cars = "🚗 CARS", inventory = "🎒 INVENTORY", crates = "📦 CRATES", challenges = "🎯 CHALLENGES", tradeup = "🔁 TRADE UP", trade = "🤝 TRADE", market = "💰 MARKET" }
local MAX_REVEAL_CARDS = 10 -- two rows of five result cards

-- Rarity names, lowest rank first: the order the odds are listed in.
local RARITY_ORDER = {}
for rarity in Catalog.rarities do
	table.insert(RARITY_ORDER, rarity)
end
table.sort(RARITY_ORDER, function(a, b)
	return Catalog.rarities[a].rank < Catalog.rarities[b].rank
end)

local function num(value, fallback)
	return if type(value) == "number" and value == value then value else fallback
end

local function timeLabel(seconds)
	seconds = math.max(0, seconds)
	return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
end

local function money(amount)
	local text = tostring(math.floor(amount))
	local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return "$" .. (out:gsub("^,", ""))
end

-- "3d 4h", "5h 12m" or "12m 05s": how long until a day or a week rolls over.
local function spanLabel(seconds)
	seconds = math.max(0, math.floor(seconds))
	if seconds >= 86400 then
		return string.format("%dd %dh", math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
	elseif seconds >= 3600 then
		return string.format("%dh %02dm", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
	end
	return string.format("%dm %02ds", math.floor(seconds / 60), seconds % 60)
end

-- Odds are shown exactly, without trailing zeros: 15%, 5.6%, 7.6667%. CarCatalog.cratePool works
-- them out in whole units of 0.0001%, so four decimals lose nothing.
local function percent(value)
	local text = string.format("%.4f", value):gsub("0+$", ""):gsub("%.$", "")
	return text .. "%"
end

local function rarityColorOf(rarity)
	local row = Catalog.rarities[rarity]
	return if row then row.color else C.Text
end

-- "Rush Hour Crate" -> "Rush Hour", for lines that list several tiers.
local function tierShort(tier)
	return (tier.label:gsub(" Crate$", ""))
end

-- "Rare 48%  ·  Epic 39%  ·  Legendary 13%", each rarity name in its colour (for a label with RichText on).
local function oddsRich(tier)
	local parts = {}
	for _, rarity in RARITY_ORDER do
		if tier.odds[rarity] then
			table.insert(parts, string.format("<font color=\"%s\">%s</font> %s", UI.hex(Catalog.rarities[rarity].color), rarity, percent(tier.odds[rarity])))
		end
	end
	return table.concat(parts, "  ·  ")
end

-- "In crates: Commuter 15%, Rush Hour —": the chance of this exact car in each tier. A limited car
-- is in one crate only ("Only in the Green Light Crate: 25%"), and the limited crates are left out
-- of every other car's line.
local function crateLine(car)
	if car.crate and Seasons.paused(car.crate) then
		return "Not in any crate right now"
	elseif car.crate then
		for _, item in Catalog.cratePool(car.crate) do
			if item.car.id == car.id then
				return string.format("Only in the %s: %s", TIERS[car.crate].label, percent(item.chance))
			end
		end
		return "Not in any crate"
	end
	local parts, any = {}, false
	for _, tierId in CRATES.Order do
		if not Seasons.limited(tierId) then
			local chance
			for _, item in Catalog.cratePool(tierId) do
				if item.car.id == car.id then chance = item.chance end
			end
			any = any or chance ~= nil
			table.insert(parts, tierShort(TIERS[tierId]) .. " " .. (if chance then percent(chance) else "—"))
		end
	end
	return if any then "In crates: " .. table.concat(parts, ", ") else "Not in any crate"
end

local CollectionService = game:GetService("CollectionService")
local FIT_TAG = "RoadRageBookFit" -- on every size limit `fit` makes
local textScale = 1 -- the book's scale that those limits were last set for, never under 1

local function label(parent, x, y, w, h, fontSize, color, font)
	return UI.label({ Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y),
		TextXAlignment = Enum.TextXAlignment.Left, TextScaled = false, TextSize = fontSize,
		Text = "", Font = font or UI.Font, TextColor3 = color, Parent = parent })
end

local function centered(object)
	object.TextXAlignment = Enum.TextXAlignment.Center
	return object
end

-- For a line that may not fit its box (a long car name, a big price): it shrinks instead of spilling.
-- A TextScaled label ignores the book's UIScale: its size limit counts screen pixels, so on a big
-- screen it stayed small while everything round it grew. Every
-- limit is therefore tagged with its size at scale 1, and setTextScale multiplies them all when
-- the book's scale changes. (Below 1 the box itself is what limits the text, as before.)
local function fit(object, maxSize)
	object.TextScaled = true
	local limit = UI.new("UITextSizeConstraint", { MinTextSize = 7, MaxTextSize = math.max(7, math.floor(maxSize * textScale + 0.5)) })
	limit:SetAttribute("Base", maxSize)
	limit:AddTag(FIT_TAG)
	limit.Parent = object
	return object
end

local function setTextScale(scale)
	scale = math.max(1, scale)
	if math.abs(scale - textScale) < 0.01 then return end
	textScale = scale
	for _, limit in CollectionService:GetTagged(FIT_TAG) do
		local base = limit:GetAttribute("Base")
		if type(base) == "number" then
			limit.MaxTextSize = math.max(7, math.floor(base * scale + 0.5))
		end
	end
end

local function button(parent, name, caption, x, y, w, h, color, callback)
	local b = UI.button({ Name = name, Text = caption, TextSize = 15, TextScaled = false,
		Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y),
		BackgroundColor3 = color, Parent = parent })
	b.Activated:Connect(callback)
	return b
end

-- Spreads the visible buttons of a row evenly from `x`; hidden ones leave no gap.
local function layoutRow(buttons, x, y, width, height, gap, maxWidth)
	local shown = 0
	for _, b in buttons do
		if b.Visible then shown += 1 end
	end
	if shown == 0 then return end
	local each = math.min(maxWidth, math.floor((width - gap * (shown - 1)) / shown))
	for _, b in buttons do
		if b.Visible then
			b.Position = UDim2.fromOffset(x, y)
			b.Size = UDim2.fromOffset(each, height)
			x += each + gap
		end
	end
end

local viewportIn

-- A tier's crate for the CRATES tab (designs in GarageCrateArt), in a see-through viewport.
local function crateArt(parent, x, y, w, h, tierId, color)
	local viewport, camera = viewportIn(parent, x, y, w, h)
	viewport.BackgroundTransparency = 1
	viewport.Ambient = Color3.fromRGB(200, 205, 222)
	CrateArt.build(viewport, tierId, color)
	CrateArt.aim(camera, 0, 0)
	return viewport, camera
end

function viewportIn(parent, x, y, w, h)
	local viewport = UI.new("ViewportFrame", { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Ambient = Color3.fromRGB(183, 194, 218),
		LightColor = Color3.fromRGB(255, 245, 224), LightDirection = Vector3.new(-1, -1, -0.6), Parent = parent },
		{ UI.corner(10) })
	local camera = Instance.new("Camera")
	camera.FieldOfView = 30
	camera.Parent = viewport
	viewport.CurrentCamera = camera
	return viewport, camera
end

-- `entry` is a book entry: { id, spec, collection } (collection = a CarCatalog car, else a host original).
local function buildModel(entry, parent)
	local model = Instance.new("Model")
	if entry.collection then Body.build(model, entry.spec) else Body.buildLegacy(model, entry.id, entry.spec) end
	model.Parent = parent
	return model
end

local function aim(camera, entry, angle, lift)
	-- Tall bodies (the ice-cream scoops) need more room than their length gives: at this field of
	-- view the frame tops out about 0.47 studs up per stud of "length".
	local distance = math.max(Body.lengthOf(entry.id, entry.spec), 8, ((entry.spec.height or 0) - 1.4) * 2.2) * 1.75
	local focus = Vector3.new(0, 0.5, 0)
	camera.CFrame = CFrame.lookAt(focus + Vector3.new(math.sin(angle) * distance, distance * (lift or 0.3), -math.cos(angle) * distance), focus)
end

-- An overlay that covers the whole book. It is a button so that it swallows every tap meant for the
-- tabs and cards behind it, and its ZIndex puts it over them (the ScreenGui orders siblings by ZIndex).
local function overlay(panel, name, zIndex, transparency)
	return UI.new("TextButton", { Name = name, Text = "", AutoButtonColor = false, Selectable = false,
		Size = UDim2.fromOffset(W, H), BackgroundColor3 = C.Ink, BackgroundTransparency = transparency,
		BorderSizePixel = 0, Visible = false, ZIndex = zIndex, Parent = panel }, { UI.corner(16) })
end

--[[ The odds sheet: every car a crate tier can give with its percent, the total per rarity, what a
	duplicate pays and the rounding note. For a Robux tier its bottom button is the only place in the
	game that starts the purchase. ]]
local lastCash = 0 -- the host's cash balance from the last state, for the crate BUY button
-- Tiers that are also handed out free (playtime, the streak, challenges): what a restricted
-- account is told it can still earn.
local EARNED = {}
if CRATES.Playtime.Enabled ~= false then EARNED[CRATES.Playtime.Tier] = true end
local TUTORIAL_CRATE = Config.Tutorial and Config.Tutorial.Enabled and Config.Tutorial.Crate
if type(TUTORIAL_CRATE) == "string" then EARNED[TUTORIAL_CRATE] = true end
for _, tierId in CC.Streak.Crates do EARNED[tierId] = true end
for _, period in CC.Challenges do
	for _, list in { period.Pool, period.Fixed or {}, { period.Bonus or {} } } do
		for _, challenge in list do
			if challenge.crate then EARNED[challenge.crate] = true end
		end
	end
end
-- The server's clock in seconds, for limited crates: a device with a wrong clock still counts down right.
local function serverNow()
	return workspace:GetServerTimeNow()
end
local function cashText(amount)
	local digits = tostring(math.floor(amount)):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return "$" .. digits
end

local function newOddsSheet(panel, request)
	local INNER = PAGE_W - 20 -- the list's width inside its padding
	local sheet = {}
	local current, lastState, listed, buyable, buyAt = nil, nil, false, false, 0
	local robux, robuxRetryAt = {}, {}
	local cells, yours = {}, nil -- per car: its two labels; `yours` is the "your odds right now" line

	local root = overlay(panel, "Odds", 10, 0)
	local title = fit(label(root, 18, 9, 400, 27, 18, C.Text), 18)
	local have = label(root, 424, 9, 200, 27, 13, C.Muted, UI.BodyFont)
	have.TextXAlignment = Enum.TextXAlignment.Right
	button(root, "Close", "X", W - 46, 8, 32, 30, C.PanelLight, function() sheet.hide() end)
	-- Rows: 46..372. Bottom bar: 380..418.
	local list = UI.new("ScrollingFrame", { Name = "List", Position = UDim2.fromOffset(14, 46), Size = UDim2.fromOffset(PAGE_W, 326),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = root }, { UI.corner(10) })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10),
		PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8), Parent = list })
	local status = label(root, 18, 380, 400, 38, 11, C.Muted, UI.BodyFont)
	status.TextWrapped = true
	local buy = button(root, "Buy", "", 430, 380, 236, 38, C.Robux, function()
		if not current or not buyable or os.clock() < buyAt then return end
		buyAt = os.clock() + 1.5 -- one purchase prompt per tap, however fast the thumb
		request("garage", "buy", current)
	end)
	fit(buy, 15)

	local function line(order, height, text, fontSize, color, font)
		local row = label(list, 0, 0, INNER, height, fontSize, color, font)
		row.LayoutOrder = order
		row.Text = text
		return row
	end

	local function build(tierId)
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
		local tier = TIERS[tierId]
		local groups = {}
		for _, item in Catalog.cratePool(tierId) do
			local rarity = item.car.rarity
			groups[rarity] = groups[rarity] or {}
			table.insert(groups[rarity], item)
		end
		table.clear(cells)
		line(1, 18, "One crate gives one car. Each car's chance is next to its name.", 12, C.Text, UI.BodyFont)
		yours = line(2, 18, "", 12, C.Good, UI.BodyFont)
		local order, cashParts = 2, {}
		for _, rarity in RARITY_ORDER do
			local group = groups[rarity]
			if group then
				order += 1
				local color = rarityColorOf(rarity)
				local rows = math.ceil(#group / 3)
				local block = UI.new("Frame", { Name = rarity, Size = UDim2.fromOffset(INNER, 24 + rows * 22),
					BackgroundTransparency = 1, LayoutOrder = order, Parent = list })
				label(block, 0, 0, 300, 20, 14, color).Text = string.format("%s   %s", string.upper(rarity), percent(tier.odds[rarity] or 0))
				local each = label(block, 300, 0, INNER - 300, 20, 11, C.Muted, UI.BodyFont)
				each.TextXAlignment = Enum.TextXAlignment.Right
				each.Text = if #group == 1 then "1 car" else #group .. " cars"
				-- Three cars to a row: 3 x 202 + 2 x 10 = 626 of the 632 px.
				local grid = UI.new("Frame", { Position = UDim2.fromOffset(0, 24), Size = UDim2.fromOffset(INNER, rows * 22),
					BackgroundTransparency = 1, Parent = block })
				UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(202, 20), CellPadding = UDim2.fromOffset(10, 2),
					FillDirectionMaxCells = 3, SortOrder = Enum.SortOrder.LayoutOrder, Parent = grid })
				for position, item in group do
					local cell = UI.new("Frame", { BackgroundColor3 = C.Ink, BorderSizePixel = 0, LayoutOrder = position, Parent = grid },
						{ UI.corner(5) })
					local carName = label(cell, 8, 0, 102, 20, 11, C.Text, UI.BodyFont)
					carName.TextTruncate = Enum.TextTruncate.AtEnd
					carName.Text = item.car.label
					local chance = label(cell, 112, 0, 84, 20, 11, color)
					chance.TextXAlignment = Enum.TextXAlignment.Right
					chance.Text = percent(item.chance)
					cells[item.car.id] = { name = carName, chance = chance, item = item, color = color }
				end
				table.insert(cashParts, string.format("%s %s", rarity, money(CRATES.DuplicateCash[rarity] or 0)))
			end
		end
		if COPIES then
			-- Condition and edition are part of what the crate gives, so their odds are listed too.
			line(order + 1, 20, "Every car comes in a condition, rolled separately with these odds:", 12, C.Text, UI.BodyFont)
			fit(line(order + 2, 18, Copies.oddsLine(), 12, C.Good), 12)
			fit(line(order + 3, 16, "Wear: " .. Copies.rangeLine() .. ". Every wear value inside a condition is equally likely.", 10, C.Muted, UI.BodyFont), 10)
			line(order + 4, 18, string.format("%s%% of cars are a %s %s edition, whatever the car and condition.",
				tostring(CP.SignatureChance), CP.SignatureMark, CP.SignatureLabel), 12, C.Text, UI.BodyFont)
			line(order + 5, 18, string.format("A car you already own is kept as another copy. Any copy can be scrapped (%s edition x%s):",
				CP.SignatureLabel, tostring(CP.SignatureScrap)), 11, C.Text, UI.BodyFont)
			fit(line(order + 6, 18, table.concat(cashParts, "   ·   "), 12, C.Cash), 12)
			order += 4
		else
			line(order + 1, 20, "A car you already own (marked cash) is paid out as cash instead:", 12, C.Text, UI.BodyFont)
			fit(line(order + 2, 18, table.concat(cashParts, "   ·   "), 12, C.Cash), 12)
		end
		line(order + 3, 16, "The odds are exact, not rounded, and add up to 100%.", 10, C.Muted, UI.BodyFont)
		local now = serverNow()
		if not Seasons.limited(tierId) then
			line(order + 4, 16, "Every car in this crate is also sold at the dealership for cash (CARS tab).", 10, C.Muted, UI.BodyFont)
		elseif Seasons.retired(tierId, now) then
			fit(line(order + 4, 16, "Retired: these cars are no longer sold. They can still be traded, and traded up inside their set.", 10, C.Muted, UI.BodyFont), 10)
		else
			fit(line(order + 4, 16, "Limited: only this crate gives these cars. Until it retires they are also sold at the dealership (CARS tab).", 10, C.Muted, UI.BodyFont), 10)
		end
		list.CanvasPosition = Vector2.new(0, 0)
	end

	-- The Robux price comes from Roblox, never from Config. Asked once per product and remembered.
	local function askPrice(productId)
		if robux[productId] or os.clock() < (robuxRetryAt[productId] or 0) then return end
		robuxRetryAt[productId] = os.clock() + 30 -- one call at a time, and a failing one isn't repeated on every state message
		task.spawn(function()
			local ok, info = pcall(function()
				return MarketplaceService:GetProductInfo(productId, Enum.InfoType.Product)
			end)
			if ok and type(info) == "table" and type(info.PriceInRobux) == "number" then
				robux[productId] = info.PriceInRobux
				sheet.refresh(lastState)
			end
		end)
	end

	function sheet.refresh(state)
		lastState = state
		if not root.Visible or not current then return end
		local tier = TIERS[current]
		local count = math.max(0, math.floor(num(state and state.crates and state.crates[current], 0)))
		have.Text = string.format("You have %d", count)
		-- How long a limited crate has left, for everyone (also an account that can't buy it).
		local timeLeft = Seasons.left(current, serverNow())
		if timeLeft then
			have.Text ..= string.format("  ·  %s left", Seasons.leftText(timeLeft))
		end
		-- Roblox: when an outcome can only be had once, show each player what is left for them. A car
		-- this player owns turns into its cash payout, so its cell says so and the line on top gives
		-- the two totals.
		-- `earned` is what the server's roll checks: the saved cars, without bought game-pass cars.
		-- With copies on nothing is once-only: a car you own comes again as another copy, so every
		-- player's odds are the ones listed.
		local owned = if COPIES then nil else state and (state.earned or state.owned)
		local newCar, all = 0, 0
		for id, cell in cells do
			local mine = owned ~= nil and owned[id] == true
			all += cell.item.chance
			if not mine then newCar += cell.item.chance end
			cell.name.TextColor3 = if mine then C.Muted else C.Text
			cell.chance.TextColor3 = if mine then C.Cash else cell.color
			cell.chance.Text = if mine then percent(cell.item.chance) .. " cash" else percent(cell.item.chance)
		end
		if yours then
			if COPIES then
				yours.Text = "You keep every car you pull: one you already own is added as another copy."
			elseif not owned then
				yours.Text = ""
			elseif newCar <= 0 then
				yours.Text = "Your odds right now: you own every car in this crate, so it pays cash every time."
			else
				-- Rounded to the 0.0001% the list is written in, so float dust never shows.
				local fresh = math.floor(newCar * 10000 + 0.5) / 10000
				local total = math.floor(all * 10000 + 0.5) / 10000
				yours.Text = string.format("Your odds right now: a car you don't own %s   ·   cash for one you own %s",
					percent(fresh), percent(total - fresh))
			end
		end
		buyable = false
		buy.Visible = false
		status.TextColor3 = C.Muted
		local cashPrice = if type(tier.cashPrice) == "number" and tier.cashPrice > 0 then tier.cashPrice else nil
		if Seasons.paused(current) then
			status.Text = "Off for now: not sold or opened. Crates you have are kept safe."
			status.TextColor3 = C.Warning
		elseif Seasons.retired(current, serverNow()) then
			-- Never sold again; the ones a player still holds open from the CRATES tab.
			status.Text = "Retired: no longer sold or earned. Crates you still have can be opened."
			status.TextColor3 = C.Warning
		elseif cashPrice then
			-- Sold for cash, which can be bought with Robux: a paid random item, so the same rules
			-- as a Robux crate (odds on screen, PolicyService), and the button lives only here.
			if not listed then
				status.Text = "The odds could not be shown, so this crate can't be bought right now."
			elseif not state then
				status.Text = "Loading your garage…"
			elseif state.paidCrates == false then
				status.Text = if EARNED[current]
					then "Can't be bought on your account. You can still earn it by playing."
					else "Not available for your account"
				status.TextColor3 = C.Warning
			elseif state.paidCrates ~= true then
				status.Text = "Checking availability…"
			else
				local left = Seasons.left(current, serverNow())
				status.Text = if left then string.format("Optional. Retires in %s: its cars are also at the dealership until then.", Seasons.leftText(left))
					elseif Seasons.limited(current) then "Optional. Its cars are also sold at the dealership while this crate lasts."
					else "Optional. Every car in it can also be won from free crates or bought at the dealership."
				buy.Visible = true
				buyable = true
				local wallet = lastCash or 0
				buy.BackgroundColor3 = if wallet >= cashPrice then C.Cash else C.PanelLight
				buy.Text = if wallet >= cashPrice then string.format("BUY 1  ·  %s", cashText(cashPrice)) else string.format("NEED %s MORE", cashText(cashPrice - wallet))
				buyable = wallet >= cashPrice
			end
		elseif tier.productId == nil then
			status.Text = "Free crate: one a day for finishing all the daily challenges, and one for the tutorial. It is never sold."
		elseif not listed then
			-- No odds on screen means no purchase.
			status.Text = "The odds could not be shown, so this crate can't be bought right now."
		elseif not state then
			status.Text = "Loading your garage…"
		elseif state.paidCrates == false then
			status.Text = "Not available for your account"
			status.TextColor3 = C.Warning
		elseif state.paidCrates ~= true then
			status.Text = "Checking availability…"
		else
			status.Text = "Optional. Every car in it can also be won from free crates or bought with cash."
			buy.Visible = true
			if tier.productId > 0 then
				buyable = true
				buy.BackgroundColor3 = C.Robux
				buy.Text = if robux[tier.productId] then string.format("BUY 1  ·  R$ %d", robux[tier.productId]) else "BUY 1 WITH ROBUX"
				askPrice(tier.productId)
			elseif RunService:IsStudio() and CRATES.StudioTestPurchases then
				buyable = true
				buy.BackgroundColor3 = C.Robux
				buy.Text = "TEST BUY (STUDIO)"
			else
				buy.BackgroundColor3 = C.PanelLight
				buy.Text = "COMING SOON"
			end
		end
	end

	function sheet.show(tierId, state)
		local tier = TIERS[tierId]
		if not tier then return end
		current = tierId
		title.Text = string.upper(tier.label) .. "   ·   ODDS"
		title.TextColor3 = tier.color
		listed = pcall(build, tierId)
		root.Visible = true
		sheet.refresh(state)
	end

	function sheet.hide()
		root.Visible = false
		current, buyable = nil, false
	end

	return sheet
end

--[[ The CRATES tab: a card per tier and the countdown to the next free crate. OPEN sends the intent;
	the server answers with `opened` in the next state, which the reveal plays. ]]
local function newCratesPage(panel, top, request, showOdds)
	local page = {}
	local cards, lastState = {}, nil
	local opening, busyUntil = nil, 0

	local frame = UI.new("Frame", { Name = "Crates", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(PAGE_W, H - top - 14),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame
	-- Two cards to a row: 3 + 2 x 316 + 8 = 643 of 652 px. Two rows (four tiers) are 294 px and need
	-- no scrolling; more tiers scroll.
	-- A paused tier (Config `paused`) has no card; crates players hold of it stay in their save.
	local shown = {}
	for _, tierId in CRATES.Order do
		if TIERS[tierId] and not Seasons.paused(tierId) then table.insert(shown, tierId) end
	end
	local rows = math.ceil(#shown / 2)
	local list = UI.new("ScrollingFrame", { Name = "Tiers", Size = UDim2.fromOffset(PAGE_W, 296), BackgroundTransparency = 1,
		BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		CanvasSize = UDim2.fromOffset(0, math.max(0, rows * 148 - 2)), Parent = frame })
	-- Inset by the card outline: the ScrollingFrame clips at its edge.
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 3), PaddingTop = UDim.new(0, 3), Parent = list })
	UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(316, 140), CellPadding = UDim2.fromOffset(8, 8),
		FillDirectionMaxCells = 2, SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
	-- Offers (Config.Passes): the VIP pass and the one-time Starter Pack, bottom right, only once
	-- they exist in Creator Hub and only while the player doesn't have them. The Starter Pack is
	-- cash and Bolts, nothing random; VIP's daily gift is a free crate tier.
	local player = game:GetService("Players").LocalPlayer
	local PASSES = Config.Passes or {}
	local offerW = 104
	local only = PASSES.Only -- (Config.Passes.Only: while set, only that offer exists)
	local vipId = if (only == nil or only == "VIP") and PASSES.VIP and type(PASSES.VIP.id) == "number" then PASSES.VIP.id else 0
	-- The Starter Pack is granted by the merged wallet only (Config.Economy.Unified).
	local starterId = if (only == nil or only == "StarterPack") and Config.Economy.Unified and PASSES.StarterPack and type(PASSES.StarterPack.productId) == "number" then PASSES.StarterPack.productId else 0
	local vipButton = button(frame, "VIP", "👑 VIP", PAGE_W - offerW * 2 - 6, 302, offerW, 34, C.Robux, function()
		if vipId > 0 then pcall(function() MarketplaceService:PromptGamePassPurchase(player, vipId) end) end
	end)
	local starterButton = button(frame, "StarterPack", "🎁 STARTER", PAGE_W - offerW, 302, offerW, 34, C.Robux, function()
		if starterId > 0 then pcall(function() MarketplaceService:PromptProductPurchase(player, starterId) end) end
	end)
	fit(vipButton, 13)
	fit(starterButton, 13)
	local function showOffers()
		vipButton.Visible = vipId > 0 and player:GetAttribute("Pass_VIP") ~= true
		starterButton.Visible = starterId > 0 and player:GetAttribute("StarterPackBought") == false
	end
	player:GetAttributeChangedSignal("Pass_VIP"):Connect(showOffers)
	player:GetAttributeChangedSignal("StarterPackBought"):Connect(showOffers)
	showOffers()
	local textW = if vipId > 0 or starterId > 0 then PAGE_W - offerW * 2 - 16 else PAGE_W - 8
	local nextLine = label(frame, 4, 302, textW, 18, 13, C.Text)
	nextLine.TextTruncate = Enum.TextTruncate.AtEnd
	local hint = label(frame, 4, 320, textW, 16, 10, C.Muted, UI.BodyFont)
	hint.TextTruncate = Enum.TextTruncate.AtEnd
	hint.Text = "Free crates: finish all the daily challenges (1 a day) or all the weekly ones (1 a week). "
		.. (if COPIES then "A car you already own is kept as another copy." else "A car you already own pays cash.")

	local function send(card, amount)
		if amount < 1 or os.clock() < busyUntil then return end
		-- The server has the same cooldown; waiting here saves it a refused request.
		opening, busyUntil = card.id, os.clock() + math.max(num(CRATES.OpenCooldown, 1.5), 1.5)
		request("garage", "open", card.id, amount)
		page.refresh(lastState)
	end

	for order, tierId in shown do
		local tier = TIERS[tierId]
		local card = { id = tierId, tier = tier, count = 0, many = 0, buttons = {}, phase = order * 1.7 }
		-- A wash of the tier's colour that brightens toward the crate, a pool of light under it, and
		-- the crate itself (GarageCrateArt) swaying on the right.
		local box = UI.new("Frame", { Name = tierId, BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, LayoutOrder = order,
			ClipsDescendants = true, Parent = list }, { UI.corner(10) })
		UI.new("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, UI.darken(tier.color, 0.9)),
			ColorSequenceKeypoint.new(0.55, UI.darken(tier.color, 0.8)), ColorSequenceKeypoint.new(1, UI.darken(tier.color, 0.5)) }), Parent = box })
		card.stroke = UI.stroke(tier.color, 2)
		card.stroke.Parent = box
		UI.new("Frame", { Name = "Floor", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(256, 80), Size = UDim2.fromOffset(112, 18),
			BackgroundColor3 = UI.lighten(tier.color, 0.35), BackgroundTransparency = 0.35, BorderSizePixel = 0, Parent = box },
			{ UI.round(), UI.new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1),
				NumberSequenceKeypoint.new(0.5, 0), NumberSequenceKeypoint.new(1, 1) }) }) })
		local _, crateCamera = crateArt(box, 196, 0, 120, 96, tierId, tier.color)
		card.camera = crateCamera
		local title = fit(label(box, 12, 7, 184, 24, 18, UI.lighten(tier.color, 0.15), UI.DisplayFont), 18)
		title.Text = string.upper(tier.label)
		UI.textStroke(title, 1.5, 0.2)
		-- How many are waiting, as a badge: amber when there is one to open.
		card.have = label(box, 266, 6, 44, 20, 13, C.Text)
		card.have.TextXAlignment = Enum.TextXAlignment.Center
		card.have.BackgroundColor3 = C.Accent
		card.have.ZIndex = 3
		UI.round().Parent = card.have
		card.tag = label(box, 12, 32, 184, 26, 10, C.Muted, UI.BodyFont)
		card.tag.TextWrapped = true
		card.tag.TextYAlignment = Enum.TextYAlignment.Top
		card.tag.TextTruncate = Enum.TextTruncate.AtEnd
		local odds = label(box, 12, 60, 184, 34, 11, C.Text, UI.BodyFont)
		odds.TextWrapped = true
		odds.TextYAlignment = Enum.TextYAlignment.Top
		-- Each rarity in its own colour.
		odds.RichText = true
		odds.Text = oddsRich(tier)
		-- Buttons: y 96..130 of the 140 px card; layoutRow places the visible ones.
		card.open = button(box, "Open", "OPEN", 10, 96, 68, 34, C.Blue, function() send(card, 1) end)
		card.openMany = button(box, "OpenMany", "OPEN x2", 84, 96, 68, 34, C.Blue, function() send(card, card.many) end)
		table.insert(card.buttons, card.open)
		table.insert(card.buttons, card.openMany)
		if tier.productId ~= nil or type(tier.cashPrice) == "number" then
			-- GET only opens the odds sheet: the purchase button is in there, under the odds.
			card.get = button(box, "Get", "GET", 158, 96, 68, 34, C.Robux, function() showOdds(tierId) end)
			table.insert(card.buttons, card.get)
		end
		card.details = button(box, "Details", "DETAILS", 232, 96, 68, 34, C.PanelLight, function() showOdds(tierId) end)
		table.insert(card.buttons, card.details)
		for _, b in card.buttons do fit(b, 13) end
		table.insert(cards, card)
	end

	-- Returns how many unopened crates the player has, for the tab's counter.
	function page.refresh(state)
		lastState = state
		local total = 0
		for _, card in cards do
			local count = math.max(0, math.floor(num(state and state.crates and state.crates[card.id], 0)))
			local paid = card.tier.productId ~= nil
			local forCash = type(card.tier.cashPrice) == "number" and card.tier.cashPrice > 0
			-- Robux tiers stay shut until the server has said this account may use them.
			local allowed = not paid or (state ~= nil and state.paidCrates == true)
			local canBuy = state ~= nil and state.paidCrates == true
			total += count
			card.count, card.many = count, math.min(count, math.max(1, math.floor(num(CRATES.OpenMax, 10))))
			card.have.Text = "x" .. count
			card.have.TextColor3 = if count > 0 then C.Ink else C.Muted
			card.have.BackgroundTransparency = if count > 0 then 0 else 1
			-- A crate waiting to be opened gets a thicker, brighter outline.
			card.stroke.Thickness = if count > 0 then 3 else 2
			card.stroke.Color = if count > 0 then UI.lighten(card.tier.color, 0.3) else card.tier.color
			card.tag.TextColor3 = C.Muted
			-- A limited crate says so first: "RETIRED", or how long it has left.
			local now = serverNow()
			local retired, left = Seasons.retired(card.id, now), Seasons.left(card.id, now)
			card.timed = left ~= nil
			local limit = if left then string.format("LIMITED  ·  %s left", Seasons.leftText(left))
				elseif Seasons.limited(card.id) then "LIMITED"
				else nil
			if retired then
				card.tag.Text = "RETIRED  ·  open the ones you have"
				card.tag.TextColor3 = C.Warning
			elseif forCash and not paid and limit then
				card.tag.Text = if canBuy then string.format("%s  ·  %s  ·  odds in DETAILS", limit, cashText(card.tier.cashPrice))
					elseif EARNED[card.id] then limit .. "  ·  earned by playing"
					elseif state and state.paidCrates == false then "Not available for your account"
					else "Checking availability…"
				card.tag.TextColor3 = card.tier.color
			elseif forCash and not paid then
				local price = cashText(card.tier.cashPrice)
				card.tag.Text = if canBuy and EARNED[card.id] then string.format("Earned by playing, or %s  ·  odds in DETAILS", price)
					elseif canBuy then string.format("%s  ·  odds in DETAILS", price)
					elseif EARNED[card.id] then "FREE  ·  earned by playing"
					elseif state and state.paidCrates == false then "Not available for your account"
					else "Checking availability…"
			elseif not paid then
				card.tag.Text = "FREE  ·  earned by playing"
			elseif not state then
				card.tag.Text = "ROBUX CRATE"
			elseif state.paidCrates == false then
				card.tag.Text = "Not available for your account"
				card.tag.TextColor3 = C.Warning
			elseif state.paidCrates ~= true then
				card.tag.Text = "Checking availability…"
			else
				card.tag.Text = "ROBUX CRATE  ·  optional, the odds are in DETAILS"
			end
			if limit and not retired and not (forCash and not paid) then
				-- A limited tier that is free-only or sold for Robux says so too.
				card.tag.Text = limit .. "  ·  " .. card.tag.Text
				card.tag.TextColor3 = card.tier.color
			end
			local busy = opening == card.id and os.clock() < busyUntil
			card.open.Visible = allowed and count > 0
			card.open.Text = if busy then "OPENING" else "OPEN"
			card.openMany.Visible = allowed and count > 1
			card.openMany.Text = "OPEN x" .. card.many
			if card.get then card.get.Visible = not retired and (if forCash then canBuy else allowed) end
			layoutRow(card.buttons, 10, 96, 296, 34, 6, 110)
		end
		return total
	end

	-- While the CRATES tab shows: each crate sways a little and bobs, each on its own beat. Moving a
	-- camera redraws its viewport, so this runs 30 times a second on computers and 12 on phones.
	local swayTime, swayWait = 0, 0
	local SWAY_STEP = if UI.isTouch then 1 / 12 else 1 / 30
	function page.step(dt)
		swayTime += dt
		swayWait -= dt
		if swayWait > 0 then return end
		swayWait = SWAY_STEP
		for _, card in cards do
			local t = swayTime + card.phase
			CrateArt.aim(card.camera, 0.5 * math.sin(t * 0.6), (if card.count > 0 then 0.14 else 0.06) * math.sin(t * 1.9))
		end
	end

	-- The server answered an open: the button can say OPEN again.
	function page.opened()
		-- The server's cooldown runs from the end of its save, not from our tap: wait from the answer,
		-- or a quick second OPEN would be refused without a word.
		opening, busyUntil = nil, os.clock() + math.max(num(CRATES.OpenCooldown, 1.5), 1.5)
		page.refresh(lastState)
	end

	-- Once a second while the book is open: the countdown runs locally between state messages.
	local timedAt = 0
	function page.tick(state, received)
		if opening and os.clock() >= busyUntil then
			opening = nil
			page.refresh(lastState)
		end
		-- A limited crate's "time left" (and the moment it retires) moves without a state message.
		if os.clock() - timedAt >= 20 then
			timedAt = os.clock()
			for _, card in cards do
				if card.timed then
					page.refresh(lastState)
					break
				end
			end
		end
		local nextCrate = state and state.nextCrate
		if not state then
			nextLine.Text = "Loading your garage…"
		elseif type(nextCrate) ~= "table" then
			nextLine.Text = ""
		else
			local today, cap = math.floor(num(nextCrate.today, 0)), math.floor(num(nextCrate.cap, 0))
			-- Playtime only runs while you play: an idle player's countdown holds where it is.
			local idle = state.idle == true
			local left = num(nextCrate.seconds, 0) - (num(state.seconds, 0) + (if idle then 0 else os.clock() - received))
			if cap > 0 and today >= cap then
				nextLine.Text = "Today's free crate is done. Come back tomorrow, or finish the weekly challenges."
			elseif type(nextCrate.text) == "string" then
				nextLine.Text = nextCrate.text -- today's crate is the daily challenges' bonus
			elseif idle and left > 0 then
				nextLine.Text = string.format("⏸ Next free crate in %s: paused while you're idle. Drive, honk or chat to resume", timeLabel(left))
			elseif left > 0 then
				nextLine.Text = string.format("📦 Next free crate in %s  (%d of %d today)", timeLabel(left), today, cap)
			else
				nextLine.Text = "📦 Your free crate is on its way…"
			end
		end
	end

	return page
end

--[[ The CHALLENGES tab: the daily reward calendar, then the day's and the week's challenges. Rows
	are made once and reused, so a state message only rewrites text. Each row has an icon for what it
	counts, a thick progress bar, and its reward as a ticket; a row close to done glows amber, a done
	one turns green, and the "finish them all" row wears its crate's colour. ]]
-- The icon for a challenge, from its id ("d_honk", "w_minutes", "d_all"). Emoji 1.0 only.
local CHALLENGE_ICONS = { honk = "📢", rage = "😡", minutes = "⏱", chat = "💬", sabotage = "💣", spot = "🅿", all = "🏆" }
local function challengeIcon(id)
	local key = type(id) == "string" and string.match(id, "_(%a+)$")
	return CHALLENGE_ICONS[key or ""] or "🎯"
end

local function newChallengesPage(panel, top)
	local ROW_W = PAGE_W - 8 -- room for the scroll bar
	local page = {}
	local frame = UI.new("ScrollingFrame", { Name = "Challenges", Position = UDim2.fromOffset(14, top),
		Size = UDim2.fromOffset(PAGE_W, H - top - 14), BackgroundTransparency = 1, BorderSizePixel = 0,
		ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good, AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(), Visible = false, Parent = panel })
	page.frame = frame
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = frame })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 2), PaddingTop = UDim.new(0, 2), Parent = frame })

	-- A section header: a solid pill with the title, a line of detail beside it, a count on the right.
	local function header(order, title, color)
		local row = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 28), BackgroundTransparency = 1, LayoutOrder = order, Parent = frame })
		-- About 11 px a letter in the display font at this size, plus the pill's ends.
		local pillW = #title * 11 + 26
		local pill = centered(label(row, 0, 2, pillW, 24, 15, C.Ink, UI.DisplayFont))
		pill.BackgroundTransparency = 0
		pill.BackgroundColor3 = color
		pill.Text = title
		UI.round().Parent = pill
		local detail = label(row, pillW + 10, 2, ROW_W - pillW - 180, 24, 12, C.Muted, UI.BodyFont)
		detail.TextTruncate = Enum.TextTruncate.AtEnd
		local count = label(row, ROW_W - 160, 2, 156, 24, 13, color)
		count.TextXAlignment = Enum.TextXAlignment.Right
		return { pill = pill, detail = detail, count = count }
	end

	local function group(key, title, ends, color, base)
		local head = header(base, title, color)
		local empty = label(frame, 0, 0, ROW_W, 20, 11, C.Muted, UI.BodyFont)
		empty.LayoutOrder = base + 1
		empty.Visible = false
		return { key = key, title = title, ends = ends, color = color, head = head, empty = empty, base = base, rows = {} }
	end
	local groups = {
		group("daily", "DAILY", "dayEnds", C.Warning, 0),
		group("weekly", "WEEKLY", "weekEnds", C.Good, 1000),
	}

	-- The daily reward calendar (Config.Collection.Streak): seven days of rewards, cash every day, a
	-- free crate on some and a free shop item on others (day 1: Insurance). The first join of each UTC
	-- day claims that day's reward (the server pays it); this strip only shows where you are in the week.
	local calendarHead = header(-2, "DAILY REWARDS", C.Rage)
	local strip = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 64), BackgroundTransparency = 1, LayoutOrder = -1, Parent = frame })
	local TILE_W = math.floor((ROW_W - 6 * 6) / 7)
	local tiles = {}
	for d = 1, 7 do
		local tile = UI.new("Frame", { Position = UDim2.fromOffset((d - 1) * (TILE_W + 6), 2), Size = UDim2.fromOffset(TILE_W, 60),
			BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = strip }, { UI.corner(10) })
		local wash = UI.gradient(C.PanelLight, C.Panel)
		wash.Parent = tile
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = tile
		local dayLabel = centered(label(tile, 0, 4, TILE_W, 14, 10, C.Muted, UI.BodyFont))
		dayLabel.Text = "DAY " .. d
		-- (Worked out when the book is built: a crate that retires mid-visit shows its stand-in next visit.)
		local crate = Seasons.grants(CC.Streak.Crates[d], serverNow())
		local tier = crate and TIERS[crate]
		local cash = CC.Streak.Cash[d]
		local reward = centered(fit(label(tile, 2, 19, TILE_W - 4, 20, 13, if tier then tier.color else C.Cash), 13))
		reward.Text = if tier then "📦 " .. string.upper((string.gsub(tier.label, " Crate", ""))) elseif cash then money(cash) else ""
		UI.textStroke(reward, 1, 0.4)
		local extra = centered(fit(label(tile, 2, 40, TILE_W - 4, 14, 10, C.Cash, UI.BodyFont), 10))
		-- A free shop item that day (Config.Collection.Streak.Items): day 1's Insurance.
		local item = CC.Streak.Items and CC.Streak.Items[d]
		extra.Text = if item then "+ " .. (item.label or item.id) elseif tier and cash then "+ " .. money(cash) else ""
		tiles[d] = { tile = tile, wash = wash, stroke = stroke, day = dayLabel, color = if tier then tier.color else C.Cash }
	end
	local function paintCalendar(state)
		local streak = math.max(0, math.floor(num(state and state.streak, 0)))
		local today = if streak > 0 then (streak - 1) % 7 + 1 else 0
		calendarHead.detail.Text = if streak > 0
			then string.format("come back tomorrow for day %d", today % 7 + 1)
			else "join every day to climb the week"
		calendarHead.count.Text = if streak > 0 then string.format("🔥 %d-DAY STREAK", streak) else ""
		for d, t in tiles do
			local claimed, isToday = d <= today, d == today
			t.wash.Color = if isToday then ColorSequence.new(UI.darken(C.Cash, 0.35), UI.darken(C.Cash, 0.75))
				elseif claimed then ColorSequence.new(C.Panel, C.Ink)
				else ColorSequence.new(UI.darken(t.color, 0.72), UI.darken(t.color, 0.88))
			t.stroke.Color = if isToday then UI.lighten(C.Cash, 0.3) elseif claimed then C.PanelLight else UI.darken(t.color, 0.45)
			t.stroke.Thickness = if isToday then 3 else 2
			t.day.Text = if isToday then "TODAY ✅" elseif claimed then "DAY " .. d .. " ✅" else "DAY " .. d
			t.day.TextColor3 = if isToday then C.Text else C.Muted
		end
	end

	-- The text column, the count and the reward ticket sit side by side with a gap, so a long count
	-- ("120 / 120!") never slides under the ticket's outline.
	local TEXT_W = 320
	local function newRow(g, position)
		local box = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W - 4, 52), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0,
			LayoutOrder = g.base + 1 + position, Parent = frame }, { UI.corner(10) })
		local wash = UI.new("UIGradient", { Rotation = 0 })
		wash.Parent = box
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = box
		-- The icon in a round badge.
		local badge = UI.new("Frame", { Position = UDim2.fromOffset(9, 8), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, Parent = box }, { UI.round() })
		local badgeStroke = UI.stroke(g.color, 2)
		badgeStroke.Parent = badge
		local icon = centered(label(badge, 0, 0, 36, 36, 19, C.Text))
		local text = label(box, 56, 6, TEXT_W, 20, 14, C.Text)
		text.TextTruncate = Enum.TextTruncate.AtEnd
		local track = UI.new("Frame", { Position = UDim2.fromOffset(56, 31), Size = UDim2.fromOffset(TEXT_W, 12),
			BackgroundColor3 = C.Ink, BorderSizePixel = 0, Parent = box }, { UI.round() })
		local fill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = track },
			{ UI.round() })
		local fillShade = UI.gradient(C.Good, C.Good, 0)
		fillShade.Parent = fill
		local count = label(box, 56 + TEXT_W + 6, 0, 84, 52, 13, C.Muted)
		count.TextXAlignment = Enum.TextXAlignment.Right
		-- The reward as a ticket on the right.
		local ticket = UI.new("Frame", { Position = UDim2.fromOffset(ROW_W - 4 - 162, 9), Size = UDim2.fromOffset(152, 34),
			BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = box }, { UI.corner(8) })
		local ticketStroke = UI.stroke(C.Cash, 2)
		ticketStroke.Parent = ticket
		local reward = centered(fit(label(ticket, 6, 0, 140, 34, 14, C.Cash), 14))
		UI.textStroke(reward, 1, 0.5)
		return { box = box, wash = wash, stroke = stroke, badge = badge, badgeStroke = badgeStroke, icon = icon, text = text,
			fill = fill, fillShade = fillShade, count = count, ticket = ticket, ticketStroke = ticketStroke, reward = reward }
	end

	-- Returns how many of the group's challenges are still open.
	local function paint(g, list, loading)
		local shown, open, finished = 0, 0, 0
		-- The "finish them all" bonus row is a reward, not one more challenge: the header counts
		-- without it, so it agrees with the CRATES tab ("finish all 4 daily challenges", not "0 / 5").
		local counted, countedDone = 0, 0
		if type(list) == "table" then
			for i = 1, #list do
				local item = list[i]
				if type(item) == "table" then
					shown += 1
					local row = g.rows[shown]
					if not row then
						row = newRow(g, shown)
						g.rows[shown] = row
					end
					local goal = math.max(1, math.floor(num(item.goal, 1)))
					local progress = math.clamp(math.floor(num(item.progress, 0)), 0, goal)
					local done = item.done == true
					local share = if done then 1 else progress / goal
					local almost = not done and share >= 0.75
					local tier = TIERS[item.crate]
					local isBonus = type(item.id) == "string" and string.match(item.id, "_all$") ~= nil
					if done then finished += 1 else open += 1 end
					if not isBonus then
						counted += 1
						countedDone += if done then 1 else 0
					end
					-- What the row is coloured by: green once done, the crate's colour for the bonus row,
					-- amber when nearly there, else the group's colour.
					local tint = if done then C.Cash elseif isBonus and tier then tier.color elseif almost then C.Accent else g.color
					row.box.Visible = true
					row.wash.Color = ColorSequence.new(UI.darken(tint, if done or isBonus or almost then 0.72 else 0.86), UI.darken(tint, 0.92))
					row.stroke.Color = if done or isBonus or almost then tint else C.PanelLight
					row.stroke.Thickness = if almost or isBonus then 3 else 2
					row.icon.Text = if done then "✅" else challengeIcon(item.id)
					row.badge.BackgroundColor3 = UI.darken(tint, 0.6)
					row.badgeStroke.Color = tint
					row.text.Text = if type(item.text) == "string" then item.text else ""
					row.text.TextColor3 = if done then C.Muted else C.Text
					row.fill.Size = UDim2.fromScale(math.max(share, if share > 0 then 0.03 else 0), 1)
					row.fillShade.Color = ColorSequence.new(UI.darken(tint, 0.15), UI.lighten(tint, 0.35))
					row.count.Text = if done then "DONE" elseif almost then string.format("%d / %d!", progress, goal) else string.format("%d / %d", progress, goal)
					row.count.TextColor3 = if done then C.Cash elseif almost then C.Accent else C.Muted
					local rewardColor = if type(item.cash) == "number" then C.Cash elseif tier then tier.color else C.Muted
					if type(item.cash) == "number" then
						row.reward.Text = "+" .. money(item.cash)
					elseif tier then
						row.reward.Text = "📦 +1 " .. tierShort(tier)
					else
						row.reward.Text = ""
					end
					row.reward.TextColor3 = rewardColor
					row.ticket.BackgroundColor3 = UI.darken(rewardColor, if done then 0.85 else 0.7)
					row.ticketStroke.Color = rewardColor
					row.ticketStroke.Transparency = if done then 0.6 else 0
					row.reward.TextTransparency = if done then 0.45 else 0
				end
			end
		end
		for i = shown + 1, #g.rows do
			g.rows[i].box.Visible = false
		end
		g.empty.Visible = shown == 0
		g.empty.Text = if loading then "Loading your garage…" else "No challenges right now."
		g.head.count.Text = if shown > 0 then string.format("%d / %d DONE", if counted > 0 then countedDone else finished, if counted > 0 then counted else shown) else ""
		return open
	end

	function page.refresh(state)
		paintCalendar(state)
		local challenges = state and state.challenges
		local open = 0
		for _, g in groups do
			open += paint(g, type(challenges) == "table" and challenges[g.key] or nil, state == nil)
		end
		return open
	end

	function page.tick(state, received)
		for _, g in groups do
			local ends = state and num(state[g.ends], nil)
			if not ends then
				g.head.detail.Text = ""
			else
				local left = ends - (os.clock() - received)
				g.head.detail.Text = if left > 0 then "resets in " .. spanLabel(left) else "new challenges any moment"
			end
		end
	end

	return page
end

--[[ The crate reveal. One crate: a few cars flick past and it lands on the pull. Several: a grid of
	face-down cards that turn over one by one. It is driven by `step` from the book's one render
	loop, a tap skips to the result, and any error simply closes it: the cars are already in the
	collection, so the reveal must never stand between the player and the book. ]]
-- A crate result that was paid out as cash (copies off). With copies on every result is a car.
local function paidOut(result)
	return result.duplicate == true and result.uid == nil
end
-- A crate copy's condition as text, or nil when the result carries none.
local function conditionOf(result)
	return if type(result.w) == "number" then Copies.label(result.w, result.s == true) else nil
end
-- What a result card says under the car: "NEW!  ·  Garage Kept", "COPY  ·  Beater", "+$50".
local function outcomeOf(result)
	if paidOut(result) then return "+" .. money(num(result.cash, 0)), C.Warning end
	local condition = conditionOf(result)
	local head = if result.duplicate then "COPY" else "NEW!"
	local color = if result.s == true then CP.SignatureColor elseif result.duplicate then C.Text else C.Cash
	return if condition then head .. "  ·  " .. condition else head, color
end

local function newReveal(panel, byId, request, deliver)
	local reveal = {}
	local run, model, angle = nil, nil, 0
	local cards = {}

	local root = overlay(panel, "CrateReveal", 20, 0.04)
	local title = centered(fit(label(root, 20, 14, W - 40, 26, 20, C.Text), 20))
	-- One crate: car 48..218, name 224..252, rarity 252..270, outcome 274..298.
	local single = UI.new("Frame", { Position = UDim2.fromOffset(0, 48), Size = UDim2.fromOffset(W, 250),
		BackgroundTransparency = 1, Parent = root })
	local view, camera = viewportIn(single, 190, 0, 300, 170)
	view.AnchorPoint = Vector2.new(0.5, 0.5) -- so the landing "pop" grows from its middle
	view.Position = UDim2.fromOffset(W / 2, 85)
	local viewStroke = UI.stroke(C.PanelLight, 3)
	viewStroke.Parent = view
	local pop = UI.new("UIScale", { Parent = view })
	local name = centered(fit(label(single, 20, 176, W - 40, 28, 22, C.Text), 22))
	local rarity = centered(label(single, 0, 204, W, 18, 12, C.Muted))
	local outcome = centered(label(single, 0, 226, W, 24, 16, C.Cash))
	-- Several crates: cards 50..296 (5 x 112 + 4 x 10 = 600 wide, 2 x 118 + 10 = 246 high), summary 302..324.
	local many = UI.new("Frame", { Position = UDim2.fromOffset(40, 50), Size = UDim2.fromOffset(600, 246),
		BackgroundTransparency = 1, Parent = root })
	UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(112, 118), CellPadding = UDim2.fromOffset(10, 10),
		FillDirectionMaxCells = 5, HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder, Parent = many })
	local summary = centered(fit(label(root, 20, 302, W - 40, 22, 14, C.Text), 14))
	-- Buttons 344..384, hint 392..408.
	local drive = button(root, "Drive", "DRIVE IT", 176, 344, 160, 40, C.Blue, function()
		local result = run and run.results[1]
		if result then request("buyCar", result.id) end
		reveal.close()
	end)
	local close = button(root, "Close", "CLOSE", 260, 344, 160, 40, C.PanelLight, function() reveal.close() end)
	local hint = centered(label(root, 0, 392, W, 16, 10, C.Muted, UI.BodyFont))

	local function clear()
		if model then model:Destroy(); model = nil end
		for _, card in cards do card.box:Destroy() end
		table.clear(cards)
		pop.Scale = 1
	end
	function reveal.close()
		root.Visible = false
		run = nil
		clear()
	end
	local function placeButtons(driveShown)
		drive.Visible = driveShown
		close.Position = UDim2.fromOffset(if driveShown then 344 else 260, 344)
	end
	local function showCar(entry)
		if model then model:Destroy(); model = nil end
		run.entry = entry
		if entry then model = buildModel(entry, view) end
	end

	-- One crate: stop on the pull.
	local function land()
		local result = run.results[1]
		local entry = byId[result.id]
		local color = rarityColorOf(result.rarity or (entry and entry.spec.rarity))
		run.done = true
		showCar(entry)
		name.Text = if entry then entry.spec.label else result.id
		name.TextColor3 = color
		rarity.Text = string.upper(tostring(result.rarity or (entry and entry.spec.rarity) or ""))
		rarity.TextColor3 = color
		viewStroke.Color = color
		outcome.Text, outcome.TextColor3 = outcomeOf(result)
		if paidOut(result) then outcome.Text = "DUPLICATE   " .. outcome.Text end
		hint.Text = ""
		run.popAt = os.clock()
		placeButtons(entry ~= nil and not paidOut(result))
	end

	-- Several crates: turn one card over.
	local function faceUp(position)
		local card, result = cards[position], run.results[position]
		if not card or card.shown then return end
		card.shown = true
		local entry = byId[result.id]
		local color = rarityColorOf(result.rarity or (entry and entry.spec.rarity))
		card.stroke.Color = color
		card.name.Text = if entry then entry.spec.label else result.id
		card.name.TextColor3 = color
		card.rarity.Text = string.upper(tostring(result.rarity or (entry and entry.spec.rarity) or ""))
		card.outcome.Text, card.outcome.TextColor3 = outcomeOf(result)
		if entry then
			buildModel(entry, card.thumb)
			aim(card.camera, entry, -0.62)
		end
	end
	local function finishMany()
		run.done = true
		for position = 1, #cards do faceUp(position) end
		local fresh, duplicates, cash, extra = 0, 0, 0, 0
		for _, result in run.results do
			if paidOut(result) then
				duplicates += 1
				cash += num(result.cash, 0)
			elseif result.duplicate then
				extra += 1
			else
				fresh += 1
			end
		end
		local parts = {}
		if fresh > 0 then
			table.insert(parts, string.format("%d new %s", fresh, if fresh == 1 then "car" else "cars"))
		end
		if extra > 0 then
			table.insert(parts, string.format("%d extra %s", extra, if extra == 1 then "copy" else "copies"))
		end
		if duplicates > 0 then
			table.insert(parts, string.format("%d %s: +%s", duplicates, if duplicates == 1 then "duplicate" else "duplicates", money(cash)))
		end
		summary.Text = table.concat(parts, "   ·   ")
		hint.Text = if #run.results > #cards then string.format("Showing the first %d of %d", #cards, #run.results) else ""
	end

	local function start(opened)
		local results = {}
		if type(opened) == "table" and type(opened.results) == "table" then
			for i = 1, #opened.results do
				local result = opened.results[i]
				if type(result) == "table" and type(result.id) == "string" then table.insert(results, result) end
			end
		end
		run = nil
		clear()
		if #results == 0 then
			root.Visible = false
			return
		end
		local tier = TIERS[opened.tier]
		local tierName = if tier then string.upper(tier.label) else "CRATE"
		title.Text = if #results > 1 then string.format("%d x %s", #results, tierName) else tierName
		title.TextColor3 = if tier then tier.color else C.Text
		hint.Text = "Tap to skip"
		summary.Text = ""
		placeButtons(false)
		single.Visible = #results == 1
		many.Visible = #results > 1
		local function delivery(result, onDone)
			local entry = byId[result.id]
			return entry ~= nil and deliver ~= nil and deliver(entry, { rarity = result.rarity, source = tierName,
				sourceColor = if tier then tier.color else nil, duplicate = paidOut(result),
				condition = conditionOf(result), cash = num(result.cash, 0), onDone = onDone })
		end
		-- One crate is the full-screen delivery (CarReveal). What follows it here is the fallback
		-- for when that can't play.
		if #results == 1 and delivery(results[1]) then
			root.Visible = false
			return
		end
		if #results == 1 then
			-- The cars that flick past are ones this crate could have given.
			local source = {}
			if tier then
				for _, item in Catalog.cratePool(opened.tier) do
					if byId[item.car.id] then table.insert(source, byId[item.car.id]) end
				end
			end
			local cycle, last = {}, nil
			if #source > 1 then
				for _ = 1, 6 do
					local pick = math.random(#source)
					if source[pick] == last then pick = pick % #source + 1 end
					last = source[pick]
					table.insert(cycle, last)
				end
			end
			name.Text, rarity.Text, outcome.Text = "", "", ""
			viewStroke.Color = C.PanelLight
			run = { results = results, many = false, cycle = cycle, step = 0, nextAt = os.clock(), done = false }
		else
			for position = 1, math.min(#results, MAX_REVEAL_CARDS) do
				local box = UI.new("Frame", { BackgroundColor3 = C.Panel, BorderSizePixel = 0, LayoutOrder = position, Parent = many },
					{ UI.corner(8) })
				local stroke = UI.stroke(C.PanelLight, 2)
				stroke.Parent = box
				local thumb, thumbCamera = viewportIn(box, 0, 0, 112, 62)
				thumb.BackgroundTransparency = 1
				local cardName = centered(label(box, 4, 64, 104, 16, 11, C.Muted))
				cardName.TextTruncate = Enum.TextTruncate.AtEnd
				cardName.Text = "?"
				local cardRarity = centered(label(box, 4, 80, 104, 13, 9, C.Muted))
				local cardOutcome = centered(fit(label(box, 4, 95, 104, 18, 12, C.Cash), 12))
				table.insert(cards, { box = box, stroke = stroke, thumb = thumb, camera = thumbCamera,
					name = cardName, rarity = cardRarity, outcome = cardOutcome, shown = false })
			end
			run = { results = results, many = true, shown = 0, nextAt = os.clock() + 0.3, done = false }
			-- Several crates: the best new car gets the delivery first, then the cards turn over.
			local best, bestRank = nil, 0
			for _, result in results do
				local entry = byId[result.id]
				local row = Catalog.rarities[result.rarity or (entry and entry.spec.rarity)]
				-- A Signature beats a plain copy of the same rarity; a new car beats one more copy.
				local rank = if row then row.rank * 4 + (if result.s == true then 2 else 0) + (if result.duplicate then 0 else 1) else 0
				if entry and not paidOut(result) and rank > bestRank then
					best, bestRank = result, rank
				end
			end
			local mine = run
			mine.nextAt = math.huge
			local function showCards()
				if run == mine and not mine.done then
					mine.nextAt = os.clock() + 0.3
					root.Visible = true
				end
			end
			if best and delivery(best, showCards) then
				root.Visible = false
				return
			end
			mine.nextAt = os.clock() + 0.3
		end
		root.Visible = true
	end

	local function advance(dt)
		local now = os.clock()
		if run.many then
			if not run.done and now >= run.nextAt then
				run.shown += 1
				faceUp(run.shown)
				run.nextAt = now + 0.16
				if run.shown >= #cards then finishMany() end
			end
			return
		end
		angle += dt * 0.9
		if run.entry then aim(camera, run.entry, angle, 0.3) end
		if run.popAt then
			local t = (now - run.popAt) / 0.25
			pop.Scale = if t >= 1 then 1 else 1.12 - 0.12 * t
			if t >= 1 then run.popAt = nil end
		end
		if not run.done and now >= run.nextAt then
			run.step += 1
			local entry = run.cycle[run.step]
			if entry then
				showCar(entry)
				name.Text = entry.spec.label
				name.TextColor3 = C.Muted
				run.nextAt = now + 0.09 + run.step * 0.035 -- each car stays a little longer than the last
			else
				land()
			end
		end
	end

	root.Activated:Connect(function()
		if not run or run.done then return end
		local ok = pcall(function()
			if run.many then finishMany() else land() end
		end)
		if not ok then reveal.close() end
	end)

	function reveal.play(opened)
		if not pcall(start, opened) then reveal.close() end
	end
	function reveal.step(dt)
		if run and not pcall(advance, dt) then reveal.close() end
	end

	return reveal
end

--[[ The copies sheet: every copy of one car the player holds, best first, each with its condition,
	its exact wear and SCRAP (two taps). The first row is the copy they drive. It only sends the
	intent ("garage", "scrap", uid): the server decides what the copy pays and whether it can go. ]]
local function newCopiesSheet(panel, request)
	local INNER = PAGE_W - 20
	local sheet = {}
	local current, shownKey = nil, nil
	local confirming, confirmAt = nil, 0
	local rows = {}

	local root = overlay(panel, "Copies", 10, 0)
	local title = fit(label(root, 18, 9, 420, 27, 18, C.Text), 18)
	local have = label(root, 424, 9, 200, 27, 13, C.Muted, UI.BodyFont)
	have.TextXAlignment = Enum.TextXAlignment.Right
	button(root, "Close", "X", W - 46, 8, 32, 30, C.PanelLight, function() sheet.hide() end)
	local list = UI.new("ScrollingFrame", { Name = "List", Position = UDim2.fromOffset(14, 46), Size = UDim2.fromOffset(PAGE_W, 326),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = root }, { UI.corner(10) })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10),
		PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8), Parent = list })
	local status = label(root, 18, 380, W - 36, 38, 11, C.Muted, UI.BodyFont)
	status.TextWrapped = true
	status.Text = "You drive your best copy: a Signature first, then the least wear. Scrapping a copy pays cash and can't be undone."

	local function paint()
		for _, row in rows do
			local asking = confirming == row.copy.uid and os.clock() < confirmAt
			row.scrap.Visible = not row.locked
			row.scrap.Text = if asking then "TAP AGAIN" else "SCRAP  +" .. money(row.value)
			row.scrap.BackgroundColor3 = if asking then C.Rage else C.PanelLight
		end
	end

	-- `copies` = this car's copies, best first. `driving` = it is the equipped car.
	function sheet.refresh(byCar, selected, total)
		if not root.Visible or not current then return end
		local copies = byCar[current.id] or {}
		have.Text = string.format("%d in your garage  ·  %d / %d cars", #copies, total, CP.MaxCopies)
		local key = if selected == current.id then "d" else "-"
		for _, copy in copies do key ..= copy.uid end
		if key == shownKey then paint(); return end
		shownKey = key
		for _, row in rows do row.frame:Destroy() end
		table.clear(rows)
		local rarity = current.spec.rarity
		for position, copy in copies do
			local band = Copies.condition(copy.wear)
			local frame = UI.new("Frame", { Size = UDim2.fromOffset(INNER, 40), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
				LayoutOrder = position, Parent = list }, { UI.corner(8) })
			local name = label(frame, 12, 4, 300, 18, 14, if copy.signature then CP.SignatureColor else band.color)
			name.Text = if copy.signature
				then string.format("%s %s  ·  %s", CP.SignatureMark, string.upper(CP.SignatureLabel), band.label)
				else band.label
			-- The wear bar: the whole 0..100% scale, so two copies of one band can be told apart.
			local track = UI.new("Frame", { Position = UDim2.fromOffset(12, 27), Size = UDim2.fromOffset(200, 5),
				BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = frame }, { UI.corner(3) })
			UI.new("Frame", { Size = UDim2.fromScale(math.clamp(1 - copy.wear, 0.02, 1), 1), BackgroundColor3 = band.color,
				BorderSizePixel = 0, Parent = track }, { UI.corner(3) })
			label(frame, 222, 21, 120, 16, 10, C.Muted, UI.BodyFont).Text = Copies.wearText(copy.wear)
			-- The last copy of the car being driven stays (the server refuses it too).
			local locked = selected == current.id and #copies <= 1
			local tag = label(frame, 330, 0, 130, 40, 11, C.Cash)
			tag.TextXAlignment = Enum.TextXAlignment.Right
			tag.Text = if position == 1 and selected == current.id then "DRIVING" elseif position == 1 then "BEST" else ""
			local row = { frame = frame, copy = copy, locked = locked, value = Copies.scrapValue(rarity, copy.signature) }
			row.scrap = button(frame, "Scrap", "", INNER - 152, 5, 144, 30, C.PanelLight, function()
				if row.locked then return end
				if confirming == copy.uid and os.clock() < confirmAt then
					confirming = nil
					request("garage", "scrap", copy.uid)
				else
					confirming, confirmAt = copy.uid, os.clock() + 4
				end
				paint()
			end)
			fit(row.scrap, 13)
			table.insert(rows, row)
		end
		paint()
	end

	function sheet.show(entry, byCar, selected, total)
		current, shownKey, confirming = entry, nil, nil
		title.Text = string.upper(entry.spec.label) .. "   ·   YOUR COPIES"
		title.TextColor3 = rarityColorOf(entry.spec.rarity)
		list.CanvasPosition = Vector2.new(0, 0)
		root.Visible = true
		sheet.refresh(byCar, selected, total)
	end

	function sheet.hide()
		root.Visible = false
		current = nil
	end
	function sheet.tick()
		if root.Visible then paint() end -- lets "TAP AGAIN" fall back by itself
	end

	return sheet
end

--[[ The TRADE UP tab: a contract of `TradeUp.inputs` copies of one rarity for one car of the next.
	Left: the player's copies of the chosen rarity; a tap puts one in or takes it out. Right: the
	contract's slots, what it gives (condition, edition) and every possible car with its exact chance.
	SIGN CONTRACT (two taps) only works with that list on screen: the result is random and the cars
	may have been paid for, so Roblox's paid random items rules apply. It sends only the uids; the
	server works the contract out again from the save. ]]
local function newTradeUpPage(panel, top, request, notify)
	local page = {}
	local PAGE_H = H - top - 14
	local SIDE_X = RIGHT_X - 14 -- the page's own coordinates start 14 px into the book
	local NEED = TradeUp.inputs
	local frame = UI.new("Frame", { Name = "TradeUp", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(PAGE_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame

	local byCar, selected, state = {}, nil, nil
	local rarity = nil -- the rarity being listed
	local chosen = {} -- uids in the contract, in the order they were picked
	local rows, rowsKey = {}, nil
	local plan, listed, oddsKey = nil, false, nil
	local confirmAt, busyUntil = 0, 0

	-- Rarities a contract can take (every one but the top), lowest first.
	local tradeable, rarityButtons = {}, {}
	for _, name in RARITY_ORDER do
		if TradeUp.nextRarity(name) then table.insert(tradeable, name) end
	end

	local list = UI.new("ScrollingFrame", { Name = "Copies", Position = UDim2.fromOffset(0, 32), Size = UDim2.fromOffset(LEFT_W, PAGE_H - 32),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = frame }, { UI.corner(10) })
	UI.new("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 10),
		PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), Parent = list })
	local empty = label(frame, 14, 44, LEFT_W - 28, 40, 12, C.Muted, UI.BodyFont)
	empty.TextWrapped = true
	empty.TextYAlignment = Enum.TextYAlignment.Top

	-- The contract side: title 0..20, slots from 22 (18 px each), result, possible cars, status, buttons.
	local slotsEnd = 22 + NEED * 18
	local title = label(frame, SIDE_X, 0, RIGHT_W, 20, 14, C.Text)
	local slots = {}
	for position = 1, NEED do
		local slot = label(frame, SIDE_X, 22 + (position - 1) * 18, RIGHT_W, 16, 11, C.Muted, UI.BodyFont)
		slot.TextTruncate = Enum.TextTruncate.AtEnd
		slots[position] = slot
	end
	local result = label(frame, SIDE_X, slotsEnd + 2, RIGHT_W, 30, 11, C.Text, UI.BodyFont)
	result.TextWrapped = true
	result.TextYAlignment = Enum.TextYAlignment.Top
	local oddsHead = fit(label(frame, SIDE_X, slotsEnd + 34, RIGHT_W, 14, 10, C.Muted), 10)
	local oddsY = slotsEnd + 50
	local odds = UI.new("ScrollingFrame", { Name = "Odds", Position = UDim2.fromOffset(SIDE_X, oddsY),
		Size = UDim2.fromOffset(RIGHT_W, math.max(40, PAGE_H - 62 - oddsY)), BackgroundColor3 = C.Panel, BorderSizePixel = 0,
		ScrollBarThickness = 4, ScrollBarImageColor3 = C.Good, AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(), Parent = frame }, { UI.corner(8) })
	UI.new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder, Parent = odds })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 10),
		PaddingTop = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4), Parent = odds })
	local status = fit(label(frame, SIDE_X, PAGE_H - 60, RIGHT_W, 24, 10, C.Muted, UI.BodyFont), 10)
	status.TextWrapped = true
	local clear, sign

	local function copyByUid(uid)
		for _, copies in byCar do
			for _, copy in copies do
				if copy.uid == uid then return copy end
			end
		end
		return nil
	end
	local function isChosen(uid)
		return table.find(chosen, uid) ~= nil
	end
	-- How many copies of a car are in the contract.
	local function chosenOf(carId)
		local total = 0
		for _, uid in chosen do
			local copy = copyByUid(uid)
			if copy and copy.car == carId then total += 1 end
		end
		return total
	end
	-- The car being driven keeps one copy out of the contract (the server refuses otherwise).
	local function lastOfDriven(copy)
		return copy.car == selected and #(byCar[copy.car] or {}) - chosenOf(copy.car) <= 1
	end

	local function paintSide()
		local full = #chosen == NEED
		title.Text = string.format("CONTRACT   %d / %d", #chosen, NEED)
		local inputs, anyPaid = {}, false
		for position = 1, NEED do
			local copy = chosen[position] and copyByUid(chosen[position])
			local slot = slots[position]
			if copy then
				local car = Catalog.byId[copy.car]
				slot.Text = string.format("%d   %s  ·  %s", position, if car then car.label else copy.car, Copies.label(copy.wear, copy.signature))
				slot.TextColor3 = if car then rarityColorOf(car.rarity) else C.Text
				table.insert(inputs, { car = copy.car, wear = copy.wear, signature = copy.signature })
				anyPaid = anyPaid or copy.paid == true
			else
				slot.Text = string.format("%d   empty", position)
				slot.TextColor3 = C.Muted
			end
		end
		-- The possible cars: only for a full contract, and only if the list could be worked out.
		-- Rebuilt only when the contract changed, so a state message doesn't scroll it back to the top.
		local up = rarity and TradeUp.nextRarity(rarity)
		local key = if full then table.concat(chosen, ",") else ""
		if key ~= oddsKey then
			oddsKey = key
			for _, child in odds:GetChildren() do
				if child:IsA("GuiObject") then child:Destroy() end
			end
			plan, listed = nil, false
		end
		if full and not plan then
			local ok, made = pcall(TradeUp.plan, inputs)
			if ok and made then
				plan = made
				listed = pcall(function()
					for position, outcome in made.outcomes do
						local row = UI.new("Frame", { Size = UDim2.fromOffset(RIGHT_W - 18, 16), BackgroundTransparency = 1,
							LayoutOrder = position, Parent = odds })
						local name = label(row, 0, 0, RIGHT_W - 90, 16, 11, rarityColorOf(outcome.car.rarity), UI.BodyFont)
						name.TextTruncate = Enum.TextTruncate.AtEnd
						name.Text = outcome.car.label
						local chance = label(row, RIGHT_W - 90, 0, 72, 16, 11, C.Text)
						chance.TextXAlignment = Enum.TextXAlignment.Right
						chance.Text = percent(outcome.chance)
					end
				end)
			end
		end
		if plan then
			result.Text = string.format("Gives 1 %s car: %s%s, %s.", plan.next,
				if plan.signature then CP.SignatureMark .. " " .. CP.SignatureLabel .. " " else "",
				Copies.condition(plan.wear).label, Copies.wearText(plan.wear))
			result.TextColor3 = rarityColorOf(plan.next)
			oddsHead.Text = "POSSIBLE CARS  ·  EXACT ODDS"
		else
			result.Text = if up
				then string.format("Pick %d %s cars to get 1 %s car.", NEED, rarity, up)
				else "Open crates to get cars for a contract."
			result.TextColor3 = C.Text
			oddsHead.Text = if up then "POSSIBLE CARS SHOW WHEN IT IS FULL" else ""
		end
		-- Signing: the list must be on screen, and a restricted account can't use a paid-for copy.
		local allowed = false
		status.TextColor3 = C.Muted
		if not full then
			status.Text = string.format("Its condition is the average of yours, its set follows the sets you put in, and it is a %s only if all %d are.",
				CP.SignatureLabel, NEED)
		elseif not listed then
			status.Text = "The possible cars could not be shown, so this contract can't be signed right now."
		elseif anyPaid and state and state.paidCrates == false then
			status.Text = "Not available for your account: this contract holds a paid-for car."
			status.TextColor3 = C.Warning
		elseif anyPaid and not (state and state.paidCrates == true) then
			status.Text = "Checking availability…"
		else
			status.Text = string.format("The %d cars are gone for good once you sign.", NEED)
			allowed = true
		end
		local asking = allowed and os.clock() < confirmAt
		sign.Text = if asking then "TAP AGAIN TO SIGN" else "SIGN CONTRACT"
		sign.BackgroundColor3 = if not allowed then C.PanelLight elseif asking then C.Rage else C.Blue
		sign.TextColor3 = if allowed then C.Text else C.Muted
		page.allowed = allowed
		clear.Visible = #chosen > 0
	end

	local function paintRows()
		for _, row in rows do
			local picked = isChosen(row.copy.uid)
			local locked = not picked and lastOfDriven(row.copy)
			row.frame.BackgroundColor3 = if picked then C.PanelLight else C.Ink
			row.stroke.Enabled = picked
			row.tag.Text = if picked then "IN CONTRACT" elseif locked then "DRIVING" else ""
			row.tag.TextColor3 = if picked then C.Cash else C.Muted
			row.name.TextTransparency = if locked then 0.5 else 0
		end
	end

	local function toggle(copy)
		local at = table.find(chosen, copy.uid)
		if at then
			table.remove(chosen, at)
		elseif #chosen >= NEED then
			notify(string.format("The contract is full: %d cars.", NEED))
			return
		elseif lastOfDriven(copy) then
			local car = Catalog.byId[copy.car]
			notify(string.format("Keep one %s: you're driving it.", if car then car.label else "copy"))
			return
		else
			table.insert(chosen, copy.uid)
		end
		confirmAt = 0
		paintRows()
		paintSide()
	end

	local function buildRows()
		-- Copies that have left (a signed contract, a scrap) drop out of the contract, and so does
		-- one that has since become the last copy of the car being driven (equipped on the CARS tab).
		for position = #chosen, 1, -1 do
			local copy = copyByUid(chosen[position])
			if not copy or (copy.car == selected and #(byCar[copy.car] or {}) - chosenOf(copy.car) < 1) then
				table.remove(chosen, position)
			end
		end
		local shown = {}
		for carId, copies in byCar do
			local car = Catalog.byId[carId]
			if car and car.rarity == rarity and TradeUp.accepts(carId) then
				for _, copy in copies do
					table.insert(shown, { copy = copy, car = car })
				end
			end
		end
		table.sort(shown, function(a, b)
			if a.car.label ~= b.car.label then return a.car.label < b.car.label end
			return Copies.better(a.copy, b.copy)
		end)
		local key = tostring(rarity) .. "|" .. tostring(selected)
		for _, item in shown do key ..= item.copy.uid end
		if key ~= rowsKey then
			rowsKey = key
			for _, row in rows do row.frame:Destroy() end
			table.clear(rows)
			for position, item in shown do
				local copy, car = item.copy, item.car
				local band = Copies.condition(copy.wear)
				local b = UI.new("TextButton", { Name = copy.uid, Text = "", AutoButtonColor = true, Size = UDim2.fromOffset(LEFT_W - 22, 30),
					BackgroundColor3 = C.Ink, BorderSizePixel = 0, LayoutOrder = position, Parent = list }, { UI.corner(6) })
				local stroke = UI.stroke(C.Cash, 2)
				stroke.Enabled = false
				stroke.Parent = b
				local name = label(b, 10, 0, 128, 30, 12, rarityColorOf(car.rarity))
				name.TextTruncate = Enum.TextTruncate.AtEnd
				name.Text = car.label
				local condition = label(b, 142, 0, 132, 30, 11, if copy.signature then CP.SignatureColor else band.color, UI.BodyFont)
				condition.TextTruncate = Enum.TextTruncate.AtEnd
				condition.Text = Copies.label(copy.wear, copy.signature) .. string.format("  %.0f%%", copy.wear * 100)
				local tag = label(b, 276, 0, 90, 30, 10, C.Cash)
				tag.TextXAlignment = Enum.TextXAlignment.Right
				b.Activated:Connect(function() toggle(copy) end)
				table.insert(rows, { frame = b, stroke = stroke, name = name, tag = tag, copy = copy })
			end
			list.CanvasPosition = Vector2.new(0, 0)
		end
		empty.Text = if #shown > 0 then ""
			elseif rarity then string.format("You have no %s cars. A contract takes %d cars of one rarity.", rarity, NEED)
			else ""
		paintRows()
	end

	local function paintRarities()
		local counts = {}
		for carId, copies in byCar do
			local car = Catalog.byId[carId]
			if car and TradeUp.accepts(carId) then counts[car.rarity] = (counts[car.rarity] or 0) + #copies end
		end
		for name, b in rarityButtons do
			b.Text = string.format("%s (%d)", string.upper(name), counts[name] or 0)
			b.BackgroundColor3 = if name == rarity then C.PanelLight else C.Panel
			b.TextColor3 = if name == rarity then rarityColorOf(name) else C.Muted
		end
		return counts
	end

	local function pickRarity(name)
		if name == rarity then return end
		rarity = name
		table.clear(chosen) -- a contract is one rarity
		confirmAt = 0
		paintRarities()
		buildRows()
		paintSide()
	end

	local each = math.floor((LEFT_W - 6 * math.max(0, #tradeable - 1)) / math.max(1, #tradeable))
	for position, name in tradeable do
		local b = button(frame, name, string.upper(name), (position - 1) * (each + 6), 0, each, 26, C.Panel, function()
			pickRarity(name)
		end)
		fit(b, 11)
		rarityButtons[name] = b
	end
	clear = button(frame, "Clear", "CLEAR", SIDE_X, PAGE_H - 34, 64, 34, C.PanelLight, function()
		table.clear(chosen)
		confirmAt = 0
		paintRows()
		paintSide()
	end)
	fit(clear, 12)
	sign = button(frame, "Sign", "SIGN CONTRACT", SIDE_X + 70, PAGE_H - 34, RIGHT_W - 70, 34, C.Blue, function()
		if not page.allowed or not plan or not listed or #chosen ~= NEED or os.clock() < busyUntil then return end
		if os.clock() < confirmAt then
			confirmAt = 0
			busyUntil = os.clock() + 2 -- one contract per answer
			request("garage", "tradeup", table.clone(chosen))
		else
			confirmAt = os.clock() + 4
		end
		paintSide()
	end)
	fit(sign, 14)

	-- `copies` by car id, best first; `equipped` = the car being driven; `garage` = the snapshot.
	function page.refresh(copies, equipped, garage)
		byCar, selected, state = copies, equipped, garage
		local counts = paintRarities()
		-- Start on the lowest rarity the player has cars of.
		if not rarity then
			for _, name in tradeable do
				if (counts[name] or 0) > 0 then rarity = name; break end
			end
			rarity = rarity or tradeable[1]
			paintRarities()
		end
		buildRows()
		paintSide()
	end
	local wasAsking = false
	function page.tick()
		-- Lets "TAP AGAIN" fall back by itself, without rebuilding the list every second.
		local asking = os.clock() < confirmAt
		if wasAsking and not asking and frame.Visible then paintSide() end
		wasAsking = asking
	end
	return page
end

function GarageView.new(gui, legacy, request, onClose)
	local enabled = CC.Enabled == true
	local entries, byId = {}, {}
	local function add(id, spec, collection)
		local entry = { id = id, spec = spec, collection = collection }
		table.insert(entries, entry)
		byId[id] = entry
		return entry
	end
	for _, car in Catalog.order do add(car.id, car, true) end
	for _, id in {"Starter", "Mini", "Truck", "Sport", "Tank"} do
		if legacy[id] then
			-- A copy with the add-on's price (CarCatalog.originalPrice), which is what the host charges.
			local spec = table.clone(legacy[id])
			spec.price = Catalog.originalPrice(id, spec.price)
			add(id, spec, false)
		end
	end

	-- Sibling z-order: the reveal popup (ZIndex 5) sits over the book, and its own children draw on it.
	-- (A ScreenGui made by Instance.new defaults to Global, which would bury them under its background.)
	local layer = UI.new("ScreenGui", { Name = "RoadRageGarage", ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = gui.DisplayOrder + 20, Parent = gui.Parent })
	local panel = UI.new("Frame", { Name = "CollectionBook", Size = UDim2.fromOffset(W, H),
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = C.Ink, Visible = false, Active = true, Parent = layer }, { UI.corner(16) })
	UI.panel(panel, C.Good)
	local scale = UI.new("UIScale", { Parent = panel })
	-- Showroom lights: a warm amber wash down from the header and a cool blue one up from the floor,
	-- drawn under everything else in the book (ZIndex 0).
	for _, glow in { { C.Accent, 0, 0.78, 0 }, { C.Blue, H - 150, 0.85, 180 } } do
		UI.new("Frame", { Name = "Glow", Position = UDim2.fromOffset(0, glow[2]), Size = UDim2.fromOffset(W, 150),
			BackgroundColor3 = glow[1], BorderSizePixel = 0, ZIndex = 0, Parent = panel }, { UI.corner(16),
			UI.new("UIGradient", { Rotation = 90 + glow[4], Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, glow[3]), NumberSequenceKeypoint.new(1, 1) }) }) })
	end

	-- Where things sit down the book. With the collection on, the tabs take 32 px under the header
	-- and the detail side also carries the "In crates" line, so it is packed a little tighter.
	local TOP = if enabled then 78 else 46
	local Y = if enabled
		then { viewH = 118, name = 198, nameH = 24, rarity = 222, stats = 238, how = 256, howH = 30, crates = 288,
			track = 320, primary = 334, primaryH = 36, pass = 376, passH = 30, note = 408 }
		else { viewH = 150, name = 200, nameH = 26, rarity = 226, stats = 244, how = 262, howH = 36, crates = 262,
			track = 302, primary = 318, primaryH = 40, pass = 364, passH = 34, note = 404 }

	-- The CARS tab. It keeps the book's own coordinates, so it is a see-through frame the size of the
	-- book: hiding it hides the grid and the detail side without touching their thumbnails.
	local carsPage = UI.new("Frame", { Name = "CarsPage", Size = UDim2.fromOffset(W, H), BackgroundTransparency = 1, Parent = panel })

	-- Header
	local title = fit(label(panel, 18, 7, 214, 30, 23, C.Accent, UI.DisplayFont), 23)
	title.Text = if enabled then "CAR COLLECTION" else "GARAGE"
	UI.textStroke(title, 2, 0.3)
	local summary = label(panel, 240, 9, 382, 24, 13, C.Muted, UI.BodyFont)
	summary.TextTruncate = Enum.TextTruncate.AtEnd
	-- How much of the collection is yours, as a thin bar under the header.
	local collectedTrack = UI.new("Frame", { Name = "Collected", Position = UDim2.fromOffset(18, 38), Size = UDim2.fromOffset(W - 82, 3),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Visible = enabled, Parent = panel }, { UI.corner(2) })
	local collectedFill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Accent, BorderSizePixel = 0,
		Parent = collectedTrack }, { UI.corner(2) })
	button(panel, "Close", "X", W - 46, 8, 32, 30, C.PanelLight, onClose)

	-- Today's dealership deals: a slim bar over the grid (collection only).
	local dealsBar = UI.new("Frame", { Name = "Deals", Position = UDim2.fromOffset(14, TOP), Size = UDim2.fromOffset(LEFT_W, 30),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Visible = false, Parent = carsPage }, { UI.corner(8) })
	local dealsText = label(dealsBar, 8, 0, 108, 30, 10, C.Warning)
	dealsText.Text = "TODAY'S DEALS"
	local dealButtons, dealsKey = {}, nil

	local scroll = UI.new("ScrollingFrame", { Name = "Cars", Position = UDim2.fromOffset(14, TOP), Size = UDim2.fromOffset(LEFT_W, H - 14 - TOP),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = carsPage })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = scroll })

	-- Detail side
	-- The showroom: a backdrop in the car's rarity colour with a pool of light on the floor, and the
	-- car turning on top of it. (A UIGradient on the viewport itself would tint the car too.)
	local stage = UI.new("Frame", { Name = "Stage", Position = UDim2.fromOffset(RIGHT_X, TOP), Size = UDim2.fromOffset(RIGHT_W, Y.viewH),
		BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ClipsDescendants = true, Parent = carsPage }, { UI.corner(10) })
	local stageGlow = UI.gradient(C.Panel, C.Ink)
	stageGlow.Parent = stage
	local stageEdge = UI.stroke(C.PanelLight, 2, 0.35)
	stageEdge.Parent = stage
	local stageFloor = UI.new("Frame", { Name = "Floor", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.8),
		Size = UDim2.new(0.9, 0, 0, 20), BackgroundColor3 = C.Text, BackgroundTransparency = 0.5, BorderSizePixel = 0, Parent = stage },
		{ UI.round(), UI.new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.5, 0), NumberSequenceKeypoint.new(1, 1) }) }) })
	local viewport, camera = viewportIn(carsPage, RIGHT_X, TOP, RIGHT_W, Y.viewH)
	viewport.BackgroundTransparency = 1
	local name = fit(label(carsPage, RIGHT_X, Y.name, RIGHT_W, Y.nameH, 20, C.Text), 20)
	local rarityLine = label(carsPage, RIGHT_X, Y.rarity, RIGHT_W, 16, 12, C.Muted)
	rarityLine.TextTruncate = Enum.TextTruncate.AtEnd
	local stats = label(carsPage, RIGHT_X, Y.stats, RIGHT_W, 16, 11, C.Muted, UI.BodyFont)
	-- Speed and toughness as two small bars, measured against the best car in the book.
	local statBars = {}
	for position, key in { "speed", "hp" } do
		local x = RIGHT_X + (position - 1) * 124
		local caption = fit(label(carsPage, x, Y.stats, 64, 16, 11, C.Text), 11)
		local track = UI.new("Frame", { Position = UDim2.fromOffset(x + 66, Y.stats + 5), Size = UDim2.fromOffset(50, 6),
			BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = carsPage }, { UI.corner(3) })
		local bar = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = if key == "speed" then C.Good else C.Cash,
			BorderSizePixel = 0, Parent = track }, { UI.corner(3) })
		local best = 1
		for _, entry in entries do
			best = math.max(best, num(entry.spec[key], 0))
		end
		statBars[key] = { caption = caption, track = track, bar = bar, best = best }
	end
	local how = label(carsPage, RIGHT_X, Y.how, RIGHT_W, Y.howH, 12, C.Text, UI.BodyFont)
	how.TextWrapped = true
	how.TextYAlignment = Enum.TextYAlignment.Top
	local crateText = label(carsPage, RIGHT_X, Y.crates, RIGHT_W, 28, 10, C.Muted, UI.BodyFont)
	crateText.TextWrapped = true
	crateText.TextYAlignment = Enum.TextYAlignment.Top
	crateText.Visible = enabled
	local track = UI.new("Frame", { Position = UDim2.fromOffset(RIGHT_X, Y.track), Size = UDim2.fromOffset(RIGHT_W, 6),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = carsPage }, { UI.corner(3) })
	local fill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Good,
		BorderSizePixel = 0, Parent = track }, { UI.corner(3) })
	local note = label(carsPage, RIGHT_X, Y.note, RIGHT_W, 14, 10, C.Muted, UI.BodyFont)

	local index, model, angle = 1, nil, 0.65
	local state, selected, oldOwned, cash, received = nil, nil, {}, 0, 0
	local confirming, confirmAt = nil, 0
	local primary, pass, customize, copiesButton
	-- Copies by car id, best first (the server sends the list only when it changes), and the
	-- revision it belongs to.
	local copiesByCar, copiesRev, copiesTotal, copiesAskedAt = {}, nil, 0, 0
	local copiesSheet
	local function copiesOf(entry)
		return if COPIES and entry.collection then copiesByCar[entry.id] or {} else {}
	end
	-- Tabs and overlays exist only with the collection on.
	local tab, tabs, tabCounts = "cars", {}, {}
	local noticeNow = function(_text) end -- the book's own notice bar, made further down (view.notice)
	local cratesPage, challengesPage, tradePage, sheet, reveal
	local swapPage -- the TRADE tab (player trading); `tradePage` is the TRADE UP tab
	local marketPage -- the MARKET tab (cars for cash, GarageMarketView)
	local inventoryPage -- the INVENTORY tab (every copy as an item, GarageInventoryView)
	local thumbQueue, thumbsRunning = {}, false -- car pictures the TRADE tab is waiting for
	local tradeSeen, pendingTrade = nil, nil
	local crateTotal, challengesOpen = 0, 0
	local openSeen, pendingOpen = nil, nil

	-- A car on a game-pass free trial can be driven but isn't kept: it doesn't count for sets or size.
	local function onTrial(entry)
		return entry.collection and state ~= nil and state.trial ~= nil and state.trial[entry.id] == true
	end
	local function kept(entry)
		if entry.collection then return state ~= nil and state.owned ~= nil and state.owned[entry.id] == true end
		return oldOwned[entry.id] == true
	end
	local function owned(entry)
		return kept(entry) or onTrial(entry)
	end
	-- The cash price right now (today's deal when there is one), or nil when cash can't buy this car.
	local function priceNow(entry)
		local car = entry.spec
		if not entry.collection then return car.price end
		if not car.price or Seasons.carRetired(entry.id, serverNow()) then return nil end
		local deal = state and type(state.deals) == "table" and state.deals[entry.id]
		return if type(deal) == "number" then deal else car.price
	end
	local function revealed(entry)
		if not entry.collection or not enabled or entry.spec.launch or owned(entry) then return true end
		if state and state.spotted and state.spotted[entry.id] then return true end
		-- (A retired car has no price any more, but it was in the showroom: it stays shown.)
		return entry.spec.price ~= nil
	end
	local function ownedCount()
		local total = 0
		for _, entry in entries do
			if entry.collection and kept(entry) then total += 1 end
		end
		return total
	end
	-- The delivery (CarReveal): the full-screen moment for one new car. Returns false when it can't
	-- play, so the caller falls back to its plain reveal.
	local delivery = CarReveal.new(layer, { build = buildModel, aim = aim })
	local function deliver(entry, options)
		if not (CC.Reveal and CC.Reveal.Enabled) then return false end
		local info = {}
		if entry.collection then
			local have, total, setHave, setTotal = 0, 0, 0, 0
			for _, other in entries do
				if other.collection then
					local mine = other == entry or kept(other)
					total += 1
					if mine then have += 1 end
					-- Pass exclusives don't count toward a set (GarageLedger.completedSets).
					if other.spec.set == entry.spec.set and not other.spec.passOnly and not other.spec.crate and not other.spec.power then
						setTotal += 1
						if mine then setHave += 1 end
					end
				end
			end
			local set = Catalog.setById[entry.spec.set]
			info.number, info.total = have, total
			if set and setTotal > 0 and not entry.spec.passOnly and not entry.spec.crate and not entry.spec.power then
				info.setLabel, info.setHave, info.setTotal = set.label, setHave, setTotal
				info.setDone = setHave >= setTotal and not options.duplicate
			end
		end
		local item = { entry = entry, rarity = options.rarity, condition = options.condition, known = options.known, source = options.source, sourceColor = options.sourceColor,
			duplicate = options.duplicate, cash = options.cash, info = info, onDone = options.onDone,
			onFail = options.onFail or options.onDone }
		if not options.duplicate then
			item.onDrive = function() request("buyCar", entry.id) end
			-- Customization is another module that may not be in this build: look it up, never require it up front.
			local module = entry.collection and script.Parent:FindFirstChild("CustomizeController")
			if module and module:IsA("ModuleScript") then
				item.onCustomize = function()
					local ok, controller = pcall(require, module)
					if ok and type(controller) == "table" and type(controller.open) == "function" then
						controller.open(entry.id)
					end
				end
			end
		end
		return delivery.play(item)
	end
	-- The "In crates" line never changes while the game runs: worked out once per car.
	local crateLines = {}
	local function crateLineFor(entry)
		if not enabled or not entry.collection then return "" end
		if not crateLines[entry.id] then crateLines[entry.id] = crateLine(entry.spec) end
		return crateLines[entry.id]
	end
	-- How to get a car: long text for the detail side, short text for its card, progress 0..1 or nil.
	local function requirement(entry)
		local car = entry.spec
		if not entry.collection then return "Buy with cash", money(car.price), nil end
		local passOn = car.passId ~= nil and car.passId > 0
		local price = priceNow(entry)
		local long, short, progress
		if car.minutes then
			-- Only with the collection switched off: the six cars unlock by total playtime.
			local seconds = if state then num(state.seconds, 0) + (if state.idle == true then 0 else math.floor(os.clock() - received)) else 0
			local goal = car.minutes * 60
			long = string.format("Play for %d minutes in total  (%s / %s)", car.minutes, timeLabel(math.min(seconds, goal)), timeLabel(goal))
			short = string.format("%d / %d min", math.min(car.minutes, math.floor(seconds / 60)), car.minutes)
			progress = seconds / goal
		elseif price then
			if car.price and price < car.price then
				long = string.format("Today's deal: %s  (was %s, -%d%%)", money(price), money(car.price),
					math.floor((1 - price / car.price) * 100 + 0.5))
				short = "DEAL " .. money(price)
			else
				long = "Dealership: " .. money(price)
				short = money(price)
			end
			progress = if price > 0 then cash / price else 1
			if car.crate then
				long ..= "  ·  LIMITED" -- still sold, but not for ever (the crate line below names its crate)
			end
		elseif car.crate and car.price then
			-- Its crate has retired: nothing sells it any more.
			long, short = "RETIRED: get one in a trade, or trade up inside its set", "RETIRED"
		else
			long, short = if passOn then "Exclusive: comes with its game pass" else "Currently unavailable", if passOn then "Game pass" else "Locked"
		end
		if passOn and (car.minutes or price) then
			long ..= ", or a game pass"
		end
		return long, short, progress
	end

	local function cardStatus(entry)
		if selected == entry.id and owned(entry) then
			local count = #copiesOf(entry)
			return if count > 1 then "EQUIPPED  x" .. count else "EQUIPPED", C.Cash
		end
		if onTrial(entry) and not kept(entry) then return "Free trial", C.Text end
		if owned(entry) then
			local count = #copiesOf(entry)
			return if count > 1 then "Owned  x" .. count else "Owned", C.Text
		end
		local _, short = requirement(entry)
		return short, C.Muted
	end
	local function rarityColor(entry)
		return if entry.collection then rarityColorOf(entry.spec.rarity) else ORIGINAL_COLOR
	end
	local function refreshCard(entry)
		local card = entry.card
		if not card then return end
		local has, shown = owned(entry), revealed(entry)
		card.name.Text = if shown then entry.spec.label else "???"
		card.name.TextColor3 = if has then rarityColor(entry) else C.Muted
		card.status.Text, card.status.TextColor3 = cardStatus(entry)
		local picked = entries[index] == entry
		card.stroke.Color = if picked then C.Text elseif has then rarityColor(entry) else C.PanelLight
		card.stroke.Thickness = if picked then 3 else 2
		-- An owned car's card carries a wash of its rarity colour; the rest stay dark.
		card.button.BackgroundColor3 = if has then UI.darken(rarityColor(entry), 0.82) else C.Panel
		card.strip.BackgroundColor3 = if shown then rarityColor(entry) else C.PanelLight
		card.strip.BackgroundTransparency = if has then 0 elseif shown then 0.55 else 0
		local held = #copiesOf(entry)
		card.count.Visible = held > 1
		card.count.Text = "x" .. held
		card.thumb.ImageColor3 = if not shown then MYSTERY elseif has then Color3.new(1, 1, 1) else LOCKED
		card.glow.BackgroundColor3 = rarityColor(entry)
		card.glow.BackgroundTransparency = if has then 0.35 elseif shown then 0.82 else 1
		card.thumb.BackgroundTransparency = if shown then 1 else 0
	end

	local function update()
		local e = entries[index]
		local car = e.spec
		local has, shown = owned(e), revealed(e)
		local active = selected == e.id
		local long, _, progress = requirement(e)
		name.Text = if shown then car.label else "???"
		name.TextColor3 = if shown then rarityColor(e) else C.Muted
		viewport.ImageColor3 = if shown then Color3.new(1, 1, 1) else MYSTERY
		local tint = if not shown then MYSTERY_BACK elseif e.collection then rarityColor(e) else ORIGINAL_COLOR
		stageGlow.Color = if shown then ColorSequence.new(UI.darken(tint, 0.45), UI.darken(tint, 0.9)) else ColorSequence.new(MYSTERY_BACK, MYSTERY_BACK)
		stageEdge.Color = if shown then tint else C.PanelLight
		stageFloor.BackgroundColor3 = if shown then UI.lighten(tint, 0.4) else C.Ink
		if e.collection then
			local set = Catalog.setById[car.set]
			rarityLine.Text = string.upper(car.rarity) .. (if set and enabled then "   ·   " .. set.label else "")
			rarityLine.TextColor3 = rarityColor(e)
		else
			rarityLine.Text, rarityLine.TextColor3 = "ORIGINAL", ORIGINAL_COLOR
		end
		stats.Text = if shown then "" else "Spot it on the road to reveal it"
		for key, row in statBars do
			local value = num(car[key], 0)
			row.caption.Visible, row.track.Visible = shown and not car.power, shown and not car.power
			row.caption.Text = string.format("%s %d", if key == "speed" then "SPEED" else "HP", value)
			row.bar.Size = UDim2.fromScale(math.clamp(value / row.best, 0.04, 1), 1)
		end
		track.Visible = progress ~= nil and not has and state ~= nil
		fill.Size = UDim2.fromScale(math.clamp(progress or 0, 0, 1), 1)
		if not state then
			how.Text = "Loading your garage…"
		elseif has and car.power then
			local use = Config.Powers[car.power]
			local button = ({ Bomb = "💣 BOMB", Oil = "🛢️ OIL", OilCannon = "🛢️ CANNON", Shield = "🛡️ FIELD" })[car.power] or "🔫 LASER"
			-- One power on the HUD at a time, chosen in the ⚡ POWERS shop (PowerLoadout).
			if game:GetService("Players").LocalPlayer:GetAttribute("RoadRagePower") == car.power then
				how.Text = "Equipped! Use it on the road with the " .. button .. " button" .. (if UI.isTouch or not (use and use.Key) then "" else " (" .. use.Key.Name .. ")")
			else
				how.Text = "Yours! EQUIP it in the 🎒 ITEMS menu to put it on your HUD"
			end
		elseif has then
			how.Text = if active then "Your current ride" else "In your collection"
			-- The copy you drive is your best one: say what it is.
			local best = copiesOf(e)[1]
			if best then
				how.Text ..= "\n" .. (if best.signature then CP.SignatureMark .. " " .. CP.SignatureLabel .. "  ·  " else "")
					.. Copies.condition(best.wear).label
			end
		else
			how.Text = long
		end
		crateText.Text = crateLineFor(e)
		note.Text = if state and state.temporary then "Garage progress is session-only right now" else ""
		local price = if state and not has then priceNow(e) else nil
		primary.Visible = (has and not car.power) or price ~= nil
		if has then
			primary.Text = if active then "EQUIPPED" else "DRIVE"
			primary.BackgroundColor3 = if active then C.PanelLight else C.Blue
		elseif price then
			local short = cash < price
			local asking = not short and confirming == e.id and os.clock() < confirmAt
			-- The host's "Not enough cash" toast is drawn under this book on small screens, so say it here.
			primary.Text = if short then "NEED " .. money(math.ceil(price - cash)) .. " MORE"
				elseif asking then "TAP AGAIN: " .. money(price) else "BUY  " .. money(price)
			primary.BackgroundColor3 = if short then C.PanelLight elseif asking then C.Rage else C.Robux
		end
		pass.Visible = state ~= nil and not kept(e) and e.collection and car.passId ~= nil and car.passId > 0
		if customize then
			customize.Visible = state ~= nil and e.collection and has and not car.power and Customize.available(e.id) and not pass.Visible
		end
		-- COPIES shares the row with CUSTOMIZE (or takes all of it).
		if copiesButton then
			local count = #copiesOf(e)
			copiesButton.Visible = state ~= nil and count > 0 and not pass.Visible
			copiesButton.Text = string.format("COPIES (%d)", count)
			local both = copiesButton.Visible and customize ~= nil and customize.Visible
			if customize then customize.Size = UDim2.fromOffset(if both then 140 else RIGHT_W, Y.passH) end
			copiesButton.Position = UDim2.fromOffset(if both then RIGHT_X + 146 else RIGHT_X, Y.pass)
			copiesButton.Size = UDim2.fromOffset(if both then RIGHT_W - 146 else RIGHT_W, Y.passH)
		end
	end

	local function display()
		if model then model:Destroy() end
		model = buildModel(entries[index], viewport)
		if entries[index].collection and owned(entries[index]) and not entries[index].spec.power then Customize.dress(model, entries[index].id) end
		angle = 0.65
		confirming = nil
		update()
	end
	local function choose(position)
		local previous = entries[index]
		index = position
		refreshCard(previous)
		refreshCard(entries[index])
		if panel.Visible then display() end
	end

	primary = button(carsPage, "Drive", "DRIVE", RIGHT_X, Y.primary, RIGHT_W, Y.primaryH, C.Blue, function()
		local e = entries[index]
		if not state then return end
		if owned(e) then
			if selected ~= e.id and not e.spec.power then request("buyCar", e.id) end
			return
		end
		local price = priceNow(e)
		if not price then return end
		if cash < price then -- the button already says how much is missing
			confirming = nil
			update()
			return
		end
		-- Spending cash takes two taps, so a slip of the thumb can't buy a $20,000 car.
		if confirming == e.id and os.clock() < confirmAt then
			confirming = nil
			request("buyCar", e.id)
		else
			confirming, confirmAt = e.id, os.clock() + 4
		end
		update()
	end)
	fit(primary, 15) -- "NEED $100,000 MORE" is the longest it says
	pass = button(carsPage, "Pass", "VIEW ROBUX PASS", RIGHT_X, Y.pass, RIGHT_W, Y.passH, C.Purple, function()
		local e = entries[index]
		if state and not kept(e) then request("carPass", e.id) end
	end)
	-- An owned collection car can be customized (paint, rims, underglow, tuning): same spot as the
	-- pass button, which only shows for cars you don't own.
	customize = button(carsPage, "Customize", "🎨 CUSTOMIZE", RIGHT_X, Y.pass, RIGHT_W, Y.passH, C.Accent, function()
		local e = entries[index]
		if state and e.collection and owned(e) then
			Customize.open(e.id, function()
				if panel.Visible then display() end -- show the car as it was just built
			end)
		end
	end)
	customize.TextColor3 = C.Ink
	customize.Visible = false
	fit(customize, 15)
	if COPIES then
		copiesButton = button(carsPage, "Copies", "COPIES", RIGHT_X, Y.pass, RIGHT_W, Y.passH, C.PanelLight, function()
			local e = entries[index]
			if state and copiesSheet and #copiesOf(e) > 0 then
				copiesSheet.show(e, copiesByCar, selected, copiesTotal)
			end
		end)
		copiesButton.Visible = false
		fit(copiesButton, 13)
	end

	-- Cards, grouped by set. Thumbnails are built a few per frame the first time the book opens.
	local sections = {}
	local function section(title, order)
		local frame = UI.new("Frame", { Size = UDim2.new(1, -8, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1, LayoutOrder = order, Parent = scroll })
		local header = label(frame, 2, 0, LEFT_W - 12, 20, 12, C.Text)
		header.Text = title
		local bonus = label(frame, 2, 0, LEFT_W - 12, 20, 10, C.Muted, UI.BodyFont)
		bonus.TextXAlignment = Enum.TextXAlignment.Right
		-- Inset by the widest card outline (3 px when selected): the ScrollingFrame clips at its left edge.
		local grid = UI.new("Frame", { Position = UDim2.fromOffset(3, 22), Size = UDim2.new(1, -3, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = frame })
		UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(122, 96), CellPadding = UDim2.fromOffset(6, 6),
			SortOrder = Enum.SortOrder.LayoutOrder, Parent = grid })
		local s = { frame = frame, header = header, bonus = bonus, grid = grid, title = title, entries = {} }
		table.insert(sections, s)
		return s
	end
	local function card(s, entry, position)
		local b = UI.new("TextButton", { Name = entry.id, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, LayoutOrder = position, Parent = s.grid }, { UI.corner(8) })
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = b
		-- A glow of the car's rarity rising behind it (strong once it's yours, faint before).
		local glow = UI.new("Frame", { Name = "Glow", Size = UDim2.fromOffset(122, 62), BackgroundColor3 = C.Panel,
			BackgroundTransparency = 1, BorderSizePixel = 0, Parent = b }, { UI.corner(8), UI.new("UIGradient", {
				Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }) }) })
		local thumb, thumbCamera = viewportIn(b, 0, 0, 122, 60)
		thumb.BackgroundTransparency = 1
		thumb.BackgroundColor3 = MYSTERY_BACK
		local nameLabel = label(b, 6, 60, 110, 18, 11, C.Text)
		nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
		local status = label(b, 6, 76, 110, 15, 10, C.Muted, UI.BodyFont)
		status.TextTruncate = Enum.TextTruncate.AtEnd
		-- The rarity, as a strip of its colour along the bottom edge (dim until the car is yours).
		local strip = UI.new("Frame", { Name = "Rarity", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -3),
			Size = UDim2.new(1, -16, 0, 3), BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = b }, { UI.corner(2) })
		-- "x3" in the corner when there are several copies of it.
		local count = label(b, 122 - 34, 4, 30, 14, 10, C.Ink)
		count.TextXAlignment = Enum.TextXAlignment.Center
		count.BackgroundTransparency = 0
		count.BackgroundColor3 = C.Accent
		count.Visible = false
		UI.round().Parent = count
		entry.card = { button = b, stroke = stroke, thumb = thumb, camera = thumbCamera, name = nameLabel, status = status,
			strip = strip, count = count, glow = glow, home = s.grid }
		table.insert(s.entries, entry)
		b.Activated:Connect(function() choose(position) end)
	end
	local sectionBySet = {}
	for order, set in Catalog.sets do
		sectionBySet[set.id] = section(string.upper(set.label), order)
	end
	local loose = if #Catalog.sets == 0 then section("COLLECTION", 1) else nil
	local originals = section("ORIGINALS", 100)
	-- Without this the canvas ends exactly at the last card's edge and clips its bottom outline.
	UI.new("Frame", { Name = "End", Size = UDim2.new(1, 0, 0, 4), BackgroundTransparency = 1, LayoutOrder = 101, Parent = scroll })
	for position, entry in entries do
		local s = if not entry.collection then originals else sectionBySet[entry.spec.set] or loose
		if s then card(s, entry, position) end
	end

	-- Search, sort and filters (GarageCarFilter, collection only). Any sort but SET shows one flat
	-- grid instead of the set sections, and filters hide cards in either. Cards only move between
	-- grids, so no thumbnail is ever rebuilt. Kept in one table: this function is near Luau's limit
	-- of 200 locals.
	local browse = {}
	if enabled then
		browse.flat = UI.new("Frame", { Name = "Sorted", Size = UDim2.new(1, -8, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1, LayoutOrder = 0, Visible = false, Parent = scroll })
		browse.header = label(browse.flat, 2, 0, LEFT_W - 12, 20, 12, C.Text)
		browse.grid = UI.new("Frame", { Position = UDim2.fromOffset(3, 22), Size = UDim2.new(1, -3, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Parent = browse.flat })
		UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(122, 96), CellPadding = UDim2.fromOffset(6, 6),
			SortOrder = Enum.SortOrder.LayoutOrder, Parent = browse.grid })
		browse.empty = UI.new("Frame", { Name = "NoMatch", Size = UDim2.new(1, -8, 0, 96), BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, LayoutOrder = -1, Visible = false, Parent = scroll }, { UI.corner(10) })
		centered(label(browse.empty, 0, 14, LEFT_W - 8, 22, 15, C.Text)).Text = "No cars match"
		centered(label(browse.empty, 0, 36, LEFT_W - 8, 16, 11, C.Muted, UI.BodyFont)).Text = "Try other words, or clear the filters."
		button(browse.empty, "ClearFilters", "CLEAR FILTERS", math.floor((LEFT_W - 8 - 150) / 2), 58, 150, 28, C.Blue, function()
			browse.filter.reset()
		end).TextSize = 12
		local setList, rarityList = {}, {}
		for _, set in Catalog.sets do
			if sectionBySet[set.id] and #sectionBySet[set.id].entries > 0 then table.insert(setList, set) end
		end
		if #originals.entries > 0 then table.insert(setList, { id = "Originals", label = "Originals" }) end
		for _, rarity in RARITY_ORDER do
			table.insert(rarityList, { id = rarity, color = rarityColorOf(rarity) })
		end
		browse.sets, browse.rarities = setList, rarityList
		-- One car as the filter rules see it (GarageCarFilter's `info`).
		function browse.info(entry, position)
			local car = entry.spec
			local held = copiesOf(entry)
			local conditions, signature = {}, false
			for _, copy in held do
				conditions[Copies.condition(copy.wear).id] = true
				if copy.signature then signature = true end
			end
			local has = owned(entry)
			local price = if has or not state then nil else priceNow(entry)
			local set = entry.collection and Catalog.setById[car.set]
			local rarity = if entry.collection then car.rarity else nil
			return { position = position, shown = revealed(entry), name = car.label,
				setId = if entry.collection then car.set else "Originals", setLabel = if set then set.label else "Originals",
				rarity = rarity, rank = if rarity and Catalog.rarities[rarity] then Catalog.rarities[rarity].rank else 0,
				owned = has, price = price,
				tags = { owned = has, missing = not has, buy = price ~= nil and cash >= price,
					deal = not has and entry.collection and state ~= nil and type(state.deals) == "table" and type(state.deals[entry.id]) == "number",
					limited = car.crate ~= nil, pass = car.passOnly == true or (type(car.passId) == "number" and car.passId > 0),
					dupes = #held > 1 },
				-- CarCatalog lists sets in the order they came out, so later in the book is newer.
				newest = if entry.collection then position else -1,
				speed = num(car.speed, 0), hp = num(car.hp, 0), copies = #held,
				bestWear = if held[1] then num(held[1].wear, nil) else nil,
				conditions = conditions, signature = signature }
		end
		-- Shows, hides and orders the cards for the current search, sort and filters.
		function browse.apply()
			local f = browse.filter
			if not f then return end
			local rules = f.state
			local flatMode = rules.sort ~= "set"
			local matched = {}
			for position, entry in entries do
				local c = entry.card
				if c then
					local info = browse.info(entry, position)
					local ok = CarFilter.matches(rules, info)
					c.button.Visible = ok
					if ok then table.insert(matched, info) end
					local home = if flatMode then browse.grid else c.home
					if c.button.Parent ~= home then c.button.Parent = home end
					if not flatMode then c.button.LayoutOrder = position end
				end
			end
			if flatMode then
				table.sort(matched, function(a, b) return CarFilter.less(rules.sort, a, b) end)
				for rank, info in matched do
					entries[info.position].card.button.LayoutOrder = rank
				end
			end
			for _, s in sections do
				local any = false
				for _, e in s.entries do
					if e.card.button.Visible then any = true; break end
				end
				s.frame.Visible = not flatMode and any
			end
			browse.flat.Visible = flatMode and #matched > 0
			browse.header.Text = string.format("SORTED BY %s   ·   %d %s", f.sortLabel(), #matched, if #matched == 1 then "CAR" else "CARS")
			browse.empty.Visible = #matched == 0
			f.setCount(#matched)
		end
		browse.filter = CarFilter.new(carsPage, { x = 14, y = TOP, w = LEFT_W,
			panel = { x = 14, y = TOP, w = PAGE_W, h = H - TOP - 14 },
			sets = setList, rarities = rarityList, conditions = if COPIES then Copies.conditions else nil,
			signatureLabel = CP.SignatureLabel, kit = { UI = UI, label = label, button = button, fit = fit },
			onChange = function()
				browse.apply()
				scroll.CanvasPosition = Vector2.zero
			end })
		browse.apply()
	end

	local thumbsBuilt = false
	local function buildThumbs()
		if thumbsBuilt then return end
		thumbsBuilt = true
		task.spawn(function()
			for position, entry in entries do
				if entry.card then
					buildModel(entry, entry.card.thumb)
					aim(entry.card.camera, entry, -0.62)
				end
				if position % 3 == 0 then task.wait() end
			end
		end)
	end

	-- Tabs: y 44..72, three to five across the book. Only the active tab's page is visible; switching only
	-- flips Visible, so no thumbnail is ever rebuilt.
	local function paintTabs()
		for id, b in tabs do
			b.BackgroundColor3 = if id == tab then C.Blue else C.Panel
			b.TextColor3 = if id == tab then C.Text else C.Muted
			local under = b:FindFirstChild("Under")
			if under then under.Visible = id == tab end
		end
		-- Counts ride on the tab's corner as a badge, so the name keeps its size. Unopened crates are
		-- the one thing worth pulling the eye to another tab for: theirs is amber.
		for id, badge in tabCounts do
			local count = if id == "crates" then crateTotal else challengesOpen
			badge.Visible = count > 0
			badge.Text = tostring(count)
		end
		if crateTotal > 0 and tab ~= "crates" then tabs.crates.TextColor3 = C.Warning end
		-- So is an invite that is waiting, or a trade that is open.
		if swapPage and tab ~= "trade" and swapPage.calling() then tabs.trade.TextColor3 = C.Warning end
	end
	local function showTab(id)
		tab = id
		carsPage.Visible = id == "cars"
		cratesPage.frame.Visible = id == "crates"
		challengesPage.frame.Visible = id == "challenges"
		if tradePage then
			tradePage.frame.Visible = id == "tradeup"
			if id == "tradeup" then tradePage.refresh(copiesByCar, selected, state) end
		end
		if swapPage then
			swapPage.frame.Visible = id == "trade"
			if id == "trade" then
				swapPage.refresh(copiesByCar, selected)
				swapPage.opened()
			end
		end
		if marketPage then
			marketPage.frame.Visible = id == "market"
			if id == "market" then
				marketPage.refresh(copiesByCar, selected)
				marketPage.opened()
			end
		end
		if inventoryPage then
			inventoryPage.frame.Visible = id == "inventory"
			if id == "inventory" then inventoryPage.refresh(copiesByCar, selected) end
		end
		paintTabs()
	end
	if enabled then
		cratesPage = newCratesPage(panel, TOP, request, function(tierId) sheet.show(tierId, state) end)
		challengesPage = newChallengesPage(panel, TOP)
		local tabIds = { "cars", "crates", "challenges" }
		if COPIES then
			inventoryPage = InventoryView.new(panel, TOP, { UI = UI, label = label, button = button, fit = fit, centered = centered,
				money = money, rarityColorOf = rarityColorOf, viewportIn = viewportIn, buildModel = buildModel, aim = aim,
				Filter = CarFilter, entries = entries, sets = browse.sets or {}, rarities = browse.rarities or {},
				H = H, PAGE_W = PAGE_W,
				drive = function(carId) request("buyCar", carId) end,
				scrap = function(uid) request("garage", "scrap", uid) end,
				offered = function(uid) return swapPage ~= nil and swapPage.offered(uid) end,
				hasTab = function(id) return tabs[id] ~= nil end,
				goTab = function(id) if tabs[id] then showTab(id) end end,
				notify = function(text) noticeNow(text) end })
			table.insert(tabIds, 2, "inventory")
		end
		if TradeUp.enabled then
			tradePage = newTradeUpPage(panel, TOP, request, function(text) noticeNow(text) end)
			table.insert(tabIds, "tradeup")
		end
		if Trading.enabled then
			-- What the TRADE and MARKET pages borrow from the book, so all three look the same.
			local pageKit = { label = label, button = button, fit = fit, rarityColorOf = rarityColorOf,
				H = H, PAGE_W = PAGE_W, LEFT_W = LEFT_W, RIGHT_X = RIGHT_X, RIGHT_W = RIGHT_W,
				-- A small picture of a car, for the cards on the trade table. The cars are built a few
				-- per frame, like the CARS tab's thumbnails: a full table is twelve of them at once.
				thumb = function(parent, x, y, w, h, carId)
					local viewport, camera = viewportIn(parent, x, y, w, h)
					viewport.BackgroundTransparency = 1
					local entry = byId[carId]
					if entry then
						table.insert(thumbQueue, { viewport = viewport, camera = camera, entry = entry })
						if not thumbsRunning then
							thumbsRunning = true
							task.defer(function()
								local built = 0
								while #thumbQueue > 0 do
									local job = table.remove(thumbQueue, 1)
									-- A card that was cleared again before its turn has no parent any more.
									if job.viewport.Parent then
										buildModel(job.entry, job.viewport)
										aim(job.camera, job.entry, -0.62)
										built += 1
										if built % 3 == 0 then task.wait() end
									end
								end
								thumbsRunning = false
							end)
						end
					end
					return viewport
				end }
			swapPage = TradeView.new(panel, TOP, request, pageKit)
			table.insert(tabIds, "trade")
			if Market.enabled then
				marketPage = MarketView.new(panel, TOP, request, pageKit)
				table.insert(tabIds, "market")
			end
		end
		-- Three tabs are 212 px with 8 between; four are 158 with 6 (4 x 158 + 3 x 6 = 650 of 652);
		-- five are 126 with 5 (5 x 126 + 4 x 5 = 650); six are 105 with 4 (6 x 105 + 5 x 4 = 650).
		local tabW, tabStep = 212, 220
		if #tabIds == 4 then
			tabW, tabStep = 158, 164
		elseif #tabIds == 5 then
			tabW, tabStep = 126, 131
		elseif #tabIds == 6 then
			tabW, tabStep = 105, 109
		elseif #tabIds > 6 then
			-- Seven (with INVENTORY): 89 with 4 between (7 x 89 + 6 x 4 = 647).
			tabW = math.floor((650 - 4 * (#tabIds - 1)) / #tabIds)
			tabStep = tabW + 4
		end
		for position, id in tabIds do
			local b = button(panel, "Tab" .. id, TAB_LABELS[id] or string.upper(id),
				14 + (position - 1) * tabStep, 44, tabW, 28, C.Panel, function()
					showTab(id)
				end)
			b.TextSize = 13
			fit(b, 13) -- "CHALLENGES" with its icon in the narrower tab
			tabs[id] = b
			-- The open tab has an amber bar under it.
			UI.new("Frame", { Name = "Under", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 3),
				Size = UDim2.new(0.62, 0, 0, 3), BackgroundColor3 = C.Accent, BorderSizePixel = 0, Visible = false, Parent = b }, { UI.round() })
			if id == "crates" or id == "challenges" then
				local badge = centered(label(b, tabW - 20, -6, 24, 15, 10, if id == "crates" then C.Ink else C.Text))
				badge.Name = "Count"
				badge.BackgroundTransparency = 0
				badge.BackgroundColor3 = if id == "crates" then C.Accent else C.PanelLight
				badge.Visible = false
				badge.ZIndex = b.ZIndex + 1
				UI.round().Parent = badge
				tabCounts[id] = badge
			end
		end
		-- Made last so they are also later siblings of everything they cover.
		sheet = newOddsSheet(panel, request)
		if COPIES then copiesSheet = newCopiesSheet(panel, request) end
		reveal = newReveal(panel, byId, request, deliver)
		paintTabs()
	end

	-- The deals bar is rebuilt only when the deals themselves change, not on every state message.
	local function refreshDeals()
		local shown, key = {}, ""
		if state and type(state.deals) == "table" then
			for position, entry in entries do
				local price = entry.collection and state.deals[entry.id]
				if type(price) == "number" and not owned(entry) and #shown < MAX_DEAL_BUTTONS then
					table.insert(shown, { position = position, entry = entry, price = price })
					key ..= entry.id .. ":" .. price .. ";"
				end
			end
		end
		if key ~= dealsKey then
			dealsKey = key
			for _, b in dealButtons do b:Destroy() end
			table.clear(dealButtons)
			-- Buttons share x 120..392 of the 396 px bar.
			local width = math.floor((272 - 6 * math.max(0, #shown - 1)) / math.max(1, #shown))
			for slot, deal in shown do
				local b = button(dealsBar, deal.entry.id, string.format("%s  %s", deal.entry.spec.label, money(deal.price)),
					120 + (slot - 1) * (width + 6), 3, width, 24, C.PanelLight, function()
						choose(deal.position)
					end)
				fit(b, 11)
				b.TextColor3 = rarityColor(deal.entry)
				table.insert(dealButtons, b)
			end
		end
		dealsBar.Visible = #shown > 0
		-- Under the search / sort / filter toolbar when there is one.
		local base = TOP + (if browse.filter then 34 else 0)
		dealsBar.Position = UDim2.fromOffset(14, base)
		local y = base + (if dealsBar.Visible then 36 else 0)
		scroll.Position = UDim2.fromOffset(14, y)
		scroll.Size = UDim2.fromOffset(LEFT_W, H - 14 - y)
	end

	-- Everything that counts down. Called once a second by the render loop while the book is open,
	-- and after each state message, so no timer needs a connection of its own.
	local function tickTimers()
		if not enabled then return end
		local dayEnds = state and num(state.dayEnds, nil)
		dealsText.Text = if dayEnds then "TODAY'S DEALS\n" .. spanLabel(dayEnds - (os.clock() - received)) .. " left" else "TODAY'S DEALS"
		cratesPage.tick(state, received)
		challengesPage.tick(state, received)
		if copiesSheet then copiesSheet.tick() end
		if tradePage then tradePage.tick() end
		if swapPage then swapPage.tick() end
		if marketPage then marketPage.tick() end
		if inventoryPage then inventoryPage.tick() end
	end

	local function refreshAll()
		for _, entry in entries do refreshCard(entry) end
		for _, s in sections do
			local have, crateCars, crateHave = 0, 0, 0
			local limitedTier = nil
			for _, entry in s.entries do
				local held = kept(entry)
				if held then have += 1 end
				-- Game-pass cars and limited cars don't count toward set rewards (GarageLedger.completedSets).
				if entry.spec and entry.spec.crate then
					limitedTier = entry.spec.crate
				elseif not (entry.spec and entry.spec.passOnly) then
					crateCars += 1
					if held then crateHave += 1 end
				end
			end
			s.header.Text = string.format("%s   %d/%d", s.title, have, #s.entries)
			if s == originals or s == loose or not enabled then
				s.bonus.Text = ""
			elseif crateCars == 0 and limitedTier and TIERS[limitedTier] then
				-- A limited set: no reward to miss out on, only the cars themselves.
				local now = serverNow()
				local left = Seasons.left(limitedTier, now)
				s.bonus.Text = if Seasons.paused(limitedTier) then "LIMITED  ·  not available right now"
					elseif Seasons.retired(limitedTier, now) then "RETIRED  ·  trade or trade up to get them"
					elseif left then string.format("LIMITED  ·  %s  ·  %s left", TIERS[limitedTier].label, Seasons.leftText(left))
					else "LIMITED  ·  only from the " .. TIERS[limitedTier].label
				s.bonus.TextColor3 = TIERS[limitedTier].color
			elseif crateCars == 0 then
				s.bonus.Text = "Game-pass cars: no set reward"
				s.bonus.TextColor3 = C.Muted
			elseif crateHave == crateCars then
				s.bonus.Text = string.format("COMPLETE  +%d%% driving cash", math.floor(CC.SetDriveBonus * 100 + 0.5))
				s.bonus.TextColor3 = C.Cash
			else
				s.bonus.Text = string.format("Complete it: %s and +%d%% driving cash", money(CC.SetCashReward), math.floor(CC.SetDriveBonus * 100 + 0.5))
				s.bonus.TextColor3 = C.Muted
			end
		end
		local total = 0
		for _, entry in entries do
			if entry.collection then total += 1 end
		end
		local text = string.format("%d / %d cars", ownedCount(), total)
		if enabled and state then
			local streak, bonus = num(state.streak, 0), num(state.bonus, 0)
			text ..= string.format("   ·   ★ %d", Catalog.score(state.owned or {}))
			if streak > 0 then text ..= string.format("   ·   🔥 %d-day streak", streak) end
			if bonus > 0 then text ..= string.format("   ·   +%d%% cash", math.floor(bonus * 100 + 0.5)) end
		end
		summary.Text = text
		collectedFill.Size = UDim2.fromScale(if total > 0 then math.clamp(ownedCount() / total, 0, 1) else 0, 1)
		if enabled then
			refreshDeals()
			crateTotal = cratesPage.refresh(state)
			challengesOpen = challengesPage.refresh(state)
			sheet.refresh(state)
			if copiesSheet then copiesSheet.refresh(copiesByCar, selected, copiesTotal) end
			if tradePage and tab == "tradeup" then tradePage.refresh(copiesByCar, selected, state) end
			if swapPage then swapPage.refresh(copiesByCar, selected) end
			if marketPage and tab == "market" then marketPage.refresh(copiesByCar, selected) end
			if browse.apply then browse.apply() end
			if inventoryPage and tab == "inventory" then inventoryPage.refresh(copiesByCar, selected) end
			paintTabs()
			tickTimers()
		end
	end

	-- "NEW CAR" reveal: shown over the game, one fresh unlock at a time.
	local popup = UI.new("Frame", { Name = "NewCar", Size = UDim2.fromOffset(360, 300), AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.45), BackgroundColor3 = C.Ink, Visible = false, Active = true, ZIndex = 5, Parent = layer },
		{ UI.corner(16) })
	-- A plain stroke, not UI.panel's edge: that one carries a gradient, and this outline is recoloured
	-- to the car's rarity for every reveal.
	local popupStroke = UI.stroke(C.Warning, 3)
	popupStroke.Parent = popup
	local popupScale = UI.new("UIScale", { Parent = popup })
	local popupTitle = label(popup, 0, 10, 360, 28, 22, C.Warning)
	popupTitle.TextXAlignment = Enum.TextXAlignment.Center
	popupTitle.Text = "NEW CAR!"
	local popupView, popupCamera = viewportIn(popup, 14, 44, 332, 150)
	local popupName = label(popup, 0, 198, 360, 28, 22, C.Text)
	popupName.TextXAlignment = Enum.TextXAlignment.Center
	local popupRarity = label(popup, 0, 226, 360, 18, 12, C.Muted)
	popupRarity.TextXAlignment = Enum.TextXAlignment.Center
	local popupEntry, popupModel, popupAngle = nil, nil, 0
	local queue, freshSeen = {}, 0
	local showNext
	button(popup, "Drive", "DRIVE IT", 14, 252, 162, 36, C.Blue, function()
		if popupEntry then request("buyCar", popupEntry.id) end
		showNext()
	end)
	button(popup, "Close", "NICE", 184, 252, 162, 36, C.PanelLight, function() showNext() end)

	-- The one loop of this view: it turns the cars, steps the crate reveal and ticks the timers. It
	-- only runs while the book or the popup is on screen.
	local render
	local function stopRender()
		if render and not panel.Visible and not popup.Visible then
			render:Disconnect()
			render = nil
		end
	end
	local function startRender()
		if render then return end
		local lastTick = -1
		render = RunService.RenderStepped:Connect(function(dt)
			local cam = workspace.CurrentCamera
			if cam then
				local size = cam.ViewportSize
				scale.Scale = math.clamp(math.min((size.X - 24) / W, (size.Y - 74) / H), 0.35, MAX_SCALE)
				setTextScale(scale.Scale)
				-- The popup sits a little above centre, so it may only take nine tenths of the height.
				popupScale.Scale = math.clamp(math.min((size.X - 24) / 360, (size.Y - 58) * 0.9 / 300), 0.4, MAX_SCALE)
			end
			if panel.Visible then
				if tab == "cars" then
					angle += dt * 0.35
					aim(camera, entries[index], angle, 0.34)
				elseif tab == "crates" and cratesPage then
					cratesPage.step(dt)
				elseif tab == "inventory" and inventoryPage then
					inventoryPage.step(dt)
				end
				if reveal then reveal.step(dt) end
				local tick = math.floor(os.clock())
				if tick ~= lastTick then
					lastTick = tick
					update()
					refreshCard(entries[index])
					tickTimers()
				end
			end
			if popup.Visible and popupEntry then
				popupAngle += dt * 0.9
				aim(popupCamera, popupEntry, popupAngle, 0.3)
			end
		end)
	end
	showNext = function()
		if popupModel then popupModel:Destroy(); popupModel = nil end
		popupEntry = table.remove(queue, 1)
		popup.Visible = popupEntry ~= nil
		if not popupEntry then stopRender(); return end
		popupModel = buildModel(popupEntry, popupView)
		popupAngle = 0.4
		popupName.Text = popupEntry.spec.label
		popupName.TextColor3 = rarityColor(popupEntry)
		local set = Catalog.setById[popupEntry.spec.set]
		popupRarity.Text = string.upper(popupEntry.spec.rarity) .. (if set then "   ·   " .. set.label else "")
		popupRarity.TextColor3 = rarityColor(popupEntry)
		popupStroke.Color = rarityColor(popupEntry)
		startRender()
	end

	-- The server's answers to the book's own requests ("Not enough cash", "That crate isn't on sale
	-- yet") arrive as host notices, and the host's toast is drawn under the book. So the book repeats
	-- them here, over everything it shows, for as long as the host's toast stays up.
	local noticeBar = UI.new("TextLabel", { Name = "Notice", AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -10), Size = UDim2.fromOffset(440, 30), BackgroundColor3 = C.Ink,
		BorderSizePixel = 0, Font = UI.BodyFont, TextSize = 13, TextColor3 = C.Text, Text = "",
		Visible = false, ZIndex = 30, Parent = panel }, { UI.corner(8), UI.stroke(C.Warning, 2) })
	fit(noticeBar, 13)
	local noticeId = 0

	local view = {}
	-- A trade-up contract's result: the delivery when it can play, a line on the notice bar if not.
	local function showTrade(traded)
		local entry = byId[traded.id]
		if not entry then return end
		local condition = if type(traded.w) == "number" then Copies.label(traded.w, traded.s == true) else nil
		local function plain()
			noticeNow(string.format("🔁 Trade-up: %s%s", entry.spec.label, if condition then " (" .. condition .. ")" else ""))
		end
		-- known: the contract named the rarity before it was signed, so the delivery doesn't tease it.
		if not deliver(entry, { rarity = entry.spec.rarity, condition = condition, known = true, source = "TRADE-UP CONTRACT", onFail = plain }) then
			plain()
		end
	end
	function view.notice(text)
		if type(text) ~= "string" or text == "" or not panel.Visible then return end
		noticeId += 1
		local id = noticeId
		noticeBar.Text = text
		noticeBar.Visible = true
		task.delay(3, function()
			if id == noticeId then noticeBar.Visible = false end
		end)
	end
	noticeNow = view.notice
	function view.state(legacyCash, legacyOwned, equipped, progress)
		cash, oldOwned, selected, state, received = legacyCash or 0, legacyOwned or {}, equipped, progress, os.clock()
		lastCash = cash
		-- Copies: the list rides along only when it changed. A revision without its list means this
		-- view missed one (it was built after the message went out): ask for it, not too often.
		if COPIES and state then
			local rev = num(state.copiesRev, nil)
			if type(state.copies) == "table" then
				copiesByCar, copiesRev, copiesTotal = Copies.group(state.copies), rev, #state.copies
			elseif rev and rev ~= copiesRev and os.clock() >= copiesAskedAt then
				copiesAskedAt = os.clock() + 3
				request("garage", "copies")
			end
		end
		-- Trading: the trade's state rides along the same way (the page asks when it missed one).
		if swapPage then swapPage.take(state) end
		if marketPage then marketPage.take(state) end
		-- The host resends state often (every bump and cash tick): only redraw the book while it's open.
		if panel.Visible then
			refreshAll()
			update()
		end
		-- Queue a reveal for every car unlocked since the last message.
		local fresh = state and state.fresh
		if fresh then
			for i = freshSeen + 1, #fresh do
				local entry = byId[fresh[i]]
				if entry then
					local source = if not entry.collection then "UNLOCKED"
						elseif entry.spec.passOnly then "GAME PASS CAR" else "DEALERSHIP DELIVERY"
					-- The small popup is the fallback, and what a pass car on a free trial gets: the
					-- delivery says "registered to you" and counts the car, and a trial is neither.
					local function plain()
						table.insert(queue, entry)
						if not popup.Visible then showNext() end
					end
					if (onTrial(entry) and not kept(entry)) or not deliver(entry, { source = source, onFail = plain }) then
						table.insert(queue, entry)
					end
				end
			end
			freshSeen = math.max(freshSeen, #fresh)
			if not popup.Visible and #queue > 0 then showNext() end
		end
		-- A signed trade-up contract, the same way as a crate open below.
		if enabled and state and tradePage then
			local traded = state.traded
			local seq = if type(traded) == "table" then num(traded.seq, 0) else 0
			if tradeSeen == nil then
				tradeSeen = seq
			elseif seq > tradeSeen and type(traded.id) == "string" then
				tradeSeen = seq
				if panel.Visible then showTrade(traded) else pendingTrade = traded end
			end
		end
		-- Play a crate open the server reports. The first snapshot only sets the mark: an open from
		-- before this view existed must not play again.
		if enabled and state then
			local opened = state.opened
			local seq = if type(opened) == "table" then num(opened.seq, 0) else 0
			if openSeen == nil then
				openSeen = seq
			elseif seq > openSeen then
				openSeen = seq
				cratesPage.opened()
				if panel.Visible then
					reveal.play(opened)
				else
					pendingOpen = opened -- the book was closed before the answer came: show it when it reopens
				end
			end
		end
	end
	function view.visible(visible)
		if panel.Visible == visible then return end
		panel.Visible = visible
		if not visible then
			noticeId += 1
			noticeBar.Visible = false
			if browse.filter then browse.filter.close() end
			if inventoryPage then inventoryPage.close() end
			if model then model:Destroy(); model = nil end
			if enabled then
				sheet.hide()
				if copiesSheet then copiesSheet.hide() end
				reveal.close()
			end
			stopRender()
			return
		end
		-- Open on the car you're driving.
		for position, entry in entries do
			if entry.id == selected then index = position end
		end
		buildThumbs()
		refreshAll()
		display()
		startRender()
		if pendingTrade then
			local traded = pendingTrade
			pendingTrade = nil
			showTrade(traded)
		end
		if pendingOpen then
			local opened = pendingOpen
			pendingOpen = nil
			reveal.play(opened)
		end
	end
	return view
end

return GarageView
