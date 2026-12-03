--[[
	AutoDriveController: the 🚗 AUTO DRIVE toggle (AutoDriveService does the driving on the server).

	One pill at the bottom centre, just above the host game's dock: thumb-reachable on a phone and
	clear of the right-edge button columns and the dashboards in the bottom corners. Q (or R3 on a
	gamepad) toggles it too. To take the wheel back you just drive: the server sees your input and
	turns it off, so there's nothing to remember.

	The client only asks (JamAction "autodrive" true / false). Whether it's on comes back in the
	State packet (state.autoDrive), and the reason it stopped in a JamEvent ("AutoDrive").
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local AC = Config.AutoDrive
local C = UI.Colors
local player = Players.LocalPlayer
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

-- Why the server turned it off (or wouldn't turn it on). nil = say nothing.
local REASONS = {
	input = "✋ You took the wheel. Auto Drive off",
	off = "🚗 Auto Drive off",
	nocar = "🚗 Hop in your car first",
	unsupported = "🚗 Auto Drive isn't available in this car",
	offroad = "🚗 Get back on the road to use Auto Drive",
	commute = "🏁 No Auto Drive during a commute race. Drive it yourself!",
	timeout = "⏰ Auto Drive switched off. Drive a little to switch it back on",
	drivefirst = "⏰ Drive a little yourself first, then Auto Drive can take over again",
	stuck = "🚗 Auto Drive got stuck. You have the wheel",
	wrongway = "↩ Facing the wrong way. You have the wheel",
	reset = nil,
	error = "🚗 Auto Drive hiccuped. You have the wheel",
}

local AutoDrive = {}

local controllers = nil
local pill: TextButton? = nil
local state = nil -- state.autoDrive: { on, left } or nil when the feature is off
local onRoad = false
local commuting = false
local sentAt = -math.huge

local function hud()
	return controllers.HudController
end

local function send(on: boolean)
	local now = os.clock()
	if now - sentAt < 0.4 then
		return -- a double tap mustn't flip it straight back
	end
	sentAt = now
	Remotes.event("JamAction"):FireServer("autodrive", on)
end

function AutoDrive.toggle()
	if not state then
		return
	end
	send(not state.on)
end

local function refresh()
	if not pill then
		return
	end
	pill.Visible = state ~= nil and onRoad and (state.on or not commuting)
	if not state then
		return
	end
	if state.on then
		local left = state.left or 0
		pill.Text = string.format("🚗 AUTO %d:%02d", left // 60, left % 60)
		pill.BackgroundColor3 = UI.darken(C.Cash, 0.35)
	else
		pill.Text = "🚗 AUTO"
		pill.BackgroundColor3 = C.PanelLight
	end
end

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageAutoDrive",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	-- Beside the host's speed pill on computers, just above it on phones (UI.Hud.auto).
	local slot = UI.Hud.auto
	local button = UI.button({
		Name = "AutoDrive",
		Text = "",
		AnchorPoint = slot.anchor,
		Position = slot.position,
		Size = UDim2.fromOffset(slot.size.X, slot.size.Y),
		BackgroundColor3 = C.PanelLight,
		TextScaled = false,
		TextSize = if isTouch then 15 else 17,
		TextXAlignment = if isTouch then Enum.TextXAlignment.Center else Enum.TextXAlignment.Left,
		Font = UI.Font,
		Visible = false,
		Parent = root,
	})
	button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	if not isTouch then
		UI.new("UIPadding", { PaddingLeft = UDim.new(0, 14), Parent = button })
		UI.chip({
			Text = AC.Key.Name,
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, -10, 0.5, 0),
			BackgroundColor3 = C.Ink,
			BackgroundTransparency = 0.05,
			TextColor3 = C.Accent,
			TextSize = 11,
			Parent = button,
		})
	end
	button.Activated:Connect(AutoDrive.toggle)
	pill = button
end

function AutoDrive.start(ctx)
	controllers = ctx
	if not AC.Enabled then
		return
	end
	build()

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		if input.KeyCode == AC.Key or input.KeyCode == AC.GamepadKey then
			AutoDrive.toggle()
		end
	end)

	Remotes.event("State").OnClientEvent:Connect(function(packet)
		state = packet.autoDrive
		onRoad = packet.onRoad == true
		commuting = packet.commute ~= nil and packet.commute.state == "driving"
		refresh()
	end)

	Remotes.event("JamEvent").OnClientEvent:Connect(function(kind, data)
		if kind ~= "AutoDrive" or typeof(data) ~= "table" then
			return
		end
		if data.on then
			state = { on = true, left = (data.minutes or AC.MaxMinutes) * 60 }
			hud().toast("🚗 Auto Drive on. Your car crawls with the jam. Drive to take over", C.Good)
		else
			if state then
				state = { on = false }
			end
			local text = REASONS[data.reason]
			if text then
				hud().toast(text, if data.reason == "input" or data.reason == "off" then C.Muted else C.Warning)
			end
		end
		refresh()
	end)
end

return AutoDrive
