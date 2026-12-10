--[[ The TRADE tab of the collection book: swap copies of cars with another player in this server
	(Config.Collection.Trading, shared CarTrading, server GarageTrades; docs/CAR_ECONOMY.md stage 3).

	Two screens in one page:
	  * THE LOBBY, while no trade is open: the players in this server with their faces and one big
	    button each (INVITE, or ACCEPT / DECLINE for an invite that came in), the three steps of a
	    trade, the last result and the HISTORY of past trades;
	  * THE TABLE, while a trade is open: a step bar (ADD CARS, LOCK IN, CONFIRM), the two offers side
	    by side as car cards (the real car, its rarity colour, its condition), the player's own cars
	    underneath (a tap puts one on the table, a tap on its card takes it back), one sentence that
	    says what to do next, the warnings and the buttons.
	  When a trade goes through, a TRADE COMPLETE screen shows the cars that arrived.

	It only sends intents ("garage", "trade", action, arg) and draws the trade state the server
	sends (`state.trade`, see GarageTrades.snapshot). Nothing here decides anything: the other side's
	offer is drawn from the server's rows, never from anything a client said. Every effect (a card
	popping in, the lock glow, the countdown, the confetti) only follows that state.

	GarageView makes it with `TradeView.new(panel, top, request, kit)`; `kit` lends it the book's
	own label / button / car thumbnail helpers and sizes, so both look the same. ]]
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Copies = require(RS.RoadRage.CarCopies)
local Sfx = require(RS.RoadRage:WaitForChild("Sfx")) -- sounds play in the player's SOUND groups
local Trading = require(RS.RoadRage.CarTrading)

local C = UI.Colors
local CP = Config.Collection.Copies
local TR = Config.Collection.Trading

-- The table has room for two rows of three cards a side (Trading.MaxOffer is 6).
local COLUMNS, MAX_SLOTS = 3, 6
local CONFETTI = { C.Cash, C.Accent, C.Good, C.Purple, C.Rage }

local TradeView = {}

if Trading.maxOffer > MAX_SLOTS then
	warn(string.format("[RoadRage] Config.Collection.Trading.MaxOffer is %d, but the trade table draws %d cars a side: the rest would be traded unseen.",
		Trading.maxOffer, MAX_SLOTS))
end

local function num(value, fallback)
	return if type(value) == "number" and value == value then value else fallback
end

-- "just now", "12m ago", "5h ago", "3d ago"
local function ago(seconds)
	seconds = math.max(0, seconds)
	if seconds < 60 then return "just now" end
	if seconds < 3600 then return string.format("%dm ago", seconds // 60) end
	if seconds < 86400 then return string.format("%dh ago", seconds // 3600) end
	return string.format("%dd ago", seconds // 86400)
end

-- A saved or sent row ({ c, w, s } or { car, wear, signature }) as a CarTrading item, or nil.
local function itemOf(row)
	if type(row) ~= "table" then return nil end
	local car, wear = row.c or row[1], row.w or row[2]
	if type(car) ~= "string" or type(wear) ~= "number" then return nil end
	return { car = car, wear = wear, signature = (row.s or row[3]) == true }
end

local function rarityRank(carId)
	local car = Catalog.byId[carId]
	return if car then Catalog.rarities[car.rarity].rank else 0
end

-- A player's face. Roblox draws it from the id, so nothing is asked of the server and nothing yields.
local function headshot(userId)
	local id = math.floor(num(userId, 0))
	-- Studio's test players have negative ids, which have no picture.
	return if id > 0 then string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48", id) else ""
end

local function centered(object)
	object.TextXAlignment = Enum.TextXAlignment.Center
	return object
end

-- A sound that must never break the screen (a key the catalog doesn't have plays nothing).
local function sound(key, pitch)
	pcall(Sfx.play, key, nil, { pitch = pitch, lifetime = 6 })
end

function TradeView.new(panel, top, request, kit)
	local label, button, fit, rarityColorOf, thumb = kit.label, kit.button, kit.fit, kit.rarityColorOf, kit.thumb
	local PAGE_W, LEFT_W, RIGHT_W = kit.PAGE_W, kit.LEFT_W, kit.RIGHT_W
	local PAGE_H = kit.H - top - 14
	local SIDE_X = kit.RIGHT_X - 14 -- the page's own coordinates start 14 px into the book
	local MAX = Trading.maxOffer
	local SLOTS = math.min(MAX, MAX_SLOTS)
	local myId = if Players.LocalPlayer then Players.LocalPlayer.UserId else 0
	local page = {}
	local frame = UI.new("Frame", { Name = "Trade", Position = UDim2.fromOffset(14, top), Size = UDim2.fromOffset(PAGE_W, PAGE_H),
		BackgroundTransparency = 1, Visible = false, Parent = panel })
	page.frame = frame

	local byCar, selected = {}, nil
	local data, rev, askedAt = nil, nil, 0 -- the server's trade state, its revision, when it was last asked for
	local opensAt = 0 -- os.clock() at which CONFIRM opens
	local showLog, log, logAskedAt = false, nil, 0
	local playersKey, copiesKey, logKey = nil, nil, nil
	local copyRows = {}
	local sentAt = 0 -- one tap at a time: the host takes four actions a second
	local party, partyAt = nil, 0 -- a finished trade (`trade.last`) whose TRADE COMPLETE screen hasn't been shown yet, and when it ended
	local copiesFrom, copiesShown = nil, 0 -- the copies table the list was last built from, and how many it shows
	local seen = nil -- what the table looked like at the last paint, so a change can flash once
	local pulses = {} -- functions that stop the lobby's breathing outlines

	local function send(action, arg)
		if os.clock() < sentAt then return end
		sentAt = os.clock() + 0.3
		request("garage", "trade", action, arg)
	end

	local function clear(list)
		for _, child in list:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
	end

	------------------------------------------------------------------------------------------------
	-- The lobby
	------------------------------------------------------------------------------------------------
	local lobby = UI.new("Frame", { Name = "Lobby", Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundTransparency = 1, Parent = frame })
	local function scroller(name)
		local list = UI.new("ScrollingFrame", { Name = name, Position = UDim2.fromOffset(0, 32), Size = UDim2.fromOffset(LEFT_W, PAGE_H - 32),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
			AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Visible = false, Parent = lobby }, { UI.corner(10) })
		UI.new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 10),
			PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), Parent = list })
		return list
	end
	local ROW_W = LEFT_W - 22
	local heading = fit(label(lobby, 2, 0, LEFT_W - 100, 28, 14, C.Text), 14)
	local playersList, logList = scroller("Players"), scroller("History")
	local empty = label(lobby, 14, 44, LEFT_W - 28, 60, 12, C.Muted, UI.BodyFont)
	empty.TextWrapped = true
	empty.TextYAlignment = Enum.TextYAlignment.Top
	local logButton

	-- Right side: the three steps, the rules that keep a trade safe, what is left today, the last result.
	local info = UI.new("Frame", { Name = "Info", Position = UDim2.fromOffset(SIDE_X, 0), Size = UDim2.fromOffset(RIGHT_W, PAGE_H),
		BackgroundTransparency = 1, Parent = lobby })
	label(info, 0, 0, RIGHT_W, 20, 14, C.Text).Text = "HOW TRADING WORKS"
	local STEPS = {
		{ "INVITE A PLAYER", "Anyone in this server." },
		{ "PUT CARS ON THE TABLE", string.format("Up to %d each. Cars for cars only.", SLOTS) },
		{ "LOCK IN, THEN CONFIRM", "Read both sides. It can't be undone." },
	}
	for position, step in STEPS do
		local card = UI.new("Frame", { Position = UDim2.fromOffset(0, 24 + (position - 1) * 46), Size = UDim2.fromOffset(RIGHT_W, 42),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = info }, { UI.corner(8) })
		local badge = centered(label(card, 7, 7, 28, 28, 16, C.Text))
		badge.BackgroundTransparency = 0
		badge.BackgroundColor3 = C.Blue
		badge.Text = tostring(position)
		UI.round().Parent = badge
		fit(label(card, 44, 5, RIGHT_W - 50, 16, 12, C.Text), 12).Text = step[1]
		fit(label(card, 44, 21, RIGHT_W - 50, 16, 11, C.Muted, UI.BodyFont), 11).Text = step[2]
	end
	-- Five lines at most in this box; anything longer is cut, never run into the line below.
	local rules = label(info, 0, 164, RIGHT_W, 62, 10, C.Muted, UI.BodyFont)
	rules.TextWrapped = true
	rules.TextYAlignment = Enum.TextYAlignment.Top
	rules.TextTruncate = Enum.TextTruncate.AtEnd
	rules.Text = string.format(
		"A car you get can't be traded again for %d days. Never trade for a promise of something outside this screen. Selling cars for Robux or real money breaks Roblox's rules. Report scams from the Roblox menu.",
		TR.RelockDays)
	local why = label(info, 0, 230, RIGHT_W, 32, 12, C.Warning, UI.BodyFont)
	why.TextTruncate = Enum.TextTruncate.AtEnd
	why.TextWrapped = true
	why.TextYAlignment = Enum.TextYAlignment.Top
	local lastTitle = label(info, 0, 266, RIGHT_W, 14, 10, C.Muted)
	local lastText = label(info, 0, 280, RIGHT_W, PAGE_H - 280, 11, C.Text, UI.BodyFont)
	lastText.TextTruncate = Enum.TextTruncate.AtEnd
	lastText.TextWrapped = true
	lastText.TextYAlignment = Enum.TextYAlignment.Top

	------------------------------------------------------------------------------------------------
	-- The table
	------------------------------------------------------------------------------------------------
	local deal = UI.new("Frame", { Name = "Table", Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundTransparency = 1, Visible = false, Parent = frame })

	-- The step bar: where the trade is, in three words.
	local STEP_W = math.floor((PAGE_W - 12) / 3)
	local stepPills = {}
	for position, text in { "1   ADD CARS", "2   LOCK IN", "3   CONFIRM" } do
		local pill = centered(fit(label(deal, (position - 1) * (STEP_W + 6), 0, STEP_W, 24, 12, C.Muted), 12))
		pill.BackgroundTransparency = 0
		pill.BackgroundColor3 = C.Panel
		pill.Text = text
		UI.round().Parent = pill
		stepPills[position] = pill
	end

	-- The two offers. Each is a panel of cards; the centre column between them carries the countdown.
	local OFFER_Y, OFFER_W, OFFER_H = 30, 296, 152
	local SLOT_W = math.floor((OFFER_W - 12 - (COLUMNS - 1) * 5) / COLUMNS)
	local SLOT_H = 58
	local function offerPanel(name, x, mineSide)
		local box = UI.new("Frame", { Name = name, Position = UDim2.fromOffset(x, OFFER_Y), Size = UDim2.fromOffset(OFFER_W, OFFER_H),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = deal }, { UI.corner(10) })
		local stroke = UI.stroke(C.PanelLight, 2)
		stroke.Parent = box
		local face = UI.new("ImageLabel", { Position = UDim2.fromOffset(6, 3), Size = UDim2.fromOffset(20, 20), BackgroundColor3 = C.PanelLight,
			BorderSizePixel = 0, Image = "", Parent = box }, { UI.round() })
		local title = fit(label(box, 32, 3, OFFER_W - 140, 20, 12, C.Text), 12)
		title.TextTruncate = Enum.TextTruncate.AtEnd
		-- LOCKED / CONFIRMED, stamped on when that side commits.
		local badge = centered(fit(label(box, OFFER_W - 106, 4, 100, 18, 10, C.Ink), 10))
		badge.BackgroundTransparency = 0
		badge.BackgroundColor3 = C.Cash
		badge.Visible = false
		UI.round().Parent = badge
		local slots = {}
		for position = 1, SLOTS do
			local column, row = (position - 1) % COLUMNS, (position - 1) // COLUMNS
			-- Anchored at its middle, so a card pops out of its own centre.
			local slot = UI.new("TextButton", { Name = "Slot" .. position, Text = "", AutoButtonColor = mineSide, Selectable = mineSide,
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(6 + column * (SLOT_W + 5) + SLOT_W / 2, 28 + row * (SLOT_H + 4) + SLOT_H / 2),
				Size = UDim2.fromOffset(SLOT_W, SLOT_H), BackgroundColor3 = C.Ink, BorderSizePixel = 0, Parent = box }, { UI.corner(7) })
			local edge = UI.stroke(C.PanelLight, 1.5, 0.4)
			edge.Parent = slot
			local plus = centered(label(slot, 0, 0, SLOT_W, SLOT_H, 22, C.PanelLight))
			plus.Text = if mineSide then "+" else ""
			local carName = centered(fit(label(slot, 3, SLOT_H - 25, SLOT_W - 6, 13, 11, C.Text), 11))
			local condition = centered(fit(label(slot, 3, SLOT_H - 13, SLOT_W - 6, 11, 9, C.Muted, UI.BodyFont), 9))
			slots[position] = { frame = slot, stroke = edge, plus = plus, name = carName, condition = condition, key = "", uid = nil }
			if mineSide then
				slot.Activated:Connect(function()
					local uid = slots[position].uid
					if uid then send("remove", uid) end
				end)
			end
		end
		return { box = box, stroke = stroke, face = face, title = title, badge = badge, slots = slots }
	end
	local CENTRE_X, CENTRE_W = OFFER_W, PAGE_W - OFFER_W * 2
	local givePanel = offerPanel("Give", 0, true)
	local getPanel = offerPanel("Get", PAGE_W - OFFER_W, false)
	local emblem = centered(label(deal, CENTRE_X, OFFER_Y + 44, CENTRE_W, 34, 26, C.Text))
	emblem.Text = "🔁"
	local countdown = centered(label(deal, CENTRE_X, OFFER_Y + 80, CENTRE_W, 40, 34, C.Accent, UI.DisplayFont))
	local spin = nil -- the tween that turns the emblem while the swap runs

	-- The player's own cars, three across: a tap puts one on the table.
	local INV_Y = OFFER_Y + OFFER_H + 6
	local invTitle = fit(label(deal, 2, INV_Y, PAGE_W - 4, 16, 11, C.Muted), 11)
	local INV_H = PAGE_H - 44 - (INV_Y + 18)
	local CHIP_W = math.floor((PAGE_W - 20 - (COLUMNS - 1) * 4) / COLUMNS)
	local copiesList = UI.new("ScrollingFrame", { Name = "Copies", Position = UDim2.fromOffset(0, INV_Y + 18), Size = UDim2.fromOffset(PAGE_W, INV_H),
		BackgroundColor3 = C.Panel, BorderSizePixel = 0, ScrollBarThickness = 5, ScrollBarImageColor3 = C.Good,
		AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Parent = deal }, { UI.corner(10) })
	UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(CHIP_W, 24), CellPadding = UDim2.fromOffset(4, 4),
		SortOrder = Enum.SortOrder.LayoutOrder, Parent = copiesList })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 9),
		PaddingTop = UDim.new(0, 5), PaddingBottom = UDim.new(0, 5), Parent = copiesList })
	local noCars = centered(label(deal, 10, INV_Y + 18, PAGE_W - 20, INV_H, 12, C.Muted, UI.BodyFont))
	noCars.TextWrapped = true

	-- The bottom line: what to do next, the warnings, the buttons.
	local TEXT_W = 330
	local status = fit(label(deal, 2, PAGE_H - 41, TEXT_W, 17, 13, C.Text), 13)
	-- At most two short lines (CarTrading.warnings); anything longer is cut, never spilled on the buttons.
	local warning = label(deal, 2, PAGE_H - 24, TEXT_W, 24, 10, C.Rage, UI.BodyFont)
	warning.TextWrapped = true
	warning.TextYAlignment = Enum.TextYAlignment.Top
	warning.TextTruncate = Enum.TextTruncate.AtEnd
	warning.ClipsDescendants = true
	local BUTTON_X, BUTTON_Y = TEXT_W + 8, PAGE_H - 36
	local cancel, unlock, main, glow, glowRest, stopGlow

	local function copyByUid(uid)
		for _, copies in byCar do
			for _, copy in copies do
				if copy.uid == uid then return copy end
			end
		end
		return nil
	end
	local function live()
		return if data and type(data.live) == "table" then data.live else nil
	end
	local function mine()
		local trade = live()
		return if trade and type(trade.mine) == "table" then trade.mine else {}
	end
	local function offeredOf(carId)
		local total = 0
		for _, uid in mine() do
			local copy = copyByUid(uid)
			if copy and copy.car == carId then total += 1 end
		end
		return total
	end

	-- One card of an offer. Rebuilt only when what it shows has changed; `flash` pops a new car in.
	local function fillSlot(slot, item, uid, flash)
		local key = if item then string.format("%s|%s|%s|%s", item.car, tostring(item.wear), tostring(item.signature), tostring(uid)) else ""
		slot.uid = uid
		if slot.key == key then return end
		slot.key = key
		if slot.view then
			slot.view:Destroy()
			slot.view = nil
		end
		if not item then
			slot.plus.Visible = true
			slot.name.Text, slot.condition.Text = "", ""
			slot.stroke.Color, slot.stroke.Transparency = C.PanelLight, 0.4
			slot.frame.BackgroundColor3 = C.Ink
			return
		end
		local car = Catalog.byId[item.car]
		local color = if car then rarityColorOf(car.rarity) else C.Text
		slot.plus.Visible = false
		slot.view = thumb(slot.frame, 2, 1, SLOT_W - 4, SLOT_H - 25, item.car)
		slot.name.Text = if car then car.label else item.car
		slot.name.TextColor3 = color
		slot.condition.Text = Copies.label(item.wear, item.signature) .. string.format("  %.0f%%", item.wear * 100)
		slot.condition.TextColor3 = if item.signature then CP.SignatureColor else Copies.condition(item.wear).color
		slot.stroke.Color, slot.stroke.Transparency = if item.signature then CP.SignatureColor else color, 0
		slot.frame.BackgroundColor3 = UI.darken(color, 0.82)
		if flash then UI.pop(slot.frame, 0.55) end
	end

	-- A side's outline and stamp: plain, LOCKED or CONFIRMED. `flash` = it has just changed.
	local function dressPanel(side, locked, confirmed, flash)
		local color = if confirmed then C.Cash elseif locked then C.Accent else C.PanelLight
		if flash then
			UI.tween(side.stroke, UI.Motion.Base, { Color = color })
		else
			side.stroke.Color = color
		end
		side.badge.Text = if confirmed then "CONFIRMED" elseif locked then "LOCKED IN" else ""
		side.badge.BackgroundColor3 = color
		if locked or confirmed then
			if flash or not side.badge.Visible then UI.pop(side.badge, 0.4) end
		else
			side.badge.Visible = false
		end
	end

	-- The TRADE COMPLETE screen: a button, so it swallows every tap meant for the table behind it.
	local done = UI.new("TextButton", { Name = "Done", Text = "", AutoButtonColor = false, Selectable = false,
		Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundColor3 = C.Ink, BackgroundTransparency = 0.04, BorderSizePixel = 0,
		Visible = false, ZIndex = 5, Parent = frame }, { UI.corner(10) })
	local doneTitle = centered(label(done, 0, 14, PAGE_W, 48, 40, C.Cash, UI.DisplayFont))
	doneTitle.Text = "TRADE COMPLETE!"
	UI.textStroke(doneTitle, 3, 0)
	local doneWith = centered(label(done, 0, 62, PAGE_W, 18, 12, C.Muted, UI.BodyFont))
	local doneGot = centered(label(done, 0, 88, PAGE_W, 16, 12, C.Text))
	local doneCards = UI.new("Frame", { Name = "Cards", Position = UDim2.fromOffset(0, 108), Size = UDim2.fromOffset(PAGE_W, 100),
		BackgroundTransparency = 1, Parent = done })
	local doneNote = centered(label(done, 0, 214, PAGE_W, 16, 10, C.Muted, UI.BodyFont))
	local doneClose = button(done, "Close", "NICE!", (PAGE_W - 200) / 2, PAGE_H - 62, 200, 42, C.Cash, function() done.Visible = false end)
	doneClose.TextColor3 = C.Ink
	fit(doneClose, 18)

	local function confetti()
		for index = 1, 26 do
			local size = math.random(6, 11)
			local bit = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(PAGE_W / 2, 40),
				Size = UDim2.fromOffset(size, size), Rotation = math.random(0, 90), BorderSizePixel = 0,
				BackgroundColor3 = CONFETTI[(index - 1) % #CONFETTI + 1], ZIndex = 6, Parent = done }, { UI.corner(2) })
			local tween = TweenService:Create(bit, TweenInfo.new(0.9 + math.random() * 0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Position = UDim2.fromOffset(math.random(10, PAGE_W - 10), math.random(70, PAGE_H - 10)),
				Rotation = math.random(-360, 360), BackgroundTransparency = 1,
			})
			tween.Completed:Once(function() bit:Destroy() end)
			tween:Play()
		end
	end

	local function showParty(last)
		clear(doneCards)
		local got = {}
		for _, row in if type(last.got) == "table" then last.got else {} do
			local item = itemOf(row)
			if item and #got < MAX_SLOTS then table.insert(got, item) end
		end
		table.sort(got, function(a, b)
			local ra, rb = rarityRank(a.car), rarityRank(b.car)
			if ra ~= rb then return ra > rb end
			return a.wear < b.wear
		end)
		doneWith.Text = if type(last.with) == "string" then "with " .. last.with else ""
		doneGot.Text = if #got > 0 then "YOU GOT" else "Nothing came back: this one was a gift."
		doneNote.Text = if #got > 0 then string.format("New cars can't be traded again for %d days.", TR.RelockDays) else ""
		local CARD_W, CARD_H, GAP = 98, 96, 8
		local x = (PAGE_W - (#got * CARD_W + math.max(0, #got - 1) * GAP)) / 2
		local best = 0
		for position, item in got do
			local car = Catalog.byId[item.car]
			local color = if car then rarityColorOf(car.rarity) else C.Text
			best = math.max(best, rarityRank(item.car))
			local card = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromOffset(x + (position - 1) * (CARD_W + GAP) + CARD_W / 2, CARD_H / 2 + 2),
				Size = UDim2.fromOffset(CARD_W, CARD_H), BackgroundColor3 = UI.darken(color, 0.82), BorderSizePixel = 0,
				Visible = false, Parent = doneCards }, { UI.corner(8) })
			UI.stroke(if item.signature then CP.SignatureColor else color, 2).Parent = card
			thumb(card, 3, 2, CARD_W - 6, 58, item.car)
			local carName = centered(fit(label(card, 4, 62, CARD_W - 8, 16, 12, color), 12))
			carName.Text = if car then car.label else item.car
			local condition = centered(fit(label(card, 4, 78, CARD_W - 8, 13, 10, C.Muted, UI.BodyFont), 10))
			condition.Text = Copies.label(item.wear, item.signature)
			condition.TextColor3 = if item.signature then CP.SignatureColor else Copies.condition(item.wear).color
			-- One after another, like cards being dealt.
			task.delay(0.25 + (position - 1) * 0.14, function()
				if card.Parent and done.Visible then
					UI.pop(card, 0.3)
					sound("Click", 1 + position * 0.08)
				end
			end)
		end
		done.Visible = true
		UI.pop(doneTitle, 0.5)
		confetti()
		-- The kazoo fanfare is kept for an Epic or better, like the delivery of a crate car.
		local epic = Catalog.rarities.Epic
		sound(if epic and best >= epic.rank then "RevealBig" else "RevealHit")
	end

	-- The player list: rebuilt only when it changed, so a state message doesn't scroll it to the top.
	local function paintPlayers()
		local players = if data and type(data.players) == "table" then data.players else {}
		local blocked = data ~= nil and data.why ~= nil
		local key = if blocked then "x" else "-"
		for _, row in players do
			key ..= string.format("|%s:%s:%s:%s", tostring(row.id), tostring(row.name), tostring(row.asked), tostring(row.can))
		end
		if key == playersKey then return #players end
		playersKey = key
		for _, stop in pulses do stop() end
		table.clear(pulses)
		clear(playersList)
		for position, row in players do
			if type(row) == "table" and type(row.id) == "number" then
				local incoming = row.asked == "in"
				local line = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 50), BackgroundColor3 = if incoming then C.PanelLight else C.Ink,
					BorderSizePixel = 0, LayoutOrder = position, Parent = playersList }, { UI.corner(8) })
				UI.new("ImageLabel", { Position = UDim2.fromOffset(7, 7), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = C.PanelLight,
					BorderSizePixel = 0, Image = headshot(row.id), Parent = line }, { UI.round() })
				-- The words get whatever room the row's buttons leave.
				local textW = if incoming then ROW_W - 240 elseif row.can == true and not blocked and row.asked ~= "out" then ROW_W - 178 else ROW_W - 62
				local name = fit(label(line, 52, 7, textW, 20, 14, C.Text), 14)
				name.TextTruncate = Enum.TextTruncate.AtEnd
				name.Text = tostring(row.name)
				local note = label(line, 52, 27, textW, 16, 11, C.Muted, UI.BodyFont)
				note.TextTruncate = Enum.TextTruncate.AtEnd
				if incoming then
					-- An invite is the one row that should catch the eye.
					local edge = UI.stroke(C.Accent, 2)
					edge.Parent = line
					table.insert(pulses, UI.pulse(edge, 0, 0.7))
					note.Text, note.TextColor3 = "wants to trade with you!", C.Accent
					local accept = button(line, "Accept", "ACCEPT", ROW_W - 178, 8, 90, 34, C.Cash, function() send("accept", row.id) end)
					accept.TextColor3 = C.Ink
					fit(accept, 13)
					fit(button(line, "Decline", "DECLINE", ROW_W - 82, 8, 76, 34, C.Steel, function() send("decline", row.id) end), 12)
				elseif row.asked == "out" then
					note.Text, note.TextColor3 = "Invite sent. Waiting for an answer…", C.Good
				elseif row.can == true and not blocked then
					note.Text = "Ready to trade"
					fit(button(line, "Invite", "🤝 INVITE", ROW_W - 116, 8, 110, 34, C.Blue, function() send("invite", row.id) end), 13)
				elseif row.can == true then
					note.Text = ""
				else
					-- Only yes or no: why someone can't trade is their business.
					note.Text = "Can't trade right now"
					name.TextTransparency = 0.4
				end
			end
		end
		return #players
	end

	local function paintLog()
		local rows = log or {}
		local key = tostring(#rows) .. ":" .. tostring(rows[1] and rows[1].t)
		if key == logKey then return end
		logKey = key
		clear(logList)
		local now = os.time()
		local function side(list)
			local parts = {}
			for _, row in if type(list) == "table" then list else {} do
				local item = itemOf(row)
				if item then table.insert(parts, Trading.itemText(item)) end
			end
			return if #parts > 0 then table.concat(parts, ", ") else "nothing"
		end
		for position, row in rows do
			if type(row) == "table" then
				local line = UI.new("Frame", { Size = UDim2.fromOffset(ROW_W, 62), BackgroundColor3 = C.Ink, BorderSizePixel = 0,
					LayoutOrder = position, Parent = logList }, { UI.corner(8) })
				local head = label(line, 10, 3, ROW_W - 20, 16, 12, C.Text)
				head.TextTruncate = Enum.TextTruncate.AtEnd
				head.Text = string.format("%s   ·   %s", tostring(row.n or "A player"), ago(now - num(row.t, now)))
				local gave = label(line, 10, 20, ROW_W - 20, 19, 10, C.Muted, UI.BodyFont)
				gave.TextTruncate = Enum.TextTruncate.AtEnd
				gave.Text = "You gave: " .. side(row.g)
				local got = label(line, 10, 39, ROW_W - 20, 19, 10, C.Cash, UI.BodyFont)
				got.TextTruncate = Enum.TextTruncate.AtEnd
				got.Text = "You got: " .. side(row.r)
			end
		end
	end

	-- The player's copies while a trade is open, best rarity first.
	local function paintCopies()
		-- The book hands over a new table only when the copies changed, so the list is sorted and
		-- compared once per change, not on every state message.
		local shown = nil
		if byCar ~= copiesFrom then
			copiesFrom = byCar
			shown = {}
			for carId, copies in byCar do
				local car = Catalog.byId[carId]
				if car and Trading.accepts(carId) then
					for _, copy in copies do
						table.insert(shown, { copy = copy, car = car })
					end
				end
			end
			table.sort(shown, function(a, b)
				local ra, rb = rarityRank(a.car.id), rarityRank(b.car.id)
				if ra ~= rb then return ra > rb end
				if a.car.label ~= b.car.label then return a.car.label < b.car.label end
				return Copies.better(a.copy, b.copy)
			end)
			copiesShown = #shown
			local uids = table.create(#shown)
			for position, item in shown do uids[position] = item.copy.uid end
			local key = table.concat(uids, "|")
			if key == copiesKey then
				-- The same copies in the same order: the rows stay, only their copy data is refreshed.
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
				local color = rarityColorOf(car.rarity)
				local b = UI.new("TextButton", { Name = copy.uid, Text = "", AutoButtonColor = true, BackgroundColor3 = C.Ink,
					BorderSizePixel = 0, LayoutOrder = position, Parent = copiesList }, { UI.corner(6) })
				local stroke = UI.stroke(C.Cash, 2)
				stroke.Enabled = false
				stroke.Parent = b
				-- The rarity, as a bar of its colour down the left edge.
				UI.new("Frame", { Position = UDim2.fromOffset(4, 4), Size = UDim2.fromOffset(4, 16), BackgroundColor3 = color,
					BorderSizePixel = 0, Parent = b }, { UI.corner(2) })
				local name = fit(label(b, 13, 0, CHIP_W - 112, 24, 12, color), 12)
				name.TextTruncate = Enum.TextTruncate.AtEnd
				name.Text = car.label
				local tag = fit(label(b, CHIP_W - 98, 0, 92, 24, 10, C.Muted, UI.BodyFont), 10)
				tag.TextXAlignment = Enum.TextXAlignment.Right
				tag.TextTruncate = Enum.TextTruncate.AtEnd
				local row = { frame = b, stroke = stroke, name = name, tag = tag, copy = copy }
				b.Activated:Connect(function()
					local trade = live()
					if not trade or trade.running then return end
					send(if table.find(mine(), copy.uid) then "remove" else "add", copy.uid)
				end)
				table.insert(copyRows, row)
			end
		end
		local offer, now = mine(), os.time()
		for _, row in copyRows do
			local copy = row.copy
			local picked = table.find(offer, copy.uid) ~= nil
			local hold = Trading.holdLeft(copy.hold, now)
			local driving = not picked and copy.car == selected and #(byCar[copy.car] or {}) - offeredOf(copy.car) <= 1
			row.frame.BackgroundColor3 = if picked then C.PanelLight else C.Ink
			row.stroke.Enabled = picked
			if picked then
				row.tag.Text, row.tag.TextColor3 = "ON THE TABLE", C.Cash
			elseif hold > 0 then
				row.tag.Text, row.tag.TextColor3 = "ON HOLD " .. Trading.spanText(hold), C.Muted
			elseif driving then
				row.tag.Text, row.tag.TextColor3 = "DRIVING", C.Muted
			else
				row.tag.Text = Copies.label(copy.wear, copy.signature) .. string.format("  %.0f%%", copy.wear * 100)
				row.tag.TextColor3 = if copy.signature then CP.SignatureColor else Copies.condition(copy.wear).color
			end
			row.name.TextTransparency = if not picked and (hold > 0 or driving) then 0.5 else 0
		end
		return copiesShown
	end

	-- The button's own outline does the breathing (an object draws one outline, so a second
	-- UIStroke on it would not show): white and thick while it glows, then back to what it was.
	local function setGlow(on)
		if not glow then return end
		if on and not stopGlow then
			glow.Color, glow.Thickness = C.Text, 3
			stopGlow = UI.pulse(glow, 0, 0.8)
		elseif not on and stopGlow then
			stopGlow()
			stopGlow = nil
			glow.Color, glow.Thickness, glow.Transparency = glowRest.Color, glowRest.Thickness, glowRest.Transparency
		end
	end

	local function setSpin(on)
		if on and not spin then
			emblem.Rotation = 0
			spin = TweenService:Create(emblem, TweenInfo.new(1.1, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1), { Rotation = 360 })
			spin:Play()
		elseif not on and spin then
			spin:Cancel()
			spin = nil
			emblem.Rotation = 0
		end
	end

	local function paintDeal()
		local trade = live()
		if not trade then return end
		local other = if type(trade.with) == "table" then tostring(trade.with.name) else "them"
		local otherId = if type(trade.with) == "table" then num(trade.with.id, 0) else 0
		-- A new trade starts with nothing to compare against, so nothing flashes on its first paint.
		local fresh = not seen or seen.with ~= otherId
		if fresh then seen = { with = otherId, give = {}, get = {} } end
		setSpin(trade.running == true)
		-- While the swap runs the copies are already leaving the list: both sides stay as they were.
		if trade.running then
			page.ready = false
			main.Text, main.BackgroundColor3, main.TextColor3 = "TRADING…", C.PanelLight, C.Muted
			status.Text, status.TextColor3 = "Swapping the cars. Don't leave.", C.Accent
			warning.Text, countdown.Text = "", ""
			cancel.Visible, unlock.Visible = false, false
			main.Position = UDim2.fromOffset(BUTTON_X, BUTTON_Y)
			main.Size = UDim2.fromOffset(PAGE_W - BUTTON_X, 36)
			setGlow(false)
			return
		end
		local give, giveUids, get, lastOf, counted = {}, {}, {}, {}, {}
		for _, uid in mine() do
			local copy = copyByUid(uid)
			if copy then
				table.insert(give, { car = copy.car, wear = copy.wear, signature = copy.signature })
				table.insert(giveUids, uid)
				counted[copy.car] = (counted[copy.car] or 0) + 1
			end
		end
		for carId, amount in counted do
			if #(byCar[carId] or {}) - amount < 1 then table.insert(lastOf, carId) end
		end
		table.sort(lastOf)
		for _, row in if type(trade.theirs) == "table" then trade.theirs else {} do
			local item = itemOf(row)
			if item then table.insert(get, item) end
		end
		givePanel.face.Image, getPanel.face.Image = headshot(myId), headshot(otherId)
		givePanel.title.Text = string.format("YOU GIVE   %d / %d", #give, MAX)
		getPanel.title.Text = string.format("%s GIVES   %d / %d", string.upper(other), #get, MAX)
		-- A car that wasn't on the table at the last paint pops in, with a tick: mine low, theirs high.
		-- (Compared with everything that was on the table, not slot by slot: taking a car off moves
		-- the ones after it up, and those are not new.)
		local added = false
		local nowGive, nowGet = {}, {}
		for position = 1, SLOTS do
			local mineKey = giveUids[position]
			local theirs = get[position]
			local theirKey = if theirs then string.format("%s|%s|%s", theirs.car, tostring(theirs.wear), tostring(theirs.signature)) else nil
			local newMine = mineKey ~= nil and not fresh and not seen.give[mineKey]
			-- Two copies alike count separately: the second one of a pair is new when one was there.
			local theirCount = if theirKey then (nowGet[theirKey] or 0) + 1 else 0
			local newTheirs = theirKey ~= nil and not fresh and theirCount > (seen.get[theirKey] or 0)
			fillSlot(givePanel.slots[position], give[position], mineKey, newMine)
			fillSlot(getPanel.slots[position], theirs, nil, newTheirs)
			if mineKey then nowGive[mineKey] = true end
			if theirKey then nowGet[theirKey] = theirCount end
			if newTheirs then added = true end
		end
		seen.give, seen.get = nowGive, nowGet
		if added and frame.Visible then sound("Click", 1.25) end
		local lockedMe, lockedThem = trade.lockedMe == true, trade.lockedThem == true
		local confirmedMe, confirmedThem = trade.confirmedMe == true, trade.confirmedThem == true
		dressPanel(givePanel, lockedMe, confirmedMe, not fresh and (seen.lockedMe ~= lockedMe or seen.confirmedMe ~= confirmedMe))
		dressPanel(getPanel, lockedThem, confirmedThem, not fresh and (seen.lockedThem ~= lockedThem or seen.confirmedThem ~= confirmedThem))
		if not fresh and frame.Visible and ((lockedThem and not seen.lockedThem) or (confirmedThem and not seen.confirmedThem)) then
			sound("Notify")
		end
		seen.lockedMe, seen.lockedThem, seen.confirmedMe, seen.confirmedThem = lockedMe, lockedThem, confirmedMe, confirmedThem
		warning.Text = table.concat(Trading.warnings(give, get, lastOf), "\n")
		-- The buttons, the step bar and the one sentence follow the trade's stage.
		local both = lockedMe and lockedThem
		local left = math.ceil(opensAt - os.clock())
		local caption, color, ready = "🔒 LOCK IN", C.Blue, true
		status.TextColor3 = C.Text
		if not lockedMe then
			status.Text = if lockedThem then other .. " has locked in. Read their side, then lock in."
				elseif #give + #get == 0 then "Tap your cars below to put them on the table."
				else "Happy with both sides? Lock in. Any change unlocks you both."
			ready = #give + #get > 0
			if not ready then color = C.PanelLight end
		elseif not both then
			caption, color, ready = "LOCKED IN", C.PanelLight, false
			status.Text = "Waiting for " .. other .. " to lock in."
		elseif confirmedMe then
			caption, color, ready = "CONFIRMED", C.PanelLight, false
			status.Text = "Waiting for " .. other .. " to confirm."
		elseif left > 0 then
			caption, color, ready = string.format("CONFIRM IN %d", left), C.PanelLight, false
			status.Text = "Read both sides. A trade can't be undone."
			status.TextColor3 = C.Warning
		else
			caption, color = "✅ CONFIRM TRADE", C.Cash
			status.Text = if confirmedThem then other .. " has confirmed. A trade can't be undone."
				else "Read both sides. A trade can't be undone."
			status.TextColor3 = C.Warning
		end
		-- The countdown is the big number between the two offers.
		countdown.Text = if both and not confirmedMe and left > 0 then tostring(left) else ""
		emblem.TextTransparency = if countdown.Text ~= "" then 0.6 else 0
		local stage = if both then 3 elseif lockedMe or lockedThem or #give + #get > 0 then 2 else 1
		for position, pill in stepPills do
			pill.BackgroundColor3 = if position == stage then C.Blue elseif position < stage then UI.darken(C.Cash, 0.55) else C.Panel
			pill.TextColor3 = if position == stage then C.Text elseif position < stage then C.Cash else C.Muted
		end
		page.ready = ready
		main.Text = caption
		main.BackgroundColor3 = color
		main.TextColor3 = if ready then (if color == C.Cash then C.Ink else C.Text) else C.Muted
		-- CONFIRM breathes when it is the one thing left to press.
		setGlow(ready and color == C.Cash)
		local locked = lockedMe or lockedThem
		cancel.Visible = true
		unlock.Visible = locked
		local x = BUTTON_X + (if locked then 152 else 76)
		main.Position = UDim2.fromOffset(x, BUTTON_Y)
		main.Size = UDim2.fromOffset(PAGE_W - x, 36)
	end

	local function paint()
		local trade = live()
		lobby.Visible = trade == nil
		deal.Visible = trade ~= nil
		playersList.Visible = trade == nil and not showLog
		logList.Visible = trade == nil and showLog
		logButton.Text = if showLog then "PLAYERS" else "HISTORY"
		empty.Text = ""
		-- Only on the lobby, and only while it is news: a book that was closed when the swap ended
		-- doesn't throw confetti over the next trade.
		if party and (trade ~= nil or os.clock() - partyAt > 60) then
			party = nil
		elseif party then
			local last = party
			party = nil
			showParty(last)
		end
		if trade then
			local total = paintCopies()
			invTitle.Text = string.format("YOUR CARS   ·   TAP ONE TO PUT IT ON THE TABLE   ·   %d", total)
			noCars.Text = if total == 0 then "You have no cars to trade yet. Open a crate first." else ""
			paintDeal()
			return
		end
		seen = nil
		setGlow(false)
		setSpin(false)
		if showLog then
			heading.Text = "YOUR LAST TRADES"
			paintLog()
			if not log then
				empty.Text = "Loading…"
			elseif #log == 0 then
				empty.Text = "No trades yet."
			end
		else
			heading.Text = "PLAYERS IN THIS SERVER"
			if not data then
				empty.Text = "Loading…"
			elseif paintPlayers() == 0 then
				empty.Text = "Nobody else is here yet. Trading needs another player in this server."
			end
		end
		why.Text = if not data then "" elseif data.why then tostring(data.why)
			else string.format("%d trade%s left today.", num(data.left, 0), if num(data.left, 0) == 1 then "" else "s")
		why.TextColor3 = if data and data.why then C.Warning else C.Muted
		local last = data and data.last
		if type(last) == "table" and type(last.text) == "string" then
			lastTitle.Text = if last.ok == true then "LAST TRADE" else "LAST TRY"
			lastText.Text = last.text
			lastText.TextColor3 = if last.ok == true then C.Cash else C.Text
		else
			lastTitle.Text, lastText.Text = "", ""
		end
	end

	logButton = button(lobby, "History", "HISTORY", LEFT_W - 92, 0, 92, 26, C.Panel, function()
		showLog = not showLog
		-- The history is only sent when asked for.
		if showLog and os.clock() >= logAskedAt then
			logAskedAt = os.clock() + 5
			request("garage", "trade", "log")
		end
		paint()
	end)
	fit(logButton, 11)
	cancel = button(deal, "Cancel", "CANCEL", BUTTON_X, BUTTON_Y, 70, 36, C.Steel, function() send("cancel") end)
	fit(cancel, 11)
	unlock = button(deal, "Unlock", "CHANGE", BUTTON_X + 76, BUTTON_Y, 70, 36, C.Steel, function() send("unlock") end)
	fit(unlock, 11)
	main = button(deal, "Main", "🔒 LOCK IN", BUTTON_X + 76, BUTTON_Y, PAGE_W - BUTTON_X - 76, 36, C.Blue, function()
		local trade = live()
		if not trade or not page.ready then return end
		-- With the revision of the offers on screen: the server refuses if they changed meanwhile.
		send(if trade.lockedMe then "confirm" else "lock", trade.rev)
	end)
	fit(main, 15)
	glow = main:FindFirstChildOfClass("UIStroke")
	if glow then glowRest = { Color = glow.Color, Thickness = glow.Thickness, Transparency = glow.Transparency } end

	-- Every state message passes through here, open tab or not: the trade state rides along only
	-- when it changed, and a revision without it means this view missed one, so it asks.
	function page.take(state)
		if type(state) ~= "table" then return end
		local sent = num(state.tradeRev, nil)
		if type(state.trade) == "table" then
			local had = data ~= nil
			local before = data and type(data.last) == "table" and data.last.seq
			data, rev = state.trade, sent
			local trade = live()
			if trade and type(trade.confirmIn) == "number" then opensAt = os.clock() + trade.confirmIn end
			local last = data.last
			local ended = had and type(last) == "table" and last.seq ~= before
			-- A trade that went through gets its TRADE COMPLETE screen at the next paint of this tab.
			if ended then party, partyAt = if last.ok == true then last else nil, os.clock() end
			-- Between two trades there is always a state without one: what the table looked like goes.
			if not trade then seen = nil end
			if type(data.log) == "table" then
				log, logKey = data.log, nil
			elseif ended and log then
				-- A trade just ended: the history on screen is one short. Ask for it again.
				log, logAskedAt = nil, os.clock() + 5
				request("garage", "trade", "log")
			end
		elseif sent and sent ~= rev and os.clock() >= askedAt then
			askedAt = os.clock() + 3
			request("garage", "trade", "state")
		end
	end

	-- `copies` by car id, best first; `equipped` = the car being driven.
	function page.refresh(copies, equipped)
		byCar, selected = copies, equipped
		if frame.Visible then paint() end
	end

	-- The tab was opened: who can trade changes with time (playtime, the day), so ask afresh.
	function page.opened()
		if os.clock() >= askedAt then
			askedAt = os.clock() + 3
			request("garage", "trade", "state")
		end
		paint()
	end

	-- Whether a copy is on the table in the live trade (the INVENTORY tab marks it).
	function page.offered(uid)
		return table.find(mine(), uid) ~= nil
	end

	-- Whether the tab should catch the eye: an invite is waiting, or a trade is open.
	function page.calling()
		if not data then return false end
		if live() then return true end
		for _, row in if type(data.players) == "table" then data.players else {} do
			if type(row) == "table" and row.asked == "in" then return true end
		end
		return false
	end

	local lastWait = nil
	function page.tick()
		if not frame.Visible then return end
		local trade = live()
		if not trade then
			-- Who can trade changes with time and nobody is told: look again now and then.
			if os.clock() >= askedAt + 17 then
				askedAt = os.clock() + 3
				request("garage", "trade", "state")
			end
			return
		end
		-- The countdown on CONFIRM, without rebuilding anything else.
		local left = math.ceil(opensAt - os.clock())
		if left ~= lastWait then
			-- A tick for each second of the countdown, a little higher each time.
			if lastWait and left > 0 and left < lastWait and trade.lockedMe == true and trade.lockedThem == true and trade.confirmedMe ~= true then
				sound("Click", 1.6 - left * 0.08)
			end
			lastWait = left
			paintDeal()
		end
	end

	return page
end

return TradeView
