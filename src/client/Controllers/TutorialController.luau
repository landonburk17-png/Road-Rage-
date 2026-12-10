--[[
	TutorialController: the new-player tutorial's coach cards (Config.Tutorial, steps in
	shared/TutorialSteps, server half in TutorialService).

	The playtest found a new player dropped into the jam with eleven buttons and nothing saying
	what to do. So the first time someone reaches the road (the server says who, through the State
	packet's `tutorial` field), four short cards walk them through it, one at a time:
	  1. 📯 HONK      done when the server heard the honk
	  2. 🤬 RAGE      the server fills the meter once; done when Rage Mode starts
	  3. 🔥 SHOP      opens on the Boost tab; done when the free 🔥 Nitro token is used (it needs no
	                  other player, so it works in an empty server) or the shop is closed again
	  4. 💬 CHAT      Find someone, or Done
	A bouncing 👇 and a pulsing ring point at the button each card is about.

	Until a card reaches them, the buttons it hasn't explained stay hidden: the menu bar and its tab
	(the host HUD's Dock / MenuToggle), AUTO, the 📱 button, CHAT, AWAY and the 👥 panel. Their own
	controllers keep setting Visible as usual; a hidden piece just remembers the last value it was
	given and gets it back when it's revealed, so nothing else had to change. Every card can be
	skipped (Skip tutorial), and a Next button appears after Config.Tutorial.NextAfter seconds so
	nobody gets stuck. If anything here errors, everything is revealed again.

	Pure UI: the server re-checks the honk and decides the free rage; this module never pays,
	grants or moves anything.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local Steps = require(Shared:WaitForChild("TutorialSteps"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors
local L = UI.Hud
local TC = Config.Tutorial or {}
local isTouch = UI.isTouch

local Tutorial = {}
Tutorial.active = false

local controllers = nil
local remote: RemoteEvent? = nil
local refs: { [string]: any } = {}
local armed = true -- may start when the server says so (re-armed when the server stops saying so)
local running = false
local skipped = false
local honked = false
local stepDone = false
local pointerTarget: () -> (GuiObject?, string?) = function()
	return nil, nil
end

local function hud()
	return controllers and controllers.HudController
end

local function state()
	local h = hud()
	return h and h.state
end

local function send(action: string, arg: any?)
	if remote then
		remote:FireServer(action, arg)
	end
end

local function keyName(key: Enum.KeyCode?): string
	return if key then key.Name else "?"
end

local function fill(text: string): string
	local keys = Config.Controls
	return (
		text:gsub("{honk}", keyName(keys.Honk))
			:gsub("{rage}", keyName(keys.Rage))
			:gsub("{shop}", keyName(keys.Shop))
			:gsub("{seek}", keyName(keys.Seek))
	)
end

--------------------------------------------------------------------------------------------------
-- Hiding the buttons a card hasn't reached yet
--------------------------------------------------------------------------------------------------

local GROUPS = { "menu", "auto", "phone", "chat", "away", "people" }
local concealed = {} -- [GuiObject] = { wanted: boolean, conn: RBXScriptConnection, group: string }

local function findIn(guiName: string, childName: string): GuiObject?
	local gui = player:FindFirstChildOfClass("PlayerGui") and player.PlayerGui:FindFirstChild(guiName)
	local found = gui and gui:FindFirstChild(childName, true)
	return if found and found:IsA("GuiObject") then found else nil
end

-- The pieces of one group, found fresh each time (the host's HUD may build after us).
local function piecesOf(group: string): { GuiObject }
	local list = {}
	local function add(obj)
		if obj then
			table.insert(list, obj)
		end
	end
	if group == "menu" then
		add(findIn("RoadRageHUD", "Dock")) -- the host game's menu bar (GARAGE, SHOP, RESET...)
		add(findIn("RoadRageHUD", "MenuToggle")) -- and the tab that slides it away
	elseif group == "auto" then
		add(findIn("RoadRageAutoDrive", "AutoDrive"))
	elseif group == "phone" then
		add(findIn("RoadRagePhone", "PhoneButton"))
	else
		local jam = controllers and controllers.JamController
		local pieces = if jam and jam.pieces then jam.pieces() else {}
		if group == "people" then
			add(pieces.people)
			add(pieces.panel)
		else
			add(pieces[group])
		end
	end
	return list
end

local function conceal(obj: GuiObject, group: string)
	if concealed[obj] then
		return
	end
	local entry = { wanted = obj.Visible, group = group }
	concealed[obj] = entry
	obj.Visible = false
	-- Its controller keeps refreshing it: remember what it wanted and keep it hidden for now.
	entry.conn = obj:GetPropertyChangedSignal("Visible"):Connect(function()
		if obj.Visible then
			entry.wanted = true
			obj.Visible = false
		end
	end)
end

local hiddenGroups = {} -- [group] = true while that group is hidden

local function concealGroups()
	for group in hiddenGroups do
		for _, obj in piecesOf(group) do
			conceal(obj, group)
		end
	end
end

local function reveal(group: string)
	hiddenGroups[group] = nil
	for obj, entry in concealed do
		if entry.group == group then
			entry.conn:Disconnect()
			concealed[obj] = nil
			if obj.Parent then
				obj.Visible = entry.wanted -- its controller corrects it on its next refresh if that changed
			end
		end
	end
end

local function revealAll()
	for _, group in GROUPS do
		reveal(group)
	end
	for obj, entry in concealed do -- anything left over
		entry.conn:Disconnect()
		concealed[obj] = nil
		if obj.Parent then
			obj.Visible = entry.wanted
		end
	end
end

--------------------------------------------------------------------------------------------------
-- The card and the pointer
--------------------------------------------------------------------------------------------------

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageTutorial",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 7, -- over the HUD, jam and phone layers (6), under the shop (25) and the lobby (30)
		Parent = player:WaitForChild("PlayerGui"),
	})
	refs.gui = gui
	local root = UI.canvas(gui, "TutorialCanvas")

	-- Invisible stand-ins for HONK and RAGE (HudController's buttons), at the same UI.Hud slots on
	-- an identical canvas, so the pointer can find them without reaching into that controller.
	for _, name in { "honk", "rage" } do
		local slot = L[name]
		refs[name .. "Proxy"] = UI.new("Frame", {
			Name = name .. "Spot",
			AnchorPoint = slot.anchor,
			Position = slot.position,
			Size = UDim2.fromOffset(slot.size, slot.size),
			BackgroundTransparency = 1,
			Parent = root,
		})
	end

	-- The coach card: top centre, where the kill feed sits (a new player's feed is empty). Not the
	-- left column on phones: the menu the shop card reveals opens there.
	local width = if isTouch then 300 else 470
	local card = UI.glass({
		Name = "Coach",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = if isTouch then UDim2.new(0.5, 0, 0, 48) else L.feed.position,
		Size = UDim2.fromOffset(width, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		Parent = root,
	}, C.Accent)
	refs.card = card
	local edge = card:FindFirstChildOfClass("UIStroke")
	refs.cardEdge = edge and edge:FindFirstChildOfClass("UIGradient") -- the glass edge's tint lives here
	UI.padding(if isTouch then 10 else 14).Parent = card
	UI.list(Enum.FillDirection.Vertical, if isTouch then 4 else 6).Parent = card

	local top = UI.new("Frame", {
		Name = "Top",
		Size = UDim2.new(1, 0, 0, if isTouch then 20 else 24),
		BackgroundTransparency = 1,
		LayoutOrder = 1,
		Parent = card,
	})
	refs.counter = UI.chip({
		Text = "",
		TextSize = if isTouch then 12 else 13,
		TextColor3 = C.Accent,
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.2,
		Size = UDim2.fromOffset(0, if isTouch then 20 else 24),
		Parent = top,
	})
	local skip = UI.button({
		Text = "Skip tutorial",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.fromScale(1, 0),
		Size = UDim2.new(0, if isTouch then 92 else 110, 1, 0),
		BackgroundColor3 = C.PanelLight,
		TextScaled = false,
		TextSize = if isTouch then 12 else 14,
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Parent = top,
	})
	skip:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	skip.Activated:Connect(function()
		skipped = true
	end)

	refs.title = UI.label({
		Text = "",
		Size = UDim2.new(1, 0, 0, if isTouch then 24 else 32),
		Font = UI.DisplayFont,
		TextColor3 = C.Accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = 2,
		Parent = card,
	})
	UI.textStroke(refs.title, 2, 0)
	refs.body = UI.label({
		Text = "",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextScaled = false,
		TextWrapped = true,
		TextSize = if isTouch then 14 else 17,
		Font = UI.BodyFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = 3,
		Parent = card,
	})

	local row = UI.new("Frame", {
		Name = "Buttons",
		Size = UDim2.new(1, 0, 0, if isTouch then 32 else 38),
		BackgroundTransparency = 1,
		LayoutOrder = 4,
		Visible = false,
		Parent = card,
	})
	UI.list(Enum.FillDirection.Horizontal, 8, { HorizontalAlignment = Enum.HorizontalAlignment.Right }).Parent = row
	refs.row = row
	local function rowButton(order: number, color: Color3): TextButton
		local b = UI.button({
			Text = "",
			Size = UDim2.new(0, 0, 1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			BackgroundColor3 = color,
			TextScaled = false,
			TextSize = if isTouch then 14 else 16,
			LayoutOrder = order,
			Visible = false,
			Parent = row,
		})
		b:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
		UI.padding(0, 16).Parent = b
		return b
	end
	refs.action = rowButton(1, C.Blue)
	refs.next = rowButton(2, C.Steel)
	refs.next.Text = "Next"

	-- The pointer: a pulsing ring round the target and a bouncing hand beside it, with an optional
	-- caption. It's moved into the target's own ScreenGui each frame, so its pixels are the target's
	-- pixels whatever that layer's inset or scale.
	local pointer = UI.new("Frame", {
		Name = "RoadRageTutorialPointer",
		AnchorPoint = Vector2.new(0.5, 0.5),
		BackgroundTransparency = 1,
		ZIndex = 40,
		Visible = false,
	}, { UI.round() })
	local ring = UI.stroke(C.Accent, 4, 0)
	ring.Parent = pointer
	UI.pulse(ring, 0, 0.7)
	refs.pointer = pointer
	refs.hand = UI.label({
		Text = "👇",
		AnchorPoint = Vector2.new(0.5, 1),
		Size = UDim2.fromOffset(42, 42),
		ZIndex = 41,
		Parent = pointer,
	})
	refs.handCaption = UI.chip({
		Text = "",
		AnchorPoint = Vector2.new(0.5, 1),
		TextSize = 15,
		Font = UI.BodyFont,
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.08,
		TextColor3 = C.Accent,
		Size = UDim2.fromOffset(0, 30),
		Visible = false,
		ZIndex = 41,
		Parent = pointer,
	})
end

-- The card's top edge: amber while a step is open, green when it's done.
local function tintEdge(color: Color3)
	if refs.cardEdge then
		refs.cardEdge.Color = ColorSequence.new(color, UI.darken(color, 0.35))
	end
end

local function showCard(index: number, step)
	local s = state()
	local tokens = (s and s.tokens) or {}
	local text = if isTouch then step.touch else step.body
	if step.id == "shop" and (tokens.Nitro or 0) <= 0 and step.noToken then
		text = step.noToken
	end
	refs.counter.Text = string.format("NEW DRIVER  %d / %d", index, #Steps)
	refs.title.Text = step.title
	refs.title.TextColor3 = C.Accent
	refs.body.Text = fill(text)
	tintEdge(C.Accent)
	refs.action.Visible = false
	refs.next.Visible = false
	refs.row.Visible = false
	UI.pop(refs.card, 0.9)
end

local function showDone(step)
	refs.title.Text = "✅ NICE!"
	refs.title.TextColor3 = C.Cash
	refs.body.Text = step.done
	tintEdge(C.Cash)
	refs.row.Visible = false
	refs.pointer.Visible = false
	UI.pop(refs.card, 0.96)
end

local function setAction(text: string?, color: Color3?)
	refs.action.Visible = text ~= nil
	if text then
		refs.action.Text = text
		refs.action.BackgroundColor3 = color or C.Blue
	end
	refs.row.Visible = refs.action.Visible or refs.next.Visible
end

local function shown(obj: GuiObject): boolean
	local node: Instance? = obj
	while node and node:IsA("GuiObject") do
		if not node.Visible then
			return false
		end
		node = node.Parent
	end
	local gui = obj:FindFirstAncestorWhichIsA("LayerCollector")
	return gui ~= nil and gui.Enabled
end

-- Each frame: put the pointer on the current target, or hide it.
local function placePointer()
	local pointer = refs.pointer
	if not pointer then
		return
	end
	local target, caption = pointerTarget()
	if not running or not target or not target.Parent or not shown(target) then
		pointer.Visible = false
		return
	end
	local gui = target:FindFirstAncestorWhichIsA("LayerCollector")
	local size = target.AbsoluteSize
	-- AbsolutePosition is measured below Roblox's top bar in every layer; a layer that ignores the
	-- inset (the shop) starts above it, so measure from the layer's own origin.
	local origin = if gui then gui.AbsolutePosition else Vector2.zero
	local centre = target.AbsolutePosition + size / 2 - origin
	local screen = if gui then gui.AbsoluteSize else Vector2.new(1e4, 1e4)
	if centre.X < 0 or centre.Y < 0 or centre.X > screen.X or centre.Y > screen.Y then
		pointer.Visible = false -- slid off screen (the menu tucked away)
		return
	end
	if pointer.Parent ~= gui then
		pointer.Parent = gui
	end
	pointer.Position = UDim2.fromOffset(centre.X, centre.Y)
	pointer.Size = UDim2.fromOffset(size.X + 12, size.Y + 12)
	local corner = pointer:FindFirstChildOfClass("UICorner")
	if corner then
		corner.CornerRadius = if math.abs(size.X - size.Y) < 4 then UDim.new(1, 0) else UDim.new(0, 14)
	end
	-- The hand above the target, or below it when the target is near the top of the screen.
	local below = centre.Y - size.Y / 2 < 110
	local bob = math.sin(os.clock() * 7) * 6
	refs.hand.Text = if below then "👆" else "👇"
	refs.hand.AnchorPoint = if below then Vector2.new(0.5, 0) else Vector2.new(0.5, 1)
	refs.hand.Position = if below then UDim2.new(0.5, 0, 1, 4 + bob) else UDim2.new(0.5, 0, 0, -4 - bob)
	refs.handCaption.Visible = caption ~= nil
	if caption then
		refs.handCaption.Text = caption
		refs.handCaption.AnchorPoint = if below then Vector2.new(0.5, 0) else Vector2.new(0.5, 1)
		refs.handCaption.Position = if below then UDim2.new(0.5, 0, 1, 50) else UDim2.new(0.5, 0, 0, -50)
	end
	pointer.Visible = true
end

--------------------------------------------------------------------------------------------------
-- The steps
--------------------------------------------------------------------------------------------------

local function shopController()
	return controllers and controllers.ShopController
end

local function shopOpen(): boolean
	local shop = shopController()
	return shop ~= nil and shop.isOpen ~= nil and shop.isOpen()
end

-- The free Nitro's 🎟️ button in the open shop, or the BOOST tab when Nitro isn't in view. Both are
-- looked up once (the shop builds every row at start) and kept.
local TICKET = "\u{1F39F}" -- 🎟 (the shop writes it with a variation selector after it)
local shopRefs: { token: GuiObject?, boost: GuiObject? } = {}

local function shopTarget(): (GuiObject?, boolean)
	local gui = player.PlayerGui:FindFirstChild("RoadRageShop")
	if not gui then
		return nil, false
	end
	if not (shopRefs.token and shopRefs.token:IsDescendantOf(gui)) then
		shopRefs.token = nil
		local row = gui:FindFirstChild("Nitro", true)
		for _, child in (if row then row:GetDescendants() else {}) do
			if child:IsA("TextButton") and string.find(child.Text, TICKET, 1, true) == 1 then
				shopRefs.token = child
				break
			end
		end
	end
	if not (shopRefs.boost and shopRefs.boost:IsDescendantOf(gui)) then
		shopRefs.boost = nil
		for _, child in gui:GetDescendants() do
			if child:IsA("TextButton") and child.Text == "BOOST" then
				shopRefs.boost = child
				break
			end
		end
	end
	local token = shopRefs.token
	if token and shown(token) then
		local list = token:FindFirstAncestorWhichIsA("ScrollingFrame")
		local inView = true
		if list then
			local top, bottom = list.AbsolutePosition.Y, list.AbsolutePosition.Y + list.AbsoluteSize.Y
			local y = token.AbsolutePosition.Y + token.AbsoluteSize.Y / 2
			inView = y > top and y < bottom
		end
		if inView then
			return token, true
		end
	end
	return shopRefs.boost, false
end

-- The host menu bar's SHOP tile, or the menu's ◀ / ▶ tab while the bar is tucked away (phones
-- start with it tucked away).
local function hostShopTile(): (GuiObject?, string?)
	local dock = findIn("RoadRageHUD", "Dock")
	local tile = dock and dock:FindFirstChild("SHOP")
	if tile and tile:IsA("GuiObject") then
		local gui = tile:FindFirstAncestorWhichIsA("LayerCollector")
		local x = tile.AbsolutePosition.X + tile.AbsoluteSize.X / 2 - (if gui then gui.AbsolutePosition.X else 0)
		if x > 0 then
			return tile, nil
		end
	end
	local toggle = findIn("RoadRageHUD", "MenuToggle")
	return toggle, if toggle then "Menu" else nil
end

-- Waits until `check` is true, the player skips, or (with Next) the Next button is pressed.
-- Returns true when the step was done (or Next), false when skipped.
local function waitFor(check: () -> boolean): boolean
	stepDone = false
	local started = os.clock()
	while not skipped and not stepDone do
		if check() then
			return true
		end
		if not refs.next.Visible and os.clock() - started >= (TC.NextAfter or 20) then
			refs.next.Visible = true
			refs.row.Visible = true
		end
		task.wait(0.1)
	end
	return not skipped
end

local RUNNERS = {}

function RUNNERS.honk(): boolean
	pointerTarget = function()
		return refs.honkProxy, nil
	end
	return waitFor(function()
		local s = state()
		return honked or (s and s.tutorial and s.tutorial.honked == true) or false
	end)
end

function RUNNERS.rage(): boolean
	pointerTarget = function()
		return refs.rageProxy, nil
	end
	-- The server fills the meter once per save, after a honk it heard. Asked again now and then:
	-- someone who used Next on the honk card can still honk now, and the server refuses repeats.
	local askedAt = -math.huge
	return waitFor(function()
		local now = state()
		if now ~= nil and now.raging == true then
			return true
		end
		local t = now and now.tutorial
		if t and not t.rageGiven and (t.honked or honked) and os.clock() - askedAt > 1 then
			askedAt = os.clock()
			send("rage")
		end
		return false
	end)
end

function RUNNERS.shop(): boolean
	local s = state()
	local startTokens = (s and s.tokens and s.tokens.Nitro) or 0
	local opened = false
	setAction(if isTouch then "🛒 OPEN SHOP" else "🛒 OPEN SHOP (" .. keyName(Config.Controls.Shop) .. ")", C.Purple)
	local conn = refs.action.Activated:Connect(function()
		local shop = shopController()
		if shop and not shopOpen() then
			shop.open("normal", "Boost")
		end
	end)
	pointerTarget = function()
		if shopOpen() then
			local target, onToken = shopTarget()
			if onToken then
				return target, if startTokens > 0 then "Your free Nitro: tap 🎟️" else nil
			end
			return target, "Boosts are here" -- opened with the key or the menu, on the All tab
		end
		return hostShopTile()
	end
	local ok = waitFor(function()
		local now = state()
		local tokens = (now and now.tokens and now.tokens.Nitro) or 0
		if startTokens > 0 and tokens < startTokens then
			return true -- 🔥 Nitro fired
		end
		if shopOpen() then
			opened = true
		elseif opened then
			return true -- had a look and closed it
		end
		return false
	end)
	conn:Disconnect()
	-- Fired from inside the shop: close it so the boost (and the done card) can be seen.
	if ok and shopOpen() then
		local shop = shopController()
		if shop and shop.close then
			shop.close()
		end
	end
	return ok
end

function RUNNERS.chat(): boolean
	local jam = controllers and controllers.JamController
	local canSeek = jam ~= nil and jam.canSeek ~= nil and jam.canSeek()
	refs.next.Text = "Done"
	refs.next.Visible = true
	if canSeek then
		setAction(if isTouch then "🔍 FIND SOMEONE" else "🔍 FIND SOMEONE (" .. keyName(Config.Controls.Seek) .. ")", C.Blue)
	else
		setAction(nil)
	end
	local conn = refs.action.Activated:Connect(function()
		local s = state()
		if jam and jam.toggleSeek and not (s and s.match and s.match.seeking) then
			jam.toggleSeek()
		end
		stepDone = true
	end)
	pointerTarget = function()
		local pieces = if jam and jam.pieces then jam.pieces() else {}
		return pieces.people, nil
	end
	local ok = waitFor(function()
		local s = state()
		return s ~= nil and s.match ~= nil and s.match.seeking == true -- they found the button themselves
	end)
	conn:Disconnect()
	return ok
end

-- Ready to start: the server says this player gets it, they're at the wheel on the road, out of
-- the lobby and not riding in someone else's car.
local function readyToStart(s): boolean
	if not s or not s.tutorial or not s.onRoad then
		return false
	end
	if s.lobby and s.lobby.inLobby then
		return false
	end
	if s.ride and s.ride.role == "passenger" then
		return false
	end
	return true
end

local function finish()
	running = false
	Tutorial.active = false
	player:SetAttribute("RoadRageTutorialOn", nil) -- local only: other controllers release what they held back
	pointerTarget = function()
		return nil, nil
	end
	revealAll()
	if refs.pointer then
		refs.pointer.Visible = false
		refs.pointer.Parent = nil
	end
	if refs.card then
		refs.card.Visible = false
	end
	send("finish", skipped)
end

local function run()
	running = true
	Tutorial.active = true
	-- Set on this device only (never replicates): the phone's "Post this?" popup and banners and the
	-- roadside event notes wait while it's on, so the coach cards have the screen to themselves.
	player:SetAttribute("RoadRageTutorialOn", true)
	skipped = false
	honked = false
	send("begin")
	for _, group in GROUPS do
		hiddenGroups[group] = true
	end
	concealGroups()
	for index, step in Steps do
		if skipped then
			break
		end
		for _, group in step.reveals do
			reveal(group)
		end
		refs.next.Text = "Next"
		showCard(index, step)
		local runner = RUNNERS[step.id]
		local ok = if runner then runner() else waitFor(function()
			return false
		end)
		if not ok or skipped then
			break
		end
		send("step", index)
		pointerTarget = function()
			return nil, nil
		end
		showDone(step)
		task.wait(TC.DoneHold or 1.2)
	end
	local wasSkipped = skipped
	finish()
	local h = hud()
	if h and not wasSkipped then
		h.banner("🚗 YOU'RE READY! WELCOME TO THE JAM", C.Accent, 2.5)
	elseif h then
		h.toast("Tutorial skipped. Everything's unlocked.")
	end
end

function Tutorial.start(ctx)
	controllers = ctx
	if not TC.Enabled then
		return
	end
	remote = Remotes.event("Tutorial")
	build()
	refs.next.Activated:Connect(function()
		stepDone = true
	end)
	remote.OnClientEvent:Connect(function(kind)
		if kind == "honked" then
			honked = true
		end
	end)
	local lastSweep = 0
	RunService.RenderStepped:Connect(function()
		if not running then
			return
		end
		placePointer()
		-- Pieces built late (the host's HUD, a respawned layer) are hidden as soon as they show up.
		if os.clock() - lastSweep > 0.5 then
			lastSweep = os.clock()
			concealGroups()
		end
	end)

	local settleSince: number? = nil
	Remotes.event("State").OnClientEvent:Connect(function(s)
		if type(s) ~= "table" then
			return
		end
		if not s.tutorial then
			armed = true -- done, or not for this player; a later reset (Studio testing) may start it again
			settleSince = nil
			return
		end
		if running or not armed then
			return
		end
		if not readyToStart(s) then
			settleSince = nil
			return
		end
		settleSince = settleSince or os.clock()
		if os.clock() - settleSince < (TC.StartDelay or 4) then
			return
		end
		armed = false
		settleSince = nil
		task.spawn(function()
			local ok, err = pcall(run)
			if not ok then
				warn("[RoadRage] Tutorial stopped: " .. tostring(err))
				skipped = true
				pcall(finish) -- never leave buttons hidden
			end
		end)
	end)
end

return Tutorial
