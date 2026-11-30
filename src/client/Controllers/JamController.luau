--[[
	JamController: the social side of the traffic jam, on screen.

	  - "STUCK NEXT TO" card: who's beside you (side, how long, 🎙 if they have voice) and a
	    🔇 Tune out button per player (stops their voice, bubbles and honk rage reaching you).
	  - 💬 CHAT: preset quick-chat lines that pop over your car (the non-voice way to talk).
	  - 💨 DRIVE AWAY: the traffic ahead pulls aside so you can leave someone you don't like.
	  - 🚗 JOIN THE JAM when you're not in traffic.
	  - Quick-chat bubbles over other players' cars, and toasts when someone pulls up, honks at
	    you, or drives away.

	Everything here is an intent: the server (JamService) checks and decides. State arrives in the
	4 Hz State packet as `state.jam`.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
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
local onRoad = false
local chatOpen = false
local bubbles = {} -- [userId] = BillboardGui
local lastHonkToast = {} -- [name] = os.clock()

local function hud()
	return controllers.HudController
end

local function send(action: string, arg: any?)
	Remotes.event("JamAction"):FireServer(action, arg)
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

function Jam.toggleChat()
	chatOpen = not chatOpen
	if refs.chatPanel then
		refs.chatPanel.Visible = chatOpen
	end
	Jam.refresh()
end

function Jam.sendLine(index: number)
	local line = QuickChat.Lines[index]
	if line then
		send("chat", line.id)
		if chatOpen then
			Jam.toggleChat()
		end
	end
end

function Jam.driveAway()
	send("escape")
end

function Jam.join()
	send("join")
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
		Position = UDim2.new(1, -(22 + size), 0.6, (slot - 2) * (size + 10)),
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

	refs.chatButton = actionButton(gui, if isTouch then "💬\nCHAT" else "💬 CHAT\n[" .. keys.QuickChat.Name .. "]", Color3.fromRGB(40, 120, 200), 1, size, Jam.toggleChat)
	refs.awayButton = actionButton(gui, "💨", Color3.fromRGB(230, 120, 30), 3, size, Jam.driveAway)
	refs.awayButton.TextSize = if isTouch then 16 else 14
	refs.awayButton.TextScaled = false
	refs.awayButton.TextWrapped = true

	refs.join = UI.button({
		Name = "JoinJam",
		Text = "🚗 JOIN THE JAM",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 204),
		Size = UDim2.fromOffset(260, 48),
		BackgroundColor3 = Color3.fromRGB(230, 120, 30),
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
		Size = UDim2.fromOffset(260, 32 + JC.MaxNeighborsShown * (rowHeight + 4)),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.2,
		Visible = false,
		Parent = gui,
	}, { UI.corner(12) })
	refs.card = card
	UI.label({ Text = "🚗 STUCK NEXT TO", Position = UDim2.fromOffset(10, 4), Size = UDim2.new(1, -20, 0, 22), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Warning, Parent = card })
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
			Size = UDim2.new(1, -56, 1, -4),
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
		local entry = { frame = row, label = label, tune = tune, userId = nil }
		tune.Activated:Connect(function()
			if entry.userId then
				send("tune", entry.userId)
			end
		end)
		rows[i] = entry
	end

	local columns = if isTouch then 1 else 2
	local lineHeight = 34
	local lineRows = math.ceil(#QuickChat.Lines / columns)
	local chatPanel = UI.new("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = panelPosition,
		Size = UDim2.fromOffset(if isTouch then 220 else 380, 34 + lineRows * (lineHeight + 4)),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.15,
		Visible = false,
		Parent = gui,
	}, { UI.corner(12) })
	refs.chatPanel = chatPanel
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
			TextSize = 15,
			Font = UI.BodyFont,
			TextXAlignment = Enum.TextXAlignment.Left,
			Parent = grid,
		})
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), Parent = button })
		button.Activated:Connect(function()
			Jam.sendLine(i)
		end)
	end
end

function Jam.refresh()
	if not refs.gui then
		return
	end
	local s = jamState
	local neighbors = if s then s.neighbors or {} else {}
	refs.card.Visible = #neighbors > 0 and not chatOpen
	for i, entry in rows do
		local n = neighbors[i]
		entry.frame.Visible = n ~= nil
		entry.userId = if n then n.userId else nil
		if n then
			entry.label.Text = string.format(
				"%s %s%s  %s",
				SIDE_ARROWS[n.side] or "•",
				n.name,
				if n.mic and not n.tunedOut then " 🎙" else "",
				formatSeconds(n.seconds or 0)
			)
			entry.label.TextColor3 = if n.tunedOut then C.Muted else C.Text
			entry.tune.Text = if n.tunedOut then "🔊" else "🔇"
		end
	end

	local commuteState = hud().state and hud().state.commute and hud().state.commute.state or "none"
	refs.join.Visible = s ~= nil and s.canJoin == true and commuteState == "none"

	refs.awayButton.Visible = onRoad
	if s then
		local keyHint = if isTouch then "" else "\n[" .. Config.Controls.DriveAway.Name .. "]"
		local rage = hud().state and hud().state.rage or 0
		if s.escapeReady then
			refs.awayButton.Text = "💨\nDRIVE\nAWAY" .. keyHint
			refs.awayButton.BackgroundColor3 = Color3.fromRGB(230, 120, 30)
		else
			refs.awayButton.Text = string.format("💨 %ds\nor %d💢%s", s.escapeIn, s.escapeRageCost, keyHint)
			refs.awayButton.BackgroundColor3 = if rage >= s.escapeRageCost then Color3.fromRGB(170, 90, 30) else Color3.fromRGB(80, 70, 64)
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Bubbles and events
--------------------------------------------------------------------------------------------------

local function showBubble(data)
	local adornee = data.adornee
	if typeof(adornee) ~= "Instance" or not adornee:IsA("BasePart") or not adornee:IsDescendantOf(workspace) then
		return -- that car isn't streamed in for us
	end
	local old = bubbles[data.userId]
	if old then
		old:Destroy()
	end
	local color = if typeof(data.color) == "Color3" then data.color else Color3.new(1, 1, 1)
	local gui = UI.new("BillboardGui", {
		Name = "RoadRageQuickChat",
		Adornee = adornee,
		Size = UDim2.fromOffset(240, 46),
		StudsOffset = Vector3.new(0, 10, 0),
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
	bubbles[data.userId] = gui
	Debris:AddItem(gui, JC.BubbleSeconds)
	task.delay(JC.BubbleSeconds, function()
		if bubbles[data.userId] == gui then
			bubbles[data.userId] = nil
		end
	end)
	if data.userId ~= player.UserId then
		hud().feed("💬 " .. tostring(data.name) .. ": " .. tostring(data.text), C.Muted)
	end
end

local EVENTS = {}

function EVENTS.Bubble(data)
	showBubble(data)
end

function EVENTS.NewNeighbor(data)
	if data.tunedOut then
		return
	end
	local where = if data.side == "left" or data.side == "right" then "on your " .. data.side else data.side
	local hint = if isTouch then "Tap 💬 to say hi" else "Press " .. Config.Controls.QuickChat.Name .. " to say hi"
	hud().toast(string.format("🚗 %s pulled up %s! %s 👋", data.name, where, hint), C.Good)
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
	hud().toast("💨 " .. data.name .. " drove away from you. Rude. 😤", C.Rage)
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
		hud().toast("🔇 Tuned out " .. data.name .. ": no voice, bubbles or honk rage from them", C.Muted)
	else
		hud().toast("🔊 " .. data.name .. " is tuned back in", C.Good)
	end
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

	Remotes.event("State").OnClientEvent:Connect(function(state)
		jamState = state.jam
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
