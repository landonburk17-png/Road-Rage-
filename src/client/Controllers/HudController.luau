--[[
	HudController: the driving HUD. Clock, commute progress, rage meter, cash, kill feed,
	banners and the big mobile buttons. It reads the State packet the server pushes 4 times
	per second, so it can never drift out of sync for long.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors
local CC = Config.Commute
local FACES = { "😐", "😠", "😡", "🤬" }
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

local Hud = {}
Hud.state = nil -- latest State packet from the server
Hud.standings = {} -- latest standings list

local refs = {}
local controllers = nil
local feedCounter = 0

local function formatClock(totalMinutes: number): string
	local hours = math.floor(totalMinutes / 60) % 24
	local minutes = math.floor(totalMinutes % 60)
	local hour12 = hours % 12
	if hour12 == 0 then
		hour12 = 12
	end
	return string.format("%d:%02d %s", hour12, minutes, if hours >= 12 then "PM" else "AM")
end

local function formatElapsed(seconds: number): string
	return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
end

local function formatCash(amount: number): string
	local digits = tostring(math.floor(amount))
	local withCommas = digits:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return "$" .. withCommas
end

local function escapeRichText(text: string): string
	return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

local DEADLINE = formatClock(CC.ClockStartMinutes + CC.ParTime * CC.ClockSecondsPerRealSecond / 60)

--------------------------------------------------------------------------------------------------
-- Messages other controllers can use
--------------------------------------------------------------------------------------------------

function Hud.toast(text: string, color: Color3?)
	if not refs.toast then
		return
	end
	refs.toast.Text = text
	refs.toast.TextColor3 = color or C.Text
	refs.toast.BackgroundColor3 = C.Ink
	refs.toast.BackgroundTransparency = 0.12
	refs.toast.Visible = true
	refs.toastId = (refs.toastId or 0) + 1
	local id = refs.toastId
	task.delay(3, function()
		if refs.toastId == id then
			refs.toast.Visible = false
		end
	end)
end

function Hud.banner(text: string, color: Color3?, duration: number?)
	local label = refs.banner
	if not label then
		return
	end
	label.Text = text
	label.TextColor3 = color or C.Text
	label.BackgroundColor3 = C.Ink
	label.BackgroundTransparency = 0.08
	label.Visible = true
	label.Size = UDim2.fromScale(0.45, 0.07)
	TweenService:Create(label, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Size = UDim2.fromScale(0.7, 0.11) }):Play()
	refs.bannerId = (refs.bannerId or 0) + 1
	local id = refs.bannerId
	task.delay(duration or 2.5, function()
		if refs.bannerId == id then
			label.Visible = false
		end
	end)
end

function Hud.feed(text: string, color: Color3?)
	if not refs.feed then
		return
	end
	feedCounter += 1
	local entry = UI.label({
		Text = text,
		TextColor3 = color or C.Text,
		Size = UDim2.new(1, 0, 0, 22),
		LayoutOrder = -feedCounter, -- newest on top
		TextXAlignment = Enum.TextXAlignment.Right,
		TextStrokeTransparency = 0.3,
		Font = UI.BodyFont,
		Parent = refs.feed,
	})
	local entries = {}
	for _, child in refs.feed:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(entries, child)
		end
	end
	table.sort(entries, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	for i = 6, #entries do
		entries[i]:Destroy()
	end
	task.delay(10, function()
		if entry.Parent then
			entry:Destroy()
		end
	end)
end

-- 0..1 loudness from VoiceRageController; the yellow bar beside the rage meter.
function Hud.setMic(fraction: number)
	if refs.mic then
		refs.mic.Visible = fraction > 0.02
		refs.mic.Size = UDim2.new(0, 8, math.clamp(fraction, 0, 1), 0)
	end
end

--------------------------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------------------------

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageHud",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})

	-- Commute panel (top centre): clock, deadline, race position, progress bar.
	local commute = UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 6),
		Size = UDim2.fromOffset(340, 80),
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.2,
		Parent = gui,
	}, { UI.corner(8) })
	UI.panel(commute, C.Good)
	refs.clock = UI.label({ Text = formatClock(CC.ClockStartMinutes), Position = UDim2.fromOffset(12, 4), Size = UDim2.new(0.6, -12, 0, 36), TextXAlignment = Enum.TextXAlignment.Left, Parent = commute })
	refs.position = UI.label({ Text = "", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 6), Size = UDim2.new(0.4, -12, 0, 32), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = C.Warning, Parent = commute })
	refs.sub = UI.label({ Text = "", Position = UDim2.fromOffset(12, 42), Size = UDim2.new(1, -24, 0, 16), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Muted, Font = UI.BodyFont, Parent = commute })
	local bar = UI.new("Frame", { Position = UDim2.new(0, 12, 1, -15), Size = UDim2.new(1, -24, 0, 8), BackgroundColor3 = C.PanelLight, Parent = commute }, { UI.corner(4) })
	refs.progress = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Good, Parent = bar }, { UI.corner(4) })

	refs.start = UI.button({
		Name = "StartCommute",
		Text = "🚗 START COMMUTE",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 150),
		Size = UDim2.fromOffset(260, 48),
		BackgroundColor3 = C.Blue,
		Parent = gui,
	})
	refs.start.Activated:Connect(function()
		Remotes.event("StartCommute"):FireServer()
	end)

	-- Rage meter (left edge).
	local rageHeight = if isTouch then 220 else 300
	local rage = UI.new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 10, 0.5, 0), Size = UDim2.fromOffset(70, rageHeight), BackgroundColor3 = C.Panel, BackgroundTransparency = 0.25, Parent = gui }, { UI.corner(14) })
	UI.panel(rage, C.Rage)
	refs.face = UI.label({ Text = FACES[1], Position = UDim2.fromOffset(7, 6), Size = UDim2.fromOffset(56, 40), Parent = rage })
	local tube = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 52), Size = UDim2.new(0, 26, 1, -100), BackgroundColor3 = C.PanelLight, ClipsDescendants = true, Parent = rage }, { UI.corner(10) })
	refs.rageFill = UI.new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), Size = UDim2.fromScale(1, 0), BackgroundColor3 = C.Rage, Parent = tube }, { UI.corner(10) })
	refs.rageText = UI.label({ Text = "RAGE", Position = UDim2.new(0, 4, 1, -44), Size = UDim2.new(1, -8, 0, 20), Parent = rage })
	UI.label({ Text = if isTouch then "" else "[" .. Config.Controls.Rage.Name .. "]", Position = UDim2.new(0, 4, 1, -22), Size = UDim2.new(1, -8, 0, 16), TextColor3 = C.Muted, Font = UI.BodyFont, Parent = rage })
	refs.mic = UI.new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(1, 4, 1, 0), Size = UDim2.new(0, 8, 0, 0), BackgroundColor3 = C.Warning, Visible = false, Parent = rage }, { UI.corner(4) })

	-- Wallet (top right, below the host game's own wallet).
	local wallet = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 88), Size = UDim2.fromOffset(230, 40), BackgroundColor3 = C.Panel, BackgroundTransparency = 0.2, Parent = gui }, { UI.corner(12) })
	UI.panel(wallet, C.Cash)
	refs.cash = UI.label({ Text = "$0", Position = UDim2.fromOffset(10, 5), Size = UDim2.new(0.5, -10, 1, -10), TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Cash, Parent = wallet })
	refs.inventory = UI.label({ Text = "", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 5), Size = UDim2.new(0.5, -10, 1, -10), TextXAlignment = Enum.TextXAlignment.Right, Parent = wallet })

	-- Kill feed (right, under the wallet).
	refs.feed = UI.new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 136), Size = UDim2.fromOffset(380, 130), BackgroundTransparency = 1, Parent = gui }, {
		UI.new("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }),
	})

	-- Live standings (top left; hidden on phones where the commute panel shows your position).
	refs.standings = UI.label({
		Text = "",
		Position = UDim2.fromOffset(12, 90),
		Size = UDim2.fromOffset(220, 120),
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 16,
		Font = UI.BodyFont,
		RichText = true,
		TextStrokeTransparency = 0.4,
		Visible = not isTouch,
		Parent = gui,
	})

	-- Banner, toast and the revenge button.
	refs.banner = UI.label({ AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.32), Size = UDim2.fromScale(0.7, 0.11), Text = "", Visible = false, TextStrokeTransparency = 0, ZIndex = 5, Parent = gui })
	UI.corner(8).Parent = refs.banner
	UI.panel(refs.banner, C.Good)
	refs.toast = UI.label({ AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -130), Size = UDim2.new(0.6, 0, 0, 28), Text = "", Visible = false, TextStrokeTransparency = 0.3, Font = UI.BodyFont, ZIndex = 5, Parent = gui })
	UI.corner(8).Parent = refs.toast
	refs.revenge = UI.button({ Text = "", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -166), Size = UDim2.fromOffset(340, 44), BackgroundColor3 = Color3.fromRGB(150, 30, 160), Visible = false, Parent = gui })
	refs.revenge.Activated:Connect(function()
		controllers.ShopController.open("revenge")
	end)

	-- Action buttons, stacked on the right edge so they stay clear of the bottom-corner
	-- dashboards and mobile controls most driving games already have. Bigger on touch screens.
	local size = if isTouch then 92 else 68
	local keys = Config.Controls
	local function action(text: string, color: Color3, slot: number, callback: () -> ())
		local button = UI.button({
			Text = text,
			AnchorPoint = Vector2.new(1, 0.5),
			-- Centred a little higher on phones so slot 3 (SHOP) stays on a short landscape screen.
			Position = UDim2.new(1, -12, if isTouch then 0.5 else 0.6, (slot - 2) * (size + 10)),
			Size = UDim2.fromOffset(size, size),
			BackgroundColor3 = color,
			Parent = gui,
		})
		local corner = button:FindFirstChildOfClass("UICorner")
		if corner then
			corner.CornerRadius = UDim.new(0, 10)
		end
		button.Activated:Connect(callback)
		return button
	end
	action(if isTouch then "📯\nHONK" else "📯 HONK\n[" .. keys.Honk.Name .. "]", Color3.fromRGB(166, 108, 0), 1, function()
		controllers.InputController.honk()
	end)
	refs.rageButton = action(if isTouch then "🤬\nRAGE" else "🤬 RAGE\n[" .. keys.Rage.Name .. "]", Color3.fromRGB(90, 40, 40), 2, function()
		controllers.InputController.rage()
	end)
	action(if isTouch then "💢\nSHOP" else "💢 SHOP\n[" .. keys.Shop.Name .. "]", C.Purple, 3, function()
		controllers.ShopController.toggle()
	end)
end

--------------------------------------------------------------------------------------------------
-- Updates
--------------------------------------------------------------------------------------------------

local function tokenCount(tokens): number
	local total = 0
	for _, count in tokens or {} do
		total += count
	end
	return total
end

local function refresh()
	local s = Hud.state
	if not s or not refs.cash then
		return
	end
	refs.cash.Text = "💢 " .. formatCash(s.cash)
	-- Merged economy: the host's top-right wallet shows the one balance, so ours only shows inventory.
	refs.cash.Visible = not Config.Economy.Unified
	refs.inventory.Text = string.format("🛡️%d  🎟️%d", s.shields or 0, tokenCount(s.tokens))

	local fraction = math.clamp(s.rage / Config.Rage.Max, 0, 1)
	TweenService:Create(refs.rageFill, TweenInfo.new(0.2), { Size = UDim2.fromScale(1, fraction) }):Play()
	refs.face.Text = FACES[math.clamp(math.floor(fraction * #FACES) + 1, 1, #FACES)]
	refs.rageText.Text = if s.raging then "RAGING" elseif s.rageReady then "READY!" else "RAGE"
	refs.rageText.TextColor3 = if s.rageReady or s.raging then C.Rage else C.Text
	refs.rageButton.BackgroundColor3 = if s.rageReady then C.Rage else Color3.fromRGB(90, 40, 40)

	local commute = s.commute or { state = "none" }
	refs.start.Visible = commute.state == "none"
	refs.position.Text = if commute.position then string.format("P%d/%d", commute.position, commute.total) else ""
	refs.progress.Size = UDim2.fromScale(commute.progress or 0, 1)

	local revenge = s.revenge
	refs.revenge.Visible = revenge ~= nil
	if revenge then
		refs.revenge.Text = string.format("😈 FREE REVENGE on %s (%ds)", revenge.attackerName, revenge.seconds)
	end
end

local function updateClock()
	local commute = Hud.state and Hud.state.commute
	if commute and commute.state == "driving" and commute.startTime then
		local elapsed = math.max(0, workspace:GetServerTimeNow() - commute.startTime)
		local late = elapsed > CC.ParTime
		refs.clock.Text = formatClock(CC.ClockStartMinutes + elapsed * CC.ClockSecondsPerRealSecond / 60)
		refs.clock.TextColor3 = if late then C.Rage else C.Text
		refs.sub.Text = (if late then "LATE FOR WORK!  " else "Clock in by " .. DEADLINE .. "  ") .. formatElapsed(elapsed)
	else
		refs.clock.Text = formatClock(CC.ClockStartMinutes)
		refs.clock.TextColor3 = C.Text
		refs.sub.Text = if commute and commute.state == "staged"
			then "Cross the on-ramp sign to start the clock"
			else "Get in a car and hit START COMMUTE"
	end
end

local FEED_COLORS = {
	sabotage = C.Rage,
	reflected = Color3.fromRGB(200, 120, 255),
	blocked = C.Good,
	rage = C.Rage,
	finish = C.Cash,
	item = C.Warning,
}

function Hud.start(ctx)
	controllers = ctx
	build()

	Remotes.event("State").OnClientEvent:Connect(function(state)
		Hud.state = state
		refresh()
	end)

	Remotes.event("Standings").OnClientEvent:Connect(function(list)
		Hud.standings = list
		local lines = {}
		for i, entry in list do
			if i > 5 then
				break
			end
			local line = string.format("%d. %s  %d%%", i, escapeRichText(entry.name), math.floor(entry.progress * 100))
			if entry.userId == player.UserId then
				line = '<font color="#FFD23F">' .. line .. "</font>"
			end
			table.insert(lines, line)
		end
		refs.standings.Text = if #lines > 0 then "🏁 <b>RACE TO WORK</b>\n" .. table.concat(lines, "\n") else ""
	end)

	Remotes.event("Announce").OnClientEvent:Connect(function(message)
		Hud.feed(message.text, FEED_COLORS[message.kind])
		if message.kind == "reflected" and message.targetId == player.UserId then
			Hud.banner("↩️ REFLECTED! It bounced back at you!", FEED_COLORS.reflected)
		end
	end)

	Remotes.event("Effect").OnClientEvent:Connect(function(kind, data)
		data = data or {}
		if kind == "Toast" then
			Hud.toast(data.text)
		elseif kind == "CommuteStarted" then
			Hud.banner("⏱️ CLOCKED IN! GO GO GO", C.Good, 1.8)
		elseif kind == "CommuteFinished" then
			Hud.banner(
				string.format(
					"%s %s  +%s%s",
					if data.onTime then "🏢 ON TIME!" else "😬 LATE!",
					formatElapsed(data.elapsed),
					formatCash(data.reward),
					if data.personalBest then "  🏆 NEW PB" else ""
				),
				if data.onTime then C.Cash else C.Warning,
				4
			)
		elseif kind == "RageReady" then
			Hud.banner(if isTouch then "🤬 RAGE READY! Tap RAGE" else "🤬 RAGE READY! Press " .. Config.Controls.Rage.Name, C.Rage, 2)
		elseif kind == "BrakeChecked" then
			Hud.toast("😤 BRAKE CHECKED!", C.Rage)
		elseif kind == "Sabotaged" then
			Hud.banner(string.format("%s %s got you with %s!", data.emoji or "💢", data.from or "Someone", data.item or "a sabotage"), C.Rage, 2.5)
			task.delay(2.6, function()
				Hud.toast("😈 Free revenge unlocked - hit the purple button!", Color3.fromRGB(220, 140, 255))
			end)
		end
	end)

	RunService.RenderStepped:Connect(updateClock)
end

return Hud
