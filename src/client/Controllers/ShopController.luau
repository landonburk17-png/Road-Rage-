--[[
	ShopController: the Sabotage Shop. Pick a target, pick a weapon, then pay with cash (earned
	in game), a token (free), revenge (free) or Robux. The server re-checks everything.
]]

local TweenService = game:GetService("TweenService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Catalog = require(Shared:WaitForChild("SabotageCatalog"))
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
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
local rows = {} -- [itemId] = { item, row, cooldown, revenge, token, cash?, robux? }
local headers = {} -- [kind] = TextLabel
local targetButtons = {}
local target: any = "Leader" -- "Leader" | "Ahead" | "Behind" | a UserId
local mode = "normal" -- "normal" | "revenge"
local busy = false
local pricesLoaded = false
local category = "All"
local categoryButtons = {}
local list, balanceLabel, panelScale
local KIND_COLORS = { Sabotage = C.Purple, Boost = C.Blue, Defense = Color3.fromRGB(0, 112, 108), Chaos = Color3.fromRGB(164, 65, 44) }

local function hud()
	return controllers.HudController
end

local function setTarget(value: any)
	target = value
	for key, button in targetButtons do
		local selected = key == value or (key == "Player" and typeof(value) == "number")
		button.BackgroundColor3 = if selected then C.Blue else C.PanelLight
	end
	local text
	if typeof(value) == "number" then
		local other = Players:GetPlayerByUserId(value)
		text = if other then other.DisplayName else "(left the game)"
	else
		text = TARGET_TEXT[value] or "?"
	end
	targetLabel.Text = "Target: " .. text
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

local function makeRow(item, parent: Instance, order: number)
	local row = UI.new("Frame", { Name = item.id, Size = UDim2.new(1, -10, 0, 152), BackgroundColor3 = KIND_COLORS[item.kind] or C.PanelLight, LayoutOrder = order, Parent = parent }, { UI.corner(10) })
	UI.panel(row, C.Good)
	local icon = UI.new("Frame", { Position = UDim2.fromOffset(10, 10), Size = UDim2.fromOffset(54, 54), BackgroundColor3 = C.Ink, BackgroundTransparency = 0.25, Parent = row }, { UI.corner(8) })
	UI.label({ Text = item.emoji, Size = UDim2.fromScale(1, 1), Parent = icon })
	UI.label({ Text = string.upper(item.name), Position = UDim2.fromOffset(74, 8), Size = UDim2.new(1, -84, 0, 26), TextXAlignment = Enum.TextXAlignment.Left, Parent = row })
	UI.label({
		Text = item.description
			.. (if item.maxRange then " Hits your 👤 pick, or the nearest driver in range." else "")
			.. (if item.blockable then " 🛡️ Insurance can block & reflect this." else ""),
		Position = UDim2.fromOffset(74, 38),
		Size = UDim2.new(1, -84, 0, 60),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 14,
		TextWrapped = true,
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Parent = row,
	})
	local buttons = UI.new("Frame", { AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -8, 1, -8), Size = UDim2.new(1, -16, 0, 42), BackgroundTransparency = 1, Parent = row }, {
		UI.new("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			HorizontalAlignment = Enum.HorizontalAlignment.Right,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})

	local r = { item = item, row = row }
	r.cooldown = UI.label({ Text = "", Size = UDim2.new(0.16, 0, 1, 0), LayoutOrder = 0, TextColor3 = C.Warning, Visible = false, Parent = buttons })
	r.revenge = UI.button({ Text = "😈 FREE", Size = UDim2.new(0.45, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(150, 30, 160), LayoutOrder = 1, Visible = false, Parent = buttons })
	r.token = UI.button({ Text = "🎟️", Size = UDim2.new(0.2, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(70, 90, 160), LayoutOrder = 2, Visible = false, Parent = buttons })
	r.revenge.Activated:Connect(function()
		buy(item, "revenge")
	end)
	r.token.Activated:Connect(function()
		buy(item, "token")
	end)
	if item.cashPrice then
		r.cash = UI.button({ Text = "$" .. item.cashPrice, Size = UDim2.new(0.28, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(40, 120, 60), LayoutOrder = 3, Parent = buttons })
		r.cash.Activated:Connect(function()
			buy(item, "cash")
		end)
	end
	if item.productId ~= 0 then
		r.robux = UI.button({ Text = "R$" .. item.robuxPrice, Size = UDim2.new(0.28, 0, 1, 0), BackgroundColor3 = C.Robux, LayoutOrder = 4, Parent = buttons })
		r.robux.Activated:Connect(function()
			buy(item, "robux")
		end)
	end
	rows[item.id] = r
end

local refresh

local function build()
	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 10, Parent = player:WaitForChild("PlayerGui") })
	panel = UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.95, 0, 0.85, 0),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0,
		Visible = false,
		Parent = gui,
	}, {
		UI.corner(16),
		UI.stroke(C.Good, 3),
		UI.new("UISizeConstraint", { MaxSize = Vector2.new(780, 720) }),
	})
	panelScale = UI.new("UIScale", { Scale = 1, Parent = panel })
	local header = UI.new("Frame", { Position = UDim2.fromOffset(8, 8), Size = UDim2.new(1, -16, 0, 58), BackgroundColor3 = C.Blue, Parent = panel }, { UI.corner(10) })
	title = UI.label({ Text = "💢 SABOTAGE SHOP", Position = UDim2.fromOffset(10, 2), Size = UDim2.new(1, -62, 0, 32), TextXAlignment = Enum.TextXAlignment.Left, Parent = header })
	balanceLabel = UI.label({ Text = "CASH / TOKENS / ROBUX", Position = UDim2.fromOffset(10, 34), Size = UDim2.new(1, -62, 0, 18), TextColor3 = C.Cash, TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, Parent = header })
	local close = UI.button({ Text = "✕", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 8), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = Color3.fromRGB(170, 40, 40), Parent = panel })
	close.Activated:Connect(function()
		Shop.close()
	end)

	-- Target picker.
	targetRow = UI.new("Frame", { Position = UDim2.fromOffset(12, 72), Size = UDim2.new(1, -24, 0, 62), BackgroundTransparency = 1, Parent = panel })
	targetLabel = UI.label({ Text = "", Size = UDim2.new(1, 0, 0, 20), TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, TextColor3 = C.Muted, Parent = targetRow })
	local buttonRow = UI.new("Frame", { Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 36), BackgroundTransparency = 1, Parent = targetRow }, {
		UI.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
	})
	for i, option in { { "Leader", "🏆 Leader" }, { "Ahead", "⬆️ Ahead" }, { "Behind", "⬇️ Behind" }, { "Player", "👤 Pick ▸" } } do
		local key, text = option[1], option[2]
		local button = UI.button({ Text = text, Size = UDim2.new(0.25, -5, 1, 0), LayoutOrder = i, Parent = buttonRow })
		targetButtons[key] = button
		button.Activated:Connect(function()
			if key == "Player" then
				cyclePlayer()
			else
				setTarget(key)
			end
		end)
	end

	-- Item list grouped by kind.
	local tabs = UI.new("Frame", { Position = UDim2.fromOffset(12, 142), Size = UDim2.new(1, -24, 0, 36), BackgroundTransparency = 1, Parent = panel }, { UI.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }) })
	for i, kind in { "All", "Sabotage", "Boost", "Defense", "Chaos" } do
		local button = UI.button({ Text = string.upper(kind), Size = UDim2.new(0.2, -4, 1, 0), LayoutOrder = i, Parent = tabs })
		categoryButtons[kind] = button
		button.Activated:Connect(function()
			category = kind
			list.CanvasPosition = Vector2.zero
			refresh()
		end)
	end
	list = UI.new("ScrollingFrame", {
		Position = UDim2.fromOffset(10, 188),
		Size = UDim2.new(1, -20, 1, -198),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		ScrollBarThickness = 6,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(),
		Parent = panel,
	}, {
		UI.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 6) }),
	})
	local order = 0
	for _, kind in Catalog.Kinds do
		order += 1
		headers[kind] = UI.label({ Text = KIND_TITLES[kind] or kind, Size = UDim2.new(1, -10, 0, 26), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Warning, LayoutOrder = order, Parent = list })
		for _, item in Catalog.Items do
			if item.kind == kind then
				order += 1
				makeRow(item, list, order)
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
	balanceLabel.Text = string.format("BALANCE  $%d", state.cash or 0)
	for kind, button in categoryButtons do
		button.Visible = not revengeMode
		button.BackgroundColor3 = if kind == category then C.Blue else C.PanelLight
	end
	for kind, header in headers do
		header.Visible = if revengeMode then kind == "Sabotage" else category == "All" or category == kind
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
			r.cash.BackgroundColor3 = if state.cash >= item.cashPrice then Color3.fromRGB(40, 120, 60) else Color3.fromRGB(70, 70, 70)
		end
		if r.robux then
			r.robux.Visible = not revengeMode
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
					r.robux.Text = "R$" .. info.PriceInRobux
				end
			end
		end
	end)
end

function Shop.open(newMode: string?)
	mode = newMode or "normal"
	local state = hud().state
	if mode == "revenge" and not (state and state.revenge) then
		mode = "normal"
	end
	category = "All"
	list.CanvasPosition = Vector2.zero
	panel.Visible = true
	panelScale.Scale = 0.96
	TweenService:Create(panelScale, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	loadPrices()
	refresh()
end

function Shop.close()
	panel.Visible = false
	mode = "normal"
end

function Shop.toggle()
	if panel.Visible then
		Shop.close()
	else
		Shop.open()
	end
end

function Shop.start(ctx)
	controllers = ctx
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
