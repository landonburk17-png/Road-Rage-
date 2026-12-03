--[[
	HudController: the driving HUD. Clock, commute progress, rage meter, cash, kill feed,
	banners and the big mobile buttons. It reads the State packet the server pushes 4 times
	per second, so it can never drift out of sync for long.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local player = Players.LocalPlayer
local C = UI.Colors
local CC = Config.Commute
local FACES = { "😐", "😠", "😡", "🤬" }
local isTouch = UI.isTouch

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
	local toast = refs.toast
	if not toast then
		return
	end
	toast.Text = text
	toast.TextColor3 = color or C.Text
	refs.toastEdge.Color = color or C.Line
	refs.toastId = (refs.toastId or 0) + 1
	local id = refs.toastId
	UI.pop(toast, 0.9)
	task.delay(3, function()
		if refs.toastId == id then
			toast.Visible = false
		end
	end)
end

-- The big centre-screen moment ("CLOCKED IN!", "RAGE READY!"). Display font, colored ribbon,
-- and a springy pop so it reads in a 10-second clip.
function Hud.banner(text: string, color: Color3?, duration: number?)
	local banner = refs.banner
	if not banner then
		return
	end
	local tint = color or C.Accent
	refs.bannerText.Text = text
	refs.bannerText.TextColor3 = UI.lighten(tint, 0.15)
	banner.BackgroundColor3 = UI.darken(tint, 0.72)
	refs.bannerEdge.Color = tint
	refs.bannerId = (refs.bannerId or 0) + 1
	local id = refs.bannerId
	UI.pop(banner, 0.6)
	task.delay(duration or 2.5, function()
		if refs.bannerId == id then
			UI.tween(UI.motionScale(banner), UI.Motion.Fast, { Scale = 0.85 })
			task.delay(0.12, function()
				if refs.bannerId == id then
					banner.Visible = false
				end
			end)
		end
	end)
end

function Hud.feed(text: string, color: Color3?)
	if not refs.feed then
		return
	end
	feedCounter += 1
	local tint = color or C.Text
	local entry = UI.chip({
		Text = text,
		TextColor3 = tint,
		Font = UI.BodyFont,
		TextSize = 15,
		Size = UDim2.fromOffset(0, 26),
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.3,
		TextTruncate = Enum.TextTruncate.AtEnd,
		LayoutOrder = -feedCounter, -- newest on top
		Parent = refs.feed,
	})
	-- Long lines stop at the feed's width instead of growing across the middle of the screen.
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(400, 26), Parent = entry })
	UI.stroke(tint, 1, 0.6).Parent = entry
	UI.pop(entry, 0.8)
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
		refs.mic.Size = UDim2.new(0, 6, math.clamp(fraction, 0, 1), 0)
	end
end

--------------------------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------------------------

local RAGE_IDLE = UI.darken(C.Rage, 0.55)

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageHud",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	-- Everything sits on one canvas laid out in design pixels and scaled to the screen (UI.canvas).
	local root = UI.canvas(gui)

	-- Commute panel (top centre): clock, deadline, race position, progress bar.
	local commute = UI.glass({
		Name = "Commute",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 10),
		Size = UDim2.fromOffset(340, 80),
		Parent = root,
	}, C.Accent)
	refs.clock = UI.label({
		Text = formatClock(CC.ClockStartMinutes),
		Position = UDim2.fromOffset(14, 6),
		Size = UDim2.new(0.6, -14, 0, 34),
		TextScaled = false,
		TextSize = 32,
		Font = UI.NumberFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = commute,
	})
	refs.position = UI.chip({
		Text = "",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 11),
		Size = UDim2.fromOffset(0, 26),
		TextSize = 18,
		BackgroundColor3 = C.Accent,
		BackgroundTransparency = 0,
		TextColor3 = C.Ink,
		Visible = false,
		Parent = commute,
	})
	refs.sub = UI.label({
		Text = "",
		Position = UDim2.fromOffset(14, 41),
		Size = UDim2.new(1, -28, 0, 16),
		TextScaled = false,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Parent = commute,
	})
	local _, progress = UI.bar({ Position = UDim2.new(0, 14, 1, -15), Size = UDim2.new(1, -28, 0, 7), Parent = commute }, C.Accent)
	refs.progress = progress

	refs.start = UI.button({
		Name = "StartCommute",
		Text = "🚗  START COMMUTE",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 150),
		Size = UDim2.fromOffset(280, 52),
		BackgroundColor3 = C.Blue,
		TextScaled = false,
		TextSize = 24,
		Font = UI.DisplayFont,
		Parent = root,
	})
	refs.start:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	if isTouch then
		-- Phones: the button lives inside the commute card (where the race position shows once you're
		-- racing), so it never sits on top of the jam panels in the middle of a small screen.
		refs.start.Text = "🚗 START"
		refs.start.TextSize = 18
		refs.start.AnchorPoint = Vector2.new(1, 0)
		refs.start.Position = UDim2.new(1, -10, 0, 9)
		refs.start.Size = UDim2.fromOffset(118, 34)
		refs.start.Parent = commute
	end
	refs.start.Activated:Connect(function()
		Remotes.event("StartCommute"):FireServer()
	end)

	-- Rage meter (left edge): a gauge that heats from amber to red and pulses when Rage Mode is ready.
	-- Shorter on phones so it clears the host's dashboard (top left there) and the drive buttons.
	local rageHeight = if isTouch then 190 else 300
	local rage = UI.glass({
		Name = "Rage",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.5, if isTouch then 10 else 0),
		Size = UDim2.fromOffset(64, rageHeight),
		Parent = root,
	}, C.Rage)
	rage:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, UI.Radius.L)
	refs.rageEdge = rage:FindFirstChild("Edge")
	refs.face = UI.label({ Text = FACES[1], AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.fromOffset(40, 40), Parent = rage })
	local tube = UI.new("Frame", {
		Name = "Tube",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 54),
		Size = UDim2.new(0, 24, 1, -104),
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.3,
		ClipsDescendants = true,
		Parent = rage,
	}, { UI.round() })
	refs.rageFill = UI.new("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 0),
		BackgroundColor3 = C.Accent,
		BorderSizePixel = 0,
		Parent = tube,
	}, { UI.round(), UI.gradient(Color3.new(1, 1, 1), Color3.fromRGB(205, 205, 205), 0) })
	-- Notches every quarter, so "almost ready" is readable at a glance.
	for i = 1, 3 do
		UI.new("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, i / 4),
			Size = UDim2.new(1, -8, 0, 2),
			BackgroundColor3 = C.Line,
			BackgroundTransparency = 0.7,
			BorderSizePixel = 0,
			ZIndex = 2,
			Parent = tube,
		})
	end
	refs.rageText = UI.label({ Text = "RAGE", Position = UDim2.new(0, 4, 1, -46), Size = UDim2.new(1, -8, 0, 20), TextScaled = false, TextSize = 15, Parent = rage })
	if not isTouch then
		UI.chip({
			Text = Config.Controls.Rage.Name,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.new(0.5, 0, 1, -8),
			TextColor3 = C.Accent,
			Parent = rage,
		})
	end
	refs.mic = UI.new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(1, 5, 1, 0), Size = UDim2.new(0, 6, 0, 0), BackgroundColor3 = C.Accent, Visible = false, Parent = rage }, { UI.round() })

	-- Wallet (top right, below the host game's own wallet).
	local wallet = UI.glass({
		Name = "Wallet",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -18, 0, 84),
		Size = UDim2.fromOffset(176, 34),
		Parent = root,
	}, C.Cash)
	wallet:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	refs.cash = UI.label({ Text = "$0", Position = UDim2.fromOffset(12, 0), Size = UDim2.new(0.55, -12, 1, 0), TextScaled = false, TextSize = 19, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = C.Cash, Parent = wallet })
	refs.inventory = UI.label({ Text = "", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 0), Size = UDim2.new(0.45, -12, 1, 0), TextScaled = false, TextSize = 17, TextXAlignment = Enum.TextXAlignment.Right, Font = UI.BodyFont, Parent = wallet })

	-- Kill feed (right, under the wallet).
	refs.feed = UI.new("Frame", { Name = "Feed", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -18, 0, 130), Size = UDim2.fromOffset(400, 170), BackgroundTransparency = 1, Parent = root }, {
		UI.list(Enum.FillDirection.Vertical, 4, { HorizontalAlignment = Enum.HorizontalAlignment.Right }),
	})

	-- Live standings (top left, under the host's brand; hidden on phones where the commute panel shows your position).
	local standings = UI.glass({
		Name = "Standings",
		Position = UDim2.fromOffset(18, 90),
		Size = UDim2.fromOffset(218, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		Parent = root,
	}, C.Accent)
	UI.padding(10, 12).Parent = standings
	refs.standingsPanel = standings
	refs.standings = UI.label({
		Text = "",
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextScaled = false,
		TextSize = 15,
		TextWrapped = true,
		Font = UI.BodyFont,
		RichText = true,
		Parent = standings,
	})

	-- Banner, toast and the revenge button.
	refs.banner = UI.new("Frame", {
		Name = "Banner",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.3),
		Size = UDim2.new(0.62, 0, 0, 76),
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.12,
		Visible = false,
		ZIndex = 5,
		Parent = root,
	}, { UI.corner(UI.Radius.XL), UI.new("UISizeConstraint", { MaxSize = Vector2.new(760, 76) }) })
	refs.bannerEdge = UI.stroke(C.Accent, 3, 0)
	refs.bannerEdge.Parent = refs.banner
	refs.bannerText = UI.label({
		Text = "",
		Position = UDim2.fromOffset(16, 8),
		Size = UDim2.new(1, -32, 1, -14),
		Font = UI.DisplayFont,
		ZIndex = 6,
		Parent = refs.banner,
	})
	refs.bannerText:FindFirstChildOfClass("UITextSizeConstraint").MaxTextSize = 46
	UI.textStroke(refs.bannerText, 3, 0)

	refs.toast = UI.chip({
		Name = "Toast",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -136),
		Size = UDim2.fromOffset(0, 36),
		AutomaticSize = Enum.AutomaticSize.XY,
		Text = "",
		TextSize = 17,
		TextWrapped = true,
		Font = UI.BodyFont,
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.08,
		Visible = false,
		ZIndex = 5,
		Parent = root,
	})
	-- Long toasts wrap onto a second line instead of running off a phone screen.
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(540, math.huge), Parent = refs.toast })
	local toastPadding = refs.toast:FindFirstChildOfClass("UIPadding")
	toastPadding.PaddingLeft = UDim.new(0, 18)
	toastPadding.PaddingRight = UDim.new(0, 18)
	toastPadding.PaddingTop = UDim.new(0, 8)
	toastPadding.PaddingBottom = UDim.new(0, 8)
	refs.toast:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, 18)
	refs.toastEdge = UI.stroke(C.Line, 1.5, 0.45)
	refs.toastEdge.Parent = refs.toast

	refs.revenge = UI.button({
		Text = "",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -180),
		Size = UDim2.fromOffset(360, 48),
		BackgroundColor3 = C.Revenge,
		Visible = false,
		Parent = root,
	})
	-- Scaled text, so a long attacker name shrinks to fit instead of spilling out of the pill.
	refs.revenge:FindFirstChildOfClass("UITextSizeConstraint").MaxTextSize = 19
	UI.padding(6, 16).Parent = refs.revenge
	refs.revenge:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	UI.pulse(refs.revenge:FindFirstChildOfClass("UIStroke"), 0, 0.8)
	refs.revenge.Activated:Connect(function()
		controllers.ShopController.open("revenge")
	end)

	-- Action buttons, stacked on the right edge so they stay clear of the bottom-corner
	-- dashboards and mobile controls most driving games already have. Bigger on touch screens.
	-- Phones: 76 design px (about 65 pt on screen), so both columns fit between the wallets and the
	-- bottom edge. JamController's column uses the same numbers.
	local size = if isTouch then 76 else 68
	local keys = Config.Controls
	local function action(icon: string, caption: string, key: Enum.KeyCode, color: Color3, slot: number, callback: () -> ())
		local a = UI.actionButton({
			icon = icon,
			caption = caption,
			key = key.Name,
			color = color,
			size = size,
			anchor = Vector2.new(1, 0.5),
			position = UDim2.new(1, -12, 0.6, (slot - 2) * (size + 10)),
			parent = root,
		})
		a.button.Activated:Connect(callback)
		return a
	end
	action("📯", "HONK", keys.Honk, Color3.fromRGB(232, 150, 20), 1, function()
		controllers.InputController.honk()
	end)
	refs.rageButton = action("🤬", "RAGE", keys.Rage, RAGE_IDLE, 2, function()
		controllers.InputController.rage()
	end)
	refs.rageButtonStroke = refs.rageButton.button:FindFirstChildOfClass("UIStroke")
	action("💢", "SHOP", keys.Shop, C.Purple, 3, function()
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
	refs.inventory.Text = string.format("🛡️ %d   🎟️ %d", s.shields or 0, tokenCount(s.tokens))

	local fraction = math.clamp(s.rage / Config.Rage.Max, 0, 1)
	TweenService:Create(refs.rageFill, TweenInfo.new(0.2), {
		Size = UDim2.fromScale(1, fraction),
		BackgroundColor3 = C.Accent:Lerp(C.Rage, math.clamp(fraction * 1.3 - 0.2, 0, 1)),
	}):Play()
	refs.face.Text = FACES[math.clamp(math.floor(fraction * #FACES) + 1, 1, #FACES)]
	refs.rageText.Text = if s.raging then "RAGING" elseif s.rageReady then "READY!" else "RAGE"
	refs.rageText.TextColor3 = if s.rageReady or s.raging then C.Rage else C.Text
	local hot = s.rageReady or s.raging
	refs.rageButton.button.BackgroundColor3 = if hot then C.Rage else RAGE_IDLE
	-- Ready: the meter's edge and the RAGE button breathe until it's used.
	if hot and not refs.stopRagePulse then
		local stopEdge = UI.pulse(refs.rageEdge, 0, 0.85)
		local stopButton = UI.pulse(refs.rageButtonStroke, 0, 0.9)
		refs.rageButtonStroke.Color = C.Accent
		refs.stopRagePulse = function()
			stopEdge()
			stopButton()
			refs.rageButtonStroke.Color = C.Ink
			refs.rageButtonStroke.Transparency = 0.15
		end
	elseif not hot and refs.stopRagePulse then
		refs.stopRagePulse()
		refs.stopRagePulse = nil
	end

	local commute = s.commute or { state = "none" }
	refs.start.Visible = commute.state == "none"
	refs.position.Text = if commute.position then string.format("P%d/%d", commute.position, commute.total) else ""
	refs.position.Visible = commute.position ~= nil
	TweenService:Create(refs.progress, UI.Motion.Base, { Size = UDim2.fromScale(commute.progress or 0, 1) }):Play()

	local revenge = s.revenge
	refs.revenge.Visible = revenge ~= nil
	if revenge then
		refs.revenge.Text = string.format("😈  FREE REVENGE on %s  %ds", revenge.attackerName, revenge.seconds)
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
	reflected = C.Revenge,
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
				line = '<font color="' .. UI.hex(C.Accent) .. '"><b>' .. line .. "</b></font>"
			end
			table.insert(lines, line)
		end
		refs.standings.Text = if #lines > 0 then '<font color="' .. UI.hex(C.Accent) .. '">🏁 RACE TO WORK</font>\n' .. table.concat(lines, "\n") else ""
		refs.standingsPanel.Visible = #lines > 0 and not isTouch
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
				Hud.toast("😈 Free revenge unlocked - hit the purple button!", UI.lighten(C.Revenge, 0.35))
			end)
		end
	end)

	RunService.RenderStepped:Connect(updateClock)
end

return Hud
