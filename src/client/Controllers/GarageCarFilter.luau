--[[ Search, sort and filters for the CARS tab of the collection book (GarageView).

	A toolbar over the car grid:
	  [ 🔍 search box ]  [ SORT: SET ]  [ FILTER ]
	SORT opens a short list (book order by set, rarity, name, newest, speed, toughness, price, owned
	first, condition, most copies). FILTER opens a panel over the CARS tab with chips: what to show
	(all, owned, not owned, can buy now), rarity, set, condition and a few extras (today's deals,
	limited, game pass, several copies). Chips in one row are OR'd, rows are AND'd, and an empty row
	means "any".

	This module owns only the controls and the rules. GarageView describes each car as a plain
	`info` table (see `Filter.matches` and `Filter.less`), hides the cards that don't match and
	orders the rest. Nothing here is sent to the server or saved: it is how one player looks at
	their own book, kept for the play session.

	Typing in the search box never drives the car: Roblox doesn't run ContextActionService bindings
	(the host's WASD, H and C) while a TextBox has focus, and every UserInputService key handler in
	the add-on returns early on `gameProcessed`. The box drops focus when the book closes. ]]
local Filter = {}

-- The CARS tab's sort choices, in the order the list shows them. `set` is the book's own order and
-- keeps the set sections; every other sort shows one flat grid. The INVENTORY tab passes its own.
Filter.SORTS = {
	{ id = "set", label = "SET" },
	{ id = "rarity", label = "RARITY" },
	{ id = "name", label = "NAME A-Z" },
	{ id = "newest", label = "NEWEST" },
	{ id = "speed", label = "FASTEST" },
	{ id = "hp", label = "TOUGHEST" },
	{ id = "price", label = "PRICE" },
	{ id = "owned", label = "OWNED FIRST" },
	{ id = "condition", label = "CONDITION" },
	{ id = "copies", label = "MOST COPIES" },
}
-- What the INVENTORY tab sorts its copies by.
Filter.ITEM_SORTS = {
	{ id = "rarity", label = "RARITY" },
	{ id = "condition", label = "BEST CONDITION" },
	{ id = "worst", label = "WORST CONDITION" },
	{ id = "name", label = "NAME A-Z" },
	{ id = "book", label = "SET" },
	{ id = "tradable", label = "TRADABLE FIRST" },
	{ id = "speed", label = "FASTEST" },
	{ id = "hp", label = "TOUGHEST" },
}
local SORT_LABEL = {}
for _, list in { Filter.SORTS, Filter.ITEM_SORTS } do
	for _, sort in list do
		SORT_LABEL[sort.id] = SORT_LABEL[sort.id] or sort.label
	end
end

function Filter.sortLabel(id: string): string
	return SORT_LABEL[id] or "SET"
end

-- "Show" chips: one at a time; `all` or a tag the info must have. "More" chips: any of their tags.
Filter.SHOW = {
	{ id = "all", label = "ALL" },
	{ id = "owned", label = "OWNED" },
	{ id = "missing", label = "NOT OWNED" },
	{ id = "buy", label = "CAN BUY NOW" },
}
Filter.MORE = {
	{ id = "deal", label = "TODAY'S DEALS" },
	{ id = "limited", label = "LIMITED" },
	{ id = "pass", label = "GAME PASS" },
	{ id = "dupes", label = "2+ COPIES" },
}
Filter.ITEM_SHOW = {
	{ id = "all", label = "ALL" },
	{ id = "tradable", label = "TRADABLE" },
	{ id = "hold", label = "ON HOLD" },
	{ id = "driving", label = "DRIVING" },
}
Filter.ITEM_MORE = {
	{ id = "dupes", label = "DUPLICATES" },
	{ id = "limited", label = "LIMITED" },
	{ id = "offered", label = "IN A TRADE" },
}
local MAX_SEARCH = 30 -- characters

-- A driving key held down as the box takes focus could stay "held" in the host's input table while
-- you type (no End reaches it). The phone's text box already guards against that by sinking the
-- driving keys while it types (Phone/Composer.holdDriving): borrow the same guard. Looked up, never
-- required up front, so the book works in a build without the phone.
local function holdDriving(on: boolean)
	local phone = script.Parent:FindFirstChild("Phone")
	local module = phone and phone:FindFirstChild("Composer")
	if not (module and module:IsA("ModuleScript")) then return end
	local ok, composer = pcall(require, module)
	if ok and type(composer) == "table" and type(composer.holdDriving) == "function" then
		pcall(composer.holdDriving, "GarageSearch", on)
	end
end

--[[ info = {
	position: number   book order (a stable tie-break)
	shown: boolean     revealed (not a "???" silhouette): its name and stats may be used
	name: string       the car's label
	setId: string      its set id ("Originals" for the host's cars)
	setLabel: string
	rarity: string?    nil for the host's originals
	rank: number       rarity rank, 0 for originals
	owned: boolean
	canBuy: boolean    not owned, has a cash price and the player has the cash
	price: number?     cash price now, nil when cash can't buy it
	deal, limited, pass: boolean
	newest: number     higher = later in the book (CarCatalog lists sets in the order they came out)
	speed, hp: number
	copies: number
	bestWear: number?  the best copy's wear (0 = perfect), nil without copies
	conditions: { [string]: true }  condition ids it has a copy in
	signature: boolean has a Signature copy
	tags: { [string]: boolean? }  what the "show" and "more" chips test (owned, missing, buy, deal,
	                   limited, pass, dupes for a car; tradable, hold, driving, offered... for a copy)
} ]]

local function lower(text: string): string
	return string.lower(text)
end

-- True when the car passes the search text and every filter row.
function Filter.matches(state, info): boolean
	local search = state.search
	if search ~= "" then
		-- A silhouette's name is a secret until it is spotted: only its "???" is searchable.
		local hay = if info.shown then lower(info.name) .. " " .. lower(info.setLabel) .. " " .. lower(info.rarity or "original") else "???"
		if not string.find(hay, search, 1, true) then return false end
	end
	if state.show ~= "all" and not info.tags[state.show] then return false end
	if next(state.rarity) and not (info.rarity and state.rarity[info.rarity]) then return false end
	if next(state.set) and not state.set[info.setId] then return false end
	if next(state.cond) then
		local any = false
		for id in state.cond do
			if (id == "SIG" and info.signature) or info.conditions[id] then any = true end
		end
		if not any then return false end
	end
	if next(state.more) then
		local any = false
		for id in state.more do
			if info.tags[id] then any = true end
		end
		if not any then return false end
	end
	return true
end

-- Sort order for the flat grid. Strict (never a < a), ties broken by book order.
function Filter.less(sortId: string, a, b): boolean
	local function byName(): boolean
		if a.shown ~= b.shown then return a.shown end
		if a.shown and lower(a.name) ~= lower(b.name) then return lower(a.name) < lower(b.name) end
		return a.position < b.position
	end
	local function higher(x: number, y: number): boolean?
		if x ~= y then return x > y end
		return nil
	end
	local result: boolean?
	if sortId == "rarity" then
		result = higher(a.rank, b.rank)
	elseif sortId == "name" then
		return byName()
	elseif sortId == "newest" then
		result = higher(a.newest, b.newest)
	elseif sortId == "speed" or sortId == "hp" then
		-- A silhouette's numbers stay hidden: those go last.
		if a.shown ~= b.shown then return a.shown end
		if not a.shown then return byName() end
		result = higher(a[sortId], b[sortId])
	elseif sortId == "price" then
		if (a.price ~= nil) ~= (b.price ~= nil) then return a.price ~= nil end
		if a.price and b.price and a.price ~= b.price then return a.price < b.price end
	elseif sortId == "owned" then
		if a.owned ~= b.owned then return a.owned end
		result = higher(a.rank, b.rank)
	elseif sortId == "condition" then
		if (a.bestWear ~= nil) ~= (b.bestWear ~= nil) then return a.bestWear ~= nil end
		if a.bestWear and b.bestWear and a.bestWear ~= b.bestWear then return a.bestWear < b.bestWear end
		result = higher(a.rank, b.rank)
	elseif sortId == "worst" then
		if (a.bestWear ~= nil) ~= (b.bestWear ~= nil) then return a.bestWear ~= nil end
		if a.bestWear and b.bestWear and a.bestWear ~= b.bestWear then return a.bestWear > b.bestWear end
	elseif sortId == "copies" then
		result = higher(a.copies, b.copies)
	elseif sortId == "tradable" then
		local x, y = a.tags.tradable == true, b.tags.tradable == true
		if x ~= y then return x end
		result = higher(a.rank, b.rank)
	elseif sortId == "book" then
		return a.position < b.position
	end
	if result ~= nil then return result end
	return byName()
end

-- How many filter rows are narrowed (the search box doesn't count: it shows its own text).
function Filter.count(state): number
	local n = if state.show ~= "all" then 1 else 0
	for _, row in { state.rarity, state.set, state.cond, state.more } do
		for _ in row do n += 1 end
	end
	return n
end

--[[ Builds the toolbar and the panel inside `page` (GarageView's CARS frame, in book coordinates).
	opts = {
		x, y, w        the toolbar's spot (the car grid's column, 28 px tall)
		panel = { x, y, w, h }  where the filter panel covers the tab
		sets           { { id, label } } in book order (Originals included when the book has them)
		rarities       { { id, color } } lowest first
		conditions     { { id, label, color } } or nil when copies are off
		kit            { UI, label, button, fit }
		onChange       called after any change, with the state
		sorts, show, more   optional lists (default: the CARS tab's), sort = the first sort,
		placeholder    the search box's grey text
	}
	Returns { state, setCount(n), close() }. ]]
function Filter.new(page: GuiObject, opts)
	local kit = opts.kit
	local UI, label, button, fit = kit.UI, kit.label, kit.button, kit.fit
	local C = UI.Colors
	local SORTS = opts.sorts or Filter.SORTS
	local SHOW = opts.show or Filter.SHOW
	local MORE = opts.more or Filter.MORE
	local defaultSort = opts.sort or SORTS[1].id
	local labels = {}
	for _, sort in SORTS do
		labels[sort.id] = sort.label
	end
	local noun = opts.noun or { "CAR", "CARS" } -- singular, plural
	local state = { search = "", sort = defaultSort, show = "all", rarity = {}, set = {}, cond = {}, more = {} }
	local api = { state = state }
	local x, y, w = opts.x, opts.y, opts.w
	local refreshChips -- set further down

	local function changed()
		if refreshChips then refreshChips() end
		opts.onChange(state)
	end

	-- The search box, with a magnifier and an X that clears it.
	local SEARCH_W = w - 118 - 98 - 12
	local searchFrame = UI.new("Frame", { Name = "Search", Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(SEARCH_W, 28),
		BackgroundColor3 = C.Ink, BorderSizePixel = 0, Parent = page }, { UI.corner(8) })
	local searchStroke = UI.stroke(C.PanelLight, 2)
	searchStroke.Parent = searchFrame
	local glass = label(searchFrame, 6, 0, 20, 28, 13, C.Muted)
	glass.Text = "🔍"
	local box = UI.new("TextBox", { Name = "Box", Position = UDim2.fromOffset(26, 0), Size = UDim2.fromOffset(SEARCH_W - 52, 28),
		BackgroundTransparency = 1, Text = "", PlaceholderText = opts.placeholder or "Search cars", PlaceholderColor3 = C.Muted,
		TextColor3 = C.Text, Font = UI.BodyFont, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left,
		ClearTextOnFocus = false, TextTruncate = Enum.TextTruncate.AtEnd, Parent = searchFrame })
	local clear = button(searchFrame, "Clear", "X", SEARCH_W - 26, 3, 22, 22, C.PanelLight, function()
		box.Text = ""
	end)
	clear.TextSize = 12
	clear.Visible = false
	box:GetPropertyChangedSignal("Text"):Connect(function()
		-- Cut by characters, not bytes, so a pasted emoji at the limit isn't split in half.
		local length = utf8.len(box.Text)
		if length and length > MAX_SEARCH then
			local cut = utf8.offset(box.Text, MAX_SEARCH + 1)
			if cut then
				box.Text = string.sub(box.Text, 1, cut - 1)
				return
			end
		end
		local text = string.lower((string.gsub(box.Text, "^%s+", ""):gsub("%s+$", "")))
		clear.Visible = box.Text ~= ""
		if text ~= state.search then
			state.search = text
			changed()
		end
	end)
	box.Focused:Connect(function()
		searchStroke.Color = C.Accent
		holdDriving(true)
	end)
	box.FocusLost:Connect(function()
		searchStroke.Color = C.PanelLight
		holdDriving(false)
	end)

	-- SORT and FILTER buttons.
	local sortButton, filterButton
	local list, panel -- the sort list and the filter panel, made below
	local catcher -- a see-through button behind the sort list: a tap anywhere else closes it
	local function closeList()
		list.Visible = false
		catcher.Visible = false
	end
	sortButton = button(page, "Sort", "SORT: SET", x + SEARCH_W + 6, y, 118, 28, C.PanelLight, function()
		local open = not list.Visible
		panel.Visible = false
		list.Visible = open
		catcher.Visible = open
	end)
	fit(sortButton, 12)
	filterButton = button(page, "Filter", "FILTER", x + SEARCH_W + 130, y, 98, 28, C.PanelLight, function()
		closeList()
		panel.Visible = not panel.Visible
	end)
	fit(filterButton, 12)

	catcher = UI.new("TextButton", { Name = "SortCatcher", Text = "", AutoButtonColor = false, Selectable = false,
		BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Visible = false, ZIndex = 40, Parent = page })
	catcher.Activated:Connect(closeList)
	local ROW = 26
	list = UI.new("Frame", { Name = "SortList", Position = UDim2.fromOffset(x + SEARCH_W + 6, y + 32),
		Size = UDim2.fromOffset(160, #SORTS * ROW + 8), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
		Visible = false, ZIndex = 41, Parent = page }, { UI.corner(10) })
	UI.stroke(C.Accent, 2).Parent = list
	local sortRows = {}
	for i, sort in SORTS do
		local row = UI.new("TextButton", { Name = sort.id, Text = sort.label, Font = UI.Font, TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left, Position = UDim2.fromOffset(4, 4 + (i - 1) * ROW), Size = UDim2.fromOffset(152, ROW - 2),
			BackgroundColor3 = C.Blue, BackgroundTransparency = 1, TextColor3 = C.Text, AutoButtonColor = true, BorderSizePixel = 0,
			ZIndex = 42, Parent = list }, { UI.corner(6), UI.new("UIPadding", { PaddingLeft = UDim.new(0, 10) }) })
		row.Activated:Connect(function()
			state.sort = sort.id
			closeList()
			changed()
		end)
		sortRows[sort.id] = row
	end

	-- The filter panel. It is a button so taps on its empty parts don't reach the cards under it.
	local P = opts.panel
	panel = UI.new("TextButton", { Name = "FilterPanel", Text = "", AutoButtonColor = false, Selectable = false,
		Position = UDim2.fromOffset(P.x, P.y), Size = UDim2.fromOffset(P.w, P.h), BackgroundColor3 = C.Ink,
		BorderSizePixel = 0, Visible = false, ZIndex = 45, Parent = page }, { UI.corner(12) })
	UI.stroke(C.Accent, 2).Parent = panel
	local heading = label(panel, 14, 6, 200, 28, 18, C.Accent, UI.DisplayFont)
	heading.Text = "FILTERS"
	local clearAll = button(panel, "ClearAll", "CLEAR ALL", P.w - 118, 6, 104, 28, C.PanelLight, function()
		api.reset()
	end)
	fit(clearAll, 12)
	local done = button(panel, "Done", "SHOW CARS", P.w - 168, P.h - 40, 154, 32, C.Blue, function()
		panel.Visible = false
	end)
	fit(done, 13)

	-- The chip rows scroll if a later set list outgrows the panel.
	local rows = UI.new("ScrollingFrame", { Name = "Rows", Position = UDim2.fromOffset(0, 40), Size = UDim2.fromOffset(P.w, P.h - 86),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		CanvasSize = UDim2.new(), Parent = panel })
	local LABEL_W, CHIP_H, GAP = 96, 26, 6
	local chipsX, chipsW = 14 + LABEL_W, P.w - 14 - LABEL_W - 18
	local chips = {} -- { button, stroke, selected = fn, color }
	local rowY = 0
	local function chipRow(title: string, items, chipW: number, isOn, toggle)
		local caption = label(rows, 14, rowY, LABEL_W - 6, CHIP_H, 11, C.Muted)
		caption.Text = title
		local perRow = math.max(1, math.floor((chipsW + GAP) / (chipW + GAP)))
		for i, item in items do
			local col, line = (i - 1) % perRow, math.floor((i - 1) / perRow)
			local chip = UI.new("TextButton", { Name = item.id, Text = item.label, Font = UI.Font, TextSize = 11,
				Position = UDim2.fromOffset(chipsX + col * (chipW + GAP), rowY + line * (CHIP_H + GAP)), Size = UDim2.fromOffset(chipW, CHIP_H),
				BackgroundColor3 = C.Panel, TextColor3 = C.Muted, AutoButtonColor = true, BorderSizePixel = 0, Parent = rows }, { UI.round() })
			fit(chip, 11)
			local stroke = UI.stroke(item.color or C.PanelLight, 2)
			stroke.Parent = chip
			chip.Activated:Connect(function()
				toggle(item.id)
				changed()
			end)
			table.insert(chips, { button = chip, stroke = stroke, on = function() return isOn(item.id) end, color = item.color or C.Accent })
		end
		rowY += math.ceil(#items / perRow) * (CHIP_H + GAP) + 6
	end
	local function multi(target)
		return function(id) return target[id] == true end, function(id) target[id] = if target[id] then nil else true end
	end
	chipRow("SHOW", SHOW, 112, function(id) return state.show == id end, function(id) state.show = id end)
	local rarityItems = {}
	for _, r in opts.rarities do
		table.insert(rarityItems, { id = r.id, label = string.upper(r.id), color = r.color })
	end
	local isRarity, toggleRarity = multi(state.rarity)
	chipRow("RARITY", rarityItems, 100, isRarity, toggleRarity)
	local setItems = {}
	for _, s in opts.sets do
		table.insert(setItems, { id = s.id, label = string.upper(s.label) })
	end
	local isSet, toggleSet = multi(state.set)
	chipRow("SET", setItems, 128, isSet, toggleSet)
	if opts.conditions then
		local condItems = {}
		for _, c in opts.conditions do
			table.insert(condItems, { id = c.id, label = string.upper(c.label), color = c.color })
		end
		table.insert(condItems, { id = "SIG", label = string.upper(opts.signatureLabel or "Signature"), color = C.Accent })
		local isCond, toggleCond = multi(state.cond)
		chipRow("CONDITION", condItems, 84, isCond, toggleCond)
	end
	local more = {}
	for _, item in MORE do
		-- "2+ copies" means nothing without copies.
		if opts.conditions or item.id ~= "dupes" then table.insert(more, item) end
	end
	local isMore, toggleMore = multi(state.more)
	chipRow("MORE", more, 112, isMore, toggleMore)
	rows.CanvasSize = UDim2.fromOffset(0, rowY)

	refreshChips = function()
		for _, chip in chips do
			local on = chip.on()
			chip.button.BackgroundColor3 = if on then chip.color else C.Panel
			chip.button.TextColor3 = if on then C.Ink else C.Muted
			chip.stroke.Color = if on then UI.lighten(chip.color, 0.3) else UI.darken(chip.color, 0.35)
		end
		for id, row in sortRows do
			local on = id == state.sort
			row.BackgroundTransparency = if on then 0 else 1
			row.TextColor3 = if on then C.Text else C.Muted
		end
		local n = Filter.count(state)
		sortButton.Text = "SORT: " .. (labels[state.sort] or "?")
		sortButton.BackgroundColor3 = if state.sort ~= defaultSort then C.Blue else C.PanelLight
		filterButton.Text = if n > 0 then string.format("FILTER  %d", n) else "FILTER"
		filterButton.BackgroundColor3 = if n > 0 then C.Accent else C.PanelLight
		filterButton.TextColor3 = if n > 0 then C.Ink else C.Text
	end
	refreshChips()

	-- GarageView tells the panel how many cars match, for its bottom button.
	function api.setCount(n: number)
		done.Text = if n == 1 then "SHOW 1 " .. noun[1] elseif n > 0 then string.format("SHOW %d %s", n, noun[2]) else "NO " .. noun[2] .. " MATCH"
	end
	function api.sortLabel(): string
		return labels[state.sort] or "?"
	end
	function api.close()
		closeList()
		panel.Visible = false
		if box:IsFocused() then box:ReleaseFocus() end
		holdDriving(false)
	end
	function api.reset()
		state.show = "all"
		table.clear(state.rarity)
		table.clear(state.set)
		table.clear(state.cond)
		table.clear(state.more)
		box.Text = ""
		changed()
	end
	return api
end

return Filter
