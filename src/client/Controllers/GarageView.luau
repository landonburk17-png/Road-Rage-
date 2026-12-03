--[[ The collection book behind the host's GARAGE button (design: docs/GARAGE.md).

	Left: every car as a card, grouped by set, with today's dealer lot on top. Right: the selected
	car turning in 3D, how to earn it, and the DRIVE / BUY button. A "NEW CAR" reveal pops up over
	the game whenever the server reports a fresh unlock.

	Everything shown comes from the host's `state` message (cash, owned originals, equipped id, and
	GarageService.snapshot). This view only ever sends a car id ("buyCar" / "carPass"); the server
	decides what that id costs and whether it unlocks.

	Cars you neither own nor have spotted on the road are shown as dark silhouettes named "???",
	unless they can be bought today: seeing one beside you in the jam is how the book fills in. ]]
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Body = require(RS.RoadRage.CarBody)
local C = UI.Colors
local CC = Config.Collection
local GarageView = {}

local W, H = 680, 430
local LEFT_W = 396
local RIGHT_X, RIGHT_W = 422, 244
local MYSTERY = Color3.fromRGB(10, 14, 26) -- ViewportFrame tint that turns a car into a silhouette
local MYSTERY_BACK = Color3.fromRGB(70, 100, 170) -- backdrop behind a silhouette: the tint can only darken, so contrast comes from behind
local LOCKED = Color3.fromRGB(170, 176, 190)
local ORIGINAL_COLOR = Color3.fromRGB(204, 220, 255)
local STAT_TEXT = {
	honks = { "Honk %d times", "honks" },
	chats = { "Meet %d chat partners with 🔍 Looking to chat", "met" },
	commutes = { "Finish %d commutes", "commutes" },
	sabotages = { "Land %d sabotages on other players", "landed" },
}

local function timeLabel(seconds)
	return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
end

local function money(amount)
	local text = tostring(math.floor(amount))
	local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return "$" .. (out:gsub("^,", ""))
end

local function hoursLabel(seconds)
	seconds = math.max(0, seconds)
	return string.format("%dh %02dm", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
end

function GarageView.new(gui, legacy, request, onClose)
	local entries, byId = {}, {}
	local function add(id, spec, collection)
		local entry = { id = id, spec = spec, collection = collection }
		table.insert(entries, entry)
		byId[id] = entry
		return entry
	end
	for _, car in Catalog.order do add(car.id, car, true) end
	for _, id in {"Starter", "Mini", "Truck", "Sport", "Tank"} do
		if legacy[id] then add(id, legacy[id], false) end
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
	local function label(parent, x, y, w, h, fontSize, color, font)
		return UI.label({ Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y),
			TextXAlignment = Enum.TextXAlignment.Left, TextScaled = false, TextSize = fontSize,
			Text = "", Font = font or UI.Font, TextColor3 = color, Parent = parent })
	end
	local function button(parent, name, caption, x, y, w, h, color, callback)
		local b = UI.button({ Name = name, Text = caption, TextSize = 15, TextScaled = false,
			Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y),
			BackgroundColor3 = color, Parent = parent })
		b.Activated:Connect(callback)
		return b
	end
	local function viewportIn(parent, x, y, w, h)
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

	-- Header
	label(panel, 18, 9, 210, 27, 18, C.Text).Text = if CC.Enabled then "CAR COLLECTION" else "GARAGE"
	local summary = label(panel, 232, 9, 390, 27, 13, C.Muted, UI.BodyFont)
	summary.TextTruncate = Enum.TextTruncate.AtEnd
	button(panel, "Close", "X", W - 46, 8, 32, 30, C.PanelLight, onClose)

	-- Today's dealer lot
	local lotBar = UI.new("Frame", { Name = "Lot", Position = UDim2.fromOffset(14, 46), Size = UDim2.fromOffset(LEFT_W, 34),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Visible = false, Parent = panel }, { UI.corner(8) })
	local lotText = label(lotBar, 10, 0, 150, 34, 11, C.Warning)
	local lotButtons = {}

	local scroll = UI.new("ScrollingFrame", { Name = "Cars", Position = UDim2.fromOffset(14, 46), Size = UDim2.fromOffset(LEFT_W, H - 60),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = panel })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = scroll })

	-- Detail side
	local viewport, camera = viewportIn(panel, RIGHT_X, 46, RIGHT_W, 150)
	local name = label(panel, RIGHT_X, 200, RIGHT_W, 26, 20, C.Text)
	local rarityLine = label(panel, RIGHT_X, 226, RIGHT_W, 18, 12, C.Muted)
	local stats = label(panel, RIGHT_X, 244, RIGHT_W, 16, 11, C.Muted, UI.BodyFont)
	local how = label(panel, RIGHT_X, 262, RIGHT_W, 36, 12, C.Text, UI.BodyFont)
	how.TextWrapped = true
	how.TextYAlignment = Enum.TextYAlignment.Top
	local track = UI.new("Frame", { Position = UDim2.fromOffset(RIGHT_X, 302), Size = UDim2.fromOffset(RIGHT_W, 6),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = panel }, { UI.corner(3) })
	local fill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Good,
		BorderSizePixel = 0, Parent = track }, { UI.corner(3) })
	local note = label(panel, RIGHT_X, 404, RIGHT_W, 16, 10, C.Muted, UI.BodyFont)

	local index, model, angle = 1, nil, 0.65
	local state, selected, oldOwned, cash, received = nil, nil, {}, 0, 0
	local confirming, confirmAt = nil, 0
	local primary, pass

	-- A car on a game-pass free trial can be driven but isn't kept: it doesn't count for sets or size.
	local function onTrial(entry)
		return entry.collection and state ~= nil and state.trial ~= nil and state.trial[entry.id] == true
	end
	local function kept(entry)
		if entry.collection then return state ~= nil and state.owned[entry.id] == true end
		return oldOwned[entry.id] == true
	end
	local function owned(entry)
		return kept(entry) or onTrial(entry)
	end
	-- The cash price right now, or nil when this car can't be bought with cash today.
	local function priceNow(entry)
		local car = entry.spec
		if not entry.collection then return car.price end
		if not car.price then return nil end
		if car.dealer then return state and state.lot and state.lot[entry.id] or nil end
		return car.price
	end
	local function revealed(entry)
		if not entry.collection or not CC.Enabled or entry.spec.launch or owned(entry) then return true end
		if state and state.spotted and state.spotted[entry.id] then return true end
		return priceNow(entry) ~= nil
	end
	local function ownedCount()
		local total = 0
		for _, entry in entries do
			if entry.collection and kept(entry) then total += 1 end
		end
		return total
	end
	local function setsDone()
		local total = 0
		for _, set in Catalog.sets do
			local complete = true
			for _, entry in entries do
				if entry.collection and entry.spec.set == set.id and not kept(entry) then complete = false end
			end
			if complete then total += 1 end
		end
		return total
	end
	local function count(map)
		local total = 0
		for _ in map or {} do total += 1 end
		return total
	end
	-- How to earn a car: long text for the detail side, short text for its card, progress 0..1 or nil.
	local function requirement(entry)
		local car = entry.spec
		if not entry.collection then return "Buy with cash", money(car.price), nil end
		local seconds = if state then state.seconds + math.floor(os.clock() - received) else 0
		local passOn = car.passId ~= nil and car.passId > 0
		local long, short, progress
		if car.minutes then
			local goal = car.minutes * 60
			long = string.format("Play for %d minutes in total  (%s / %s)", car.minutes, timeLabel(math.min(seconds, goal)), timeLabel(goal))
			short = string.format("%d / %d min", math.min(car.minutes, math.floor(seconds / 60)), car.minutes)
			progress = seconds / goal
		elseif car.price and car.dealer then
			local price = priceNow(entry)
			if price then
				long = string.format("In today's lot for %s%s", money(price), if price < car.price then string.format("  (was %s)", money(car.price)) else "")
				short = "TODAY " .. money(price)
				progress = cash / price
			else
				long = "Sold at the daily lot. Not in stock today: the lot changes every day."
				short = "Daily lot"
			end
		elseif car.price then
			long = string.format("Buy for %s cash", money(car.price))
			short = money(car.price)
			progress = cash / car.price
		elseif car.streak then
			local have = if state then math.min(state.streak or 0, car.streak) else 0
			long = string.format("Play %d days in a row  (%d / %d)", car.streak, have, car.streak)
			short = string.format("Streak %d/%d", have, car.streak)
			progress = have / car.streak
		elseif car.stat and STAT_TEXT[car.stat.key] then
			local have = math.min(state and state.stats and state.stats[car.stat.key] or 0, car.stat.goal)
			long = string.format(STAT_TEXT[car.stat.key][1], car.stat.goal) .. string.format("  (%d / %d)", have, car.stat.goal)
			short = string.format("%d/%d %s", have, car.stat.goal, STAT_TEXT[car.stat.key][2])
			progress = have / car.stat.goal
		elseif car.spots then
			local have = math.min(count(state and state.spotted), car.spots)
			long = string.format("Spot %d different cars driven by other players  (%d / %d)", car.spots, have, car.spots)
			short = string.format("%d/%d spotted", have, car.spots)
			progress = have / car.spots
		elseif car.sets then
			local have = math.min(setsDone(), car.sets)
			long = string.format("Complete %d car sets  (%d / %d)", car.sets, have, car.sets)
			short = string.format("%d/%d sets", have, car.sets)
			progress = have / car.sets
		elseif car.cars then
			local have = math.min(ownedCount(), car.cars)
			long = string.format("Own %d collection cars  (%d / %d)", car.cars, have, car.cars)
			short = string.format("%d/%d cars", have, car.cars)
			progress = have / car.cars
		else
			long, short = if passOn then "Available with a game pass" else "Currently unavailable", if passOn then "Game pass" else "Locked"
		end
		if passOn and (car.minutes or car.price or car.streak or car.stat or car.spots or car.sets or car.cars) then
			long ..= ", or a game pass"
		end
		return long, short, progress
	end

	local function cardStatus(entry)
		if selected == entry.id and owned(entry) then return "EQUIPPED", C.Cash end
		if onTrial(entry) and not kept(entry) then return "Free trial", C.Text end
		if owned(entry) then return "Owned", C.Text end
		local _, short = requirement(entry)
		return short, C.Muted
	end
	local function rarityColor(entry)
		return if entry.collection then Catalog.rarities[entry.spec.rarity].color else ORIGINAL_COLOR
	end
	local function refreshCard(entry)
		local card = entry.card
		if not card then return end
		local has, shown = owned(entry), revealed(entry)
		card.name.Text = if shown then entry.spec.label else "???"
		card.name.TextColor3 = if has then rarityColor(entry) else C.Muted
		card.status.Text, card.status.TextColor3 = cardStatus(entry)
		card.stroke.Color = if has then rarityColor(entry) elseif entries[index] == entry then C.Good else C.PanelLight
		card.stroke.Thickness = if entries[index] == entry then 3 else 2
		card.thumb.ImageColor3 = if not shown then MYSTERY elseif has then Color3.new(1, 1, 1) else LOCKED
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
		viewport.BackgroundColor3 = if shown then C.Panel else MYSTERY_BACK
		if e.collection then
			local set = Catalog.setById[car.set]
			rarityLine.Text = string.upper(car.rarity) .. (if set and CC.Enabled then "   ·   " .. set.label else "")
			rarityLine.TextColor3 = rarityColor(e)
		else
			rarityLine.Text, rarityLine.TextColor3 = "ORIGINAL", ORIGINAL_COLOR
		end
		stats.Text = if shown then string.format("%d SPEED   /   %d HP", car.speed, car.hp) else "Spot it on the road to reveal it"
		track.Visible = progress ~= nil and not has and state ~= nil
		fill.Size = UDim2.fromScale(math.clamp(progress or 0, 0, 1), 1)
		if not state then
			how.Text = "Loading your garage…"
		elseif has then
			how.Text = if active then "Your current ride" else "In your collection"
		else
			how.Text = long
		end
		note.Text = if state and state.temporary then "Garage progress is session-only right now" else ""
		local price = if state and not has then priceNow(e) else nil
		primary.Visible = has or price ~= nil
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
	end

	local function display()
		if model then model:Destroy() end
		model = buildModel(entries[index], viewport)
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

	primary = button(panel, "Drive", "DRIVE", RIGHT_X, 318, RIGHT_W, 40, C.Blue, function()
		local e = entries[index]
		if not state then return end
		if owned(e) then
			if selected ~= e.id then request("buyCar", e.id) end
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
	pass = button(panel, "Pass", "VIEW ROBUX PASS", RIGHT_X, 364, RIGHT_W, 34, C.Purple, function()
		local e = entries[index]
		if state and not kept(e) then request("carPass", e.id) end
	end)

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
		local s = { header = header, bonus = bonus, grid = grid, title = title, entries = {} }
		table.insert(sections, s)
		return s
	end
	local function card(s, entry, position)
		local b = UI.new("TextButton", { Name = entry.id, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, LayoutOrder = position, Parent = s.grid }, { UI.corner(8) })
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = b
		local thumb, thumbCamera = viewportIn(b, 0, 0, 122, 60)
		thumb.BackgroundTransparency = 1
		thumb.BackgroundColor3 = MYSTERY_BACK
		local nameLabel = label(b, 6, 60, 110, 18, 11, C.Text)
		nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
		local status = label(b, 6, 77, 110, 15, 10, C.Muted, UI.BodyFont)
		status.TextTruncate = Enum.TextTruncate.AtEnd
		entry.card = { button = b, stroke = stroke, thumb = thumb, camera = thumbCamera, name = nameLabel, status = status }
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

	local function refreshAll()
		for _, entry in entries do refreshCard(entry) end
		for _, s in sections do
			local have = 0
			for _, entry in s.entries do
				if kept(entry) then have += 1 end
			end
			s.header.Text = string.format("%s   %d/%d", s.title, have, #s.entries)
			if s == originals or s == loose or not CC.Enabled then
				s.bonus.Text = ""
			elseif have == #s.entries then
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
		if CC.Enabled and state then
			text ..= string.format("   ·   ★ %d", Catalog.score(state.owned))
			if (state.streak or 0) > 0 then text ..= string.format("   ·   🔥 %d-day streak", state.streak) end
			if (state.bonus or 0) > 0 then text ..= string.format("   ·   +%d%% cash", math.floor(state.bonus * 100 + 0.5)) end
		end
		summary.Text = text
		-- Lot bar
		for _, b in lotButtons do b:Destroy() end
		table.clear(lotButtons)
		local x = 150
		for position, entry in entries do
			local price = state and state.lot and entry.collection and state.lot[entry.id]
			if price and not owned(entry) then
				local b = button(lotBar, entry.id, string.format("%s  %s", entry.spec.label, money(price)), x, 4, 118, 26, C.PanelLight, function()
					choose(position)
				end)
				b.TextSize = 11
				b.TextColor3 = rarityColor(entry)
				table.insert(lotButtons, b)
				x += 122
			end
		end
		lotBar.Visible = #lotButtons > 0
		scroll.Position = UDim2.fromOffset(14, if lotBar.Visible then 86 else 46)
		scroll.Size = UDim2.fromOffset(LEFT_W, H - (if lotBar.Visible then 100 else 60))
	end

	-- "NEW CAR" reveal: shown over the game, one fresh unlock at a time.
	local popup = UI.new("Frame", { Name = "NewCar", Size = UDim2.fromOffset(360, 300), AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.45), BackgroundColor3 = C.Ink, Visible = false, Active = true, ZIndex = 5, Parent = layer },
		{ UI.corner(16) })
	local popupStroke = UI.panel(popup, C.Warning)
	popupStroke.Thickness = 3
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
				scale.Scale = math.clamp(math.min((size.X - 24) / W, (size.Y - 58) / H), 0.35, 1.1)
				popupScale.Scale = math.clamp(math.min((size.X - 24) / 360, (size.Y - 58) / 300), 0.4, 1.1)
			end
			if panel.Visible then
				angle += dt * 0.35
				aim(camera, entries[index], angle, 0.34)
				local tick = math.floor(os.clock())
				if tick ~= lastTick then
					lastTick = tick
					update()
					refreshCard(entries[index])
					if state and state.lotEnds then
						lotText.Text = "TODAY'S LOT\nnew in " .. hoursLabel(state.lotEnds - (os.clock() - received))
					end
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

	local view = {}
	function view.state(legacyCash, legacyOwned, equipped, progress)
		cash, oldOwned, selected, state, received = legacyCash, legacyOwned, equipped, progress, os.clock()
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
				if entry then table.insert(queue, entry) end
			end
			freshSeen = math.max(freshSeen, #fresh)
			if not popup.Visible and #queue > 0 then showNext() end
		end
	end
	function view.visible(visible)
		if panel.Visible == visible then return end
		panel.Visible = visible
		if not visible then
			if model then model:Destroy(); model = nil end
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
	end
	return view
end

return GarageView
