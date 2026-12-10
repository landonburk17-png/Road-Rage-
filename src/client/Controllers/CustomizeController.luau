--[[ The paint shop: customize one car (design: docs/CUSTOMIZE.md, options in Config.Customize).

	Opened from the collection book (CUSTOMIZE on an owned car, and the crate reveal) with
	CustomizeController.open(carId, onClose). It draws its own panel over the book:

	  left    the car turning in 3D, wearing what you're trying on, its build value (cash sunk into
	          it) and its tuning numbers
	  right   one tab per slot (Paint, Finish, Stripes, Rims, Trim, Windows, Underglow, Horn, Engine,
	          Turbo, Tires), the slot's options as swatches with their price, and one button: EQUIP
	          an owned option, BUY one you don't have (two taps over Config.Customize.ConfirmOver),
	          or say how much cash is missing

	Tapping a swatch only tries it on (nothing is sent); the car on the road changes when you buy or
	equip. The server decides prices and ownership: this sends ("buy" | "equip", carId, slot, option)
	and shows the state the server sends back. Cash is read from the host's own state message.

	The module also animates rainbow underglow (parts tagged CarMods.RAINBOW_TAG) on this device, on
	the road and in previews, and `dress(model, carId)` lets the book show your car as you built it. ]]
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local UI = require(script.Parent.UI)
local Shared = RS:WaitForChild("RoadRage")
local Catalog = require(Shared.CarCatalog)
local Config = require(Shared.Config)
local Body = require(Shared.CarBody)
local CarMods = require(Shared.CarMods)
local Remotes = require(Shared.Remotes)

local C = UI.Colors
local CFG = Config.Customize
local SLOTS = CFG.Slots

local CustomizeController = {}

local W, H = 680, 430
local VIEW_W, VIEW_H = 300, 236
local RIGHT_X, RIGHT_W = 330, 336
local CARD_W, CARD_H, CARD_GAP = 106, 58, 7

local remote = nil
local state = nil -- the server's last "state": { enabled, ready, canBuy, note, cars, cash }
local cash = 0
local gui = nil -- built on first open
local started = false

-- Paid in 🔩 Bolts with the two currencies on (the server says so in its state: `bolts`).
local BOLTS = Config.Economy.Bolts
local function inBolts()
	return state ~= nil and state.bolts == true
end

-- A Pro Paint option once that pass exists, for a player without it (the server checks too).
local function needsPass(option): number?
	local key = option and option.pass
	local pass = type(key) == "string" and Config.Passes and Config.Passes[key]
	if type(pass) ~= "table" or type(pass.id) ~= "number" or pass.id <= 0 then return nil end
	if type(Config.Passes.Only) == "string" and Config.Passes.Only ~= key then return nil end -- (one pass on offer)
	if Players.LocalPlayer:GetAttribute("Pass_" .. key) == true then return nil end
	return pass.id
end

local function money(amount)
	local text = tostring(math.floor(amount))
	local digits = (text:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
	return if inBolts() and BOLTS then BOLTS.Icon .. " " .. digits else "$" .. digits
end

local function carState(carId)
	local cars = state and type(state.cars) == "table" and state.cars
	local car = cars and cars[carId]
	if type(car) ~= "table" then return { own = {}, on = {}, spent = 0 } end
	return {
		own = if type(car.own) == "table" then car.own else {},
		on = CarMods.clean(car.on),
		spent = if type(car.spent) == "number" then car.spent else 0,
	}
end

-- Rainbow underglow: every tagged part on this device cycles hue (about 20 times a second).
local function animateRainbows()
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc < 0.05 then return end
		acc = 0
		local t = os.clock() * 0.25
		for i, part in CollectionService:GetTagged(CarMods.RAINBOW_TAG) do
			if part:IsA("BasePart") then
				part.Color = Color3.fromHSV((t + i * 0.13) % 1, 0.9, 1)
			end
		end
	end)
end

local function ensure()
	if started then return end
	started = true
	remote = Remotes.event("Customize")
	remote.OnClientEvent:Connect(function(kind, a, b)
		if kind == "state" and type(a) == "table" then
			state = a
			if type(a.cash) == "number" and a.cash == a.cash then cash = a.cash end
			if gui then gui.refresh() end
		elseif kind == "result" and gui then
			gui.toast(if type(b) == "string" then b else "", a == true)
		end
	end)
	-- The host's state message carries the wallet: ("state", cash, owned, selected, hp, snapshot).
	task.spawn(function()
		local hostRemote = RS:WaitForChild("RoadRageEvent", 60) -- made by the host script, maybe after us
		if hostRemote and hostRemote:IsA("RemoteEvent") then
			hostRemote.OnClientEvent:Connect(function(action, value)
				if action == "state" and type(value) == "number" and value == value and not inBolts() then
					cash = value
					if gui then gui.cashChanged() end
				end
			end)
		end
	end)
	-- With Bolts, the balance comes from the add-on's 4 Hz State packet (the host's is cash).
	Remotes.event("State").OnClientEvent:Connect(function(packet)
		if inBolts() and type(packet) == "table" and type(packet.bolts) == "number" and packet.bolts == packet.bolts and packet.bolts ~= cash then
			cash = packet.bolts
			if gui then gui.cashChanged() end
		end
	end)
	animateRainbows()
	remote:FireServer("sync")
end

-- Puts the local player's saved look for `carId` on a model the book built (no root: a viewport).
function CustomizeController.dress(model, carId)
	local spec = Catalog.byId[carId]
	if not CFG.Enabled or not spec or not model then return end
	ensure()
	CarMods.apply(model, spec, carState(carId).on, nil)
end

-- Whether the button that opens this should show for a car.
function CustomizeController.available(carId)
	return CFG.Enabled == true and Catalog.byId[carId] ~= nil
end

local function build()
	local player = Players.LocalPlayer
	local layer = UI.new("ScreenGui", { Name = "RoadRageCustomize", ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 120, Enabled = false,
		Parent = player:WaitForChild("PlayerGui") })
	local shade = UI.new("TextButton", { Name = "Shade", Text = "", AutoButtonColor = false, Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.Ink, BackgroundTransparency = 0.45, BorderSizePixel = 0, Parent = layer })
	-- The holder carries the fit-to-screen scale; the panel inside gets the pop animation's own
	-- UIScale (one UIScale per object).
	local holder = UI.new("Frame", { Name = "PaintShopHolder", Size = UDim2.fromOffset(W, H), AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5), BackgroundTransparency = 1, Parent = layer })
	local scale = UI.new("UIScale", { Parent = holder })
	local panel = UI.new("Frame", { Name = "PaintShop", Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.Ink, Active = true, Parent = holder }, { UI.corner(16) })
	UI.panel(panel, C.Accent)

	local function label(parent, x, y, w, h, size, color, font)
		return UI.label({ Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y),
			TextXAlignment = Enum.TextXAlignment.Left, TextScaled = false, TextSize = size,
			Text = "", Font = font or UI.Font, TextColor3 = color, Parent = parent })
	end
	local function button(parent, name, caption, x, y, w, h, color, callback)
		local b = UI.button({ Name = name, Text = caption, TextSize = 14, TextScaled = false,
			Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y), BackgroundColor3 = color, Parent = parent })
		b.Activated:Connect(callback)
		return b
	end

	local title = label(panel, 18, 9, 440, 27, 18, C.Text)
	title.TextTruncate = Enum.TextTruncate.AtEnd
	local cashLabel = label(panel, W - 230, 9, 172, 27, 15, C.Cash)
	cashLabel.TextXAlignment = Enum.TextXAlignment.Right

	-- The car
	local viewport = UI.new("ViewportFrame", { Position = UDim2.fromOffset(14, 46), Size = UDim2.fromOffset(VIEW_W, VIEW_H),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, Ambient = Color3.fromRGB(150, 160, 186),
		LightColor = Color3.fromRGB(255, 245, 224), LightDirection = Vector3.new(-1, -1, -0.6), Parent = panel }, { UI.corner(10) })
	local camera = Instance.new("Camera")
	camera.FieldOfView = 30
	camera.Parent = viewport
	viewport.CurrentCamera = camera
	local valueLine = label(panel, 14, 290, VIEW_W, 20, 14, C.Accent)
	local tuneLine = label(panel, 14, 312, VIEW_W, 34, 12, C.Muted, UI.BodyFont)
	tuneLine.TextWrapped = true
	tuneLine.TextYAlignment = Enum.TextYAlignment.Top
	local note = label(panel, 14, 352, VIEW_W, 30, 11, C.Muted, UI.BodyFont)
	note.TextWrapped = true
	note.TextYAlignment = Enum.TextYAlignment.Top

	-- Slot tabs: four to a row.
	local tabs = {}
	local TAB_W, TAB_H = 80, 28
	for i, slot in SLOTS do
		local col, row = (i - 1) % 4, (i - 1) // 4
		local tab = button(panel, "Tab_" .. slot.id, slot.icon .. " " .. slot.label, RIGHT_X + col * (TAB_W + 5), 46 + row * (TAB_H + 5), TAB_W, TAB_H, C.PanelLight, function() end)
		tab.TextSize = 12
		tabs[slot.id] = tab
	end
	local rows = math.ceil(#SLOTS / 4)
	local listTop = 46 + rows * (TAB_H + 5) + 4
	local list = UI.new("ScrollingFrame", { Name = "Options", Position = UDim2.fromOffset(RIGHT_X, listTop),
		Size = UDim2.fromOffset(RIGHT_W, 358 - listTop), BackgroundTransparency = 1, BorderSizePixel = 0,
		ScrollBarThickness = 5, ScrollBarImageColor3 = C.Accent, AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new(), Parent = panel })
	UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(CARD_W, CARD_H), CellPadding = UDim2.fromOffset(CARD_GAP, CARD_GAP),
		SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
	local message = label(panel, RIGHT_X, 362, RIGHT_W, 16, 12, C.Muted, UI.BodyFont)
	local action

	local carId, spec, model, angle = nil, nil, nil, 0.7
	local slotId = SLOTS[1].id
	local picked = nil -- option id tried on in the current slot ("" = stock), nil = what's equipped
	local confirmAt = 0
	local onClose = nil
	local cards = {}
	local toastUntil = 0

	local function equipped()
		return carState(carId).on
	end
	local function preview()
		local mods = table.clone(equipped())
		if picked ~= nil then mods[slotId] = if picked == "" then nil else picked end
		return mods
	end
	local function ownsOption(id)
		return id == "" or carState(carId).own[slotId .. ":" .. id] == true
	end

	local function aim()
		local distance = math.max(spec.length or 8, 8, ((spec.height or 0) - 1.4) * 2.2) * 1.75
		local focus = Vector3.new(0, 0.4, 0)
		camera.CFrame = CFrame.lookAt(focus + Vector3.new(math.sin(angle) * distance, distance * 0.3, -math.cos(angle) * distance), focus)
	end
	local function rebuild()
		if model then model:Destroy() end
		model = Instance.new("Model")
		Body.build(model, spec)
		CarMods.apply(model, spec, preview(), nil)
		model.Parent = viewport
	end

	local function updateAction()
		local slot = CarMods.slotById[slotId]
		local current = equipped()[slotId]
		local choice = if picked == nil then (current or "") else picked
		local option = CarMods.option(slotId, choice)
		local canBuy = state ~= nil and state.canBuy == true
		action.Visible = true
		if choice == (current or "") then
			action.Text, action.BackgroundColor3 = "EQUIPPED", C.PanelLight
		elseif ownsOption(choice) then
			action.Text, action.BackgroundColor3 = if choice == "" then "BACK TO STOCK" else "EQUIP", C.Blue
		elseif not option then
			action.Visible = false
		elseif slot.kind == "tune" and (CarMods.index(slotId, choice) or 1) > 1
			and not ownsOption(slot.options[(CarMods.index(slotId, choice) or 1) - 1].id) then
			action.Text, action.BackgroundColor3 = "BUY " .. string.upper(slot.options[CarMods.index(slotId, choice) - 1].label) .. " FIRST", C.PanelLight
		elseif needsPass(option) then
			action.Text, action.BackgroundColor3 = "GET THE PRO PAINT PASS", C.Robux
		elseif not canBuy then
			action.Text, action.BackgroundColor3 = "NOT AVAILABLE", C.PanelLight
		elseif cash < option.price then
			action.Text, action.BackgroundColor3 = "NEED " .. money(option.price - cash) .. " MORE", C.PanelLight
		elseif option.price >= CFG.ConfirmOver and os.clock() < confirmAt then
			action.Text, action.BackgroundColor3 = "TAP AGAIN: " .. money(option.price), C.Rage
		else
			action.Text, action.BackgroundColor3 = "BUY  " .. money(option.price), C.Cash
		end
	end

	local function updateInfo()
		local car = carState(carId)
		valueLine.Text = "Build value  " .. money(car.spent)
		local tune = CarMods.tune(spec, preview())
		local parts = { string.format("Top speed %d%s", spec.speed + tune.speed, if tune.speed > 0 then string.format(" (+%d)", tune.speed) else "") }
		if tune.accel > 1.001 then table.insert(parts, string.format("Pull +%d%%", math.floor((tune.accel - 1) * 100 + 0.5))) end
		if tune.grip > 1.001 then table.insert(parts, string.format("Grip +%d%%", math.floor((tune.grip - 1) * 100 + 0.5))) end
		tuneLine.Text = table.concat(parts, "   ·   ")
		if spec.speed >= CFG.SpeedCap then
			tuneLine.Text ..= "\nAlready at the top speed tuning can reach"
		end
		cashLabel.Text = money(cash)
		note.Text = if state and type(state.note) == "string" then state.note else "Each car keeps its own parts. Owned parts swap for free."
	end

	local function refreshCards()
		local current = equipped()[slotId] or ""
		local choice = if picked == nil then current else picked
		for id, card in cards do
			local owned = ownsOption(id)
			local option = CarMods.option(slotId, id)
			card.stroke.Color = if id == choice then C.Accent elseif id == current then C.Cash else C.PanelLight
			card.stroke.Thickness = if id == choice then 3 else 2
			card.price.Text = if id == current then "ON" elseif owned then "OWNED" elseif option then money(option.price) else ""
			card.price.TextColor3 = if id == current or owned then C.Cash else C.Text
		end
	end

	local function fillOptions()
		for _, card in cards do card.frame:Destroy() end
		cards = {}
		local slot = CarMods.slotById[slotId]
		local entries = { { id = "", label = "Stock" } }
		for _, option in slot.options do table.insert(entries, option) end
		for order, option in entries do
			local frame = UI.new("TextButton", { Name = "Option_" .. (if option.id == "" then "stock" else option.id), Text = "",
				AutoButtonColor = true, BackgroundColor3 = C.Panel, BorderSizePixel = 0, LayoutOrder = order, Parent = list }, { UI.corner(8) })
			local stroke = UI.stroke(C.PanelLight, 2, 0)
			stroke.Parent = frame
			-- Swatch: the colour when the option has one, else the slot's icon (or a level number).
			local swatch = UI.new("Frame", { Size = UDim2.fromOffset(22, 22), Position = UDim2.fromOffset(7, 7),
				BackgroundColor3 = option.color or C.PanelLight, BorderSizePixel = 0, Parent = frame }, { UI.corner(11) })
			if option.rainbow then
				UI.new("UIGradient", { Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 60, 60)), ColorSequenceKeypoint.new(0.33, Color3.fromRGB(60, 255, 90)),
					ColorSequenceKeypoint.new(0.66, Color3.fromRGB(60, 120, 255)), ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 60, 220)) }),
					Parent = swatch })
			end
			if not option.color then
				local glyph = label(swatch, 0, 0, 22, 22, 12, C.Text)
				glyph.TextXAlignment = Enum.TextXAlignment.Center
				glyph.Text = if option.id == "" then "–" elseif slot.kind == "tune" then option.id else slot.icon
			end
			local name = label(frame, 33, 5, CARD_W - 37, 28, 12, C.Text)
			name.Text = option.label
			name.TextWrapped = true
			name.TextYAlignment = Enum.TextYAlignment.Top
			local price = label(frame, 7, CARD_H - 22, CARD_W - 12, 16, 12, C.Text)
			frame.Activated:Connect(function()
				picked = option.id
				confirmAt = 0
				rebuild()
				refreshCards()
				updateAction()
				updateInfo()
			end)
			cards[option.id] = { frame = frame, stroke = stroke, price = price }
		end
		refreshCards()
	end

	local function selectSlot(id)
		slotId = id
		picked = nil
		confirmAt = 0
		for sid, tab in tabs do
			tab.BackgroundColor3 = if sid == id then C.Accent else C.PanelLight
			tab.TextColor3 = if sid == id then C.Ink else C.Text
		end
		list.CanvasPosition = Vector2.zero
		fillOptions()
		rebuild()
		updateAction()
		updateInfo()
	end
	for id, tab in tabs do
		tab.Activated:Connect(function() selectSlot(id) end)
	end

	action = button(panel, "Action", "EQUIPPED", RIGHT_X, 382, RIGHT_W, 36, C.PanelLight, function()
		if not carId then return end
		local current = equipped()[slotId] or ""
		local choice = if picked == nil then current else picked
		if choice == current then return end
		if ownsOption(choice) then
			remote:FireServer("equip", carId, slotId, if choice == "" then nil else choice)
			return
		end
		local option = CarMods.option(slotId, choice)
		local passId = needsPass(option)
		if passId then
			pcall(function() MarketplaceService:PromptGamePassPurchase(Players.LocalPlayer, passId) end)
			return
		end
		if not option or not state or not state.canBuy or cash < option.price then return end
		if option.price >= CFG.ConfirmOver and os.clock() >= confirmAt then
			confirmAt = os.clock() + 3 -- big spends take a second tap
			updateAction()
			return
		end
		confirmAt = 0
		remote:FireServer("buy", carId, slotId, choice)
	end)

	local function close()
		layer.Enabled = false
		if model then model:Destroy() model = nil end
		local callback = onClose
		onClose = nil
		if callback then task.spawn(callback) end
	end
	button(panel, "Close", "X", W - 46, 8, 32, 30, C.PanelLight, close)
	shade.Activated:Connect(close)

	local render = nil
	local api = {}
	function api.open(id, callback)
		carId, spec = id, Catalog.byId[id]
		onClose = callback
		title.Text = "🎨 PAINT SHOP  ·  " .. string.upper(spec.label)
		title.TextColor3 = (Catalog.rarities[spec.rarity] and Catalog.rarities[spec.rarity].color) or C.Text
		message.Text = ""
		angle = 0.7
		layer.Enabled = true
		selectSlot(SLOTS[1].id)
		UI.pop(panel)
		if not render then
			render = RunService.RenderStepped:Connect(function(dt)
				if not layer.Enabled then return end
				local cam = workspace.CurrentCamera
				if cam then
					local size = cam.ViewportSize
					scale.Scale = math.clamp(math.min((size.X - 24) / W, (size.Y - 58) / H), 0.35, 1.1)
				end
				angle += dt * 0.4
				aim()
				if toastUntil > 0 and os.clock() > toastUntil then
					toastUntil = 0
					message.Text = ""
				end
				if confirmAt > 0 and os.clock() >= confirmAt then
					confirmAt = 0
					updateAction()
				end
			end)
		end
		remote:FireServer("sync")
	end
	function api.refresh()
		if not layer.Enabled or not carId then return end
		-- A buy or equip that landed: show the car as it now is.
		if picked ~= nil and (equipped()[slotId] or "") == picked then picked = nil end
		rebuild()
		refreshCards()
		updateAction()
		updateInfo()
	end
	function api.cashChanged()
		if layer.Enabled and carId then
			updateAction()
			updateInfo()
		end
	end
	function api.toast(text, ok)
		message.Text = text
		message.TextColor3 = if ok then C.Cash else C.Rage
		toastUntil = os.clock() + 3
	end
	return api
end

-- Opens the paint shop on one of the player's cars. `onClose` runs when it is closed (the book
-- uses it to redraw the car). Does nothing for a car that can't be customized.
function CustomizeController.open(carId, onClose)
	if not CustomizeController.available(carId) then return end
	ensure()
	if not gui then gui = build() end
	gui.open(carId, onClose)
end

function CustomizeController.start()
	if CFG.Enabled then ensure() end
end

return CustomizeController
