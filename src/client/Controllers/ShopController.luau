--[[
	ShopController: the Sabotage Shop. Pick a target, pick a weapon, then pay with cash (earned
	in game), a token (free), revenge (free) or Robux. The server re-checks everything.

	While Config.Sabotage.ItemsEnabled is off (2026-12-10) the sabotage items aren't built: the SHOP
	is the ⚡ POWERS shop instead (Landon: "add the laser to the shop"), one card per power in
	CarCatalog (`power` rows, only the 🔫 Laser Blaster today). A power with a Bolts price
	(Config.Powers.<power>.BoltsPrice; the Laser: 500,000, Landon 2026-12-10) is bought with 🔩 Bolts
	through its own remote (POWER_REMOTE, LaserService "buy"); one without is the dealership's own
	purchase, the host's "buyCar" action (Garage.priceFor, the cash, Garage.purchased). Two taps either
	way, like the book. The card says OWNED once the garage holds a
	copy (Player attribute RoadRageLaserOwned, set by LaserService). The host menu's SHOP tile and the
	B key open it.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Catalog = require(Shared:WaitForChild("SabotageCatalog"))
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local Sfx = require(Shared:WaitForChild("Sfx")) -- the cash register / error sound for a buy
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors

local KIND_TITLES = {
	Sabotage = "😈 SABOTAGE",
	Boost = "🚀 BOOSTS",
	Defense = "🛡️ DEFENSE",
	Chaos = "🌪️ SERVER CHAOS",
}
local TARGET_TEXT = {
	Leader = "🏆 whoever is leading",
	Ahead = "⬆️ the driver ahead of you",
	Behind = "⬇️ the driver behind you",
}

local Shop = {}

local controllers = nil
local panel, title, targetRow, targetLabel = nil, nil, nil, nil
local rows = {} -- [itemId] = { item, row, cooldown, revenge, token, cash?, robux?, bundle? }
local headers = {} -- [kind] = TextLabel
local targetButtons = {}
local target: any = "Leader" -- "Leader" | "Ahead" | "Behind" | a UserId
local mode = "normal" -- "normal" | "revenge"
local busy = false
local pricesLoaded = false
local category = "All"
local categoryButtons = {}
local list, balanceLabel, backdrop
local sections = {} -- [kind] = the grid frame holding that kind's cards
local KIND_COLORS = { Sabotage = C.Purple, Boost = C.Blue, Defense = C.Teal, Chaos = C.Orange }
-- Phones get a tighter header so more of the item grid fits on a short landscape screen.
local LAYOUT = if UI.isTouch
	then { title = 10, titleSize = 26, target = 50, targetBar = 0, targetHeight = 38, tabs = 94, tabHeight = 36, list = 138, card = 132 }
	else { title = 14, titleSize = 34, target = 62, targetBar = 22, targetHeight = 42, tabs = 134, tabHeight = 40, list = 184, card = 142 }
local CASH_ON = UI.darken(C.Cash, 0.3)
local BOLTS_ICON = (Config.Economy.Bolts and Config.Economy.Bolts.Icon) or "🔩"
local CASH_OFF = UI.darken(C.Steel, 0.25)
local UNSELECTED = C.PanelLight

local function hud()
	return controllers.HudController
end

local function setTarget(value: any)
	target = value
	for key, button in targetButtons do
		local selected = key == value or (key == "Player" and typeof(value) == "number")
		button.BackgroundColor3 = if selected then C.Accent else UNSELECTED
		button.TextColor3 = if selected then C.Ink else C.Text
	end
	local text
	if typeof(value) == "number" then
		local other = Players:GetPlayerByUserId(value)
		text = if other then other.DisplayName else "(left the game)"
	else
		text = TARGET_TEXT[value] or "?"
	end
	targetLabel.Text = "TARGET  ·  " .. text
	-- Phones hide the target line, so the pick button itself names who you picked.
	if targetButtons.Player then
		targetButtons.Player.Text = if typeof(value) == "number" then "👤 " .. text else "👤 Pick"
	end
end

local function cyclePlayer()
	local others = {}
	for _, other in Players:GetPlayers() do
		if other ~= player then
			table.insert(others, other)
		end
	end
	if #others == 0 then
		hud().toast("Nobody else is here yet - invite a friend to sabotage 😈")
		return
	end
	local index = 0
	for i, other in others do
		if other.UserId == target then
			index = i
		end
	end
	setTarget(others[index % #others + 1].UserId)
end

local function buy(item, payWith: string)
	if busy then
		return
	end
	busy = true
	local sendTarget = if item.target == "Player" and mode ~= "revenge" then target else nil
	local ok, result = pcall(function()
		return Remotes.func("BuyItem"):InvokeServer(item.id, sendTarget, payWith)
	end)
	busy = false
	if not ok or type(result) ~= "table" then
		hud().toast("Shop hiccup - try again", C.Warning)
		return
	end
	if result.message ~= "prompt" then
		hud().toast((if result.ok then "✅ " else "❌ ") .. tostring(result.message), if result.ok then C.Cash else C.Warning)
		Sfx.play(if result.ok then "Buy" else "Error")
	end
	if result.ok and mode == "revenge" then
		Shop.close()
	end
end

-- Ported CHAOS items stay hidden until the economies are merged and the host has hooked in.
local function available(item, state): boolean
	if item.mergedOnly and not Config.Economy.Unified then
		return false
	end
	if item.needsHost and not (state and state.hostLinked) then
		return false
	end
	return true
end

-- One item card: kind-colored icon tile, name, description, and the ways to pay.
local function makeRow(item, parent: Instance, order: number)
	local kindColor = KIND_COLORS[item.kind] or C.Steel
	local row = UI.new("Frame", {
		Name = item.id,
		BackgroundColor3 = C.PanelLight,
		BackgroundTransparency = 0.2,
		LayoutOrder = order,
		Parent = parent,
	}, { UI.corner(UI.Radius.L) })
	UI.panel(row, kindColor)
	local icon = UI.new("Frame", {
		Position = UDim2.fromOffset(12, 12),
		Size = UDim2.fromOffset(52, 52),
		BackgroundColor3 = kindColor,
		Parent = row,
	}, { UI.corner(UI.Radius.M), UI.shade(0.35), UI.stroke(C.Ink, 2, 0.2) })
	UI.label({ Text = item.emoji, AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(0.72, 0.72), Parent = icon })
	UI.label({
		Text = string.upper(item.name),
		Position = UDim2.fromOffset(76, 12),
		Size = UDim2.new(1, -88, 0, 22),
		TextScaled = false,
		TextSize = 19,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = row,
	})
	UI.label({
		Text = item.description
			.. (if item.maxRange then " Hits your 👤 pick, or the nearest driver in range." else "")
			.. (if item.blockable then " 🛡️ Insurance can block & reflect this." else ""),
		Position = UDim2.fromOffset(76, 36),
		Size = UDim2.new(1, -88, 0, 54),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 14,
		TextWrapped = true,
		TextTruncate = Enum.TextTruncate.AtEnd,
		TextColor3 = C.Muted,
		Font = UI.LightFont,
		Parent = row,
	})
	local buttons = UI.new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -10, 1, -10), Size = UDim2.new(1, -20, 0, 38), BackgroundTransparency = 1, Parent = row }, {
		UI.list(Enum.FillDirection.Horizontal, 6, {
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		}),
	})

	local function payButton(text: string, width: number, color: Color3, layoutOrder: number, visible: boolean?): TextButton
		local button = UI.button({
			Text = text,
			Size = UDim2.new(width, 0, 1, 0),
			BackgroundColor3 = color,
			TextScaled = false,
			TextSize = 19,
			LayoutOrder = layoutOrder,
			Visible = visible ~= false,
			Parent = buttons,
		})
		button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
		return button
	end

	local r = { item = item, row = row }
	r.cooldown = UI.chip({ Text = "", Size = UDim2.fromOffset(0, 26), TextSize = 14, TextColor3 = C.Accent, LayoutOrder = 0, Visible = false, Parent = buttons })
	r.revenge = payButton("😈 FREE", 0.45, C.Revenge, 1, false)
	r.token = payButton("🎟️", 0.2, C.Blue, 2, false)
	r.revenge.Activated:Connect(function()
		buy(item, "revenge")
	end)
	r.token.Activated:Connect(function()
		buy(item, "token")
	end)
	if item.cashPrice then
		r.cash = payButton("$" .. item.cashPrice, 0.3, CASH_ON, 3)
		r.cash.Activated:Connect(function()
			buy(item, "cash")
		end)
	end
	if item.productId ~= 0 then
		-- Robux is the secondary, darker button, so it never looks like the earned-cash price.
		r.robux = payButton("R$ " .. item.robuxPrice, 0.3, UI.darken(C.Robux, 0.55), 4)
		r.robux.TextColor3 = UI.lighten(C.Robux, 0.55)
		r.robux:FindFirstChildOfClass("UIStroke").Color = C.Robux
		r.robux.Activated:Connect(function()
			buy(item, "robux")
		end)
	end
	-- A Robux bundle (Config.Sabotage.Bundles): several at once, e.g. Insurance x5. Hidden at id 0.
	local bundle = Config.Sabotage.Bundles and Config.Sabotage.Bundles[item.id]
	if bundle and bundle.productId > 0 then
		r.bundle = payButton("", 0.34, UI.darken(C.Robux, 0.55), 5)
		r.bundle.TextColor3 = UI.lighten(C.Robux, 0.55)
		r.bundle:FindFirstChildOfClass("UIStroke").Color = C.Robux
		r.bundleCount, r.bundleProduct = bundle.Count, bundle.productId
		r.bundle.Text = string.format("%dx R$ %d", bundle.Count, bundle.RobuxPrice)
		r.bundle.Activated:Connect(function()
			buy(item, "bundle")
		end)
	end
	rows[item.id] = r
end

local refresh

-- A row of pill buttons that behaves like one segmented control.
local function segmented(parent: Instance, position: UDim2, height: number): Frame
	local bar = UI.new("Frame", {
		Position = position,
		Size = UDim2.new(1, -36, 0, height),
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.45,
		Parent = parent,
	}, { UI.round(), UI.padding(4), UI.list(Enum.FillDirection.Horizontal, 4) })
	return bar
end

local function segment(bar: Frame, text: string, share: number, order: number): TextButton
	local button = UI.button({
		Text = text,
		Size = UDim2.new(share, -4, 1, 0),
		BackgroundColor3 = UNSELECTED,
		TextScaled = false,
		TextSize = 16,
		TextTruncate = Enum.TextTruncate.AtEnd,
		LayoutOrder = order,
		Parent = bar,
	})
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6), Parent = button })
	button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	button:FindFirstChildOfClass("UIStroke").Transparency = 0.6
	return button
end

local function build()
	-- IgnoreGuiInset: the dimmed backdrop also covers the strip under Roblox's top bar.
	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 25, Parent = player:WaitForChild("PlayerGui") }) -- over the collection book (20), under the lobby (30)
	local root = UI.canvas(gui)
	backdrop = UI.backdrop(root, function()
		Shop.close()
	end)
	panel = UI.new("Frame", {
		Name = "Shop",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.94, 0, 0.88, 0),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.03,
		Visible = false,
		Active = true, -- taps on the panel don't fall through to the backdrop's close
		Parent = root,
	}, {
		UI.corner(UI.Radius.XL),
		UI.new("UISizeConstraint", { MaxSize = Vector2.new(860, 720) }),
	})
	UI.panel(panel, C.Purple)

	-- Header: title, balance chip, close.
	title = UI.label({
		Text = "💢 SABOTAGE SHOP",
		Position = UDim2.fromOffset(20, LAYOUT.title),
		Size = UDim2.new(1, -230, 0, 38),
		TextScaled = false,
		TextSize = LAYOUT.titleSize,
		Font = UI.DisplayFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Parent = panel,
	})
	UI.textStroke(title, 2.5, 0)
	balanceLabel = UI.chip({
		Text = "$0",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -66, 0, 18),
		Size = UDim2.fromOffset(0, 32),
		TextSize = 19,
		TextColor3 = C.Cash,
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.3,
		Parent = panel,
	})
	UI.stroke(C.Cash, 1.5, 0.5).Parent = balanceLabel
	-- A plain X: Roblox's fonts have no ✕ or ▸ glyph (they show as an empty box).
	local close = UI.button({ Text = "X", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -16, 0, 16), Size = UDim2.fromOffset(38, 38), TextScaled = false, TextSize = 20, Font = UI.DisplayFont, BackgroundColor3 = C.Rage, Parent = panel })
	close:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	close.Activated:Connect(function()
		Shop.close()
	end)

	-- Target picker.
	targetRow = UI.new("Frame", { Position = UDim2.fromOffset(0, LAYOUT.target), Size = UDim2.new(1, 0, 0, LAYOUT.targetBar + LAYOUT.targetHeight), BackgroundTransparency = 1, Parent = panel })
	targetLabel = UI.label({ Text = "", Position = UDim2.fromOffset(22, 0), Size = UDim2.new(1, -44, 0, 18), TextScaled = false, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, TextColor3 = C.Muted, Visible = not UI.isTouch, Parent = targetRow })
	local targetBar = segmented(targetRow, UDim2.fromOffset(18, LAYOUT.targetBar), LAYOUT.targetHeight)
	for i, option in { { "Leader", "🏆 Leader" }, { "Ahead", "⬆️ Ahead" }, { "Behind", "⬇️ Behind" }, { "Player", "👤 Pick" } } do
		local key, text = option[1], option[2]
		local button = segment(targetBar, text, 0.25, i)
		targetButtons[key] = button
		button.Activated:Connect(function()
			if key == "Player" then
				cyclePlayer()
			else
				setTarget(key)
			end
		end)
	end

	-- Category tabs.
	local tabs = segmented(panel, UDim2.fromOffset(18, LAYOUT.tabs), LAYOUT.tabHeight)
	for i, kind in { "All", "Sabotage", "Boost", "Defense", "Chaos" } do
		local button = segment(tabs, string.upper(kind), 0.2, i)
		categoryButtons[kind] = button
		button.Activated:Connect(function()
			category = kind
			list.CanvasPosition = Vector2.zero
			refresh()
		end)
	end

	-- Items: a section per kind (title + a two-column grid of cards).
	list = UI.new("ScrollingFrame", {
		Position = UDim2.fromOffset(12, LAYOUT.list),
		Size = UDim2.new(1, -24, 1, -(LAYOUT.list + 10)),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = C.Muted,
		ScrollBarImageTransparency = 0.4,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		Parent = panel,
	}, {
		UI.list(Enum.FillDirection.Vertical, 8),
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 12), PaddingBottom = UDim.new(0, 10) }),
	})
	local order = 0
	for _, kind in Catalog.Kinds do
		order += 1
		headers[kind] = UI.label({
			Text = KIND_TITLES[kind] or kind,
			Size = UDim2.new(1, 0, 0, 30),
			TextScaled = false,
			TextSize = 20,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextYAlignment = Enum.TextYAlignment.Bottom,
			TextColor3 = UI.lighten(KIND_COLORS[kind] or C.Accent, 0.35),
			LayoutOrder = order,
			Parent = list,
		})
		order += 1
		local grid = UI.new("Frame", {
			Name = kind,
			Size = UDim2.fromScale(1, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			LayoutOrder = order,
			Parent = list,
		}, {
			UI.new("UIGridLayout", {
				CellSize = UDim2.new(0.5, -5, 0, LAYOUT.card),
				CellPadding = UDim2.fromOffset(10, 10),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}),
		})
		sections[kind] = grid
		local itemOrder = 0
		for _, item in Catalog.Items do
			if item.kind == kind then
				itemOrder += 1
				makeRow(item, grid, itemOrder)
			end
		end
	end
	setTarget("Leader")
end

refresh = function()
	local state = hud().state
	if not panel or not panel.Visible or not state then
		return
	end
	local revenge = state.revenge
	if mode == "revenge" and not revenge then
		mode = "normal" -- it expired while the shop was open
	end
	local revengeMode = mode == "revenge"
	title.Text = if revengeMode then string.format("😈 REVENGE on %s (%ds)", revenge.attackerName, revenge.seconds) else "💢 SABOTAGE SHOP"
	targetRow.Visible = not revengeMode
	-- Revenge has no target or tabs, so the items move up into their space.
	local listTop = if revengeMode then LAYOUT.target else LAYOUT.list
	list.Position = UDim2.fromOffset(12, listTop)
	list.Size = UDim2.new(1, -24, 1, -(listTop + 10))
	-- Two currencies: items are paid in 🔩 Bolts (state.bolts); before the split, in cash.
	local bolts = state.twoWallets == true
	local wallet = if bolts then (state.bolts or 0) else (state.cash or 0)
	balanceLabel.Text = if bolts then string.format("%s %d", BOLTS_ICON, wallet) else string.format("💵 $%d", wallet)
	for kind, button in categoryButtons do
		button.Visible = not revengeMode
		local selected = kind == category
		button.BackgroundColor3 = if selected then (KIND_COLORS[kind] or C.Accent) else UNSELECTED
		button.TextColor3 = if selected and kind == "All" then C.Ink else C.Text
	end
	if categoryButtons.All then
		categoryButtons.All.Parent.Visible = not revengeMode
	end
	for kind, header in headers do
		local shown = if revengeMode then kind == "Sabotage" else category == "All" or category == kind
		header.Visible = shown
		sections[kind].Visible = shown
	end
	for id, r in rows do
		local item = r.item
		r.row.Visible = (if revengeMode then item.revengeAllowed == true else category == "All" or category == item.kind) and available(item, state)
		local cooldown = state.cooldowns and state.cooldowns[id]
		r.cooldown.Visible = cooldown ~= nil
		r.cooldown.Text = if cooldown then cooldown .. "s" else ""
		local tokens = (state.tokens and state.tokens[id]) or 0
		r.token.Visible = not revengeMode and tokens > 0
		r.token.Text = "🎟️" .. tokens
		r.revenge.Visible = revengeMode
		if r.cash then
			r.cash.Visible = not revengeMode
			r.cash.Text = if bolts then BOLTS_ICON .. " " .. item.cashPrice else "$" .. item.cashPrice
			r.cash.BackgroundColor3 = if wallet >= item.cashPrice then CASH_ON else CASH_OFF
		end
		if r.robux then
			r.robux.Visible = not revengeMode
		end
		if r.bundle then
			r.bundle.Visible = not revengeMode
		end
	end
end

-- Show the real (possibly regional) Robux price once the shop is first opened.
local function loadPrices()
	if pricesLoaded then
		return
	end
	pricesLoaded = true
	task.spawn(function()
		for _, r in rows do
			if r.robux then
				local ok, info = pcall(function()
					return MarketplaceService:GetProductInfo(r.item.productId, Enum.InfoType.Product)
				end)
				if ok and type(info) == "table" and info.PriceInRobux then
					r.robux.Text = "R$ " .. info.PriceInRobux
				end
			end
			if r.bundle then
				local ok, info = pcall(function()
					return MarketplaceService:GetProductInfo(r.bundleProduct, Enum.InfoType.Product)
				end)
				if ok and type(info) == "table" and info.PriceInRobux then
					r.bundle.Text = string.format("%dx R$ %d", r.bundleCount, info.PriceInRobux)
				end
			end
		end
	end)
end

-- ⚡ The powers shop (sabotage items off) ---------------------------------------------------------
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local POWER_TEXT = {
	Laser = "Point at any car in range, NPC or player, and blow it up. No ammo, just a short cooldown. Also drops from crates as a Legendary, and you can trade it.",
}
local POWER_OWNED = { Laser = "RoadRageLaserOwned" } -- the Player attribute LaserService keeps
local POWER_REMOTE = { Laser = "Laser" } -- the remote whose ("buy") sells a power for Bolts
local powerCards = {} -- { { car, buy, status } }
local confirming: string? = nil
local confirmAt = 0

local function hostCash(): number
	local cash = player:GetAttribute("RoadRageHostCash")
	return if typeof(cash) == "number" then cash else 0
end

local function commas(n: number): string
	local text = tostring(math.floor(n))
	local changed = 1
	while changed > 0 do
		text, changed = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
	end
	return text
end

local function money(n: number): string
	return "$" .. commas(n)
end

-- 🔩 Bolts: the HUD's state packet carries them (StateService `bolts`).
local function boltsBalance(): number
	local state = hud() and hud().state
	local value = state and state.bolts
	return if typeof(value) == "number" then value else 0
end

-- How a power is paid for: its Bolts price (Config.Powers) or the dealership's cash price.
-- Returns (price or nil, "bolts" | "cash").
local function powerPrice(car): (number?, string)
	local settings = Config.Powers[car.power]
	local bolts = settings and settings.BoltsPrice
	if typeof(bolts) == "number" and bolts > 0 and POWER_REMOTE[car.power] then
		return bolts, "bolts"
	end
	return car.price, "cash"
end

local function anyBoltsPower(): boolean
	for _, card in powerCards do
		local _, currency = powerPrice(card.car)
		if currency == "bolts" then
			return true
		end
	end
	return false
end

local function refreshPowers()
	if balanceLabel then
		local inBolts = anyBoltsPower()
		balanceLabel.Text = if inBolts then BOLTS_ICON .. " " .. commas(boltsBalance()) else money(hostCash())
		balanceLabel.TextColor3 = if inBolts then C.Text else C.Cash
	end
	for _, card in powerCards do
		local car = card.car
		local owned = player:GetAttribute(POWER_OWNED[car.power] or "") == true
		local price, currency = powerPrice(car)
		local wallet = if currency == "bolts" then boltsBalance() else hostCash()
		local function show(n: number): string
			return if currency == "bolts" then BOLTS_ICON .. " " .. commas(n) else money(n)
		end
		if owned then
			card.buy.Text = "✅ OWNED"
			card.buy.BackgroundColor3 = C.PanelLight
			card.buy.AutoButtonColor = false
			card.status.Text = if UI.isTouch then "Tap 🔫 LASER on the road to use it" else "Press " .. Config.Powers.Laser.Key.Name .. " or 🔫 LASER on the road to use it"
		elseif not price then
			card.buy.Text = "CRATES ONLY"
			card.buy.BackgroundColor3 = C.PanelLight
			card.status.Text = ""
		else
			local short = wallet < price
			local asking = not short and confirming == car.id and os.clock() < confirmAt
			card.buy.Text = if short then "NEED " .. show(price - wallet) .. " MORE" elseif asking then "TAP AGAIN: " .. show(price) else "BUY  " .. show(price)
			card.buy.BackgroundColor3 = if short then C.PanelLight elseif asking then C.Rage else UI.darken(if currency == "bolts" then C.Steel else C.Cash, 0.3)
			card.buy.AutoButtonColor = not short
			card.status.Text = if currency == "bolts" then BOLTS_ICON .. " Bolts from driving. Yours for good." else "💵 Cash. Yours for good."
		end
	end
end

local function buildPowers()
	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 25, Parent = player:WaitForChild("PlayerGui") })
	local root = UI.canvas(gui)
	backdrop = UI.backdrop(root, function()
		Shop.close()
	end)
	local touch = UI.isTouch
	local cardH = if touch then 150 else 176
	local powers = {}
	for _, car in CarCatalog.order do
		if car.power then
			table.insert(powers, car)
		end
	end
	local headH = if touch then 54 else 66
	panel = UI.glass({
		Name = "Shop",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(if touch then 460 else 560, headH + math.max(1, #powers) * (cardH + 10) + 12),
		Visible = false,
		Active = true,
		Parent = root,
	}, C.Purple)
	title = UI.label({ Text = "⚡ POWERS", Position = UDim2.fromOffset(18, if touch then 10 else 14), Size = UDim2.new(1, -200, 0, if touch then 30 else 38), TextScaled = false, TextSize = if touch then 24 else 32, Font = UI.DisplayFont, TextXAlignment = Enum.TextXAlignment.Left, Parent = panel })
	UI.textStroke(title, 2.5, 0)
	balanceLabel = UI.chip({ Text = "$0", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -62, 0, if touch then 12 else 18), Size = UDim2.fromOffset(0, 30), TextSize = 17, TextColor3 = C.Cash, BackgroundColor3 = C.Ink, BackgroundTransparency = 0.3, Parent = panel })
	UI.stroke(C.Cash, 1.5, 0.5).Parent = balanceLabel
	local close = UI.button({ Text = "X", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, if touch then 10 else 14), Size = UDim2.fromOffset(36, 36), TextScaled = false, TextSize = 19, Font = UI.DisplayFont, BackgroundColor3 = C.Rage, Parent = panel })
	close:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	close.Activated:Connect(function()
		Shop.close()
	end)
	for index, car in powers do
		local rarity = CarCatalog.rarities[car.rarity]
		local tint = if rarity then rarity.color else C.Accent
		local card = UI.new("Frame", { Position = UDim2.fromOffset(12, headH + (index - 1) * (cardH + 10)), Size = UDim2.new(1, -24, 0, cardH), BackgroundColor3 = C.PanelLight, BackgroundTransparency = 0.25, Parent = panel }, { UI.corner(UI.Radius.M), UI.stroke(tint, 1.5, 0.35) })
		-- The item itself, slowly turning (CarBody draws a power as its item).
		local viewSize = cardH - 16
		local view = UI.new("ViewportFrame", { Position = UDim2.fromOffset(8, 8), Size = UDim2.fromOffset(viewSize, viewSize), BackgroundColor3 = UI.darken(tint, 0.82), BorderSizePixel = 0, Ambient = Color3.fromRGB(190, 196, 220), LightColor = Color3.fromRGB(255, 245, 224), LightDirection = Vector3.new(-1, -1, -0.6), Parent = card }, { UI.corner(10) })
		local camera = Instance.new("Camera")
		camera.FieldOfView = 30
		camera.Parent = view
		view.CurrentCamera = camera
		local model = Instance.new("Model")
		CarBody.build(model, car)
		model.Parent = view
		task.spawn(function()
			local angle = 0.6
			while view.Parent do
				if panel.Visible then
					angle += 0.02
					camera.CFrame = CFrame.lookAt(Vector3.new(math.sin(angle) * 15, 5, -math.cos(angle) * 15), Vector3.new(0, 0.9, -0.2))
				end
				task.wait(1 / 30)
			end
		end)
		camera.CFrame = CFrame.lookAt(Vector3.new(math.sin(0.6) * 15, 5, -math.cos(0.6) * 15), Vector3.new(0, 0.9, -0.2))
		local x = viewSize + 20
		local name = UI.label({ Text = "🔫 " .. string.upper(car.label), Position = UDim2.fromOffset(x, 10), Size = UDim2.new(1, -x - 10, 0, if touch then 22 else 26), TextScaled = false, TextSize = if touch then 18 else 22, Font = UI.DisplayFont, TextXAlignment = Enum.TextXAlignment.Left, Parent = card })
		UI.textStroke(name, 2, 0.2)
		UI.label({ Text = string.upper(car.rarity) .. "  ·  POWER", Position = UDim2.fromOffset(x, if touch then 32 else 38), Size = UDim2.new(1, -x - 10, 0, 14), TextScaled = false, TextSize = if touch then 11 else 13, Font = UI.Font, TextColor3 = tint, TextXAlignment = Enum.TextXAlignment.Left, Parent = card })
		UI.label({ Text = POWER_TEXT[car.power] or "", Position = UDim2.fromOffset(x, if touch then 48 else 56), Size = UDim2.new(1, -x - 10, 0, if touch then 46 else 56), TextScaled = false, TextSize = if touch then 11 else 13, TextWrapped = true, Font = UI.BodyFont, TextColor3 = C.Muted, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, Parent = card })
		local status = UI.label({ Text = "", Position = UDim2.new(0, x, 1, if touch then -54 else -62), Size = UDim2.new(1, -x - 10, 0, 14), TextScaled = false, TextSize = if touch then 10 else 12, Font = UI.BodyFont, TextColor3 = C.Text, TextXAlignment = Enum.TextXAlignment.Left, Parent = card })
		local buy = UI.button({ Text = "", AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, x, 1, -10), Size = UDim2.new(1, -x - 10, 0, if touch then 34 else 40), TextScaled = false, TextSize = if touch then 15 else 18, Font = UI.Font, BackgroundColor3 = C.Cash, Parent = card })
		buy:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
		buy.Activated:Connect(function()
			local price, currency = powerPrice(car)
			local wallet = if currency == "bolts" then boltsBalance() else hostCash()
			if player:GetAttribute(POWER_OWNED[car.power] or "") == true or not price or wallet < price then
				return
			end
			-- A big spend takes two taps, as in the book. The server re-checks the price and wallet.
			if confirming == car.id and os.clock() < confirmAt then
				confirming = nil
				if currency == "bolts" then
					Remotes.event(POWER_REMOTE[car.power]):FireServer("buy")
				else
					local remote = ReplicatedStorage:FindFirstChild("RoadRageEvent")
					if remote and remote:IsA("RemoteEvent") then
						remote:FireServer("buyCar", car.id)
					end
				end
			else
				confirming, confirmAt = car.id, os.clock() + 4
			end
			refreshPowers()
		end)
		table.insert(powerCards, { car = car, buy = buy, status = status })
		local attribute = POWER_OWNED[car.power]
		if attribute then
			player:GetAttributeChangedSignal(attribute):Connect(refreshPowers)
		end
	end
	player:GetAttributeChangedSignal("RoadRageHostCash"):Connect(refreshPowers)
	-- The Bolts balance arrives in the HUD's state packet.
	Remotes.event("State").OnClientEvent:Connect(function()
		if panel and panel.Visible then
			refreshPowers()
		end
	end)
	-- The "tap again" window runs out on its own.
	task.spawn(function()
		while panel.Parent do
			task.wait(0.5)
			if confirming and os.clock() >= confirmAt and panel.Visible then
				confirming = nil
				refreshPowers()
			end
		end
	end)
end

-- `startCategory` ("Boost", "Sabotage"...) opens on that tab; the tutorial opens on Boost so the
-- free Nitro is in view.
function Shop.open(newMode: string?, startCategory: string?)
	if not panel then
		return
	end
	if not Config.Sabotage.ItemsEnabled then
		confirming = nil
		UI.openModal(panel, backdrop)
		refreshPowers()
		return
	end
	mode = newMode or "normal"
	local state = hud().state
	if mode == "revenge" and not (state and state.revenge) then
		mode = "normal"
	end
	category = if startCategory and categoryButtons[startCategory] then startCategory else "All"
	list.CanvasPosition = Vector2.zero
	UI.openModal(panel, backdrop)
	loadPrices()
	refresh()
end

function Shop.close()
	if not panel then
		return
	end
	UI.closeModal(panel, backdrop)
	mode = "normal"
end

function Shop.isOpen(): boolean
	return panel ~= nil and panel.Visible
end

function Shop.toggle()
	if not panel then
		return
	end
	if panel.Visible then
		Shop.close()
	else
		Shop.open()
	end
end

-- Items off: the host HUD's menu bar still makes a SHOP tile (host/RoadRageClient), which would only
-- say "Shop is still loading...". Its ScreenGui survives respawns, but watch for it being rebuilt.
local function removeHostShopTile()
	local playerGui = player:WaitForChild("PlayerGui")
	local function fromHud(hud: Instance)
		if hud.Name ~= "RoadRageHUD" then
			return
		end
		local dock = hud:WaitForChild("Dock", 30)
		if not dock then
			return
		end
		local function drop(child: Instance)
			if child.Name == "SHOP" and child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		for _, child in dock:GetChildren() do
			drop(child)
		end
		dock.ChildAdded:Connect(drop)
	end
	playerGui.ChildAdded:Connect(fromHud)
	for _, child in playerGui:GetChildren() do
		task.spawn(fromHud, child)
	end
end

function Shop.start(ctx)
	controllers = ctx
	if not Config.Sabotage.ItemsEnabled then
		-- The powers shop takes the SHOP's place (the host's tile and B open it), unless there are no
		-- powers at all: then there is nothing to sell and the tile goes.
		local anyPower = false
		for _, car in CarCatalog.order do
			anyPower = anyPower or car.power ~= nil
		end
		if not anyPower then
			removeHostShopTile()
			return
		end
		buildPowers()
		local openEvent = Instance.new("BindableEvent")
		openEvent.Name = "RoadRageOpenShop"
		openEvent.Event:Connect(function()
			Shop.toggle()
		end)
		openEvent.Parent = player
		return
	end
	build()
	-- The host game's dock button (SHOP, formerly CHAOS) opens this shop by firing this event:
	--   Players.LocalPlayer:WaitForChild("RoadRageOpenShop"):Fire()
	local openEvent = Instance.new("BindableEvent")
	openEvent.Name = "RoadRageOpenShop"
	openEvent.Event:Connect(function()
		Shop.toggle()
	end)
	openEvent.Parent = player
	Remotes.event("State").OnClientEvent:Connect(refresh)
	Players.PlayerRemoving:Connect(function(left)
		if left.UserId == target then
			setTarget("Leader")
		end
	end)
end

return Shop
