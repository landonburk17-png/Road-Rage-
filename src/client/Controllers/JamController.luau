--[[
	JamController: the social side of the traffic jam, on screen.

	  - "STUCK NEXT TO" card: who's beside you (side, how long, 🎙 if they have voice) and a
	    🔇 Tune out button per player (voice blocked both ways, their bubbles and honk rage hidden).
	  - 💬 CHAT: preset quick-chat lines that pop over your car (the non-voice way to talk), one
	    every Config.Jam.QuickChatCooldown seconds. Bubbles from players you blocked in the Roblox
	    menu never show.
	  - 💨 DRIVE AWAY: the traffic ahead pulls aside so you can leave someone you don't like.
	  - 🚗 JOIN THE JAM when you're not in traffic.
	  - 🔍 LOOKING TO CHAT (MatchService): a pill above the neighbour card that is both the toggle and
	    the status line (in the queue, match found and where they are, chatting). Your match's car
	    gets a 💬 marker you can see from far away, and DRIVE AWAY turns into ⏭ SKIP.
	  - WINDOW up/down (⬆ / ⬇), and per-neighbour 🍩 snack / 💦 water balloon buttons (window to window).
	  - The 🚨 fender bender banner: the whole jam is stopped, honk together to clear it.
	  - Quick-chat bubbles over other players' cars, and toasts when someone pulls up, honks at
	    you, or drives away.

	Everything here is an intent: the server (JamService) checks and decides. State arrives in the
	4 Hz State packet as `state.jam` (and `state.match` for looking to chat).
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local QuickChat = require(Shared:WaitForChild("QuickChat"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors
local JC = Config.Jam
local WC = Config.Window
local MC = Config.Match
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
local SIDE_ARROWS = { left = "◀", right = "▶", ahead = "▲", behind = "▼" }
local NUMBER_KEYS = {
	Enum.KeyCode.One,
	Enum.KeyCode.Two,
	Enum.KeyCode.Three,
	Enum.KeyCode.Four,
	Enum.KeyCode.Five,
	Enum.KeyCode.Six,
	Enum.KeyCode.Seven,
	Enum.KeyCode.Eight,
	Enum.KeyCode.Nine,
	Enum.KeyCode.Zero,
}

local Jam = {}

local controllers = nil
local refs = {}
local rows = {}
local jamState = nil
local matchState = nil -- state.match: looking to chat (nil when Config.Match is off)
local marker = nil -- the 💬 BillboardGui over our match's car
local seekSentAt = -math.huge -- our last toggle, so a double tap can't flip it straight back
local onRoad = false
local chatOpen = false
local bubbles = {} -- [userId] = BillboardGui
local lastHonkToast = {} -- [name] = os.clock()
local blockedIds = {} -- [userId] = true for players you blocked in the Roblox menu
local chatSentAt = -math.huge -- os.clock() of our last line, until the server's countdown catches up

local function hud()
	return controllers.HudController
end

local function send(action: string, arg: any?)
	Remotes.event("JamAction"):FireServer(action, arg)
end

local passSentAt = -math.huge -- os.clock() of our last "pass", so the retry runs about once a second

-- Matched with someone we have blocked in the Roblox menu: pass on the match, and keep passing until
-- the server drops it (the block list can arrive after MATCH FOUND, and JamAction's rate limit can
-- swallow a message). Called on MATCH FOUND (with its userId, a State packet before the HUD has it),
-- on every State packet and whenever the block list changes.
local function passIfBlocked(userId: number?)
	local id = userId or (matchState and matchState.userId)
	if id and blockedIds[id] and os.clock() - passSentAt >= 1 then
		passSentAt = os.clock()
		send("pass", id)
	end
end

local function formatSeconds(seconds: number): string
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

--------------------------------------------------------------------------------------------------
-- Public (InputController calls these)
--------------------------------------------------------------------------------------------------

function Jam.isChatOpen(): boolean
	return chatOpen
end

-- false once the server says Roblox chat is off for this account (age check, parental controls).
local function chatBlocked(): boolean
	return jamState ~= nil and jamState.canChat == false
end

-- Seconds until the next quick-chat line is allowed (Roblox's preset rules: one per 10 s). The
-- server's countdown (chatIn) is the truth. Right after sending, until a State packet carries the
-- new countdown, count down locally (up to CHAT_BRIDGE seconds, for slow connections). Any chatIn
-- above 0 after a send belongs to that send, because we only send when it reads 0.
local CHAT_BRIDGE = 2
local function chatWait(): number
	local server = (jamState and jamState.chatIn) or 0
	if server > 0 then
		chatSentAt = -math.huge
		return server
	end
	local sinceSend = os.clock() - chatSentAt
	if sinceSend < CHAT_BRIDGE then
		return JC.QuickChatCooldown - sinceSend
	end
	return 0
end

function Jam.toggleChat()
	if not chatOpen then
		if chatBlocked() then
			hud().toast("💬 Chat is off for your account. Honk 📯 or roll your window down instead!", C.Muted)
			return
		end
		local remaining = chatWait()
		if remaining > 0 then
			hud().toast(string.format("💬 Quick chat is ready again in %ds", math.ceil(remaining)), C.Muted)
			return
		end
	end
	chatOpen = not chatOpen
	if refs.chatPanel then
		refs.chatPanel.Visible = chatOpen
	end
	Jam.refresh()
end

function Jam.sendLine(index: number)
	local line = QuickChat.Lines[index]
	if line and not chatBlocked() then
		local remaining = chatWait()
		if remaining > 0 then
			hud().toast(string.format("💬 Quick chat is ready again in %ds", math.ceil(remaining)), C.Muted)
		else
			send("chat", line.id)
			chatSentAt = os.clock()
		end
	end
	if chatOpen then
		Jam.toggleChat()
	end
end

function Jam.driveAway()
	send("escape")
end

function Jam.join()
	send("join")
end

function Jam.toggleWindow()
	send("window")
end

-- 🔍 Looking to chat on / off. While matched, off means "leave this chat" (your match keeps looking).
function Jam.toggleSeek()
	local m = matchState
	if not m then
		return -- matchmaking is off (Config.Match.Enabled)
	end
	local now = os.clock()
	if now - seekSentAt < MC.SeekToggleCooldown + 0.3 then
		return
	end
	seekSentAt = now
	send("seek", not m.seeking)
end

-- Keyboard shortcut: snack / balloon the nearest driver right beside you.
function Jam.passNearest(kind: string)
	for _, n in (jamState and jamState.neighbors) or {} do
		if n.canPass and not n.tunedOut then
			send(kind, n.userId)
			return
		end
	end
	hud().toast("Pull up right beside someone first (window to window) 🚗", C.Muted)
end

--------------------------------------------------------------------------------------------------
-- UI
--------------------------------------------------------------------------------------------------

local function actionButton(gui: ScreenGui, text: string, color: Color3, slot: number, size: number, callback: () -> ()): TextButton
	-- A second column just left of HudController's HONK / RAGE / SHOP column (slots 1-3), so it
	-- fits on landscape phones too.
	local button = UI.button({
		Text = text,
		AnchorPoint = Vector2.new(1, 0.5),
		-- Centred a little higher on phones so slot 3 stays on a short landscape screen.
		Position = UDim2.new(1, -(22 + size), if isTouch then 0.5 else 0.6, (slot - 2) * (size + 10)),
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = color,
		Parent = gui,
	})
	local corner = button:FindFirstChildOfClass("UICorner")
	if corner then
		corner.CornerRadius = UDim.new(1, 0)
	end
	button.Activated:Connect(callback)
	return button
end

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageJam",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	refs.gui = gui
	local keys = Config.Controls
	local size = if isTouch then 92 else 68

	refs.chatButton = actionButton(gui, if isTouch then "💬\nCHAT" else "💬 CHAT\n[" .. keys.QuickChat.Name .. "]", C.Blue, 1, size, Jam.toggleChat)
	refs.awayButton = actionButton(gui, "💨", Color3.fromRGB(183, 79, 16), 3, size, Jam.driveAway)
	refs.awayButton.TextSize = if isTouch then 16 else 14
	refs.awayButton.TextScaled = false
	refs.awayButton.TextWrapped = true
	refs.windowButton = actionButton(gui, "WINDOW", Color3.fromRGB(90, 130, 170), 2, size, Jam.toggleWindow)
	refs.windowButton.TextSize = if isTouch then 16 else 14
	refs.windowButton.TextScaled = false
	refs.windowButton.TextWrapped = true

	-- 🚨 Fender bender banner (shares the slot with JOIN THE JAM: you only see one of them).
	refs.standstill = UI.label({
		Name = "Standstill",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 204),
		Size = UDim2.fromOffset(if isTouch then 340 else 460, 44),
		BackgroundColor3 = Color3.fromRGB(170, 30, 30),
		BackgroundTransparency = 0.1,
		TextScaled = true,
		Visible = false,
		Parent = gui,
	})
	UI.corner(10).Parent = refs.standstill

	refs.join = UI.button({
		Name = "JoinJam",
		Text = "🚗 JOIN THE JAM",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 204),
		Size = UDim2.fromOffset(260, 48),
		BackgroundColor3 = Color3.fromRGB(183, 79, 16),
		Visible = false,
		Parent = gui,
	})
	refs.join.Activated:Connect(Jam.join)

	-- Panel slot just left of both button columns. The neighbour card and the chat panel share it.
	local panelPosition = UDim2.new(1, -(2 * size + 40), 0.6, 0)
	local rowHeight = 34
	local card = UI.new("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = panelPosition,
		Size = UDim2.fromOffset(340, 32 + JC.MaxNeighborsShown * (rowHeight + 4)),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.2,
		Visible = false,
		Parent = gui,
	}, { UI.corner(12) })
	refs.card = card
	UI.panel(card, C.Good)
	refs.cardHeader = UI.label({ Text = "🚗 STUCK NEXT TO", Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -20, 0, 22), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Warning, Parent = card })
	for i = 1, JC.MaxNeighborsShown do
		local row = UI.new("Frame", {
			Position = UDim2.fromOffset(6, 28 + (i - 1) * (rowHeight + 4)),
			Size = UDim2.new(1, -12, 0, rowHeight),
			BackgroundColor3 = C.PanelLight,
			Visible = false,
			Parent = card,
		}, { UI.corner(8) })
		local label = UI.label({
			Position = UDim2.fromOffset(8, 2),
			Size = UDim2.new(1, -150, 1, -4),
			TextXAlignment = Enum.TextXAlignment.Left,
			Font = UI.BodyFont,
			TextScaled = false,
			TextSize = 15,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Parent = row,
		})
		local tune = UI.button({
			Text = "🔇",
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -4, 0.5, 0),
			Size = UDim2.fromOffset(42, rowHeight - 6),
			BackgroundColor3 = Color3.fromRGB(70, 74, 86),
			Parent = row,
		})
		local function rowButton(text: string, offset: number, color: Color3): TextButton
			return UI.button({
				Text = text,
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -4 - offset, 0.5, 0),
				Size = UDim2.fromOffset(42, rowHeight - 6),
				BackgroundColor3 = color,
				Parent = row,
			})
		end
		local snack = rowButton("🍩", 46, Color3.fromRGB(190, 120, 70))
		local balloon = rowButton("💦", 92, Color3.fromRGB(50, 130, 210))
		local entry = { frame = row, label = label, tune = tune, snack = snack, balloon = balloon, userId = nil, changedAt = 0 }
		-- A row that just changed hands ignores taps for a moment: the tap was aimed at whoever was
		-- there before (the server only sends the nearest few, so a row can be handed over).
		local function tap(action: string)
			if entry.userId and os.clock() - entry.changedAt >= JC.RowTapGuard then
				send(action, entry.userId)
			end
		end
		tune.Activated:Connect(function()
			tap("tune")
		end)
		snack.Activated:Connect(function()
			tap("snack")
		end)
		balloon.Activated:Connect(function()
			tap("balloon")
		end)
		rows[i] = entry
	end

	-- 🔍 Looking to chat: one pill above the card. It's the toggle and the status line in one, so it
	-- needs no slot in the button columns (a fourth round button doesn't fit a landscape phone).
	refs.matchPill = UI.button({
		Name = "LookingToChat",
		Text = "",
		AnchorPoint = Vector2.new(1, 1),
		Position = panelPosition - UDim2.fromOffset(0, card.Size.Y.Offset / 2 + 8),
		Size = UDim2.fromOffset(340, 46),
		BackgroundColor3 = C.PanelLight,
		TextScaled = false,
		TextSize = 14,
		TextWrapped = true,
		Font = UI.BodyFont,
		Visible = false,
		Parent = gui,
	})
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = refs.matchPill })
	refs.matchPill.Activated:Connect(Jam.toggleSeek)

	-- Two columns everywhere: one column of 10 lines is taller than a landscape phone screen.
	local columns = 2
	local lineHeight = if isTouch then 30 else 34
	local lineRows = math.ceil(#QuickChat.Lines / columns)
	local chatPanel = UI.new("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = panelPosition,
		Size = UDim2.fromOffset(if isTouch then 330 else 380, 34 + lineRows * (lineHeight + 4)),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.15,
		Visible = false,
		Parent = gui,
	}, { UI.corner(12) })
	refs.chatPanel = chatPanel
	UI.panel(chatPanel, C.Blue)
	UI.label({ Text = "💬 QUICK CHAT", Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -20, 0, 22), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Good, Parent = chatPanel })
	local grid = UI.new("Frame", {
		Position = UDim2.fromOffset(6, 30),
		Size = UDim2.new(1, -12, 1, -34),
		BackgroundTransparency = 1,
		Parent = chatPanel,
	}, {
		UI.new("UIGridLayout", {
			CellSize = UDim2.new(1 / columns, -4, 0, lineHeight),
			CellPadding = UDim2.fromOffset(4, 4),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}),
	})
	for i, line in QuickChat.Lines do
		local keyHint = if isTouch then "" else (if i == 10 then "0" else tostring(i)) .. "  "
		local button = UI.button({
			Text = keyHint .. line.text,
			LayoutOrder = i,
			TextScaled = false,
			TextSize = if isTouch then 13 else 15,
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Parent = grid,
		})
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), Parent = button })
		button.Activated:Connect(function()
			Jam.sendLine(i)
		end)
	end
end

-- "120 studs ahead, 1 lane left": where your match is, from the server's lane maths.
local function whereText(m): string
	if m.gap == nil then
		return "somewhere else in the jam"
	end
	local parts = {}
	local distance = math.abs(m.gap)
	if distance >= 15 then
		table.insert(parts, string.format("%s %d studs %s", if m.gap > 0 then "▲" else "▼", distance, if m.gap > 0 then "ahead" else "behind"))
	end
	local lanes = m.laneOffset or 0
	if lanes ~= 0 then
		table.insert(parts, string.format("%d lane%s %s", math.abs(lanes), if math.abs(lanes) == 1 then "" else "s", if lanes > 0 then "right ▶" else "left ◀"))
	end
	return if #parts > 0 then table.concat(parts, ", ") else "right here"
end

-- The 💬 marker over your match's car, visible from far away and through traffic.
local function refreshMarker(m)
	if marker and not marker.Parent then
		marker = nil -- removed behind our back (a PlayerGui reset on respawn): build a new one
	end
	local car = if m and m.userId and typeof(m.car) == "Instance" and m.car:IsA("BasePart") and m.car:IsDescendantOf(workspace) then m.car else nil
	if not car then
		if marker then
			marker:Destroy()
			marker = nil
		end
		return
	end
	if not marker then
		marker = UI.new("BillboardGui", {
			Name = "RoadRageMatchMarker",
			ResetOnSpawn = false, -- the host respawns the character after every explosion and garage swap
			Size = UDim2.fromOffset(200, 40),
			StudsOffset = Vector3.new(0, 14, 0),
			AlwaysOnTop = true,
			MaxDistance = MC.MarkerDistance,
			LightInfluence = 0,
		})
		local label = UI.label({
			Name = "Label",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.fromRGB(30, 110, 70),
			BackgroundTransparency = 0.15,
			Parent = marker,
		})
		UI.corner(14).Parent = label
		UI.stroke(C.Good, 2).Parent = label
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = label })
		marker.Parent = player:FindFirstChildOfClass("PlayerGui") -- BillboardGuis don't render inside a ScreenGui
	end
	marker.Adornee = car
	local label = marker:FindFirstChild("Label")
	if label then
		label.Text = "💬 " .. tostring(m.name)
	end
end

local function refreshMatch()
	local m = matchState
	local pill = refs.matchPill
	passIfBlocked()
	if m and m.userId and (blockedIds[m.userId] or m.passed) then
		-- Matched with someone you blocked: the pass is on its way. Until the server drops the match,
		-- show the queue instead of them (no pill, no marker).
		m = { seeking = true, state = "searching", waited = 0, others = 0 }
	end
	refreshMarker(m)
	-- Hidden behind the chat panel (same slot) and during a commute (you can't be matched while racing).
	local commuteState = hud().state and hud().state.commute and hud().state.commute.state or "none"
	pill.Visible = m ~= nil and not chatOpen and (m.seeking or commuteState == "none")
	if not m then
		return
	end
	local key = if isTouch then "" else "  [" .. Config.Controls.Seek.Name .. "]"
	local tap = if isTouch then "tap" else Config.Controls.Seek.Name
	local skipKey = if isTouch then "💨" else Config.Controls.DriveAway.Name
	-- Same rule as the Drive Away button: during the skip cooldown that key is an ordinary Drive Away.
	local skipHint = if (m.skipIn or 0) > 0 then string.format("skip in %ds", m.skipIn) else skipKey .. " = skip"
	local voice = if m.mic then " 🎙" else ""
	if m.state == "idle" then
		local others = m.others or 0
		local waiting = if others == 1 then "\n1 driver is looking right now" elseif others > 1 then string.format("\n%d drivers are looking right now", others) else ""
		pill.Text = "🔍 FIND SOMEONE TO CHAT WITH" .. key .. waiting
		pill.BackgroundColor3 = if others > 0 then C.Blue else C.PanelLight
	elseif m.state == "paused" then
		pill.Text = "🔍 Looking is paused\nHop in a car (and finish your commute) to be matched"
		pill.BackgroundColor3 = Color3.fromRGB(80, 70, 64)
	elseif m.state == "searching" then
		local line = if (m.others or 0) > 0 then "Finding you a match" else "Waiting for another driver to look"
		pill.Text = string.format("🔍 %s  %s\n%s to stop looking", line, formatSeconds(m.waited or 0), tap)
		pill.BackgroundColor3 = C.Blue
	elseif m.state == "merging" then
		local hint
		if m.gap == nil or not m.driveUp then
			hint = "the traffic is shuffling you together"
		elseif m.gap > 0 then
			hint = "the lane is parting: drive up"
		else
			hint = "ease off, they're coming to you"
		end
		pill.Text = string.format("💬 %s%s: %s\n%s  ·  %s", m.name, voice, whereText(m), hint, skipHint)
		pill.BackgroundColor3 = Color3.fromRGB(200, 130, 30)
	else
		pill.Text = string.format("💬 Chatting with %s%s  %s\n%s  ·  %s = leave", m.name, voice, formatSeconds(m.seconds or 0), skipHint, tap)
		pill.BackgroundColor3 = Color3.fromRGB(30, 130, 80)
	end
end

function Jam.refresh()
	if not refs.gui then
		return
	end
	refreshMatch()
	local s = jamState
	local neighbors = if s then s.neighbors or {} else {}
	refs.card.Visible = #neighbors > 0 and not chatOpen
	-- Fixed rows: the server sends neighbours nearest first, and two cars level with you swap order
	-- all the time in stop-and-go. Everyone stays in the row they're already in, even when someone
	-- above them leaves (that row just goes empty). New neighbours only take empty rows, nearest
	-- first, and a row that changes hands ignores taps for JC.RowTapGuard seconds, so a tap on
	-- 🍩 / 💦 / 🔇 never lands on someone who just appeared there.
	local byId = {}
	for _, n in neighbors do
		byId[n.userId] = n
	end
	local assigned, placed = {}, {}
	for i, entry in rows do
		local n = entry.userId and byId[entry.userId]
		if n and not placed[n.userId] then
			assigned[i] = n
			placed[n.userId] = true
		end
	end
	local slot = 1
	for _, n in neighbors do
		if not placed[n.userId] then
			while assigned[slot] do
				slot += 1
			end
			if slot > #rows then
				break
			end
			assigned[slot] = n
			placed[n.userId] = true
		end
	end
	for i, entry in rows do
		local n = assigned[i]
		local id = if n then n.userId else nil
		if id ~= entry.userId then
			entry.changedAt = os.clock()
		end
		entry.frame.Visible = n ~= nil
		entry.userId = id
		if n then
			entry.label.Text = string.format(
				"%s %s%s%s  %s",
				SIDE_ARROWS[n.side] or "•",
				n.name,
				if n.mic and not n.tunedOut then " 🎙" else "",
				if n.windowDown == false then " 🔒" else "",
				formatSeconds(n.seconds or 0)
			)
			entry.label.TextColor3 = if n.tunedOut then C.Muted else C.Text
			entry.tune.Text = if n.tunedOut then "🔊" else "🔇"
			-- Window-to-window buttons only light up when they're right beside you.
			local reach = n.canPass == true and not n.tunedOut
			local snackReady = reach and n.windowDown ~= false and (s.snackIn or 0) <= 0
			local rage = hud().state and hud().state.rage or 0
			local revenge = s.balloonRevengeUserId ~= nil and s.balloonRevengeUserId == n.userId
			local balloonReady = reach
				and (s.balloonIn or 0) <= 0
				and (revenge or rage >= (s.balloonRageCost or WC.BalloonRageCost))
			entry.snack.BackgroundTransparency = if snackReady then 0 else 0.6
			entry.balloon.BackgroundTransparency = if balloonReady then 0 else 0.6
			-- After they splash you, your balloon back at them is free for a little while.
			entry.balloon.Text = if revenge then "💦🆓" else "💦"
		end
	end

	local commuteState = hud().state and hud().state.commute and hud().state.commute.state or "none"
	refs.join.Visible = s ~= nil and s.canJoin == true and commuteState == "none"

	local jam = s and s.standstill
	local standstillText = nil
	if jam then
		local honk = if isTouch then "HONK" else "HONK (" .. Config.Controls.Honk.Name .. ")"
		if jam.opensIn > 0 then
			standstillText = string.format("🚨 FENDER BENDER AHEAD. Nobody's moving. %ds", jam.endsIn)
		else
			local together = if jam.needed > 1 then " TOGETHER" else ""
			standstillText = string.format("🚨 %s%s to clear it! 📯 %d/%d   %ds", honk, together, jam.have, jam.needed, jam.endsIn)
		end
	end
	-- On phones the banner would sit on top of the neighbour card, so while the card is up the
	-- standstill line moves into the card's header instead.
	local inCard = isTouch and refs.card.Visible and standstillText ~= nil
	refs.standstill.Visible = standstillText ~= nil and not inCard
	refs.standstill.Text = standstillText or ""
	refs.cardHeader.Text = if inCard then standstillText else "🚗 STUCK NEXT TO"
	refs.cardHeader.TextColor3 = if inCard then C.Rage else C.Warning

	refs.chatButton.Visible = not chatBlocked()
	if chatOpen and chatBlocked() then
		Jam.toggleChat()
	end
	local chatRemaining = chatWait()
	if chatRemaining > 0 then
		refs.chatButton.Text = string.format(if isTouch then "💬\n%ds" else "💬 %ds", math.ceil(chatRemaining))
		refs.chatButton.BackgroundColor3 = Color3.fromRGB(50, 70, 95)
	else
		refs.chatButton.Text = if isTouch then "💬\nCHAT" else "💬 CHAT\n[" .. Config.Controls.QuickChat.Name .. "]"
		refs.chatButton.BackgroundColor3 = C.Blue
	end

	-- Shown off the road too when someone's beside you: you can be splashed there, so you need the window.
	refs.windowButton.Visible = onRoad or #neighbors > 0
	if s then
		local down = s.windowDown ~= false
		local keyHint = if isTouch then "" else "\n[" .. Config.Controls.Window.Name .. "]"
		refs.windowButton.Text = (if down then "WINDOW\n⬇ DOWN" else "WINDOW\n⬆ UP") .. keyHint
		refs.windowButton.BackgroundColor3 = if down then Color3.fromRGB(90, 130, 170) else C.PanelLight
	end

	refs.awayButton.Visible = onRoad
	if s then
		local keyHint = if isTouch then "" else "\n[" .. Config.Controls.DriveAway.Name .. "]"
		local rage = hud().state and hud().state.rage or 0
		-- (Not for a match with someone you blocked: the HUD shows no match, and the server treats your
		-- press as an ordinary Drive Away while your pass ends it.)
		if matchState and matchState.userId and not blockedIds[matchState.userId] and not matchState.passed and (matchState.skipIn or 0) <= 0 then
			-- Matched: Drive Away is a free skip (you both go back in the queue).
			refs.awayButton.Text = "⏭\nSKIP" .. keyHint
			refs.awayButton.BackgroundColor3 = Color3.fromRGB(200, 130, 30)
		elseif s.escapeReady then
			-- Boxed in by the traffic wall (s.wall): Drive Away is the way out, and the button says so.
			refs.awayButton.Text = (if s.wall == "box" then "🚧💨" else "💨") .. "\nDRIVE\nAWAY" .. keyHint
			refs.awayButton.BackgroundColor3 = Color3.fromRGB(183, 79, 16)
		else
			refs.awayButton.Text = string.format("💨 %ds\nor %d💢%s", s.escapeIn, s.escapeRageCost, keyHint)
			refs.awayButton.BackgroundColor3 = if rage >= s.escapeRageCost then Color3.fromRGB(170, 90, 30) else Color3.fromRGB(80, 70, 64)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Bubbles and events
--------------------------------------------------------------------------------------------------

-- Players you blocked in the Roblox menu. The server's chat-permission answers are cached for a few
-- minutes, so a block made mid-session is enforced here, right away, for bubbles and the feed.
-- GetCore can error until Roblox's CoreScripts have registered these, so each one is retried.
local function getCoreWithRetry(name: string): any
	for _ = 1, 20 do
		local ok, value = pcall(StarterGui.GetCore, StarterGui, name)
		if ok and value ~= nil then
			return value
		end
		task.wait(2)
	end
	return nil
end

local function blockedUserId(value: any): number?
	if typeof(value) == "Instance" and value:IsA("Player") then
		return value.UserId
	elseif typeof(value) == "number" then
		return value
	end
	return nil
end

local function refreshBlockedIds()
	-- Only covers blocked players who are in this server right now, so it's re-read on every join.
	local list = getCoreWithRetry("GetBlockedUserIds")
	if typeof(list) == "table" then
		for _, id in list do
			if typeof(id) == "number" then
				blockedIds[id] = true
			end
		end
		passIfBlocked()
	end
end

local function watchBlocks()
	Players.PlayerAdded:Connect(function()
		-- Roblox may not know about a joiner yet after 3 s; the second read is cheap insurance.
		task.delay(3, refreshBlockedIds)
		task.delay(15, refreshBlockedIds)
	end)
	task.spawn(refreshBlockedIds)
	for name, blocked in { PlayerBlockedEvent = true, PlayerUnblockedEvent = false } do
		task.spawn(function()
			local event = getCoreWithRetry(name)
			if typeof(event) == "Instance" and event:IsA("BindableEvent") then
				event.Event:Connect(function(who)
					local id = blockedUserId(who)
					if id then
						blockedIds[id] = if blocked then true else nil
						passIfBlocked() -- blocked the driver you're matched with: pass on the match right away
					end
				end)
			end
		end)
	end
end

local function showBubble(data)
	if blockedIds[data.userId] then
		return
	end
	local adornee = data.adornee
	if typeof(adornee) ~= "Instance" or not adornee:IsA("BasePart") or not adornee:IsDescendantOf(workspace) then
		return -- that car isn't streamed in for us
	end
	-- Window bubbles get their own slot (and sit lower) so they don't wipe a quick-chat line.
	local key = if data.quiet then tostring(data.userId) .. ":window" else data.userId
	local old = bubbles[key]
	if old then
		old:Destroy()
	end
	local color = if typeof(data.color) == "Color3" then data.color else Color3.new(1, 1, 1)
	local gui = UI.new("BillboardGui", {
		Name = "RoadRageQuickChat",
		Adornee = adornee,
		Size = UDim2.fromOffset(240, 46),
		StudsOffset = Vector3.new(0, if data.quiet then 6.5 else 10, 0),
		MaxDistance = JC.BubbleRange,
		LightInfluence = 0,
	})
	local label = UI.label({
		Text = tostring(data.text),
		Size = UDim2.fromScale(0.5, 0.5),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.1,
		TextColor3 = color,
		Parent = gui,
	})
	UI.corner(14).Parent = label
	UI.stroke(color, 2).Parent = label
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = label })
	gui.Parent = player:FindFirstChildOfClass("PlayerGui") -- BillboardGuis don't render inside a ScreenGui
	TweenService:Create(label, TweenInfo.new(0.2, Enum.EasingStyle.Back), { Size = UDim2.fromScale(1, 1) }):Play()
	bubbles[key] = gui
	Debris:AddItem(gui, JC.BubbleSeconds)
	task.delay(JC.BubbleSeconds, function()
		if bubbles[key] == gui then
			bubbles[key] = nil
		end
	end)
	if data.userId ~= player.UserId and not data.quiet then
		hud().feed("💬 " .. tostring(data.name) .. ": " .. tostring(data.text), C.Muted)
	end
end

-- A 🍩 or 💦 billboard that follows path(t) for t = 0..1 over `seconds`. Purely local and visual:
-- the server already decided (or will decide, on landing) what happens.
local function flyEmoji(text: string, seconds: number, path: (number) -> Vector3?)
	local first = path(0)
	if not first then
		return
	end
	local part = UI.new("Part", {
		Name = "RoadRageToss",
		Anchored = true,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		Transparency = 1,
		Size = Vector3.new(1, 1, 1),
		CFrame = CFrame.new(first),
	})
	local gui = UI.new("BillboardGui", {
		Size = UDim2.fromOffset(46, 46),
		LightInfluence = 0,
		MaxDistance = JC.BubbleRange,
		Parent = part,
	})
	UI.label({ Text = text, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = gui })
	part.Parent = workspace
	Debris:AddItem(part, seconds + 1)
	local start = os.clock()
	local connection
	connection = RunService.PreRender:Connect(function()
		local t = (os.clock() - start) / seconds
		local position = if t < 1 and part.Parent then path(t) else nil
		if not position then
			connection:Disconnect()
			part:Destroy()
			return
		end
		part.Position = position
	end)
end

local function streamedPart(value: any): BasePart?
	if typeof(value) == "Instance" and value:IsA("BasePart") and value:IsDescendantOf(workspace) then
		return value
	end
	return nil -- that car isn't streamed in for us
end

local function tossEmoji(kind: any): string
	return if kind == "snack" then "🍩" else "💦"
end

-- Window to window: a little arc from the thrower's car to the target's.
local function showToss(data)
	local from, to = streamedPart(data.from), streamedPart(data.to)
	if not from or not to then
		return
	end
	flyEmoji(tossEmoji(data.kind), WC.TossSeconds, function(t: number): Vector3?
		if not from.Parent or not to.Parent then
			return nil
		end
		local a = from.Position + Vector3.new(0, 4, 0)
		local b = to.Position + Vector3.new(0, 4, 0)
		return a:Lerp(b, t) + Vector3.new(0, 4 * math.sin(t * math.pi), 0)
	end)
end

-- It hit a closed window: pops back toward the thrower and drops onto the road.
local function showBounce(data)
	local to = streamedPart(data.to)
	if not to then
		return
	end
	local from = streamedPart(data.from)
	local origin = to.Position + Vector3.new(0, 4, 0)
	local back = if from then (from.Position - to.Position) * Vector3.new(1, 0, 1) else Vector3.zero
	back = if back.Magnitude > 0.1 then back.Unit else Vector3.zero
	flyEmoji(tossEmoji(data.kind), 0.6, function(t: number): Vector3?
		return origin + back * (t * 7) + Vector3.new(0, 5 * t - 9 * t * t, 0)
	end)
end

local EVENTS = {}

function EVENTS.Toss(data)
	showToss(data)
end

function EVENTS.TossBounced(data)
	showBounce(data)
end

function EVENTS.Snack(data)
	if (data.calm or 0) > 0 then
		hud().toast(string.format("🍩 %s passed you a donut! -%d rage. Feeling better?", data.name, data.calm), C.Cash)
	else
		hud().toast("🍩 " .. data.name .. " passed you another donut. You're full.", C.Cash)
	end
end

function EVENTS.Bounced(data)
	if data.justInTime then
		hud().banner("😎 JUST IN TIME! " .. data.name .. "'s water balloon bounced off", C.Good, 2)
	else
		hud().toast("😎 " .. data.name .. "'s water balloon bounced off your window!", C.Good)
	end
end

function EVENTS.Standstill(data)
	hud().banner("🚨 FENDER BENDER AHEAD! The whole jam just stopped", C.Rage, 2.5)
	local how = if (data.needed or 1) > 1 then string.format("get %d drivers honking together", data.needed) else "honk"
	hud().toast(string.format("📯 In %ds, %s to clear it early", data.opensIn or 0, how), C.Warning)
end

function EVENTS.StandstillOver(data)
	if data.chorus and #data.chorus > 0 then
		hud().banner("📯 HONK CHORUS! The jam breaks loose", C.Good, 2.5)
		if (data.cash or 0) > 0 then
			hud().toast(string.format("📯 You were in the chorus: +💢%d", data.cash), C.Cash)
		end
		hud().feed("📯 Honk chorus: " .. table.concat(data.chorus, ", "), C.Warning)
	else
		hud().banner("🟢 Tow truck's gone. TRAFFIC IS MOVING!", C.Good, 2)
	end
end

function EVENTS.Bubble(data)
	showBubble(data)
end

function EVENTS.NewNeighbor(data)
	if data.tunedOut or blockedIds[data.userId] then
		return
	end
	local where = if data.side == "left" or data.side == "right" then "on your " .. data.side else data.side
	local hint = if chatBlocked()
		then "Honk 📯 to say hi 👋"
		elseif isTouch then "Tap 💬 for quick chat"
		else "Press " .. Config.Controls.QuickChat.Name .. " for quick chat"
	hud().toast(string.format("🚗 %s pulled up %s! %s", data.name, where, hint), C.Good)
end

function EVENTS.Joined(data)
	if data.buddy then
		hud().banner("🚗 You merged in next to " .. data.buddy, C.Good, 2.2)
	else
		hud().banner("🚗 Welcome to the jam", C.Good, 2.2)
	end
end

function EVENTS.DroveAway(data)
	hud().banner("💨 You left " .. data.name .. " in the dust", C.Warning, 2)
end

function EVENTS.Ditched(data)
	hud().toast("💨 " .. data.name .. " found a gap and moved on", C.Muted)
end

function EVENTS.HonkedAt(data)
	local now = os.clock()
	if now - (lastHonkToast[data.name] or 0) < 3 then
		return
	end
	lastHonkToast[data.name] = now
	hud().toast("📯 " .. data.name .. " honked at you!", C.Warning)
end

function EVENTS.Tuned(data)
	if data.on then
		hud().toast("🔇 Tuned out " .. data.name .. ": no voice either way, no bubbles or honk rage from them", C.Muted)
	else
		hud().toast("🔊 " .. data.name .. " is tuned back in", C.Good)
	end
end

-- Looking to chat (MatchService)

function EVENTS.MatchFound(data)
	if blockedIds[data.userId] then
		passIfBlocked(data.userId) -- someone you blocked in the Roblox menu: pass on the match, silently
		return
	end
	hud().banner("💬 MATCH FOUND: " .. tostring(data.name), C.Good, 2.5)
	hud().toast("🚦 The traffic is bringing you together. Look for the 💬 over their car", C.Good)
end

function EVENTS.Shuffled(data)
	if blockedIds[data.userId] then
		return -- a match with someone you blocked (the pass is on its way): never name them
	end
	if data.moved then
		hud().banner("🔀 The jam shuffled you in next to " .. tostring(data.name), C.Good, 2.2)
	else
		hud().toast("🔀 The jam shuffled " .. tostring(data.name) .. " in next to you", C.Good)
	end
end

function EVENTS.MatchTogether(data)
	if blockedIds[data.userId] then
		return -- the pass is on its way: no "say hi" to someone you blocked
	end
	local how
	if data.mic then
		how = "Say hi, your mics are live 🎙"
	elseif chatBlocked() then
		how = "Honk 📯 or pass a 🍩 to say hi"
	elseif isTouch then
		how = "Tap 💬 for quick chat"
	else
		how = "Press " .. Config.Controls.QuickChat.Name .. " for quick chat"
	end
	hud().toast(string.format("💬 You're next to %s. %s", tostring(data.name), how), C.Good)
end

local MATCH_ENDINGS = {
	skipped = "⏭ Skipped %s.",
	theySkipped = "💨 %s moved on.",
	left = "👋 You left the chat with %s.",
	theyLeft = "👋 %s stopped looking.",
	theyGone = "🚗 %s is out of the jam.",
	paused = "🔍 Your match with %s is off while you're out of the jam.",
	drifted = "🌊 You and %s drifted apart.",
	fellThrough = "🤷 The match with %s fell through.",
}

function EVENTS.MatchEnded(data)
	local text = MATCH_ENDINGS[data.reason]
	if blockedIds[data.userId] then
		-- A match with someone you blocked never names them. Only confirm a tap on the (masked) pill.
		if data.reason == "left" and not data.seeking then
			hud().toast("🔍 Stopped looking.", C.Muted)
		end
		return
	end
	if not text then
		return -- "passed": we passed on it ourselves (a blocked player), nothing to say
	end
	text = string.format(text, tostring(data.name))
	if data.seeking and data.reason ~= "paused" then
		text ..= " Finding you someone new 🔍"
	end
	hud().toast(text, C.Muted)
end

function EVENTS.Buddy(data)
	hud().toast(string.format("🤝 Jam buddies with %s! +💢%d for sticking together", data.name, data.cash), C.Cash)
end

--------------------------------------------------------------------------------------------------

function Jam.start(ctx)
	controllers = ctx
	if not JC.Enabled then
		return
	end
	build()
	task.spawn(watchBlocks)

	Remotes.event("State").OnClientEvent:Connect(function(state)
		jamState = state.jam
		matchState = state.match
		onRoad = state.onRoad == true
		Jam.refresh()
	end)

	Remotes.event("JamEvent").OnClientEvent:Connect(function(kind, data)
		local handler = EVENTS[kind]
		if handler then
			local ok, err = pcall(handler, data or {})
			if not ok then
				warn("[RoadRage] Jam event " .. tostring(kind) .. " failed: " .. tostring(err))
			end
		end
	end)
end

-- Keyboard: with the chat panel open, 1-9 and 0 send lines 1-10.
function Jam.lineForKey(key: Enum.KeyCode): number?
	return table.find(NUMBER_KEYS, key)
end

return Jam
