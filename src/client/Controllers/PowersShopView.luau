--[[
	PowersShopView: the ⚡ POWERS shop, drawn like the car collection book (GarageView) so the two
	read as one game (Landon 2026-12-10: "make the shop look more like the car collection UI").

	Same 680 x 430 book, same pieces: the display-font title with a summary line and a thin gold bar
	(how many powers you own), the amber and blue showroom lights, cards with a rarity glow behind a
	turning model, the name in its rarity colour and a rarity strip along the bottom, and on the
	right a showroom stage in the selected power's rarity colour with the item turning on it, its
	name, rarity line, numbers, what it does, how else to get it, and one big BUY button.

	One card per CarCatalog `power` row, so a new power shows up by itself. A power is bought with
	🔩 Bolts when Config.Powers.<power>.BoltsPrice is set (its service's ("buy") remote, POWERS below),
	otherwise with cash through the host's "buyCar" (the dealership's own purchase). Two taps either
	way. OWNED comes from the Player attribute each power's service keeps (POWERS[power].owned).
	Nothing here decides a purchase: the server re-checks price, wallet and garage.

	⚡ EQUIP: only one power is on your HUD at a time, and this is the only place to change it
	(Landon 2026-12-10; PowerLoadout on the server, PowerSlot.equip here). A power you may use
	(its service's `RoadRage<Power>` attribute) gets EQUIP instead of BUY, or beside BUY in Studio,
	where everyone may use every power without owning it. On the road a swap waits
	Config.Powers.Slot.SwapCooldown; the button counts it down.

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
local TOP = 54
local LEFT_X, LEFT_W = 14, 396
local RIGHT_X, RIGHT_W = 422, 244
local CARD_W, CARD_H = 192, 138
local MAX_SCALE = 1.5

-- What the shop knows about each power: its icon, the HUD button it is used with, the Player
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
			"Passive mode: while it's on, no power can touch you. A tap of FIELD covers you for %g minutes and can't be topped up: once it runs out you're open until you tap it again. Equipping another power switches it off.",
			(Config.Powers.Shield and Config.Powers.Shield.Duration or 300) / 60
		),
		stats = function(s)
			return string.format("%g MIN OF COVER, THEN RE-TAP  ·  NOT FOR %g s AFTER YOU ATTACK", s.Duration / 60, s.AttackLockout)
		end,
	},
}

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

local function rarityColor(car): Color3
	local row = CarCatalog.rarities[car.rarity]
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
	local powers = {}
	for _, car in CarCatalog.order do
		if car.power and POWERS[car.power] then
			table.insert(powers, car)
		end
	end
	-- Cheapest first: a new player opens the shop on the Common 🛡️ Force Field.
	table.sort(powers, function(a, b)
		local ra, rb = CarCatalog.rarities[a.rarity].rank, CarCatalog.rarities[b.rarity].rank
		if ra ~= rb then
			return ra < rb
		end
		return a.id < b.id
	end)
	-- Up to two powers get tall cards; more get shorter ones, so two rows and "how powers work" fit.
	local cardH = if #powers > 2 then 112 else CARD_H
	local thumbH = cardH - 46

	local gui = UI.new("ScreenGui", { Name = "RoadRageShop", ResetOnSpawn = false, IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 25, Parent = opts.parent })
	local backdrop = UI.backdrop(gui, opts.close)
	-- The holder fits the book to the screen (like the garage); the panel inside keeps its own
	-- UIScale free for UI.openModal's pop.
	local holder = UI.new("Frame", { Name = "Fit", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(W, H), BackgroundTransparency = 1, Parent = gui })
	local fitScale = UI.new("UIScale", { Parent = holder })
	local panel = UI.new("Frame", { Name = "PowersBook", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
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
	title.Text = "⚡ POWERS"
	UI.textStroke(title, 2, 0.3)
	local summary = label(panel, 196, 9, 420, 24, 13, C.Muted, UI.BodyFont)
	local track = UI.new("Frame", { Name = "Owned", Position = UDim2.fromOffset(18, 38), Size = UDim2.fromOffset(W - 82, 3),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = panel }, { UI.corner(2) })
	local trackFill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Accent, BorderSizePixel = 0, Parent = track }, { UI.corner(2) })
	local close = UI.button({ Name = "Close", Text = "X", TextScaled = false, TextSize = 15, Position = UDim2.fromOffset(W - 46, 8),
		Size = UDim2.fromOffset(32, 30), BackgroundColor3 = C.PanelLight, Parent = panel })
	close.Activated:Connect(opts.close)

	-- Left: a section header and the cards, then how powers work.
	local section = label(panel, LEFT_X + 2, TOP, LEFT_W, 18, 12, C.Text)
	local grid = UI.new("Frame", { Name = "Powers", Position = UDim2.fromOffset(LEFT_X, TOP + 22), Size = UDim2.fromOffset(LEFT_W, cardH * 2 + 8),
		BackgroundTransparency = 1, Parent = panel })
	UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(CARD_W, cardH), CellPadding = UDim2.fromOffset(8, 8),
		SortOrder = Enum.SortOrder.LayoutOrder, Parent = grid })
	local rows = math.max(1, math.ceil(#powers / 2))
	local infoY = TOP + 22 + math.min(rows, 2) * (cardH + 8) + 2
	local info = UI.new("Frame", { Name = "HowItWorks", Position = UDim2.fromOffset(LEFT_X, infoY), Size = UDim2.fromOffset(LEFT_W, H - 14 - infoY),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = panel }, { UI.corner(10) })
	label(info, 12, 8, LEFT_W - 24, 16, 12, C.Accent).Text = "HOW POWERS WORK"
	local infoText = label(info, 12, 26, LEFT_W - 24, 60, 12, C.Muted, UI.BodyFont)
	infoText.TextWrapped = true
	infoText.TextTruncate = Enum.TextTruncate.None
	infoText.TextYAlignment = Enum.TextYAlignment.Top
	infoText.Text = "Yours for good: no ammo, no uses, just a cooldown. They hit NPC cars and player cars alike. "
		.. "New players, cars with passengers, anyone just blasted and anyone in a 🛡️ Force Field are safe. "
		.. string.format("One power on your HUD at a time: EQUIP it here (on the road, once every %d s).", (Config.Powers.Slot and Config.Powers.Slot.SwapCooldown) or 0)
	info.Visible = info.Size.Y.Offset >= 60

	-- Right: the showroom stage and the detail side.
	local stageH = 132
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

	local cards = {}
	local index = 1
	local confirming, confirmAt = nil, 0
	local angle = 0.6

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
	-- (price or nil, "bolts" | "cash")
	local function priceOf(car): (number?, string)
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
	local function ownsPower(car): boolean
		return player:GetAttribute(POWERS[car.power].owned) == true
	end
	-- May use it (owns a copy, or Studio's everyone-has-it): it can be equipped.
	local function usable(car): boolean
		return player:GetAttribute("RoadRage" .. car.power) == true
	end
	local function isEquipped(car): boolean
		return PowerSlot.equipped() == car.power and usable(car)
	end

	local function refresh()
		local have = 0
		for _, car in powers do
			if ownsPower(car) then
				have += 1
			end
		end
		summary.Text = string.format("%d / %d owned  ·  %s %s Bolts  ·  $%s", have, #powers, BOLTS_ICON, commas(boltsBalance()), commas(cashBalance()))
		trackFill.Size = UDim2.fromScale(if #powers > 0 then have / #powers else 0, 1)
		section.Text = string.format("POWERS   %d/%d", have, #powers)

		for i, card in cards do
			local car = card.car
			local has = ownsPower(car)
			local tint = rarityColor(car)
			local price, currency = priceOf(car)
			card.name.TextColor3 = if has then tint else C.Text
			local on = isEquipped(car)
			card.status.Text = if on then "⚡ Equipped" elseif has then "Owned" elseif price then show(price, currency) else "Crates only"
			card.status.TextColor3 = if on then C.Accent elseif has then C.Good else C.Muted
			card.stroke.Color = if i == index then C.Text elseif has then tint else C.PanelLight
			card.stroke.Thickness = if i == index then 3 else 2
			card.button.BackgroundColor3 = if has then UI.darken(tint, 0.82) else C.Panel
			card.glow.BackgroundColor3 = tint
			card.glow.BackgroundTransparency = if has then 0.35 else 0.7
			card.strip.BackgroundColor3 = tint
			card.strip.BackgroundTransparency = if has then 0 else 0.45
		end

		local car = powers[index]
		if not car then
			return
		end
		local info, settings = POWERS[car.power], Config.Powers[car.power] or {}
		local tint = rarityColor(car)
		stageGlow.Color = ColorSequence.new(UI.darken(tint, 0.45), UI.darken(tint, 0.9))
		stageEdge.Color = tint
		name.Text = info.icon .. " " .. car.label
		name.TextColor3 = tint
		rarityLine.Text = string.upper(car.rarity) .. "  ·  POWER"
		rarityLine.TextColor3 = tint
		statsLine.Text = info.stats(settings)
		blurb.Text = info.blurb
		local article = if string.find(car.rarity, "^[AEIOU]") then "an " else "a "
		local ways = { "Drops from crates as " .. article .. car.rarity }
		if car.price then
			table.insert(ways, "the dealership sells it for $" .. commas(car.price))
		end
		table.insert(ways, "trade it like a car")
		also.Text = "Also: " .. table.concat(ways, ", ") .. "."

		local has = ownsPower(car)
		local price, currency = priceOf(car)
		local wallet = if currency == "bolts" then boltsBalance() else cashBalance()
		-- EQUIP takes the whole button for a power you own, half of it beside BUY in Studio (may use
		-- it without owning it), and is hidden when you can't use it.
		local canEquip = usable(car)
		local on = isEquipped(car)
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
				status.Text = if UI.isTouch or not key then "Tap " .. info.button .. " on the road to use it" else "Press " .. key.Name .. " or " .. info.button .. " on the road"
				status.TextColor3 = C.Good
			else
				status.Text = "EQUIP puts it on your HUD in place of your current power"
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

	local function rebuildStage()
		stageModel:ClearAllChildren()
		local car = powers[index]
		if car then
			CarBody.build(stageModel, car)
		end
	end

	for i, car in powers do
		local b = UI.new("TextButton", { Name = car.id, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Panel,
			BorderSizePixel = 0, LayoutOrder = i, Parent = grid }, { UI.corner(8) })
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = b
		local glow = UI.new("Frame", { Name = "Glow", Size = UDim2.fromOffset(CARD_W, thumbH), BackgroundColor3 = C.Panel,
			BackgroundTransparency = 1, BorderSizePixel = 0, Parent = b }, { UI.corner(8), UI.new("UIGradient", {
				Rotation = 90, Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) }) }) })
		local thumb, camera, model = viewport(b, 0, 0, CARD_W, thumbH)
		CarBody.build(model, car)
		model.Parent = thumb
		aim(camera, 0.6, 15)
		local cardName = label(b, 10, thumbH + 2, CARD_W - 20, 20, 15, C.Text)
		cardName.Text = POWERS[car.power].icon .. " " .. car.label
		local cardStatus = label(b, 10, thumbH + 22, CARD_W - 20, 15, 11, C.Muted, UI.BodyFont)
		local strip = UI.new("Frame", { Name = "Rarity", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -3),
			Size = UDim2.new(1, -16, 0, 3), BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = b }, { UI.corner(2) })
		local rarityChip = label(b, CARD_W - 78, 6, 70, 16, 10, rarityColor(car))
		rarityChip.TextXAlignment = Enum.TextXAlignment.Right
		rarityChip.Text = string.upper(car.rarity)
		UI.textStroke(rarityChip, 1.5, 0.3)
		cards[i] = { car = car, button = b, stroke = stroke, glow = glow, name = cardName, status = cardStatus, strip = strip }
		b.Activated:Connect(function()
			if index ~= i then
				index, confirming = i, nil
				rebuildStage()
			end
			refresh()
		end)
		player:GetAttributeChangedSignal(POWERS[car.power].owned):Connect(refresh)
		player:GetAttributeChangedSignal("RoadRage" .. car.power):Connect(refresh)
	end

	equip.Activated:Connect(function()
		local car = powers[index]
		if car and usable(car) and not isEquipped(car) then
			PowerSlot.equip(car.power) -- the server checks ownership and the swap wait, and says why not
		end
	end)
	player:GetAttributeChangedSignal("RoadRagePower"):Connect(refresh)
	player:GetAttributeChangedSignal("RoadRagePowerSwapAt"):Connect(refresh)

	buy.Activated:Connect(function()
		local car = powers[index]
		if not car or ownsPower(car) then
			return
		end
		local price, currency = priceOf(car)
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

	-- One loop while the shop is open: fit to the screen, turn the item, let "tap again" run out.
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

	-- powerName: open on that power's card ("Bomb"), else on the one last looked at.
	function view.opened(powerName: string?)
		confirming = nil
		for i, car in powers do
			if powerName and car.power == powerName and i ~= index then
				index = i
				stageModel:ClearAllChildren()
			end
		end
		if #stageModel:GetChildren() == 0 then
			rebuildStage()
		end
		refresh()
		step(0)
		if not render then
			render = RunService.RenderStepped:Connect(step)
		end
	end

	view.panel, view.backdrop, view.refresh, view.count = panel, backdrop, refresh, #powers
	return view
end

return PowersShopView
