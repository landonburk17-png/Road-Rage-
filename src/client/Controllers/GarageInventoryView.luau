--[[ The INVENTORY tab of the collection book (GarageView): every copy you own as its own item, the
	way a trading game shows an inventory, instead of one card per car model.

	Left: a page of item cards, four across and three down, each one copy with its picture, name,
	condition, a wear bar across all the condition bands with a marker where this copy sits, a ⭐ for
	a Signature, and a chip when it is DRIVING, ON HOLD (it arrived in a trade) or IN A TRADE (on the
	table right now). The same search box, SORT list and FILTER panel as the CARS tab
	(GarageCarFilter), with item sorts (rarity, best or worst condition, name, set, tradable first,
	speed, toughness) and item filters (tradable, on hold, driving, duplicates, limited, in a trade,
	plus rarity, set and condition). ◀ ▶ turn the pages: only twelve cars are ever built at once,
	however many copies a garage holds (up to Config.Collection.Copies.MaxCopies).

	Right: the picked copy turning on a stand, its condition and exact wear, whether it can be traded,
	and what you can do with it: DRIVE the car, TRADE UP, TRADE or SELL (those open their tabs, which
	only exist when Config switches them on), and SCRAP (two taps, the same request as the COPIES
	list; the server refuses the last copy of the car you drive and a copy in a live offer).

	Nothing new goes to the server: DRIVE is the book's "buyCar" intent for an owned car and SCRAP is
	"garage" "scrap" uid. Everything shown comes from the copies list the book already receives. ]]
local RS = game:GetService("ReplicatedStorage")
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies)
local Trading = require(RS.RoadRage.CarTrading)

local CP = Config.Collection.Copies
local InventoryView = {}

local COLS, ROWS = 4, 3
local PER_PAGE = COLS * ROWS
local CARD_W, CARD_H, GAP_X, GAP_Y = 106, 84, 8, 6
local GRID_W = COLS * CARD_W + (COLS - 1) * GAP_X -- 448
local GRID_Y = 34 -- under the toolbar
local BUILDS_PER_FRAME = 3

-- A wear bar: every condition band in its colour, as wide as its share of 0..1 wear, and a white
-- marker where `wear` sits. Returns the marker so it can be moved.
local function wearBar(UI, parent, x, y, w, h)
	local track = UI.new("Frame", { Name = "Wear", Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
		BackgroundTransparency = 1, BorderSizePixel = 0, Parent = parent })
	local low = 0
	for _, band in Copies.conditions do
		UI.new("Frame", { Position = UDim2.fromScale(low, 0), Size = UDim2.fromScale(band.max - low, 1), BackgroundColor3 = band.color,
			BackgroundTransparency = 0.25, BorderSizePixel = 0, Parent = track })
		low = band.max
	end
	local marker = UI.new("Frame", { Name = "Marker", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5),
		Size = UDim2.new(0, math.max(2, math.floor(h / 2)), 1, 6), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0,
		ZIndex = 2, Parent = track }, { UI.stroke(Color3.new(0, 0, 0), 1, 0.3) })
	return marker
end

--[[ kit = {
	UI, label, button, fit, centered, money, rarityColorOf, viewportIn, buildModel, aim,
	Filter (GarageCarFilter), entries (the book's entries in book order), sets, rarities,
	H, PAGE_W,
	drive(carId)          equip that car (the book's own DRIVE)
	scrap(uid)            the scrap request
	offered(uid) -> bool  the copy is on the table in a live trade
	hasTab(id) -> bool, goTab(id)   open another tab of the book
	notify(text)          the book's notice bar
} ]]
function InventoryView.new(panel, top, kit)
	local UI, label, button, fit, centered = kit.UI, kit.label, kit.button, kit.fit, kit.centered
	local C = UI.Colors
	local PAGE_W, PAGE_H = kit.PAGE_W, kit.H - top - 14
	local SIDE_X = GRID_W + 8
	local SIDE_W = PAGE_W - SIDE_X
	local page = {}

	local byCar, equipped = {}, nil
	local items, pageIndex, pageCount = {}, 1, 1
	local pickedUid = nil
	local confirming, confirmAt = nil, 0
	local buildQueue = {}

	local frame = UI.new("Frame", { Name = "Inventory", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(PAGE_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame

	local arrange -- made below; the filter calls it on every change
	local filter = kit.Filter.new(frame, { x = 0, y = 0, w = GRID_W, panel = { x = 0, y = 0, w = PAGE_W, h = PAGE_H },
		sets = kit.sets, rarities = kit.rarities, conditions = Copies.conditions, signatureLabel = CP.SignatureLabel,
		kit = { UI = UI, label = label, button = button, fit = fit },
		sorts = kit.Filter.ITEM_SORTS, show = kit.Filter.ITEM_SHOW, more = kit.Filter.ITEM_MORE, sort = "rarity",
		placeholder = "Search your cars", noun = { "CAR", "CARS" },
		onChange = function()
			pageIndex = 1
			arrange()
		end })

	-- The item cards: twelve slots, reused for every page.
	local slots = {}
	local pick -- made below
	for i = 1, PER_PAGE do
		local col, row = (i - 1) % COLS, math.floor((i - 1) / COLS)
		local b = UI.new("TextButton", { Name = "Item" .. i, Text = "", AutoButtonColor = true, BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0, Position = UDim2.fromOffset(col * (CARD_W + GAP_X), GRID_Y + row * (CARD_H + GAP_Y)),
			Size = UDim2.fromOffset(CARD_W, CARD_H), Visible = false, Parent = frame }, { UI.corner(8) })
		local wash = UI.new("UIGradient", { Rotation = 90 })
		wash.Parent = b
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = b
		local glow = UI.new("Frame", { Name = "Glow", Size = UDim2.fromOffset(CARD_W, 52), BackgroundColor3 = C.Panel, BackgroundTransparency = 0.5,
			BorderSizePixel = 0, Parent = b }, { UI.corner(8), UI.new("UIGradient", { Rotation = 90,
				Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }) }) })
		local viewport, camera = kit.viewportIn(b, 0, 0, CARD_W, 50)
		viewport.BackgroundTransparency = 1
		local chip = label(b, 4, 4, 0, 14, 9, C.Text)
		chip.AutomaticSize = Enum.AutomaticSize.X
		chip.BackgroundTransparency = 0.15
		chip.BackgroundColor3 = C.Ink
		chip.ZIndex = 3
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 5), Parent = chip })
		UI.round().Parent = chip
		local star = centered(label(b, CARD_W - 22, 2, 20, 18, 13, C.Text))
		star.ZIndex = 3
		star.Text = CP.SignatureMark
		local name = label(b, 6, 50, CARD_W - 12, 15, 11, C.Text)
		name.TextTruncate = Enum.TextTruncate.AtEnd
		local cond = label(b, 6, 64, CARD_W - 12, 12, 9, C.Muted, UI.BodyFont)
		cond.TextTruncate = Enum.TextTruncate.AtEnd
		local marker = wearBar(UI, b, 6, 78, CARD_W - 12, 3)
		local slot = { button = b, wash = wash, stroke = stroke, glow = glow, viewport = viewport, camera = camera, chip = chip,
			star = star, name = name, cond = cond, marker = marker }
		b.Activated:Connect(function()
			if slot.item then pick(slot.item.copy.uid) end
		end)
		slots[i] = slot
	end

	-- Nothing to show: a short note over the empty grid.
	local empty = UI.new("Frame", { Name = "Empty", Position = UDim2.fromOffset(0, GRID_Y), Size = UDim2.fromOffset(GRID_W, 120),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Visible = false, Parent = frame }, { UI.corner(10) })
	local emptyTitle = centered(label(empty, 0, 26, GRID_W, 24, 16, C.Text))
	local emptyText = centered(label(empty, 20, 54, GRID_W - 40, 40, 11, C.Muted, UI.BodyFont))
	emptyText.TextWrapped = true
	local emptyClear = button(empty, "ClearFilters", "CLEAR FILTERS", math.floor((GRID_W - 150) / 2), 82, 150, 28, C.Blue, function()
		filter.reset()
	end)
	emptyClear.TextSize = 12

	-- The pager.
	local pagerY = GRID_Y + ROWS * (CARD_H + GAP_Y) + 4
	local prev = button(frame, "Prev", "◀", 0, pagerY, 44, 30, C.PanelLight, function()
		if pageIndex > 1 then
			pageIndex -= 1
			arrange()
		end
	end)
	local nextButton = button(frame, "Next", "▶", GRID_W - 44, pagerY, 44, 30, C.PanelLight, function()
		if pageIndex < pageCount then
			pageIndex += 1
			arrange()
		end
	end)
	local pagerText = centered(label(frame, 50, pagerY, GRID_W - 100, 30, 12, C.Muted))

	-- The detail side: the picked copy on a stand.
	local stage = UI.new("Frame", { Name = "Stage", Position = UDim2.fromOffset(SIDE_X, 0), Size = UDim2.fromOffset(SIDE_W, 104),
		BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ClipsDescendants = true, Parent = frame }, { UI.corner(10) })
	local stageGlow = UI.gradient(C.Panel, C.Ink)
	stageGlow.Parent = stage
	local stageEdge = UI.stroke(C.PanelLight, 2, 0.2)
	stageEdge.Parent = stage
	UI.new("Frame", { Name = "Floor", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.82), Size = UDim2.new(0.9, 0, 0, 16),
		BackgroundColor3 = C.Text, BackgroundTransparency = 0.55, BorderSizePixel = 0, Parent = stage }, { UI.round(),
		UI.new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0),
			NumberSequenceKeypoint.new(1, 1) }) }) })
	local bigView, bigCamera = kit.viewportIn(frame, SIDE_X, 0, SIDE_W, 104)
	bigView.BackgroundTransparency = 1
	local bigModel, bigCar, bigAngle = nil, nil, 0.65
	local detailName = fit(label(frame, SIDE_X, 108, SIDE_W, 22, 17, C.Text), 17)
	local detailRarity = label(frame, SIDE_X, 130, SIDE_W, 14, 11, C.Muted)
	detailRarity.TextTruncate = Enum.TextTruncate.AtEnd
	local detailCond = fit(label(frame, SIDE_X, 147, SIDE_W, 20, 15, C.Text), 15)
	local detailMarker = wearBar(UI, frame, SIDE_X, 172, SIDE_W, 7)
	local detailWear = label(frame, SIDE_X, 184, SIDE_W, 14, 10, C.Muted, UI.BodyFont)
	local detailStatus = label(frame, SIDE_X, 200, SIDE_W, 30, 11, C.Text, UI.BodyFont)
	detailStatus.TextWrapped = true
	detailStatus.TextYAlignment = Enum.TextYAlignment.Top
	local detailHint = centered(label(frame, SIDE_X, 120, SIDE_W, 40, 12, C.Muted, UI.BodyFont))
	detailHint.TextWrapped = true
	detailHint.Text = "Pick a car on the left"

	local current -- the picked item (an `info` from describe)
	local function withPicked(fn)
		return function()
			if current then fn(current) end
		end
	end
	local driveButton = button(frame, "Drive", "DRIVE", SIDE_X, 236, SIDE_W, 30, C.Blue, withPicked(function(item)
		if equipped ~= item.entry.id then kit.drive(item.entry.id) end
	end))
	fit(driveButton, 14)
	local actions = {}
	local function action(id, caption, color, onTap)
		local b = button(frame, id, caption, SIDE_X, 270, 95, 30, color, withPicked(onTap))
		fit(b, 12)
		table.insert(actions, b)
		return b
	end
	local tradeUpButton = action("TradeUp", "🔁 TRADE UP", C.Purple, function()
		kit.goTab("tradeup")
		kit.notify("Pick five copies of one rarity for the contract")
	end)
	local tradeButton = action("Trade", "🤝 TRADE", C.Teal, function(item)
		if not item.tags.tradable then
			kit.notify(if item.hold > 0 then "On hold for " .. Trading.spanText(item.hold) .. ": it arrived in a trade"
				elseif item.tags.offered then "It's already on the trade table"
				else "This car can't be traded")
			return
		end
		kit.goTab("trade")
	end)
	local sellButton = action("Sell", "💰 SELL", C.Robux, function(item)
		if not item.tags.tradable then
			kit.notify(if item.hold > 0 then "On hold for " .. Trading.spanText(item.hold) .. ": it arrived in a trade" else "This car can't be sold")
			return
		end
		kit.goTab("market")
	end)
	local scrapButton = action("Scrap", "SCRAP", C.PanelLight, function(item)
		if item.locked then
			kit.notify(if item.tags.offered then "Take it off the trade table first" else "You can't scrap the last copy of the car you drive")
			return
		end
		if confirming == item.copy.uid and os.clock() < confirmAt then
			confirming = nil
			kit.scrap(item.copy.uid)
		else
			confirming, confirmAt = item.copy.uid, os.clock() + 4
		end
		page.paintDetail()
	end)

	-- One copy as the filter rules see it, plus what the card and the detail side need.
	local function describe(entry, bookIndex, copy, index, count)
		local car = entry.spec
		local band = Copies.condition(copy.wear)
		local hold = Trading.holdLeft(copy.hold, os.time())
		local offered = kit.offered(copy.uid) == true
		local driving = equipped == entry.id and index == 1
		local set = Catalog.setById[car.set]
		local rarity = car.rarity
		return {
			position = bookIndex * 10000 + index, shown = true, name = car.label,
			setId = car.set, setLabel = if set then set.label else "", rarity = rarity,
			rank = if Catalog.rarities[rarity] then Catalog.rarities[rarity].rank else 0, owned = true,
			newest = bookIndex, speed = tonumber(car.speed) or 0, hp = tonumber(car.hp) or 0, copies = count,
			bestWear = copy.wear, conditions = { [band.id] = true }, signature = copy.signature == true,
			tags = { tradable = Trading.enabled and hold <= 0 and not offered and Trading.accepts(entry.id),
				hold = hold > 0, driving = driving, offered = offered, dupes = count > 1, limited = car.crate ~= nil },
			entry = entry, copy = copy, band = band, hold = hold, index = index, count = count,
			-- The server refuses these too; the button says why instead of asking it.
			locked = offered or (equipped == entry.id and count <= 1),
		}
	end

	local function chipFor(item)
		if item.tags.driving then return "DRIVING", C.Cash end
		if item.tags.offered then return "IN A TRADE", C.Warning end
		if item.hold > 0 then return "HOLD " .. Trading.spanText(item.hold), C.Muted end
		return nil, nil
	end

	local function fill(slot, item)
		slot.item = item
		local b = slot.button
		local color = kit.rarityColorOf(item.entry.spec.rarity)
		local picked = current ~= nil and current.copy.uid == item.copy.uid
		b.Visible = true
		slot.wash.Color = ColorSequence.new(UI.darken(color, 0.72), UI.darken(color, 0.9))
		slot.stroke.Color = if picked then C.Text else color
		slot.stroke.Thickness = if picked then 3 else 2
		slot.glow.BackgroundColor3 = color
		slot.name.Text = item.entry.spec.label
		slot.name.TextColor3 = if item.signature then CP.SignatureColor else C.Text
		slot.cond.Text = item.band.label
		slot.cond.TextColor3 = item.band.color
		slot.star.Visible = item.signature
		slot.marker.Position = UDim2.fromScale(math.clamp(item.copy.wear, 0, 1), 0.5)
		local chipText, chipColor = chipFor(item)
		slot.chip.Visible = chipText ~= nil
		slot.chip.Text = chipText or ""
		slot.chip.TextColor3 = chipColor or C.Text
		-- The picture: built again only when the slot shows another car.
		if slot.carId ~= item.entry.id then
			slot.carId = item.entry.id
			if slot.model then slot.model:Destroy(); slot.model = nil end
			table.insert(buildQueue, slot)
		end
	end

	function page.paintDetail()
		local item = current
		local has = item ~= nil
		detailHint.Visible = not has
		for _, object in { detailName, detailRarity, detailCond, detailMarker.Parent, detailWear, detailStatus, driveButton } do
			object.Visible = has
		end
		if not has then
			for _, b in actions do b.Visible = false end
			stageGlow.Color = ColorSequence.new(C.Panel, C.Ink)
			stageEdge.Color = C.PanelLight
			if bigModel then bigModel:Destroy(); bigModel, bigCar = nil, nil end
			return
		end
		local car = item.entry.spec
		local color = kit.rarityColorOf(car.rarity)
		stageGlow.Color = ColorSequence.new(UI.darken(color, 0.45), UI.darken(color, 0.9))
		stageEdge.Color = color
		if bigCar ~= item.entry.id then
			if bigModel then bigModel:Destroy() end
			bigModel, bigCar, bigAngle = kit.buildModel(item.entry, bigView), item.entry.id, 0.65
		end
		detailName.Text = car.label
		detailName.TextColor3 = color
		local set = Catalog.setById[car.set]
		detailRarity.Text = string.upper(car.rarity) .. (if set then "   ·   " .. set.label else "")
		detailRarity.TextColor3 = color
		detailCond.Text = if item.signature then string.format("%s %s  ·  %s", CP.SignatureMark, CP.SignatureLabel, item.band.label) else item.band.label
		detailCond.TextColor3 = if item.signature then CP.SignatureColor else item.band.color
		detailMarker.Position = UDim2.fromScale(math.clamp(item.copy.wear, 0, 1), 0.5)
		detailWear.Text = Copies.wearText(item.copy.wear) .. (if item.count > 1 then string.format("   ·   copy %d of %d", item.index, item.count) else "")
		local hold = Trading.holdLeft(item.copy.hold, os.time())
		detailStatus.Text = if item.tags.driving then "You're driving this one: your best copy of the car."
			elseif item.tags.offered then "On the trade table right now."
			elseif hold > 0 then "On hold for " .. Trading.spanText(hold) .. ": it arrived in a trade."
			elseif item.tags.tradable then "Tradable."
			elseif not Trading.enabled then "In your garage."
			else "Can't be traded."
		detailStatus.TextColor3 = if item.tags.tradable or item.tags.driving then C.Cash else C.Muted
		local isDriven = equipped == item.entry.id
		driveButton.Text = if isDriven then "DRIVING" else "DRIVE"
		driveButton.BackgroundColor3 = if isDriven then C.PanelLight else C.Blue
		tradeUpButton.Visible = kit.hasTab("tradeup")
		tradeButton.Visible = kit.hasTab("trade")
		sellButton.Visible = kit.hasTab("market")
		scrapButton.Visible = true
		tradeButton.BackgroundColor3 = if item.tags.tradable then C.Teal else C.PanelLight
		sellButton.BackgroundColor3 = if item.tags.tradable then C.Robux else C.PanelLight
		local asking = confirming == item.copy.uid and os.clock() < confirmAt
		scrapButton.Text = if asking then "TAP AGAIN" else "SCRAP +" .. kit.money(Copies.scrapValue(car.rarity, item.signature))
		scrapButton.BackgroundColor3 = if asking then C.Rage else C.PanelLight
		scrapButton.TextTransparency = if item.locked then 0.5 else 0
		-- The shown action buttons, two to a row under DRIVE.
		local n = 0
		for _, b in actions do
			if b.Visible then
				local col, line = n % 2, n // 2
				b.Position = UDim2.fromOffset(SIDE_X + col * (math.floor(SIDE_W / 2) + 3), 270 + line * 34)
				b.Size = UDim2.fromOffset(math.floor(SIDE_W / 2) - 3, 30)
				n += 1
			end
		end
	end

	pick = function(uid)
		pickedUid = uid
		confirming = nil
		arrange()
	end

	arrange = function()
		local rules = filter.state
		local list = {}
		local all, byUid = 0, {}
		for bookIndex, entry in kit.entries do
			local held = if entry.collection then byCar[entry.id] else nil
			if held then
				for index, copy in held do
					all += 1
					local item = describe(entry, bookIndex, copy, index, #held)
					byUid[copy.uid] = item
					if kit.Filter.matches(rules, item) then table.insert(list, item) end
				end
			end
		end
		table.sort(list, function(a, b) return kit.Filter.less(rules.sort, a, b) end)
		items = list
		pageCount = math.max(1, math.ceil(#list / PER_PAGE))
		pageIndex = math.clamp(pageIndex, 1, pageCount)
		-- The picked copy stays picked while it is still yours (even if a filter hides it); else the first one.
		current = pickedUid and byUid[pickedUid] or list[1]
		pickedUid = current and current.copy.uid
		for i, slot in slots do
			local item = list[(pageIndex - 1) * PER_PAGE + i]
			if item then
				fill(slot, item)
			else
				slot.item = nil
				slot.button.Visible = false
			end
		end
		empty.Visible = #list == 0
		emptyClear.Visible = all > 0
		emptyTitle.Text = if all > 0 then "No cars match" else "Your inventory is empty"
		emptyText.Text = if all > 0 then "Try other words, or clear the filters."
			else "Every car you get is its own item here, with its own condition. Open a crate or visit the dealership."
		prev.Visible, nextButton.Visible = pageCount > 1, pageCount > 1
		pagerText.Text = string.format("%s%d %s", if pageCount > 1 then string.format("PAGE %d / %d   ·   ", pageIndex, pageCount) else "",
			#list, if #list == 1 then "CAR" else "CARS") .. (if #list < all then string.format("  (of %d)", all) else "")
		filter.setCount(#list)
		page.paintDetail()
	end

	-- `copies` by car id, best first; `selected` = the car being driven.
	function page.refresh(copies, selected)
		byCar, equipped = copies or {}, selected
		if frame.Visible then arrange() end
	end

	-- Every frame while the tab shows: turn the picked car and build a few card pictures.
	function page.step(dt)
		if not frame.Visible then return end
		if bigModel and current then
			bigAngle += dt * 0.35
			kit.aim(bigCamera, current.entry, bigAngle, 0.3)
		end
		local built = 0
		while #buildQueue > 0 and built < BUILDS_PER_FRAME do
			local slot = table.remove(buildQueue, 1)
			local item = slot.item
			-- Skip a slot that was emptied or moved on to another car before its turn.
			if item and item.entry.id == slot.carId and not slot.model then
				slot.model = kit.buildModel(item.entry, slot.viewport)
				kit.aim(slot.camera, item.entry, -0.62)
				built += 1
			end
		end
	end

	-- Once a second while the book is open: holds count down, "TAP AGAIN" falls back.
	function page.tick()
		if frame.Visible then page.paintDetail() end
	end

	function page.close()
		filter.close()
		confirming = nil
	end

	return page
end

return InventoryView
