--[[
	PowersShopView: the 🎒 ITEMS menu ("powers" in the code), drawn like the car collection book
	(GarageView) so the two read as one game (Landon 2026-12-10: "make the shop look more like the car
	collection UI", then "change powers to items, and make the UI menu look more organized like the car
	collection").

	Same 680 x 430 book, same pieces: the display-font title with a summary line and a thin gold bar
	(how many items you own), the book's tabs (🎒 ITEMS and 🚨 BOOSTS: blue, with an amber bar under the
	open one) and, beside them, your two equipped slots: ITEM (the one item on your HUD) and BOOST (your
	F key). Each tab is a grid of cards with a rarity glow behind a turning model, the name in its
	rarity colour and a rarity strip along the bottom; on the right, a showroom stage in the selected
	card's rarity colour with the thing turning on it, its name, rarity line, numbers, what it does, how
	else to get it, and one big button. Switching tabs only flips which grid is visible.

	ITEMS: one card per CarCatalog `power` row, so a new item shows up by itself. An item is bought with
	🔩 Bolts when Config.Powers.<power>.BoltsPrice is set (its service's ("buy") remote, POWERS below),
	otherwise with cash through the host's "buyCar" (the dealership's own purchase). Two taps either way.
	OWNED comes from the Player attribute each item's service keeps (POWERS[power].owned). Only one item
	is on your HUD at a time, and EQUIP here is the only place to change it (PowerLoadout on the server,
	PowerSlot.equip here). An item you may use (its service's `RoadRage<Power>` attribute) gets EQUIP
	instead of BUY, or beside BUY in Studio, where everyone may use every item without owning it. On the
	road a swap waits Config.Powers.Slot.SwapCooldown; the button counts it down.

	BOOSTS (Landon 2026-12-10: "make the F button boost different items"): one card per
	Config.Boosts.Order entry. A boost is what F does (JamService's Drive Away: the lane ahead parts and
	you get a shove, then a recharge). The first is the 🚨 Used Police Siren, free for every driver
	(Landon picked that on a card). EQUIP sends ("boost", name) on PowerEquip; the server (PowerLoadout)
	checks it and sets the Player attribute RoadRageBoost. No swap wait for boosts yet.

	Nothing here decides a purchase or an equip: the server re-checks everything.

	ShopController makes it (PowersShopView.new) and opens / closes `panel` with its backdrop.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local UI = require(script.Parent:WaitForChild("UI"))
local PowerSlot = require(script.Parent:WaitForChild("PowerSlot"))

local player = Players.LocalPlayer
local C = UI.Colors
local BOLTS_ICON = (Config.Economy.Bolts and Config.Economy.Bolts.Icon) or "🔩"

local W, H = 680, 430
local TOP = 82 -- below the tabs (y 44..72), as in the book
local LEFT_X, LEFT_W = 14, 396
local RIGHT_X, RIGHT_W = 422, 244
local CARD_W, CARD_H = 192, 138
local MAX_SCALE = 1.5
local TAB_W, TAB_STEP = 120, 124
local BOOSTS = Config.Boosts or { Order = {} }
local JAM = Config.Jam
local BOOST_KEY = (Config.Controls and Config.Controls.DriveAway and Config.Controls.DriveAway.Name) or "F"
local SIREN_RED, SIREN_BLUE = Color3.fromRGB(255, 50, 50), Color3.fromRGB(50, 110, 255)

-- What the menu knows about each item (code name: power): its icon, the HUD button it is used with, the Player
-- attribute that says you own one, the remote that sells it for Bolts, its numbers and its blurb.
local POWERS = {
	Laser = {
		icon = "🔫",
		button = "LASER",
		owned = "RoadRageLaserOwned",
		remote = "Laser",
		blurb = "Point at any car in range, NPC or player, and blow it up. No ammo, just a short cooldown.",
		stats = function(s)
			return string.format("RANGE %g studs  ·  COOLDOWN %g s", s.Range, s.Cooldown)
		end,
	},
	Bomb = {
		icon = "💣",
		button = "BOMB",
		owned = "RoadRageBombOwned",
		remote = "Bomb",
		blurb = "Throw it anywhere you click. It ticks and flashes red, then blows up every car near it, NPC or player. Drivers see the ring and can floor it.",
		stats = function(s)
			return string.format("BLAST %g studs  ·  FUSE %g s  ·  COOLDOWN %g s", s.Radius, s.FuseTime, s.Cooldown)
		end,
	},
	Oil = {
		icon = "🛢️",
		button = "OIL",
		owned = "RoadRageOilOwned",
		remote = "Oil",
		blurb = "Drops a slick behind your car. Cars on the edge slide and carry on; cars that hit the black middle get flung and blow up. Tap 👀 LOOK to watch.",
		stats = function(s)
			return string.format("PUDDLE %g studs  ·  LASTS %g s  ·  COOLDOWN %g s", s.Radius, s.Lifetime, s.Cooldown)
		end,
	},
	Shield = {
		icon = "🛡️",
		button = "FIELD",
		owned = "RoadRageShieldOwned",
		remote = "Shield",
		blurb = string.format(
			"While it's on, no item can touch you. A tap covers you for %g minutes and can't be topped up: tap again once it runs out. Equipping another item turns it off.",
			(Config.Powers.Shield and Config.Powers.Shield.Duration or 300) / 60
		),
		stats = function(s)
			return string.format("%g MIN OF COVER, THEN RE-TAP  ·  NOT FOR %g s AFTER YOU ATTACK", s.Duration / 60, s.AttackLockout)
		end,
	},
}

-- What the menu knows about each boost beyond Config.Boosts (its label, icon, button, rarity, Free):
-- its numbers and its blurb. A boost without an entry here still gets a card, with no numbers.
local BOOST_INFO = {
	Siren = {
		blurb = "Somebody's old police lights. Hit it and the cars ahead pull over so you can boost past, then it recharges. Everyone nearby sees and hears it.",
		stats = function()
			return string.format("PARTS %d studs  ·  %d s  ·  OR %d RAGE", JAM.EscapeRange or 0, JAM.EscapeCooldown or 0, JAM.EscapeRageCost or 0)
		end,
	},
}

-- The model a boost turns on its card and on the stage. The Siren: a second-hand light bar (red and
-- blue lenses, a strip of tape over a crack) on a square of car roof.
local function buildBoostModel(model: Model, name: string)
	local function part(partName, size, pos, color, material)
		local p = Instance.new("Part")
		p.Name = partName
		p.Anchored = true
		p.CanCollide = false
		p.Size = size
		p.CFrame = CFrame.new(pos)
		p.Color = color
		p.Material = material or Enum.Material.SmoothPlastic
		p.Parent = model
		return p
	end
	if name == "Siren" then
		part("Roof", Vector3.new(6.6, 0.3, 3.6), Vector3.new(0, 0.6, 0), Color3.fromRGB(32, 34, 40), Enum.Material.Metal)
		part("Base", Vector3.new(5.8, 0.45, 1.3), Vector3.new(0, 0.97, 0), Color3.fromRGB(18, 18, 22))
		part("Red", Vector3.new(2.4, 0.75, 1.1), Vector3.new(-1.5, 1.55, 0), SIREN_RED, Enum.Material.Neon)
		part("Blue", Vector3.new(2.4, 0.75, 1.1), Vector3.new(1.5, 1.55, 0), SIREN_BLUE, Enum.Material.Neon)
		part("Middle", Vector3.new(0.5, 0.6, 1.0), Vector3.new(0, 1.5, 0), Color3.fromRGB(190, 192, 200), Enum.Material.Metal)
		part("Tape", Vector3.new(0.35, 0.8, 1.16), Vector3.new(-1.1, 1.55, 0), Color3.fromRGB(165, 165, 170), Enum.Material.Fabric)
	else
		part("Box", Vector3.new(3, 1.5, 3), Vector3.new(0, 1.4, 0), C.Accent)
	end
end

local PowersShopView = {}

local function label(parent, x, y, w, h, size, color, font)
	return UI.label({ Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), Text = "", TextScaled = false,
		TextSize = size, TextColor3 = color, Font = font or UI.Font, TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd, Parent = parent })
end

local function commas(n: number): string
	local text = tostring(math.floor(n))
	local changed = 1
	while changed > 0 do
		text, changed = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
	end
	return text
end

local function rarityColor(rarity: string?): Color3
	local row = rarity and CarCatalog.rarities[rarity]
	return if row then row.color else C.Text
end

local function viewport(parent, x, y, w, h): (ViewportFrame, Camera, Model)
	local view = UI.new("ViewportFrame", { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
		BackgroundTransparency = 1, BorderSizePixel = 0, Ambient = Color3.fromRGB(190, 196, 220),
		LightColor = Color3.fromRGB(255, 245, 224), LightDirection = Vector3.new(-1, -1, -0.6), Parent = parent })
	local camera = Instance.new("Camera")
	camera.FieldOfView = 30
	camera.Parent = view
	view.CurrentCamera = camera
	local model = Instance.new("Model")
	return view, camera, model
end

local function aim(camera: Camera, angle: number, distance: number)
	local focus = Vector3.new(0, 1.4, 0)
	camera.CFrame = CFrame.lookAt(focus + Vector3.new(math.sin(angle) * distance, distance * 0.32, -math.cos(angle) * distance), focus)
end

-- opts: { parent = PlayerGui, state = () -> HUD state packet?, close = () -> () }
function PowersShopView.new(opts)
	local view = {}

	-- Each tab's cards, as entries: { kind = "item", car } or { kind = "boost", name, look }.
	local items = {}
	for _, car in CarCatalog.order do
		if car.power and POWERS[car.power] then
			table.insert(items, { kind = "item", id = car.id, car = car, rarity = car.rarity })
		end
	end
	-- Cheapest first: a new player opens the menu on the Common 🛡️ Force Field.
	table.sort(items, function(a, b)
		local ra, rb = CarCatalog.rarities[a.rarity].rank, CarCatalog.rarities[b.rarity].rank
		if ra ~= rb then
			return ra < rb
		end
		return a.id < b.id
	end)
	local boosts = {}
	for _, name in BOOSTS.Order or {} do
		local look = BOOSTS[name]
		if type(look) == "table" then
			table.insert(boosts, { kind = "boost", id = "Boost" .. name, name = name, look = look, rarity = look.Rarity or "Common" })
		end
	end
	local TAB_ORDER = { "items", "boosts" }
	local TAB_TEXT = { items = "🎒 ITEMS", boosts = "🚨 BOOSTS" }
	local lists = { items = items, boosts = boosts }
	local tab = if #items > 0 then "items" else "boosts"
	local selected = { items = 1, boosts = 1 }

	local function cardHeight(list): number
		-- Up to two cards are tall; more get shorter ones, so two rows and "how it works" fit.
		return if #list > 2 then 112 else CARD_H
	end

	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 25, Parent = opts.parent })
	local backdrop = UI.backdrop(gui, opts.close)
	-- The holder fits the book to the screen (like the garage); the panel inside keeps its own
	-- UIScale free for UI.openModal's pop.
	local holder = UI.new("Frame", { Name = "Fit", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(W, H), BackgroundTransparency = 1, Parent = gui })
	local fitScale = UI.new("UIScale", { Parent = holder })
	local panel = UI.new("Frame", { Name = "ItemsBook", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromScale(1, 1), BackgroundColor3 = C.Ink,
		Visible = false, Active = true, Parent = holder }, { UI.corner(16) })
	UI.panel(panel, C.Good)
	-- Showroom lights, as in the book: amber down from the header, blue up from the floor.
	for _, glow in { { C.Accent, 0, 0.78, 0 }, { C.Blue, H - 150, 0.85, 180 } } do
		UI.new("Frame", { Name = "Glow", Position = UDim2.fromOffset(0, glow[2]), Size = UDim2.fromOffset(W, 150),
			BackgroundColor3 = glow[1], BorderSizePixel = 0, ZIndex = 0, Parent = panel }, { UI.corner(16),
			UI.new("UIGradient", { Rotation = 90 + glow[4], Transparency = NumberSequence.new({
				NumberSequenceKeypoint.new(0, glow[3]), NumberSequenceKeypoint.new(1, 1) }) }) })
	end

	-- Header
	local title = label(panel, 18, 7, 170, 30, 23, C.Accent, UI.DisplayFont)
	title.Text = "🎒 ITEMS"
	UI.textStroke(title, 2, 0.3)
	local summary = label(panel, 196, 9, 420, 24, 13, C.Muted, UI.BodyFont)
	local track = UI.new("Frame", { Name = "Owned", Position = UDim2.fromOffset(18, 38), Size = UDim2.fromOffset(W - 82, 3),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = panel }, { UI.corner(2) })
	local trackFill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Accent, BorderSizePixel = 0, Parent = track }, { UI.corner(2) })
	local close = UI.button({ Name = "Close", Text = "X", TextScaled = false, TextSize = 15, Position = UDim2.fromOffset(W - 46, 8),
		Size = UDim2.fromOffset(32, 30), BackgroundColor3 = C.PanelLight, Parent = panel })
	close.Activated:Connect(opts.close)

	-- Tabs (y 44..72, like the book's), then your two equipped slots to their right.
	local tabButtons = {}
	local showTab -- set below
	for position, id in TAB_ORDER do
		local b = UI.button({ Name = "Tab" .. id, Text = TAB_TEXT[id], TextScaled = false, TextSize = 13,
			Position = UDim2.fromOffset(14 + (position - 1) * TAB_STEP, 44), Size = UDim2.fromOffset(TAB_W, 28),
			BackgroundColor3 = C.Panel, Parent = panel })
		UI.new("Frame", { Name = "Under", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 3),
			Size = UDim2.new(0.62, 0, 0, 3), BackgroundColor3 = C.Accent, BorderSizePixel = 0, Visible = false, Parent = b }, { UI.round() })
		b.Activated:Connect(function()
			showTab(id)
		end)
		tabButtons[id] = b
	end
	local slotX = 14 + #TAB_ORDER * TAB_STEP + 10
	local slotW = math.floor((W - 14 - slotX - 8) / 2)
	local slots = {}
	for i, id in TAB_ORDER do
		local chip = UI.new("TextButton", { Name = "Equipped" .. id, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, Position = UDim2.fromOffset(slotX + (i - 1) * (slotW + 8), 44), Size = UDim2.fromOffset(slotW, 28),
			Parent = panel }, { UI.corner(8) })
		local edge = UI.stroke(C.PanelLight, 1.5, 0.2)
		edge.Parent = chip
		local tagW = if id == "items" then 40 else 58
		local tag = label(chip, 8, 0, tagW, 28, 10, C.Muted)
		tag.Text = if id == "items" then "ITEM" else "BOOST " .. BOOST_KEY
		local value = label(chip, 8 + tagW, 0, slotW - tagW - 14, 28, 12, C.Text)
		slots[id] = { chip = chip, edge = edge, value = value }
		chip.Activated:Connect(function()
			showTab(id)
		end)
	end

	-- Left: a section header and the open tab's cards, then how that tab works.
	local section = label(panel, LEFT_X + 2, TOP, LEFT_W, 18, 12, C.Text)
	local grids = {}
	for _, id in TAB_ORDER do
		local cardH = cardHeight(lists[id])
		local grid = UI.new("Frame", { Name = "Grid" .. id, Position = UDim2.fromOffset(LEFT_X, TOP + 22),
			Size = UDim2.fromOffset(LEFT_W, cardH * 2 + 8), BackgroundTransparency = 1, Visible = false, Parent = panel })
		UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(CARD_W, cardH), CellPadding = UDim2.fromOffset(8, 8),
			SortOrder = Enum.SortOrder.LayoutOrder, Parent = grid })
		grids[id] = grid
	end
	local info = UI.new("Frame", { Name = "HowItWorks", Position = UDim2.fromOffset(LEFT_X, TOP), Size = UDim2.fromOffset(LEFT_W, 70),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, ClipsDescendants = true, Parent = panel }, { UI.corner(10) })
	local infoTitle = label(info, 12, 8, LEFT_W - 24, 16, 12, C.Accent)
	local infoText = label(info, 12, 26, LEFT_W - 24, 60, 12, C.Muted, UI.BodyFont)
	infoText.TextWrapped = true
	infoText.TextTruncate = Enum.TextTruncate.None
	infoText.TextYAlignment = Enum.TextYAlignment.Top
	local INFO = {
		items = { "HOW ITEMS WORK", "Yours for good: no ammo, just a cooldown. They hit NPC and player cars alike; new players, passengers and 🛡️ Force Fields are safe. "
			.. string.format("One item on your HUD at a time: EQUIP it here (on the road, every %d s).", (Config.Powers.Slot and Config.Powers.Slot.SwapCooldown) or 0) },
		boosts = { "HOW BOOSTS WORK", string.format(
			"Your boost is your %s key, on top of your item, so you always carry one of each. Boosts get you through traffic and never hurt anyone. "
				.. "Each recharges on its own, or spend rage to fire it early. EQUIP another boost here any time.", BOOST_KEY) },
	}

	-- Right: the showroom stage and the detail side.
	local stageH = 110
	local stage = UI.new("Frame", { Name = "Stage", Position = UDim2.fromOffset(RIGHT_X, TOP), Size = UDim2.fromOffset(RIGHT_W, stageH),
		BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ClipsDescendants = true, Parent = panel }, { UI.corner(10) })
	local stageGlow = UI.gradient(C.Panel, C.Ink)
	stageGlow.Parent = stage
	local stageEdge = UI.stroke(C.PanelLight, 2, 0.35)
	stageEdge.Parent = stage
	UI.new("Frame", { Name = "Floor", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.82),
		Size = UDim2.new(0.9, 0, 0, 20), BackgroundColor3 = C.Text, BackgroundTransparency = 0.5, BorderSizePixel = 0, Parent = stage },
		{ UI.round(), UI.new("UIGradient", { Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(0.5, 0), NumberSequenceKeypoint.new(1, 1) }) }) })
	local stageView, stageCamera, stageModel = viewport(panel, RIGHT_X, TOP, RIGHT_W, stageH)
	stageModel.Parent = stageView
	local y = TOP + stageH + 8
	local name = label(panel, RIGHT_X, y, RIGHT_W, 24, 20, C.Text)
	local rarityLine = label(panel, RIGHT_X, y + 24, RIGHT_W, 16, 12, C.Muted)
	local statsLine = label(panel, RIGHT_X, y + 42, RIGHT_W, 16, 11, C.Text)
	local blurb = label(panel, RIGHT_X, y + 60, RIGHT_W, 58, 12, C.Text, UI.BodyFont)
	blurb.TextWrapped = true
	blurb.TextTruncate = Enum.TextTruncate.None
	blurb.TextYAlignment = Enum.TextYAlignment.Top
	local also = label(panel, RIGHT_X, y + 120, RIGHT_W, 28, 10, C.Muted, UI.BodyFont)
	also.TextWrapped = true
	also.TextTruncate = Enum.TextTruncate.None
	also.TextYAlignment = Enum.TextYAlignment.Top
	local status = label(panel, RIGHT_X, H - 14 - 40 - 20, RIGHT_W, 16, 11, C.Text, UI.BodyFont)
	local buy = UI.button({ Name = "Buy", Text = "", TextScaled = false, TextSize = 17, Font = UI.Font,
		Position = UDim2.fromOffset(RIGHT_X, H - 14 - 40), Size = UDim2.fromOffset(RIGHT_W, 40), BackgroundColor3 = C.Blue, Parent = panel })
	local equip = UI.button({ Name = "Equip", Text = "EQUIP", TextScaled = false, TextSize = 17, Font = UI.Font,
		Position = UDim2.fromOffset(RIGHT_X, H - 14 - 40), Size = UDim2.fromOffset(RIGHT_W, 40), BackgroundColor3 = C.Good,
		Visible = false, Parent = panel })

	local cards = { items = {}, boosts = {} }
	local confirming, confirmAt = nil, 0
	local angle = 0.6
	local stageLights: { BasePart } = {}

	local function state()
		return opts.state()
	end
	local function boltsBalance(): number
		local s = state()
		return if s and typeof(s.bolts) == "number" then s.bolts else 0
	end
	local function cashBalance(): number
		local cash = player:GetAttribute("RoadRageHostCash")
		return if typeof(cash) == "number" then cash else 0
	end
	-- (price or nil, "bolts" | "cash"); boosts are never sold here.
	local function priceOf(entry): (number?, string)
		if entry.kind ~= "item" then
			return nil, "cash"
		end
		local car = entry.car
		local settings = Config.Powers[car.power]
		local bolts = settings and settings.BoltsPrice
		if typeof(bolts) == "number" and bolts > 0 and POWERS[car.power].remote then
			return bolts, "bolts"
		end
		return car.price, "cash"
	end
	local function show(n: number, currency: string): string
		return if currency == "bolts" then BOLTS_ICON .. " " .. commas(n) else "$" .. commas(n)
	end
	local function iconOf(entry): string
		return if entry.kind == "item" then POWERS[entry.car.power].icon else (entry.look.Icon or "🚨")
	end
	local function labelOf(entry): string
		return if entry.kind == "item" then entry.car.label else (entry.look.Label or entry.name)
	end
	local function buttonOf(entry): string
		return if entry.kind == "item" then POWERS[entry.car.power].button else (entry.look.Button or string.upper(entry.name))
	end
	local function owns(entry): boolean
		if entry.kind == "item" then
			return player:GetAttribute(POWERS[entry.car.power].owned) == true
		end
		return entry.look.Free == true or player:GetAttribute("RoadRageBoost" .. entry.name .. "Owned") == true
	end
	-- May use it (owns a copy, or Studio's everyone-has-it for items): it can be equipped.
	local function usable(entry): boolean
		if entry.kind == "item" then
			return player:GetAttribute("RoadRage" .. entry.car.power) == true
		end
		return owns(entry)
	end
	local function equippedBoost(): string?
		local current = player:GetAttribute("RoadRageBoost")
		if type(current) == "string" then
			return current
		end
		return (BOOSTS.Order or {})[1] -- what the server picks for everyone until it says otherwise
	end
	local function isEquipped(entry): boolean
		if entry.kind == "item" then
			return PowerSlot.equipped() == entry.car.power and usable(entry)
		end
		return equippedBoost() == entry.name and usable(entry)
	end
	local function current()
		return lists[tab][selected[tab]]
	end
	local function buildModel(model: Model, entry)
		if entry.kind == "item" then
			CarBody.build(model, entry.car)
		else
			buildBoostModel(model, entry.name)
		end
	end

	local function paintSlots()
		local itemName, itemTint = "none yet", C.Muted
		for _, entry in items do
			if isEquipped(entry) then
				itemName, itemTint = iconOf(entry) .. " " .. labelOf(entry), rarityColor(entry.rarity)
			end
		end
		slots.items.value.Text = itemName
		slots.items.value.TextColor3 = itemTint
		local boostName, boostTint = "none", C.Muted
		for _, entry in boosts do
			if isEquipped(entry) then
				boostName, boostTint = iconOf(entry) .. " " .. labelOf(entry), rarityColor(entry.rarity)
			end
		end
		slots.boosts.value.Text = boostName
		slots.boosts.value.TextColor3 = boostTint
		for id, slot in slots do
			slot.edge.Color = if id == tab then C.Accent else C.PanelLight
		end
	end

	local function refresh()
		local have = 0
		for _, entry in items do
			if owns(entry) then
				have += 1
			end
		end
		summary.Text = string.format("%d / %d items owned  ·  %s %s Bolts  ·  $%s", have, #items, BOLTS_ICON, commas(boltsBalance()), commas(cashBalance()))
		trackFill.Size = UDim2.fromScale(if #items > 0 then have / #items else 0, 1)
		local list = lists[tab]
		local listHave = 0
		for _, entry in list do
			if owns(entry) then
				listHave += 1
			end
		end
		section.Text = string.format("%s   %d/%d", if tab == "items" then "ITEMS" else "BOOSTS", listHave, #list)
		for id, b in tabButtons do
			b.BackgroundColor3 = if id == tab then C.Blue else C.Panel
			b.TextColor3 = if id == tab then C.Text else C.Muted
			local under = b:FindFirstChild("Under")
			if under then
				under.Visible = id == tab
			end
		end
		for id, grid in grids do
			grid.Visible = id == tab
		end
		paintSlots()

		-- "How it works" sits under this tab's cards (at most two rows), never taller than it needs.
		local rows = math.max(1, math.ceil(#list / 2))
		local infoY = TOP + 22 + math.min(rows, 2) * (cardHeight(list) + 8) + 2
		info.Position = UDim2.fromOffset(LEFT_X, infoY)
		info.Size = UDim2.fromOffset(LEFT_W, math.min(H - 14 - infoY, 104))
		info.Visible = info.Size.Y.Offset >= 60
		infoText.Size = UDim2.fromOffset(LEFT_W - 24, math.max(0, info.Size.Y.Offset - 30))
		infoTitle.Text, infoText.Text = INFO[tab][1], INFO[tab][2]

		for i, card in cards[tab] do
			local entry = card.entry
			local has = owns(entry)
			local tint = rarityColor(entry.rarity)
			local price, currency = priceOf(entry)
			local on = isEquipped(entry)
			card.name.TextColor3 = if has then tint else C.Text
			if entry.kind == "item" then
				card.status.Text = if on then "🎒 Equipped" elseif has then "Owned" elseif price then show(price, currency) else "Crates only"
			else
				card.status.Text = if on then "🚨 On " .. BOOST_KEY elseif entry.look.Free then "Free" elseif has then "Owned" else "Locked"
			end
			card.status.TextColor3 = if on then C.Accent elseif has then C.Good else C.Muted
			card.stroke.Color = if i == selected[tab] then C.Text elseif has then tint else C.PanelLight
			card.stroke.Thickness = if i == selected[tab] then 3 else 2
			card.button.BackgroundColor3 = if has then UI.darken(tint, 0.82) else C.Panel
			card.glow.BackgroundColor3 = tint
			card.glow.BackgroundTransparency = if has then 0.35 else 0.7
			card.strip.BackgroundColor3 = tint
			card.strip.BackgroundTransparency = if has then 0 else 0.45
		end

		local entry = current()
		for _, piece in { stage, stageView, name, rarityLine, statsLine, blurb, also, status } do
			piece.Visible = entry ~= nil
		end
		if not entry then
			buy.Visible, equip.Visible = false, false
			return
		end
		local tint = rarityColor(entry.rarity)
		stageGlow.Color = ColorSequence.new(UI.darken(tint, 0.45), UI.darken(tint, 0.9))
		stageEdge.Color = tint
		name.Text = iconOf(entry) .. " " .. labelOf(entry)
		name.TextColor3 = tint
		rarityLine.TextColor3 = tint
		local has = owns(entry)
		local canEquip = usable(entry)
		local on = isEquipped(entry)

		if entry.kind == "boost" then
			local more = BOOST_INFO[entry.name]
			rarityLine.Text = string.upper(entry.rarity) .. "  ·  BOOST  ·  " .. BOOST_KEY .. " KEY"
			statsLine.Text = if more then more.stats() else ""
			blurb.Text = if more then more.blurb else ""
			also.Text = if entry.look.Free then "Free for every driver. It stays on " .. BOOST_KEY .. " until you equip another boost." else ""
			buy.Visible = not canEquip
			buy.Size = UDim2.fromOffset(RIGHT_W, 40)
			buy.TextSize = 17
			buy.Text = "LOCKED"
			buy.BackgroundColor3 = C.PanelLight
			buy.AutoButtonColor = false
			equip.Visible = canEquip
			equip.Position = UDim2.fromOffset(RIGHT_X, H - 14 - 40)
			equip.Size = UDim2.fromOffset(RIGHT_W, 40)
			equip.TextSize = 17
			equip.Text = if on then "✅ EQUIPPED" else "EQUIP"
			equip.BackgroundColor3 = if on then C.PanelLight else C.Good
			equip.AutoButtonColor = not on
			if on then
				local button = buttonOf(entry)
				status.Text = if UI.isTouch then "Tap " .. button .. " on the road" else "Press " .. BOOST_KEY .. " or " .. button .. " on the road"
				status.TextColor3 = C.Good
			elseif canEquip then
				status.Text = "EQUIP puts it on " .. BOOST_KEY .. " in place of your current boost"
				status.TextColor3 = C.Muted
			else
				status.Text = "Not yours yet"
				status.TextColor3 = C.Muted
			end
			return
		end

		local car = entry.car
		local more, settings = POWERS[car.power], Config.Powers[car.power] or {}
		rarityLine.Text = string.upper(car.rarity) .. "  ·  ITEM"
		statsLine.Text = more.stats(settings)
		blurb.Text = more.blurb
		local article = if string.find(car.rarity, "^[AEIOU]") then "an " else "a "
		local ways = { "Drops from crates as " .. article .. car.rarity }
		if car.price then
			table.insert(ways, "the dealership sells it for $" .. commas(car.price))
		end
		table.insert(ways, "trade it like a car")
		also.Text = "Also: " .. table.concat(ways, ", ") .. "."

		local price, currency = priceOf(entry)
		local wallet = if currency == "bolts" then boltsBalance() else cashBalance()
		-- EQUIP takes the whole button for an item you own, half of it beside BUY in Studio (may use
		-- it without owning it), and is hidden when you can't use it.
		equip.Visible = canEquip
		buy.Visible = not (canEquip and (has or not price))
		local half = (RIGHT_W - 8) / 2
		buy.Size = UDim2.fromOffset(if equip.Visible then half else RIGHT_W, 40)
		equip.Position = UDim2.fromOffset(if buy.Visible then RIGHT_X + half + 8 else RIGHT_X, H - 14 - 40)
		equip.Size = UDim2.fromOffset(if buy.Visible then half else RIGHT_W, 40)
		buy.TextSize = if equip.Visible then 13 else 17
		equip.TextSize = if buy.Visible then 13 else 17
		if canEquip then
			local wait = PowerSlot.swapWait()
			equip.Text = if on then "✅ EQUIPPED" elseif wait > 0 then string.format("EQUIP (%ds)", math.ceil(wait)) else "EQUIP"
			equip.BackgroundColor3 = if on then C.PanelLight elseif wait > 0 then C.PanelLight else C.Good
			equip.AutoButtonColor = not on and wait <= 0
		end
		if canEquip and (has or not price) then
			local key = settings.Key
			if on then
				status.Text = if UI.isTouch or not key then "Tap " .. more.button .. " on the road to use it" else "Press " .. key.Name .. " or " .. more.button .. " on the road"
				status.TextColor3 = C.Good
			else
				status.Text = "EQUIP puts it on your HUD in place of your current item"
				status.TextColor3 = C.Muted
			end
		elseif has then
			buy.Text = "✅ OWNED"
			buy.BackgroundColor3 = C.PanelLight
			buy.AutoButtonColor = false
			status.Text = ""
		elseif not price then
			buy.Text = "CRATES ONLY"
			buy.BackgroundColor3 = C.PanelLight
			buy.AutoButtonColor = false
			status.Text = ""
		else
			local short = wallet < price
			local asking = not short and confirming == car.id and os.clock() < confirmAt
			buy.Text = if short then "NEED " .. show(price - wallet, currency) .. " MORE" elseif asking then "TAP AGAIN: " .. show(price, currency) else "BUY  " .. show(price, currency)
			buy.BackgroundColor3 = if short then C.PanelLight elseif asking then C.Rage else C.Blue
			buy.AutoButtonColor = not short
			status.Text = if currency == "bolts" then BOLTS_ICON .. " Bolts come from driving. Yours for good." else "💵 Cash. Yours for good."
			status.TextColor3 = C.Muted
		end
	end

	-- "Also:" sits right under the blurb, however many lines it wrapped to.
	local function placeAlso()
		local lines = math.max(blurb.TextBounds.Y, 14)
		also.Position = UDim2.fromOffset(RIGHT_X, math.min(y + 60 + lines + 4, H - 14 - 40 - 20 - 28))
	end
	blurb:GetPropertyChangedSignal("TextBounds"):Connect(placeAlso)

	local function rebuildStage()
		stageModel:ClearAllChildren()
		table.clear(stageLights)
		local entry = current()
		if entry then
			buildModel(stageModel, entry)
			for _, lightName in { "Red", "Blue" } do
				local lens = stageModel:FindFirstChild(lightName)
				if lens and lens:IsA("BasePart") then
					table.insert(stageLights, lens)
				end
			end
		end
	end

	function showTab(id: string)
		if not lists[id] or tab == id then
			return
		end
		tab, confirming = id, nil
		rebuildStage()
		refresh()
	end

	for _, id in TAB_ORDER do
		local list = lists[id]
		local cardH = cardHeight(list)
		local thumbH = cardH - 46
		for i, entry in list do
			local b = UI.new("TextButton", { Name = entry.id, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Panel,
				BorderSizePixel = 0, LayoutOrder = i, Parent = grids[id] }, { UI.corner(8) })
			local stroke = UI.stroke(C.PanelLight, 2)
			stroke.Parent = b
			local glow = UI.new("Frame", { Name = "Glow", Size = UDim2.fromOffset(CARD_W, thumbH), BackgroundColor3 = C.Panel,
				BackgroundTransparency = 1, BorderSizePixel = 0, Parent = b }, { UI.corner(8), UI.new("UIGradient", {
					Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }) }) })
			local thumb, camera, model = viewport(b, 0, 0, CARD_W, thumbH)
			buildModel(model, entry)
			model.Parent = thumb
			aim(camera, 0.6, 15)
			local cardName = label(b, 10, thumbH + 2, CARD_W - 20, 20, 15, C.Text)
			cardName.Text = iconOf(entry) .. " " .. labelOf(entry)
			local cardStatus = label(b, 10, thumbH + 22, CARD_W - 20, 15, 11, C.Muted, UI.BodyFont)
			local strip = UI.new("Frame", { Name = "Rarity", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -3),
				Size = UDim2.new(1, -16, 0, 3), BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = b }, { UI.corner(2) })
			local rarityChip = label(b, CARD_W - 78, 6, 70, 16, 10, rarityColor(entry.rarity))
			rarityChip.TextXAlignment = Enum.TextXAlignment.Right
			rarityChip.Text = string.upper(entry.rarity)
			UI.textStroke(rarityChip, 1.5, 0.3)
			cards[id][i] = { entry = entry, button = b, stroke = stroke, glow = glow, name = cardName, status = cardStatus, strip = strip }
			b.Activated:Connect(function()
				if selected[id] ~= i then
					selected[id], confirming = i, nil
					rebuildStage()
				end
				refresh()
			end)
			if entry.kind == "item" then
				player:GetAttributeChangedSignal(POWERS[entry.car.power].owned):Connect(refresh)
				player:GetAttributeChangedSignal("RoadRage" .. entry.car.power):Connect(refresh)
			else
				player:GetAttributeChangedSignal("RoadRageBoost" .. entry.name .. "Owned"):Connect(refresh)
			end
		end
	end

	equip.Activated:Connect(function()
		local entry = current()
		if not entry or not usable(entry) or isEquipped(entry) then
			return
		end
		-- The server checks ownership (and an item's swap wait) and says why not.
		if entry.kind == "item" then
			PowerSlot.equip(entry.car.power)
		else
			Remotes.event("PowerEquip"):FireServer("boost", entry.name)
		end
	end)
	player:GetAttributeChangedSignal("RoadRagePower"):Connect(refresh)
	player:GetAttributeChangedSignal("RoadRagePowerSwapAt"):Connect(refresh)
	player:GetAttributeChangedSignal("RoadRageBoost"):Connect(refresh)

	buy.Activated:Connect(function()
		local entry = current()
		if not entry or entry.kind ~= "item" or owns(entry) then
			return
		end
		local car = entry.car
		local price, currency = priceOf(entry)
		local wallet = if currency == "bolts" then boltsBalance() else cashBalance()
		if not price or wallet < price then
			return
		end
		-- A big spend takes two taps, as in the book. The server re-checks price and wallet.
		if confirming == car.id and os.clock() < confirmAt then
			confirming = nil
			if currency == "bolts" then
				Remotes.event(POWERS[car.power].remote):FireServer("buy")
			else
				local remote = ReplicatedStorage:FindFirstChild("RoadRageEvent")
				if remote and remote:IsA("RemoteEvent") then
					remote:FireServer("buyCar", car.id)
				end
			end
		else
			confirming, confirmAt = car.id, os.clock() + 4
		end
		refresh()
	end)

	player:GetAttributeChangedSignal("RoadRageHostCash"):Connect(refresh)
	Remotes.event("State").OnClientEvent:Connect(function()
		if panel.Visible then
			refresh()
		end
	end)

	-- One loop while the menu is open: fit to the screen, turn the model, flash the Siren's lenses,
	-- let "tap again" run out.
	local render: RBXScriptConnection? = nil
	local lastTick = 0
	local function step(dt: number)
		if not panel.Visible then
			if render then
				render:Disconnect()
				render = nil
			end
			return
		end
		local cam = workspace.CurrentCamera
		if cam then
			local size = cam.ViewportSize
			fitScale.Scale = math.clamp(math.min((size.X - 24) / W, (size.Y - 74) / H), 0.35, MAX_SCALE)
		end
		angle += dt * 0.5
		aim(stageCamera, angle, 15)
		if #stageLights > 0 then
			local phase = math.floor(os.clock() / 0.22) % 2
			for i, lens in stageLights do
				local base = if lens.Name == "Red" then SIREN_RED else SIREN_BLUE
				lens.Color = if (i - 1) == phase then base else UI.darken(base, 0.7)
			end
		end
		if os.clock() - lastTick > 0.5 then
			lastTick = os.clock()
			if confirming and os.clock() >= confirmAt then
				confirming = nil
				refresh()
			elseif PowerSlot.swapWait() > 0 or equip.Text:find("%(") then
				refresh() -- the EQUIP countdown
			end
		end
	end

	-- powerName: open on that item's card ("Bomb") or that boost's ("Siren"), else where it was left.
	function view.opened(powerName: string?)
		confirming = nil
		local rebuild = #stageModel:GetChildren() == 0
		if powerName then
			for _, id in TAB_ORDER do
				for i, entry in lists[id] do
					local match = if entry.kind == "item" then entry.car.power == powerName else entry.name == powerName
					if match and (tab ~= id or selected[id] ~= i) then
						tab, selected[id], rebuild = id, i, true
					end
				end
			end
		end
		if rebuild then
			rebuildStage()
		end
		refresh()
		step(0)
		if not render then
			render = RunService.RenderStepped:Connect(step)
		end
	end

	-- Draw the first tab once so nothing is blank before the first open.
	rebuildStage()
	refresh()

	view.panel, view.backdrop, view.refresh, view.count = panel, backdrop, refresh, #items
	return view
end

return PowersShopView
