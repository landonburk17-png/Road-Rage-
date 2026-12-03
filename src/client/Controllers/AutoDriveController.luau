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
	local key = if isTouch then "" else "  [" .. AC.Key.Name .. "]"
	if state.on then
		local left = state.left or 0
		local clock = string.format("%d:%02d", left // 60, left % 60)
		local how = if isTouch then "drive to take over" else "steer or brake to take over"
		pill.Text = "🚗 AUTO DRIVE ON  " .. clock .. "\n" .. how
		pill.BackgroundColor3 = UI.darken(C.Cash, 0.35)
	else
		pill.Text = "🚗 AUTO DRIVE" .. key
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
	-- Above the host's dock (360 x 54 at 72 px from the bottom) and below our toast line.
	local button = UI.button({
		Name = "AutoDrive",
		Text = "",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -80),
		Size = UDim2.fromOffset(if isTouch then 240 else 230, 42),
		BackgroundColor3 = C.PanelLight,
		TextScaled = false,
		TextSize = 15,
		TextWrapped = true,
		Font = UI.Font,
		Visible = false,
		Parent = root,
	})
	button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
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
