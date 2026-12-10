--[[
	Phone/Arcade: the 🕹️ Arcade app (Config.Arcade; brief: docs/PHONE_AND_FIRST_PERSON.md, "Arcade").
	Two skill games on the in-car phone, like an arcade cabinet: 🏗️ Car Stacker (tap to drop each car
	on the one below; overhang gets chopped) and 🏎️ Fast Lane (tap left or right to dodge oncoming
	traffic and grab 🔩). Both speed up, both are pure timing, and your score pays 🔩 Bolts up to a
	daily cap. Every play is free: nothing is ever staked (Roblox bans playable gambling).

	How a round runs
	  - PLAY asks the server for a round ("start"); it answers with a seed ("round"). A countdown,
	    then the game runs here with shared/ArcadeGames at a fixed Config.Arcade.TickRate, and every
	    tap is written down with the tick it landed on.
	  - When the run ends (a crash, the time limit, ‹ back, another app, or the phone going away)
	    the taps go back ("finish"). The server replays the round from the seed and those taps and
	    pays from ITS score ("result"). The phone's own score is only shown until the answer comes.
	  - A result that arrives while the app isn't showing becomes a toast.

	Screens: the menu (today's Bolts against the cap, a card per game with your best and this
	server's best, PLAY) and the game (score, live Bolts, the field, the game-over card with
	AGAIN / MENU). Taps only: the whole area under the top bar is the button (left and right halves
	in Fast Lane). A tap counts when the finger or mouse button goes DOWN (Activated fires on the
	release, 100 ms or so later, which is a lot in a timing game); a gamepad's A on the selected zone
	works through Activated. Car Stacker draws the sliding car exactly where the next drop lands
	(no smoothing ahead of the game), so what you see is what you get.

	No driving penalty: nothing here binds a key, touches the mouse or changes the car. The game only
	runs while this screen shows in an open phone; the only cost is split attention.
]]

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local ArcadeGames = require(Shared:WaitForChild("ArcadeGames"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))

local Arcade = {}

local C = UI.Colors
local AC = Config.Arcade
local TICK = 1 / ArcadeGames.TickRate
local MAX_CATCHUP = 8 -- ticks one frame may run: a long hitch makes a round slower, never faster
local MAX_QUEUED = 3 -- taps waiting for their tick (one tap per tick)
local STATE_GAP = 3 -- seconds between "state" requests
local ROUND_WAIT = 6 -- seconds PLAY waits for the server's seed before giving up
local RESULT_WAIT = 10 -- seconds the game-over card waits for the server's score
local CARD_GUARD = 0.5 -- seconds AGAIN / MENU ignore taps after the card pops up (a tap meant for the game)

-- Car colours (Car Stacker's `color`, Fast Lane's `kinds`), cartoon bright.
local PAINTS = {
	Color3.fromRGB(255, 82, 82),
	Color3.fromRGB(255, 196, 46),
	Color3.fromRGB(64, 200, 255),
	Color3.fromRGB(56, 224, 138),
	Color3.fromRGB(196, 110, 255),
	Color3.fromRGB(255, 140, 60),
}
local ASPHALT = Color3.fromRGB(44, 48, 58)
local GLASS = Color3.fromRGB(30, 40, 60)

local remote: RemoteEvent = nil :: any
local refs: { [string]: any } = {}
local shell = nil -- { compact, toast }
local compact = false
local W, H = 0, 0
local showing = false
local info = nil -- the server's last "state": { on, pays, earned, cap, resetIn, best, top }
local infoAt = -math.huge
local stateAskedAt = -math.huge
local lastStartSent = -math.huge
local nonce = 0 -- numbers each start request, so a late answer to an old one is never taken
local loop: RBXScriptConnection? = nil

-- The round on screen (nil on the menu):
-- { game, id, seed, state, taps, queue, phase = "wait" | "count" | "play" | "over", acc, countEnd,
--   dist, sent, result, views = {...} }
local round = nil

--------------------------------------------------------------------------------------------------
-- Small pieces
--------------------------------------------------------------------------------------------------

local function commas(n: number): string
	local s = tostring(math.floor(n))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (out:gsub("^,", ""))
end

local function size(phone: number, computer: number): number
	return if compact then phone else computer
end

local function toast(text: string)
	if shell and shell.toast then
		shell.toast(text)
	end
end

local function resetText(seconds: number?): string
	local s = math.max(0, math.floor(seconds or 0))
	if s >= 3600 then
		return string.format("%dh", math.ceil(s / 3600))
	end
	return string.format("%dm", math.max(1, math.ceil(s / 60)))
end

-- What's left of today's Bolts, as far as this phone knows.
local function roomToday(): number
	if not info or not info.pays then
		return 0
	end
	return math.max(0, (info.cap or AC.DailyBolts) - (info.earned or 0))
end

local function askState(force: boolean?)
	local now = os.clock()
	if force or now - stateAskedAt >= STATE_GAP then
		stateAskedAt = now
		remote:FireServer("state")
	end
end

-- A gamepad's UI selection follows the game (PLAY -> the tap zone -> AGAIN -> PLAY), but only when
-- it was already inside the Arcade: nothing here takes the selection on its own.
local function gamepadSelect(target: GuiObject?)
	local selected = GuiService.SelectedObject
	if target and selected and refs.root and selected:IsDescendantOf(refs.root) then
		GuiService.SelectedObject = target
	end
end

--------------------------------------------------------------------------------------------------
-- The menu
--------------------------------------------------------------------------------------------------

local function refreshMenu()
	if not refs.menu then
		return
	end
	local cap = (info and info.cap) or AC.DailyBolts
	local earned = (info and info.earned) or 0
	if info and info.pays == false then
		refs.bolts.Text = "Scores only"
		refs.fill.Size = UDim2.fromScale(0, 1)
	else
		refs.bolts.Text = string.format("🔩 %s / %s today", commas(earned), commas(cap))
		refs.fill.Size = UDim2.fromScale(math.clamp(earned / math.max(cap, 1), 0, 1), 1)
	end
	if refs.note then
		local left = info and info.resetIn and (info.resetIn - (os.clock() - infoAt))
		if info and info.on == false then
			refs.note.Text = "The arcade is closed right now."
		elseif info and info.pays and earned >= cap then
			refs.note.Text = string.format("Today's Bolts are done (back in %s). Keep playing for high scores!", resetText(left))
		else
			refs.note.Text = "Every play is free. Your score pays the Bolts."
		end
	end
	for gameId, card in refs.cards do
		local best = info and info.best and info.best[gameId]
		local top = info and info.top and info.top[gameId]
		local parts = {}
		table.insert(parts, if best and best > 0 then "🏆 " .. commas(best) else "🏆 -")
		if top and top.score then
			table.insert(parts, string.format("👑 %s %s", tostring(top.name or "?"), commas(top.score)))
		end
		card.best.Text = table.concat(parts, "   ")
		card.play.Active = not (info and info.on == false)
		card.play.AutoButtonColor = card.play.Active
		card.play.BackgroundTransparency = if card.play.Active then 0 else 0.5
	end
end

local startRound -- forward: PLAY on a card

local function buildMenu(root: Frame)
	local menu = UI.new("Frame", { Name = "Menu", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = root })
	refs.menu = menu
	local titleH = size(20, 30)
	UI.label({
		Text = "🕹️ ARCADE",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(15, 22),
		TextColor3 = C.Accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(0.5, 0, 0, titleH),
		Parent = menu,
	})
	refs.bolts = UI.label({
		Text = "",
		TextScaled = false,
		TextSize = size(10, 12),
		Font = UI.Font,
		TextColor3 = C.Cash,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0.6, 0, 0, titleH),
		Parent = menu,
	})
	local barH = size(4, 6)
	local track = UI.new("Frame", {
		Name = "Today",
		Position = UDim2.fromOffset(0, titleH + 1),
		Size = UDim2.new(1, 0, 0, barH),
		BackgroundColor3 = C.PanelLight,
		BorderSizePixel = 0,
		Parent = menu,
	}, { UI.round() })
	refs.fill = UI.new("Frame", {
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = C.Cash,
		BorderSizePixel = 0,
		Parent = track,
	}, { UI.round() })

	local cardH = size(62, 104)
	local gap = size(6, 10)
	local y = titleH + 1 + barH + gap
	refs.cards = {}
	for _, gameId in AC.Order do
		local g = AC.Games[gameId]
		if not g or not ArcadeGames.exists(gameId) then
			continue
		end
		local card = UI.new("Frame", {
			Name = gameId,
			Position = UDim2.fromOffset(0, y),
			Size = UDim2.new(1, 0, 0, cardH),
			BackgroundColor3 = C.PanelLight,
			BorderSizePixel = 0,
			Parent = menu,
		}, { UI.corner(UI.Radius.M), UI.gradient(UI.lighten(C.PanelLight, 0.1), UI.darken(C.PanelLight, 0.2)) })
		UI.stroke(C.Accent, 1.5, 0.55).Parent = card
		local icon = size(40, 54)
		UI.label({
			Text = g.Emoji,
			Position = UDim2.fromOffset(size(6, 8), size(11, 8)),
			Size = UDim2.fromOffset(icon, icon),
			Parent = card,
		})
		local textX = icon + size(12, 16)
		UI.label({
			Text = g.Name,
			Font = UI.DisplayFont,
			TextScaled = false,
			TextSize = size(13, 17),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(textX, size(6, 6)),
			Size = UDim2.new(1, -textX - size(56, 8), 0, size(16, 20)),
			Parent = card,
		})
		if not compact then
			UI.label({
				Text = g.Blurb,
				TextScaled = false,
				TextWrapped = true,
				TextSize = 11,
				Font = UI.BodyFont,
				TextColor3 = C.Muted,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				Position = UDim2.fromOffset(textX, 26),
				Size = UDim2.new(1, -textX - 8, 0, 28),
				Parent = card,
			})
		end
		local best = UI.label({
			Text = "🏆 -",
			TextScaled = false,
			TextSize = size(9, 11),
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Position = UDim2.fromOffset(textX, size(24, 56)),
			Size = UDim2.new(1, -textX - size(56, 8), 0, size(12, 14)),
			Parent = card,
		})
		local play = UI.button({
			Name = "Play",
			Text = "PLAY",
			Font = UI.DisplayFont,
			TextScaled = false,
			TextSize = size(12, 15),
			BackgroundColor3 = C.Cash,
			TextColor3 = C.Ink,
			AnchorPoint = if compact then Vector2.new(1, 0.5) else Vector2.new(0, 0),
			Position = if compact then UDim2.new(1, -6, 0.5, 0) else UDim2.fromOffset(textX, 74),
			Size = if compact then UDim2.fromOffset(48, 26) else UDim2.new(1, -textX - 8, 0, 24),
			Parent = card,
		})
		play.Activated:Connect(function()
			if play.Active then
				startRound(gameId)
			end
		end)
		refs.cards[gameId] = { best = best, play = play }
		y += cardH + gap
	end
	if not compact then
		refs.note = UI.label({
			Text = "",
			TextScaled = false,
			TextWrapped = true,
			TextSize = 11,
			Font = UI.BodyFont,
			TextColor3 = C.Muted,
			Position = UDim2.fromOffset(0, y),
			Size = UDim2.new(1, 0, 0, 30),
			Parent = menu,
		})
	end
	refreshMenu()
end

--------------------------------------------------------------------------------------------------
-- The game view: shared parts
--------------------------------------------------------------------------------------------------

local function newCar(parent: Instance, color: Color3, rounded: number): Frame
	local car = UI.new("Frame", { BackgroundColor3 = color, BorderSizePixel = 0, Parent = parent }, { UI.corner(rounded) })
	UI.stroke(C.Ink, 1.5, 0.1).Parent = car
	return car
end

local function setScore()
	if not round then
		return
	end
	local score = round.state.score
	refs.score.Text = commas(score)
	local worth = math.min(ArcadeGames.boltsFor(round.game, score), roomToday())
	refs.live.Text = if info and info.pays == false then "" elseif worth > 0 then "+" .. commas(worth) .. " 🔩" else ""
end

local function stopLoop()
	if loop then
		loop:Disconnect()
		loop = nil
	end
end

--------------------------------------------------------------------------------------------------
-- 🏎️ Fast Lane
--------------------------------------------------------------------------------------------------

local function dashBuild(field: Frame, fw: number, fh: number)
	local rules = ArcadeGames.rules("Dash")
	local laneW = fw / rules.Lanes
	local carH = rules.CarLength / rules.Field * fh
	local carW = math.min(laneW * 0.7, carH * 0.75)
	field.BackgroundColor3 = ASPHALT
	local v = { laneW = laneW, carH = carH, carW = carW, fh = fh, cars = {}, bolts = {}, dashes = {} }
	-- Lane lines: a few dashes per line that scroll with the distance driven.
	local period = fh / 6
	for lane = 1, rules.Lanes - 1 do
		for j = 1, 7 do
			table.insert(v.dashes, {
				frame = UI.new("Frame", {
					AnchorPoint = Vector2.new(0.5, 0),
					Size = UDim2.fromOffset(math.max(2, math.floor(laneW * 0.05)), period * 0.45),
					BackgroundColor3 = Color3.new(1, 1, 1),
					BackgroundTransparency = 0.35,
					BorderSizePixel = 0,
					Parent = field,
				}),
				x = lane * laneW,
				j = j,
			})
		end
	end
	v.period = period
	-- Your car: amber, at the bottom.
	local me = newCar(field, C.Accent, math.max(3, math.floor(carW * 0.3)))
	me.AnchorPoint = Vector2.new(0.5, 0)
	me.Size = UDim2.fromOffset(carW, carH)
	me.ZIndex = 3
	UI.new("Frame", {
		BackgroundColor3 = GLASS,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0.18, 0),
		Size = UDim2.fromScale(0.72, 0.24),
		ZIndex = 3,
		Parent = me,
	}, { UI.corner(2) })
	v.me = me
	v.meX = (round.state.lane - 0.5) * laneW
	v.boom = UI.label({ Text = "💥", Visible = false, AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(carH * 1.6, carH * 1.6), ZIndex = 5, Parent = field })
	return v
end

local function dashCar(v, index: number)
	local item = v.cars[index]
	if item then
		return item
	end
	local holder = UI.new("Frame", { BackgroundTransparency = 1, AnchorPoint = Vector2.new(0.5, 0), Size = UDim2.fromOffset(v.laneW, v.carH), ZIndex = 2, Parent = refs.field })
	local body = newCar(holder, PAINTS[1], math.max(3, math.floor(v.carW * 0.3)))
	body.AnchorPoint = Vector2.new(0.5, 0)
	body.Position = UDim2.fromScale(0.5, 0)
	body.Size = UDim2.fromOffset(v.carW, v.carH)
	body.ZIndex = 2
	UI.new("Frame", {
		BackgroundColor3 = GLASS,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0.18, 0),
		Size = UDim2.fromScale(0.72, 0.24),
		ZIndex = 2,
		Parent = body,
	}, { UI.corner(2) })
	local cone = UI.label({ Text = "🚧", Size = UDim2.fromScale(1, 1), ZIndex = 2, Visible = false, Parent = holder })
	item = { holder = holder, body = body, cone = cone }
	v.cars[index] = item
	return item
end

local function dashBolt(v, index: number)
	local item = v.bolts[index]
	if not item then
		local s = math.min(v.laneW, v.carH) * 0.8
		item = UI.label({ Text = "🔩", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(s, s), ZIndex = 2, Parent = refs.field })
		v.bolts[index] = item
	end
	return item
end

local function dashRender(v, alpha: number, dt: number)
	local state = round.state
	local rules = ArcadeGames.rules("Dash")
	local toPx = v.fh / rules.Field
	local moving = if round.phase == "play" then state.speed * alpha else 0
	-- Lane lines
	local scroll = ((round.dist + moving) * toPx) % v.period
	for _, d in v.dashes do
		d.frame.Position = UDim2.fromOffset(d.x, (d.j - 2) * v.period + scroll)
	end
	-- Traffic and bolts
	local carIndex, boltIndex = 0, 0
	for _, row in state.rows do
		local y = (row.y + moving) * toPx
		for lane = 1, rules.Lanes do
			if row.blocked[lane] then
				carIndex += 1
				local item = dashCar(v, carIndex)
				local kind = row.kinds[lane]
				item.holder.Visible = true
				item.holder.Position = UDim2.fromOffset((lane - 0.5) * v.laneW, y)
				item.cone.Visible = kind == 3
				item.body.Visible = kind ~= 3
				if kind ~= 3 then
					item.body.BackgroundColor3 = PAINTS[(row.id + lane * 2 + kind) % #PAINTS + 1]
				end
			end
		end
		if row.bolt > 0 and not row.got then
			boltIndex += 1
			local item = dashBolt(v, boltIndex)
			item.Visible = true
			item.Position = UDim2.fromOffset((row.bolt - 0.5) * v.laneW, y + v.carH / 2)
		end
	end
	for i = carIndex + 1, #v.cars do
		v.cars[i].holder.Visible = false
	end
	for i = boltIndex + 1, #v.bolts do
		v.bolts[i].Visible = false
	end
	-- Your car glides to its lane (the game itself moves it at once).
	local target = (state.lane - 0.5) * v.laneW
	v.meX += (target - v.meX) * math.min(1, dt * 30)
	local meY = rules.PlayerFront * toPx
	v.me.Position = UDim2.fromOffset(v.meX, meY)
	if state.crashed then
		v.me.BackgroundColor3 = C.Rage
		v.boom.Position = UDim2.fromOffset(v.meX, meY)
		if not v.boom.Visible then
			UI.pop(v.boom, 0.4)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- 🏗️ Car Stacker
--------------------------------------------------------------------------------------------------

local function stackBlock(v, x: number, w: number, color: number): Frame
	local rules = ArcadeGames.rules("Stack")
	local px = x / rules.Width * v.fw
	local pw = math.max(2, w / rules.Width * v.fw)
	local lh = v.lh
	local paint = if color < 0 then C.Steel else PAINTS[color % #PAINTS + 1]
	local block = UI.new("Frame", {
		BackgroundTransparency = 1,
		Position = UDim2.fromOffset(px, 0),
		Size = UDim2.fromOffset(pw, lh),
	})
	local body = newCar(block, paint, math.max(2, math.floor(lh * 0.3)))
	body.Size = UDim2.new(1, 0, 0, lh * 0.72)
	body.Position = UDim2.fromOffset(0, lh * 0.04)
	if color >= 0 and pw > lh then
		UI.new("Frame", {
			BackgroundColor3 = GLASS,
			BorderSizePixel = 0,
			Position = UDim2.new(0.2, 0, 0.14, 0),
			Size = UDim2.new(0.6, 0, 0.32, 0),
			Parent = body,
		}, { UI.corner(2) })
	end
	local wheel = math.max(3, math.floor(lh * 0.36))
	for _, at in { 0.2, 0.8 } do
		UI.new("Frame", {
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(at, 0, 1, 0),
			Size = UDim2.fromOffset(wheel, wheel),
			BackgroundColor3 = C.Ink,
			BorderSizePixel = 0,
			ZIndex = 2,
			Parent = block,
		}, { UI.round() })
	end
	return block
end

local function stackPlace(v, index: number)
	local placed = round.state.placed[index]
	local block = stackBlock(v, placed.x, placed.w, placed.color)
	block.Position = UDim2.fromOffset(block.Position.X.Offset, v.fh - index * v.lh)
	block.Parent = v.tower
	v.blocks[index] = block
end

local function stackBuild(field: Frame, fw: number, fh: number)
	field.BackgroundColor3 = Color3.new(1, 1, 1)
	UI.gradient(Color3.fromRGB(110, 170, 255), Color3.fromRGB(255, 196, 150), 90).Parent = field
	local lh = math.floor(fh / 10)
	local v = { fw = fw, fh = fh, lh = lh, blocks = {}, scroll = 0, shown = 0 }
	v.tower = UI.new("Frame", { Name = "Tower", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = field })
	v.moving = nil
	v.movingColor = nil
	v.flash = UI.label({
		Text = "",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(14, 22),
		TextColor3 = C.Accent,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.22),
		Size = UDim2.new(1, 0, 0, size(18, 28)),
		Visible = false,
		ZIndex = 5,
		Parent = field,
	})
	UI.textStroke(v.flash, 2, 0)
	return v
end

local function stackDropFx(v, perfect: boolean)
	local state = round.state
	local chopped = state.chopped
	local rules = ArcadeGames.rules("Stack")
	if chopped and chopped.w > 0 then
		local level = #state.placed + (if state.over then 0 else -1)
		local piece = stackBlock(v, chopped.x, chopped.w, v.movingColor or 0)
		piece.Position = UDim2.fromOffset(chopped.x / rules.Width * v.fw, v.fh - (level + 1) * v.lh)
		piece.Parent = v.tower
		local fall = UI.tween(piece, TweenInfo.new(0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Position = piece.Position + UDim2.fromOffset(0, v.fh),
			Rotation = if chopped.x < (state.placed[#state.placed].x or 0) then -50 else 50,
		})
		fall.Completed:Connect(function()
			piece:Destroy()
		end)
	end
	if perfect then
		v.flash.Text = if state.combo >= 2 then string.format("PERFECT x%d!", state.combo) else "PERFECT!"
		UI.pop(v.flash, 0.6)
		local token = (v.flashToken or 0) + 1
		v.flashToken = token
		task.delay(0.7, function()
			if v.flashToken == token then
				v.flash.Visible = false
			end
		end)
	end
end

local function stackRender(v, _alpha: number, dt: number)
	local state = round.state
	local rules = ArcadeGames.rules("Stack")
	-- New cars on the stack (the bed is index 1).
	while v.shown < #state.placed do
		v.shown += 1
		stackPlace(v, v.shown)
	end
	-- The sliding car, one level above the top of the stack.
	local level = #state.placed
	if not state.over then
		if not v.moving or v.movingWidth ~= state.width or v.movingColor ~= state.color then
			if v.moving then
				v.moving:Destroy()
			end
			v.moving = stackBlock(v, 0, state.width, state.color)
			v.moving.Parent = v.tower
			v.movingWidth, v.movingColor = state.width, state.color
		end
		-- Exactly state.x: the next drop lands where the car is drawn (smoothing it ahead by `alpha`
		-- would show it up to a tick past the spot a tap drops it on).
		v.moving.Position = UDim2.fromOffset(state.x / rules.Width * v.fw, v.fh - (level + 1) * v.lh)
	elseif v.moving then
		v.moving:Destroy()
		v.moving = nil
	end
	-- Scroll up so the sliding car stays in the lower part of the screen.
	local want = math.max(0, level - 6) * v.lh
	v.scroll += (want - v.scroll) * math.min(1, dt * 8)
	v.tower.Position = UDim2.fromOffset(0, v.scroll)
end

--------------------------------------------------------------------------------------------------
-- The game view
--------------------------------------------------------------------------------------------------

local finishRound -- forward
local showMenu -- forward

local function overText(): (string, Color3)
	local state = round.state
	if not state.crashed then
		return "⏱️ TIME!", C.Good
	end
	return if round.game == "Stack" then "💥 MISSED!" else "💥 CRASH!", C.Rage
end

local function paintOver()
	local panel = refs.over
	if not round or round.phase ~= "over" then
		panel.Visible = false
		return
	end
	local title, color = overText()
	refs.overTitle.Text = title
	refs.overTitle.TextColor3 = color
	local result = round.result
	if result and result.failed then
		refs.overScore.Text = string.format("%s POINTS", commas(round.state.score))
		refs.overBolts.Text = "Couldn't check that round, so no Bolts"
		refs.overBolts.TextColor3 = C.Muted
		refs.overBest.Text = ""
		return
	end
	local score = if result then result.score else round.state.score
	refs.overScore.Text = string.format("%s POINTS", commas(score))
	if not result then
		refs.overBolts.Text = "Checking..."
		refs.overBolts.TextColor3 = C.Muted
		refs.overBest.Text = ""
	else
		if not result.pays then
			refs.overBolts.Text = "Scores only"
			refs.overBolts.TextColor3 = C.Muted
		elseif result.bolts > 0 then
			refs.overBolts.Text = string.format("+%s 🔩 Bolts%s", commas(result.bolts), if result.capped then " (daily cap)" else "")
			refs.overBolts.TextColor3 = C.Cash
		elseif result.capped then
			refs.overBolts.Text = string.format("Daily Bolts done (back in %s)", resetText(result.resetIn))
			refs.overBolts.TextColor3 = C.Muted
		else
			refs.overBolts.Text = "No Bolts this time"
			refs.overBolts.TextColor3 = C.Muted
		end
		if result.newTop then
			refs.overBest.Text = "👑 BEST IN THE SERVER!"
		elseif result.newBest then
			refs.overBest.Text = "🏆 NEW BEST!"
		else
			refs.overBest.Text = string.format("🏆 Best %s", commas(result.best or 0))
		end
	end
end

local function buildGame(root: Frame)
	local view = UI.new("Frame", { Name = "Game", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = root })
	refs.game = view
	local topH = size(18, 26)
	local back = UI.button({
		Text = "‹",
		TextScaled = false,
		TextSize = size(14, 18),
		Size = UDim2.fromOffset(size(24, 34), topH),
		BackgroundColor3 = C.Steel,
		Parent = view,
	})
	back.Activated:Connect(function()
		showMenu()
	end)
	refs.gameName = UI.label({
		Text = "",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(11, 15),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
		Position = UDim2.fromOffset(size(28, 40), 0),
		Size = UDim2.new(0.5, -size(28, 40), 0, topH),
		Visible = not compact,
		Parent = view,
	})
	refs.live = UI.label({
		Text = "",
		TextScaled = false,
		TextSize = size(10, 12),
		Font = UI.Font,
		TextColor3 = C.Cash,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -size(34, 50), 0, 0),
		Size = UDim2.new(0, size(70, 80), 0, topH),
		Parent = view,
	})
	refs.score = UI.label({
		Text = "0",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(15, 22),
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.fromOffset(size(32, 48), topH),
		Parent = view,
	})
	local hintH = size(0, 16)
	local areaTop = topH + 2
	local areaH = H - areaTop - hintH
	refs.areaTop, refs.areaH = areaTop, areaH
	refs.area = UI.new("Frame", {
		Name = "Area",
		Position = UDim2.fromOffset(0, areaTop),
		Size = UDim2.new(1, 0, 0, areaH),
		BackgroundTransparency = 1,
		Parent = view,
	})
	if hintH > 0 then
		refs.hint = UI.label({
			Text = "",
			TextScaled = false,
			TextSize = 11,
			Font = UI.Font,
			TextColor3 = C.Muted,
			AnchorPoint = Vector2.new(0, 1),
			Position = UDim2.fromScale(0, 1),
			Size = UDim2.new(1, 0, 0, hintH),
			Parent = view,
		})
	end
	-- The countdown and the game-over card sit over the field.
	refs.count = UI.label({
		Text = "",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(36, 64),
		TextColor3 = C.Accent,
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.45),
		Size = UDim2.new(1, 0, 0, size(40, 70)),
		Visible = false,
		ZIndex = 20,
		Parent = refs.area,
	})
	UI.textStroke(refs.count, 3, 0)

	local overH = size(122, 176)
	local over = UI.new("Frame", {
		Name = "Over",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(1, -size(12, 20), 0, overH),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 20,
		Parent = refs.area,
	}, { UI.corner(UI.Radius.M), UI.list(Enum.FillDirection.Vertical, size(2, 6), { HorizontalAlignment = Enum.HorizontalAlignment.Center }), UI.padding(size(6, 10)) })
	UI.stroke(C.Accent, 2, 0.2).Parent = over
	refs.over = over
	local function line(name: string, text: string, textSize: number, font: Enum.Font, order: number): TextLabel
		return UI.label({
			Name = name,
			Text = text,
			Font = font,
			TextScaled = false,
			TextSize = textSize,
			TextWrapped = true,
			Size = UDim2.new(1, 0, 0, textSize + 3),
			LayoutOrder = order,
			ZIndex = 21,
			Parent = over,
		})
	end
	refs.overTitle = line("Title", "", size(16, 24), UI.DisplayFont, 1)
	refs.overScore = line("Score", "", size(13, 18), UI.DisplayFont, 2)
	refs.overBolts = line("Bolts", "", size(10, 13), UI.Font, 3)
	refs.overBest = line("Best", "", size(10, 13), UI.Font, 4)
	refs.overBest.TextColor3 = C.Accent
	local buttons = UI.new("Frame", { Name = "Buttons", BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, size(24, 30)), LayoutOrder = 5, ZIndex = 21, Parent = over }, {
		UI.list(Enum.FillDirection.Horizontal, 8, { HorizontalAlignment = Enum.HorizontalAlignment.Center }),
	})
	local again = UI.button({
		Text = "AGAIN",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(12, 15),
		BackgroundColor3 = C.Cash,
		TextColor3 = C.Ink,
		Size = UDim2.new(0.5, -4, 1, 0),
		LayoutOrder = 1,
		ZIndex = 21,
		Parent = buttons,
	})
	local menuButton = UI.button({
		Text = "MENU",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = size(12, 15),
		BackgroundColor3 = C.Steel,
		Size = UDim2.new(0.5, -4, 1, 0),
		LayoutOrder = 2,
		ZIndex = 21,
		Parent = buttons,
	})
	local function cardReady(): boolean
		return round ~= nil and round.phase == "over" and os.clock() - (round.overAt or 0) >= CARD_GUARD
	end
	again.Activated:Connect(function()
		if cardReady() then
			startRound(round.game)
		end
	end)
	menuButton.Activated:Connect(function()
		if cardReady() then
			showMenu()
		end
	end)
	refs.again = again
end

-- A tap on the field. Queued for the next tick (one tap per tick), so a fast double tap still counts.
local function tap(action: number)
	if not round or round.phase ~= "play" or round.state.over then
		return
	end
	-- The server takes at most MaxInputs taps a round: past that, taps stop counting rather than
	-- throwing the whole round away.
	if #round.queue < MAX_QUEUED and #round.taps < 2 * AC.MaxInputs then
		table.insert(round.queue, action)
	end
end

-- The field and its tap zones for the round's game, made fresh for each round.
local function buildField()
	if refs.fieldBox then
		refs.fieldBox:Destroy()
	end
	local aspect = if round.game == "Dash" then 0.62 else 0.85
	local fh = refs.areaH
	local fw = math.min(W, math.floor(fh * aspect))
	local box = UI.new("Frame", { Name = "FieldBox", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = refs.area })
	refs.fieldBox = box
	local field = UI.new("Frame", {
		Name = "Field",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0),
		Size = UDim2.fromOffset(fw, fh),
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Parent = box,
	}, { UI.corner(UI.Radius.S) })
	refs.field = field
	-- Tap zones over the whole area (even beside the field), above the cars, under the cards.
	local function zone(name: string, x: number, width: number, action: number)
		local button = UI.new("TextButton", {
			Name = name,
			Text = "",
			AutoButtonColor = false,
			BackgroundTransparency = 1,
			Position = UDim2.fromScale(x, 0),
			Size = UDim2.fromScale(width, 1),
			ZIndex = 10,
			Parent = box,
		})
		-- On press: mouse button or finger going down.
		button.InputBegan:Connect(function(input: InputObject)
			local kind = input.UserInputType
			if (kind == Enum.UserInputType.MouseButton1 or kind == Enum.UserInputType.Touch) and input.UserInputState == Enum.UserInputState.Begin then
				tap(action)
			end
		end)
		-- A gamepad's A on the selected zone (mouse and touch already counted on press above).
		button.Activated:Connect(function(input: InputObject?)
			if input and string.sub(input.UserInputType.Name, 1, 7) == "Gamepad" then
				tap(action)
			end
		end)
		return button
	end
	if round.game == "Dash" then
		refs.firstZone = zone("Left", 0, 0.5, 1)
		zone("Right", 0.5, 0.5, 2)
		round.view = dashBuild(field, fw, fh)
	else
		refs.firstZone = zone("Drop", 0, 1, 1)
		round.view = stackBuild(field, fw, fh)
	end
end

local function render(dt: number)
	if not round or not round.view or not round.state then
		return
	end
	local alpha = if round.phase == "play" then math.clamp(round.acc / TICK, 0, 1) else 0
	if round.game == "Dash" then
		dashRender(round.view, alpha, dt)
	else
		stackRender(round.view, alpha, dt)
	end
end

local function onFrame(dt: number)
	if not round then
		stopLoop()
		return
	end
	if round.phase == "count" then
		local left = round.countEnd - os.clock()
		if left <= 0 then
			round.phase = "play"
			round.acc = 0
			refs.count.Text = "GO!"
			UI.pop(refs.count, 0.6)
			task.delay(0.5, function()
				if round and round.phase == "play" then
					refs.count.Visible = false
				end
			end)
		else
			local n = tostring(math.ceil(left))
			if refs.count.Text ~= n then
				refs.count.Text = n
				UI.pop(refs.count, 0.6)
			end
		end
	elseif round.phase == "play" then
		local state = round.state
		round.acc += dt
		local steps = 0
		while round.acc >= TICK and not state.over and steps < MAX_CATCHUP do
			round.acc -= TICK
			steps += 1
			local action = table.remove(round.queue, 1) or 0
			if round.game == "Dash" and ((action == 1 and state.lane <= 1) or (action == 2 and state.lane >= ArcadeGames.rules("Dash").Lanes)) then
				action = 0 -- steering into the kerb changes nothing: not sent, so it can't use up MaxInputs
			end
			if action ~= 0 then
				table.insert(round.taps, state.tick)
				table.insert(round.taps, action)
			end
			local level, placed = state.level, state.placed and #state.placed
			local perfects = state.perfects
			ArcadeGames.step(state, action)
			if round.game == "Dash" then
				round.dist += state.speed
			elseif placed and (#state.placed ~= placed or state.over) and action ~= 0 then
				stackDropFx(round.view, state.perfects ~= perfects)
			end
			if level ~= state.level or action ~= 0 then
				setScore()
			end
		end
		if steps >= MAX_CATCHUP then
			round.acc = 0 -- a hitch: drop the backlog (the round runs slower, never faster)
		end
		setScore()
		if state.over then
			finishRound()
		end
	end
	render(dt)
end

local function startLoop()
	if not loop then
		loop = RunService.RenderStepped:Connect(onFrame)
	end
end

--------------------------------------------------------------------------------------------------
-- Rounds
--------------------------------------------------------------------------------------------------

-- Sends the taps (once) and shows the game-over card. `quiet`: the player left the round (back,
-- another app, the phone went away), so there's no card; the result comes back as a toast.
function finishRound(quiet: boolean?)
	if not round then
		return
	end
	if round.id and not round.sent and (round.phase == "play" or round.phase == "over") then
		round.sent = true
		remote:FireServer("finish", round.id, round.state.tick, round.taps, round.state.score)
	end
	if quiet then
		return
	end
	if round.phase ~= "over" then
		round.phase = "over"
		round.overAt = os.clock()
		refs.count.Visible = false
		Sfx.play(if round.state.crashed then "Error" else "Notify")
		paintOver()
		UI.pop(refs.over, 0.85)
		gamepadSelect(refs.again)
		local mine = round
		task.delay(RESULT_WAIT, function()
			if round == mine and not mine.result then
				mine.result = { failed = true }
				paintOver()
			end
		end)
	end
end

function showMenu()
	if round then
		finishRound(true) -- a run still going is sent as it stands; its result comes back as a toast
	end
	round = nil
	stopLoop()
	if refs.fieldBox then
		refs.fieldBox:Destroy()
		refs.fieldBox = nil
	end
	refs.game.Visible = false
	refs.menu.Visible = true
	refs.over.Visible = false
	refs.count.Visible = false
	refreshMenu()
	if showing then
		local first = refs.cards and AC.Order[1] and refs.cards[AC.Order[1]]
		gamepadSelect(first and first.play)
	end
	if showing then
		askState()
	end
end

function startRound(gameId: string)
	if not AC.Enabled or not ArcadeGames.exists(gameId) then
		return
	end
	if round and round.phase ~= "over" then
		finishRound(true)
	end
	local g = AC.Games[gameId]
	round = { game = gameId, phase = "wait", taps = {}, queue = {}, acc = 0, dist = 0, sent = false, askedAt = os.clock() }
	-- A placeholder state so the field can draw while the seed is on its way.
	round.state = ArcadeGames.new(gameId, 1)
	refs.menu.Visible = false
	refs.game.Visible = true
	refs.over.Visible = false
	refs.gameName.Text = g.Emoji .. " " .. g.Name
	if refs.hint then
		refs.hint.Text = g.Hint
	end
	refs.count.Text = "..."
	refs.count.Visible = true
	buildField()
	setScore()
	render(0)
	Sfx.play("Click")
	gamepadSelect(refs.firstZone)
	local mine = round
	local wait = lastStartSent + AC.StartGap + 0.1 - os.clock()
	task.delay(math.max(0, wait), function()
		if round ~= mine or mine.phase ~= "wait" then
			return
		end
		lastStartSent = os.clock()
		mine.askedAt = os.clock()
		nonce += 1
		mine.nonce = nonce
		remote:FireServer("start", gameId, nonce)
		task.delay(ROUND_WAIT, function()
			if round == mine and mine.phase == "wait" then
				toast("🕹️ The arcade didn't answer. Try again")
				showMenu()
			end
		end)
	end)
	startLoop()
end

local function onRound(data: any)
	if type(data) ~= "table" or not round or round.phase ~= "wait" or data.game ~= round.game then
		return
	end
	if round.nonce == nil or data.nonce ~= round.nonce then
		return -- the answer to an earlier PLAY
	end
	if type(data.id) ~= "number" or type(data.seed) ~= "number" then
		return
	end
	local state = ArcadeGames.new(data.game, data.seed)
	if not state then
		return
	end
	round.id = data.id
	round.state = state
	round.phase = "count"
	round.countEnd = os.clock() + AC.Countdown
	buildField() -- the real layout for this seed
	setScore()
	startLoop()
end

local function onResult(data: any)
	if type(data) ~= "table" then
		return
	end
	-- Keep the menu's numbers current.
	info = info or { on = true, pays = data.pays, earned = 0, cap = AC.DailyBolts, best = {}, top = {} }
	info.pays = data.pays
	info.earned = data.earned
	info.cap = data.cap
	info.resetIn = data.resetIn
	infoAt = os.clock()
	info.best = info.best or {}
	if type(data.game) == "string" and type(data.best) == "number" then
		info.best[data.game] = data.best
	end
	if type(data.top) == "table" then
		info.top = data.top
	end
	if round and round.id == data.id and round.phase == "over" and showing then
		round.result = data
		if data.bolts and data.bolts > 0 then
			Sfx.play("Buy")
		end
		paintOver()
	else
		-- The player had left the round: a toast instead of the card.
		local g = AC.Games[data.game]
		if g and type(data.score) == "number" then
			local bolts = if data.bolts and data.bolts > 0 then string.format(" · +%s 🔩", commas(data.bolts)) else ""
			toast(string.format("%s %s: %s points%s", g.Emoji, g.Name, commas(data.score), bolts))
		end
	end
	refreshMenu()
end

-- `id`: the round a refused finish belonged to (its game-over card stops waiting).
local function onRefused(text: any, id: any)
	if typeof(text) == "string" then
		toast(text)
	end
	if round and round.phase == "wait" and id == nil then
		showMenu()
	elseif round and round.phase == "over" and id ~= nil and id == round.id and not round.result then
		round.result = { failed = true }
		paintOver()
	end
end

--------------------------------------------------------------------------------------------------
-- Shell
--------------------------------------------------------------------------------------------------

function Arcade.build(screen: Frame, width: number, height: number, shellOpts)
	shell = shellOpts or {}
	compact = shell.compact == true
	W, H = width, height
	refs.root = screen
	remote = Remotes.event("Arcade")
	buildMenu(screen)
	buildGame(screen)
	remote.OnClientEvent:Connect(function(kind: any, data: any, extra: any)
		if kind == "state" and type(data) == "table" then
			info = data
			infoAt = os.clock()
			refreshMenu()
		elseif kind == "round" then
			onRound(data)
		elseif kind == "result" then
			onResult(data)
		elseif kind == "refused" then
			onRefused(data, extra)
		end
	end)
end

function Arcade.show()
	if not refs.menu then
		return
	end
	showing = true
	if not round then
		refs.menu.Visible = true
		refs.game.Visible = false
	end
	askState(info == nil)
end

-- Another app, the home bar or the phone closing: a run in progress ends and is sent as it stands.
function Arcade.hide()
	if not showing then
		return
	end
	showing = false
	if refs.menu then
		showMenu()
	end
end

function Arcade.isShowing(): boolean
	return showing
end

return Arcade
