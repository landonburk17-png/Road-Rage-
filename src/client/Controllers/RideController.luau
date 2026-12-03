--[[
	RideController: the 🚗 ride-along card (RideService does everything on the server).

	One small card, only when it has something to say:
	  - Riding in a friend's car: who's driving, who else is in the car, how much rage you've helped
	    fill, emoji reactions, and HOP OUT (your own car comes back beside them).
	  - Driving with passengers: who's in your car (DROP OFF each), reactions, + PASSENGER while a
	    seat is free.
	  - Driving alone with friends or party in the server: just a + PASSENGER pill.
	  - An invite from a friend: HOP IN / NO THANKS, with a countdown.
	Reactions from any car near you float over that car as an emoji.

	The camera already follows the car you ride in (the host's chase camera reads RideIn), honks go
	through the usual HONK button, and quick chat works from the back seat (the bubble sits on the
	car). Everything here only sends intents (RideAction); state comes back in the State packet
	(state.ride).

	Layout: bottom-left on computers (the menu bar is mid-left, the cluster bottom-right), and top
	centre under the banners on phones (the steering buttons own the bottom-left corner).
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))

local RC = Config.Ride
local C = UI.Colors
local L = UI.Hud
local player = Players.LocalPlayer

local Ride = {}

local controllers = nil
local refs = {} :: { [string]: any }
local state = nil -- state.ride
local shownKey = "" -- what the card shows now, so it's only rebuilt when that changes
local pickerOpen = false
local lastHere = 0
local lastSent = 0

local function send(action: string, arg: any?)
	local now = os.clock()
	if now - lastSent < 0.25 then
		return -- a double tap mustn't send twice
	end
	lastSent = now
	Remotes.event("RideAction"):FireServer(action, arg)
end

local function toast(text: string, color: Color3?)
	local hud = controllers and controllers.HudController
	if hud and hud.toast then
		hud.toast(text, color or C.Good)
	end
end

--------------------------------------------------------------------------------------------------
-- Building blocks
--------------------------------------------------------------------------------------------------

local function smallButton(parent: Instance, text: string, color: Color3, width: number, onClick: () -> ()): TextButton
	local button = UI.button({
		Text = text,
		Size = UDim2.fromOffset(width, 30),
		BackgroundColor3 = color,
		Parent = parent,
	})
	button.Activated:Connect(onClick)
	return button
end

local function row(parent: Instance, height: number, order: number): Frame
	local frame = UI.new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height),
		LayoutOrder = order,
		Parent = parent,
	})
	UI.list(Enum.FillDirection.Horizontal, 6, { VerticalAlignment = Enum.VerticalAlignment.Center }).Parent = frame
	return frame
end

local function text(parent: Instance, value: string, height: number, color: Color3?, order: number, font: Enum.Font?): TextLabel
	return UI.label({
		Text = value,
		Size = UDim2.new(1, 0, 0, height),
		TextColor3 = color or C.Text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Font = font or UI.Font,
		LayoutOrder = order,
		Parent = parent,
	})
end

local function emoteRow(parent: Instance, order: number)
	local line = row(parent, 34, order)
	for index, emoji in RC.Emotes do
		local button = UI.button({
			Text = emoji,
			Size = UDim2.fromOffset(38, 32),
			BackgroundColor3 = C.PanelLight,
			Parent = line,
		})
		button.Activated:Connect(function()
			send("emote", index)
		end)
	end
end

local function clear(frame: Instance)
	for _, child in frame:GetChildren() do
		if not child:IsA("UIListLayout") and not child:IsA("UIPadding") then
			child:Destroy()
		end
	end
end

--------------------------------------------------------------------------------------------------
-- The card
--------------------------------------------------------------------------------------------------

local function namesOf(list): string
	local names = {}
	for _, entry in list or {} do
		table.insert(names, tostring(entry.name))
	end
	return table.concat(names, ", ")
end

local function buildPicker(body: Instance, order: number)
	local list = state and state.canInvite or {}
	if #list == 0 then
		text(body, "No friends or party members to invite right now", 18, C.Muted, order, UI.BodyFont)
		return
	end
	for i, entry in list do
		local line = row(body, 32, order + i)
		UI.label({ Text = tostring(entry.name), Size = UDim2.new(1, -96, 1, 0), TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, Parent = line })
		smallButton(line, "INVITE", C.Blue, 90, function()
			send("invite", entry.userId)
			pickerOpen = false
			shownKey = ""
		end)
	end
end

local function render()
	local card, body = refs.card, refs.body
	local ride = state
	local key = "none"
	if ride then
		key = table.concat({
			tostring(ride.role),
			ride.driver and tostring(ride.driver.userId) or "",
			namesOf(ride.others),
			namesOf(ride.passengers),
			tostring(ride.seats),
			namesOf(ride.canInvite),
			tostring(pickerOpen),
		}, "|")
	end
	-- The rage line changes often: update it in place.
	if refs.rageLine and ride and ride.role == "passenger" then
		refs.rageLine.Text = string.format("📢 Your honks and yelling fill %s's rage: %d%%", tostring(ride.driver.name), math.floor(ride.driverRage or 0))
	end
	if key == shownKey then
		return
	end
	shownKey = key
	clear(body)
	refs.rageLine = nil
	if not ride then
		card.Visible = false
		return
	end
	local seatsFree = (ride.seats or 0) - 1 - #(ride.passengers or {})
	if ride.role == "passenger" then
		text(body, "🚗 RIDING WITH " .. string.upper(tostring(ride.driver.name)), 24, C.Accent, 1, UI.Font)
		if #(ride.others or {}) > 0 then
			text(body, "Also in the car: " .. namesOf(ride.others), 18, C.Muted, 2, UI.BodyFont)
		end
		refs.rageLine = text(body, "", 18, C.Rage, 3, UI.BodyFont)
		refs.rageLine.Text = string.format("📢 Your honks and yelling fill %s's rage: %d%%", tostring(ride.driver.name), math.floor(ride.driverRage or 0))
		emoteRow(body, 4)
		local actions = row(body, 34, 5)
		smallButton(actions, "HOP OUT", C.Orange, 120, function()
			send("leave")
		end)
		UI.label({ Text = "🔍 and the wheel are the driver's", Size = UDim2.new(1, -126, 1, 0), TextColor3 = C.Muted, Font = UI.LightFont, TextXAlignment = Enum.TextXAlignment.Left, Parent = actions })
		card.Visible = true
	elseif ride.role == "driver" then
		text(body, string.format("🚗 YOUR CAR · %d/%d SEATS", 1 + #ride.passengers, ride.seats), 24, C.Accent, 1, UI.Font)
		for i, passenger in ride.passengers do
			local line = row(body, 32, 1 + i)
			UI.label({ Text = tostring(passenger.name), Size = UDim2.new(1, -116, 1, 0), TextXAlignment = Enum.TextXAlignment.Left, Font = UI.BodyFont, Parent = line })
			smallButton(line, "DROP OFF", C.Steel, 110, function()
				send("drop", passenger.userId)
			end)
		end
		emoteRow(body, 10)
		if seatsFree > 0 then
			local actions = row(body, 34, 11)
			smallButton(actions, if pickerOpen then "CLOSE" else "+ PASSENGER", C.Blue, 140, function()
				pickerOpen = not pickerOpen
				shownKey = ""
				render()
			end)
			if pickerOpen then
				buildPicker(body, 12)
			end
		end
		card.Visible = true
	elseif (ride.seats or 0) >= 2 and #(ride.canInvite or {}) > 0 then
		-- Driving alone: just the pill (and the friend list once it's open).
		local actions = row(body, 34, 1)
		smallButton(actions, if pickerOpen then "CLOSE" else "🚗 + PASSENGER", C.Blue, 170, function()
			pickerOpen = not pickerOpen
			shownKey = ""
			render()
		end)
		if pickerOpen then
			text(body, "Invite a friend to ride in your car", 18, C.Muted, 2, UI.BodyFont)
			buildPicker(body, 3)
		end
		card.Visible = true
	else
		pickerOpen = false
		card.Visible = false
	end
end

--------------------------------------------------------------------------------------------------
-- Invites
--------------------------------------------------------------------------------------------------

local function showInvite(data)
	local box = refs.invite
	refs.inviteFrom = data.userId
	refs.inviteUntil = os.clock() + (tonumber(data.seconds) or RC.InviteSeconds)
	refs.inviteText.Text = "🚗 " .. tostring(data.name) .. " invites you to ride in their car"
	box.Visible = true
	UI.pop(box)
end

local function hideInvite()
	refs.invite.Visible = false
	refs.inviteFrom = nil
end

--------------------------------------------------------------------------------------------------
-- Reactions over cars
--------------------------------------------------------------------------------------------------

local function showEmote(data)
	local adornee = data.adornee
	if typeof(adornee) ~= "Instance" or not adornee:IsA("BasePart") or typeof(data.emoji) ~= "string" then
		return
	end
	-- Only our own catalogue of emoji is ever drawn.
	if not table.find(RC.Emotes, data.emoji) then
		return
	end
	local gui = UI.new("BillboardGui", {
		Name = "RoadRageReaction",
		Adornee = adornee,
		Size = UDim2.fromOffset(64, 64),
		StudsOffset = Vector3.new((math.random() - 0.5) * 3, 6, 0),
		MaxDistance = Config.Jam.BubbleRange,
		LightInfluence = 0,
	})
	local label = UI.label({
		Text = data.emoji,
		Size = UDim2.fromScale(0.4, 0.4),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Parent = gui,
	})
	gui.Parent = player:FindFirstChildOfClass("PlayerGui") -- BillboardGuis don't render inside a ScreenGui
	local seconds = tonumber(data.seconds) or RC.EmoteSeconds
	TweenService:Create(label, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Size = UDim2.fromScale(1, 1) }):Play()
	TweenService:Create(gui, TweenInfo.new(seconds, Enum.EasingStyle.Quad), { StudsOffset = gui.StudsOffset + Vector3.new(0, 3, 0) }):Play()
	Debris:AddItem(gui, seconds)
end

--------------------------------------------------------------------------------------------------
-- Build
--------------------------------------------------------------------------------------------------

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageRide",
		ResetOnSpawn = false, -- riding swaps cars and characters
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	local root = UI.canvas(gui)
	local card = UI.glass({
		Name = "RideCard",
		Size = UDim2.fromOffset(310, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		AnchorPoint = if UI.isTouch then Vector2.new(0.5, 0) else Vector2.new(0, 1),
		Position = if UI.isTouch
			then UDim2.new(0.5, 0, 0, L.margin + L.notice + 46)
			else UDim2.new(0, L.margin, 1, -L.margin),
		Visible = false,
		Parent = root,
	}, C.Accent)
	UI.padding(10).Parent = card
	UI.list(Enum.FillDirection.Vertical, 6).Parent = card
	refs.card = card
	refs.body = card

	local invite = UI.glass({
		Name = "RideInvite",
		Size = UDim2.fromOffset(340, 104),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, L.margin + L.notice + 46),
		Visible = false,
		Parent = root,
	}, C.Good)
	UI.padding(10).Parent = invite
	refs.inviteText = UI.label({
		Text = "",
		Size = UDim2.new(1, 0, 0, 40),
		Font = UI.BodyFont,
		TextWrapped = true,
		Parent = invite,
	})
	local buttons = UI.new("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 36),
		Position = UDim2.new(0, 0, 1, -36),
		Parent = invite,
	})
	UI.list(Enum.FillDirection.Horizontal, 8, { HorizontalAlignment = Enum.HorizontalAlignment.Center }).Parent = buttons
	refs.hopIn = UI.button({ Text = "HOP IN", Size = UDim2.fromOffset(150, 36), BackgroundColor3 = C.Cash, Parent = buttons })
	refs.noThanks = UI.button({ Text = "NO THANKS", Size = UDim2.fromOffset(150, 36), BackgroundColor3 = C.Steel, Parent = buttons })
	refs.hopIn.Activated:Connect(function()
		if refs.inviteFrom then
			send("accept", refs.inviteFrom)
		end
		hideInvite()
	end)
	refs.noThanks.Activated:Connect(function()
		send("decline")
		hideInvite()
	end)
	refs.invite = invite
end

function Ride.start(ctx)
	controllers = ctx
	if not RC.Enabled then
		return
	end
	build()

	Remotes.event("State").OnClientEvent:Connect(function(packet)
		state = packet and packet.ride or nil
		render()
		-- The invite card closes itself once the invite is gone (accepted elsewhere, expired).
		if refs.inviteFrom and (not state or not state.invite or state.invite.userId ~= refs.inviteFrom) then
			if os.clock() > (refs.inviteUntil or 0) or (state and state.role == "passenger") then
				hideInvite()
			end
		end
	end)

	Remotes.event("RideEvent").OnClientEvent:Connect(function(kind, data)
		if typeof(data) ~= "table" then
			return
		end
		if kind == "Toast" then
			toast(tostring(data.text))
		elseif kind == "Invite" then
			showInvite(data)
		elseif kind == "Emote" then
			showEmote(data)
		end
	end)

	-- Passengers earn while they're actually playing: any input now and then says "still here".
	UserInputService.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			return
		end
		local now = os.clock()
		if state and state.role == "passenger" and now - lastHere > 20 then
			lastHere = now
			Remotes.event("RideAction"):FireServer("here")
		end
	end)
end

return Ride
