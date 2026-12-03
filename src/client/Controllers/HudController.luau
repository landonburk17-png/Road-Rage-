--[[
	HudController: the driving HUD. The money pill, the commute pill (clock, race position,
	progress), the kill feed, banners and toasts, and the HONK and RAGE buttons (RAGE fills up
	and is the rage meter). It reads the State packet the server pushes 4 times per second, so it
	can never drift out of sync for long. Where things sit comes from UI.Hud, shared with
	JamController, AutoDriveController and the host game's HUD.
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
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(UI.Hud.feed.width, 26), Parent = entry })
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
	for i = UI.Hud.feed.entries + 1, #entries do
		entries[i]:Destroy()
	end
	task.delay(10, function()
		if entry.Parent then
			entry:Destroy()
		end
	end)
end

-- 0..1 loudness from VoiceRageController; the thin yellow bar beside the RAGE button.
function Hud.setMic(fraction: number)
	if refs.mic then
		refs.mic.Visible = fraction > 0.02
		refs.mic.Size = UDim2.new(0, 5, 0, math.clamp(fraction, 0, 1) * UI.Hud.rage.size)
	end
end

--------------------------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------------------------

local L = UI.Hud
local RAGE_IDLE = UI.darken(C.Rage, 0.62)

-- The host game's wallet balance arrives on its own remote ("state", cash, ...). We only read it,
-- so the one money pill can show both balances and the host hides its separate wallet.
local function hostRemote(): RemoteEvent?
	local name = Config.Integration.HornRemoteName -- the host's one RemoteEvent
	if name == "" then
		return nil
	end
	local remote = ReplicatedStorage:WaitForChild(name, 10)
	return if remote and remote:IsA("RemoteEvent") then remote else nil
end

local function walletLabel(order: number, color: Color3, parent: Instance): TextLabel
	return UI.label({
		Text = "",
		LayoutOrder = order,
		Size = UDim2.new(0, 0, 1, 0),
		AutomaticSize = Enum.AutomaticSize.X,
		TextScaled = false,
		TextSize = if isTouch then 16 else 19,
		TextColor3 = color,
		Visible = false,
		Parent = parent,
	})
end

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageHud",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	-- Everything sits on one canvas laid out in design pixels and scaled to the screen (UI.canvas).
	-- Positions come from UI.Hud, the one layout every HUD script shares.
	local root = UI.canvas(gui)

	-- Money pill (top left): the host's cash, our 💢 cash (until the economies merge), shields and
	-- revenge tokens, in one place.
	local wallet = UI.glass({
		Name = "Wallet",
		Position = L.wallet.position,
		Size = UDim2.fromOffset(0, L.wallet.height),
		AutomaticSize = Enum.AutomaticSize.X,
		Parent = root,
	}, C.Cash)
	wallet:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	UI.list(Enum.FillDirection.Horizontal, if isTouch then 10 else 14, { VerticalAlignment = Enum.VerticalAlignment.Center }).Parent = wallet
	UI.padding(0, 14).Parent = wallet
	refs.hostCash = walletLabel(1, C.Cash, wallet)
	refs.cash = walletLabel(2, UI.lighten(C.Rage, 0.2), wallet)
	refs.inventory = walletLabel(3, C.Text, wallet)
	refs.inventory.Font = UI.BodyFont
	refs.inventory.Visible = true

	-- Commute pill (top centre): clock, race position, time and a thin progress line.
	local commuteSize = L.commute.size
	local commute = UI.glass({
		Name = "Commute",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = L.commute.position,
		Size = UDim2.fromOffset(commuteSize.X, commuteSize.Y),
		Parent = root,
	}, C.Accent)
	commute:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	local clockSize = if isTouch then 24 else 30
	refs.clock = UI.label({
		Text = formatClock(CC.ClockStartMinutes),
		Position = UDim2.fromOffset(18, 0),
		Size = UDim2.new(0, if isTouch then 92 else 118, 1, -4),
		TextScaled = false,
		TextSize = clockSize,
		Font = UI.NumberFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		Parent = commute,
	})
	refs.position = UI.chip({
		Text = "",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, if isTouch then 112 else 140, 0.5, -2),
		Size = UDim2.fromOffset(0, if isTouch then 22 else 26),
		TextSize = if isTouch then 15 else 18,
		BackgroundColor3 = C.Accent,
		BackgroundTransparency = 0,
		TextColor3 = C.Ink,
		Visible = false,
		Parent = commute,
	})
	refs.sub = UI.label({
		Text = "",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -18, 0.5, -2),
		Size = UDim2.new(1, if isTouch then -170 else -210, 0, 18),
		TextScaled = true,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextColor3 = C.Muted,
		Font = UI.BodyFont,
		Parent = commute,
	})
	refs.sub:FindFirstChildOfClass("UITextSizeConstraint").MaxTextSize = if isTouch then 13 else 16
	local _, progress = UI.bar({ Position = UDim2.new(0, 22, 1, -7), Size = UDim2.new(1, -44, 0, 3), Parent = commute }, C.Accent)
	refs.progress = progress

	refs.start = UI.button({
		Name = "StartCommute",
		Text = "🚗  START COMMUTE",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = L.commute.position + UDim2.fromOffset(0, commuteSize.Y + 10),
		Size = UDim2.fromOffset(250, 46),
		BackgroundColor3 = C.Blue,
		TextScaled = false,
		TextSize = 22,
		Font = UI.DisplayFont,
		Parent = root,
	})
	refs.start:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	if isTouch then
		-- Phones: the button lives inside the commute pill (where the time shows once you're racing),
		-- so it never sits on top of the jam panels in the middle of a small screen.
		refs.start.Text = "🚗 START"
		refs.start.TextSize = 16
		refs.start.AnchorPoint = Vector2.new(1, 0.5)
		refs.start.Position = UDim2.new(1, -8, 0.5, 0)
		refs.start.Size = UDim2.fromOffset(104, 32)
		refs.start.Parent = commute
	end
	refs.start.Activated:Connect(function()
		Remotes.event("StartCommute"):FireServer()
	end)

	-- Kill feed (top right).
	refs.feed = UI.new("Frame", {
		Name = "Feed",
		AnchorPoint = Vector2.new(1, 0),
		Position = L.feed.position,
		Size = UDim2.fromOffset(L.feed.width, L.feed.entries * 30),
		BackgroundTransparency = 1,
		Parent = root,
	}, {
		UI.list(Enum.FillDirection.Vertical, 4, { HorizontalAlignment = Enum.HorizontalAlignment.Right }),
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
		Position = L.toast,
		Size = UDim2.fromOffset(0, 36),
		AutomaticSize = Enum.AutomaticSize.XY,
		Text = "",
		TextSize = if isTouch then 15 else 17,
		TextWrapped = true,
		Font = UI.BodyFont,
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.08,
		Visible = false,
		ZIndex = 5,
		Parent = root,
	})
	-- Long toasts wrap onto a second line instead of running off a phone screen.
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(if isTouch then 420 else 540, math.huge), Parent = refs.toast })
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
		AnchorPoint = if isTouch then Vector2.new(0.5, 0) else Vector2.new(0.5, 1),
		Position = L.revenge,
		Size = UDim2.fromOffset(if isTouch then 260 else 360, if isTouch then 40 else 46),
		BackgroundColor3 = C.Revenge,
		Visible = false,
		ZIndex = 4,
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

	-- Driving buttons (bottom right): RAGE is the big one, HONK beside it; JamController adds CHAT
	-- and DRIVE AWAY around it (UI.Hud.chat / .away). The shop lives in the menu bar now (and on B).
	local keys = Config.Controls
	local function action(slot, icon: string, caption: string, key: Enum.KeyCode, color: Color3, callback: () -> ())
		local a = UI.actionButton({
			icon = icon,
			caption = caption,
			key = key.Name,
			color = color,
			size = slot.size,
			anchor = slot.anchor,
			position = slot.position,
			parent = root,
		})
		a.button.Activated:Connect(callback)
		return a
	end
	action(L.honk, "📯", "HONK", keys.Honk, Color3.fromRGB(232, 150, 20), function()
		controllers.InputController.honk()
	end)

	-- RAGE doubles as the rage meter: it fills from the bottom like a glass of something angry,
	-- heating from amber to red, and glows once Rage Mode is ready.
	local rage = action(L.rage, FACES[1], "RAGE", keys.Rage, RAGE_IDLE, function()
		controllers.InputController.rage()
	end)
	refs.rageButton = rage
	refs.rageButtonStroke = rage.button:FindFirstChildOfClass("UIStroke")
	rage.icon.ZIndex = 2
	rage.caption.ZIndex = 2
	refs.rageFill = UI.new("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = C.Accent,
		BorderSizePixel = 0,
		ZIndex = 1,
		Parent = rage.button,
	}, { UI.round() })
	refs.rageFillGradient = UI.new("UIGradient", {
		Rotation = -90, -- bottom to top
		Transparency = UI.fillSequence(0),
		Parent = refs.rageFill,
	})
	refs.rageFraction = 0
	-- Mic loudness (VoiceRageController): a thin bar between the RAGE button and the screen edge.
	refs.mic = UI.new("Frame", {
		Name = "Mic",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = L.rage.position + UDim2.fromOffset(L.rage.size / 2 + 8, L.rage.size / 2),
		Size = UDim2.new(0, 5, 0, 0),
		BackgroundColor3 = C.Accent,
		Visible = false,
		Parent = root,
	}, { UI.round() })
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

-- Eases the RAGE fill toward the server's value (a UIGradient can't be tweened directly).
local function setRageFill(fraction: number)
	refs.rageTarget = fraction
	if refs.rageAnimating then
		return
	end
	refs.rageAnimating = true
	task.spawn(function()
		while refs.rageFill and math.abs(refs.rageFraction - refs.rageTarget) > 0.004 do
			local dt = task.wait()
			refs.rageFraction += (refs.rageTarget - refs.rageFraction) * math.min(dt * 10, 1)
			refs.rageFillGradient.Transparency = UI.fillSequence(refs.rageFraction)
		end
		refs.rageFraction = refs.rageTarget
		refs.rageFillGradient.Transparency = UI.fillSequence(refs.rageFraction)
		refs.rageAnimating = false
	end)
end

local function refresh()
	local s = Hud.state
	if not s or not refs.cash then
		return
	end
	refs.cash.Text = "💢 " .. formatCash(s.cash)
	-- Merged economy: the host's balance is the one balance, so ours hides.
	refs.cash.Visible = not Config.Economy.Unified
	refs.inventory.Text = string.format("🛡️ %d  🎟️ %d", s.shields or 0, tokenCount(s.tokens))

	local fraction = math.clamp(s.rage / Config.Rage.Max, 0, 1)
	setRageFill(fraction)
	refs.rageFill.BackgroundColor3 = C.Accent:Lerp(C.Rage, math.clamp(fraction * 1.3 - 0.2, 0, 1))
	local hot = s.rageReady or s.raging
	refs.rageButton.set(
		FACES[math.clamp(math.floor(fraction * #FACES) + 1, 1, #FACES)],
		if s.raging then "RAGING" elseif s.rageReady then "READY!" else "RAGE",
		if hot then C.Rage else RAGE_IDLE
	)
	-- Ready: the RAGE button breathes until it's used.
	if hot and not refs.stopRagePulse then
		refs.rageButtonStroke.Color = C.Accent
		refs.rageButtonStroke.Thickness = 4
		local stopButton = UI.pulse(refs.rageButtonStroke, 0, 0.9)
		refs.stopRagePulse = function()
			stopButton()
			refs.rageButtonStroke.Color = C.Ink
			refs.rageButtonStroke.Thickness = 2.5
			refs.rageButtonStroke.Transparency = 0.15
		end
	elseif not hot and refs.stopRagePulse then
		refs.stopRagePulse()
		refs.stopRagePulse = nil
	end

	local commute = s.commute or { state = "none" }
	refs.start.Visible = commute.state == "none"
	-- Phones: START takes the right side of the pill, where the time shows once you're racing.
	refs.sub.Visible = not (isTouch and refs.start.Visible)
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
		refs.sub.Text = if late then "LATE!  ⏱ " .. formatElapsed(elapsed) else "⏱ " .. formatElapsed(elapsed) .. "  ·  by " .. DEADLINE
		refs.sub.TextColor3 = if late then C.Rage else C.Muted
	else
		refs.clock.Text = formatClock(CC.ClockStartMinutes)
		refs.clock.TextColor3 = C.Text
		refs.sub.Text = if commute and commute.state == "staged" then "Cross the on-ramp sign" else "Race to work"
		refs.sub.TextColor3 = C.Muted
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

	-- The full standings list is kept for anyone who wants it; the commute pill shows your position.
	Remotes.event("Standings").OnClientEvent:Connect(function(list)
		Hud.standings = list
	end)

	-- Host cash for the money pill (read only).
	task.spawn(function()
		local remote = hostRemote()
		if remote then
			remote.OnClientEvent:Connect(function(action, cash)
				if action == "state" and typeof(cash) == "number" and refs.hostCash then
					refs.hostCash.Text = formatCash(cash)
					refs.hostCash.Visible = true
				end
			end)
		end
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
