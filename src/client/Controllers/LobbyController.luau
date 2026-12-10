--[[
	LobbyController: the party lobby screen (the game's start menu). LobbyService runs it.

	While you're in the lobby (state.lobby.inLobby): your car sits parked in your party's garage
	bay, the camera looks at the bay, every other ScreenGui is hidden, and this screen shows
	  - YOUR PARTY (left): members with 👑 leader, READY / IN TRAFFIC, the leader's X to remove
	    someone, Leave party.
	  - INVITE (right): everyone else in the server (friends first, people you blocked never shown),
	    and 📨 Invite Roblox friends (SocialService:PromptGameInvite with "party:<you>" launch data).
	  - The big button: DRIVE / DRIVE TOGETHER for the leader, READY for everyone else, JOIN PARTY
	    when the party is already in traffic. Drive solo leaves the party and goes alone.
	  - Emotes (bottom left): preset emoji over your car, for your party. Works without voice.
	Party invites pop up as a card at the top (in the lobby or out driving): Join / No.

	The client only asks (LobbyAction). Everything shown comes back in the State packet and in
	LobbyEvent ("Invite", "Emote", "Notice").
]]

local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SocialService = game:GetService("SocialService")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local UI = require(script.Parent:WaitForChild("UI"))
local MilesBoardView = require(script.Parent:WaitForChild("MilesBoardView")) -- 🏆 TOP DRIVERS (Config.Miles)

local LC = Config.Lobby
local C = UI.Colors
local player = Players.LocalPlayer
local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

-- Colors the older UI module may not have yet (the restyle adds them).
local ORANGE = C.Orange or Color3.fromRGB(255, 122, 30)
local STEEL = C.Steel or Color3.fromRGB(58, 70, 92)
local AMBER = C.Accent or C.Warning
local DISPLAY_FONT = UI.DisplayFont or Enum.Font.LuckiestGuy
local BODY_FONT = UI.Font

-- Design sizes (design pixels on the canvas)
local S = if isTouch
	then { panel = 220, top = 52, row = 36, avatar = 26, name = 14, sub = 10, title = 16, list = 150, main = Vector2.new(210, 54), side = Vector2.new(96, 44), emote = 36, margin = 10 }
	else { panel = 330, top = 104, row = 52, avatar = 38, name = 18, sub = 12, title = 24, list = 300, main = Vector2.new(400, 80), side = Vector2.new(140, 64), emote = 54, margin = 22 }

local Lobby = {}

local LobbyAction: RemoteEvent
local gui: ScreenGui
local root: Frame
local screen: Frame -- the lobby screen (hidden while driving)
local partyList: Frame
local partyTitleCount: TextLabel
local leaveButton: TextButton
local inviteList: ScrollingFrame
local inviteFriends: TextButton
local mainButton: TextButton
local mainTitle: TextLabel
local mainSub: TextLabel
local sideButton: TextButton
local rideButton: TextButton
local findButton: TextButton -- 🔍 FIND SOMEONE: straight into traffic, looking to chat (like Neighbors' green button)
local privacyLabel: TextLabel
local toasts: Frame
local noticeLabel: TextLabel

local lobby = nil -- last state.lobby
local showing = false
local bayCFrame: CFrame? = nil
local hiddenGuis: { [ScreenGui]: boolean } = {}
local guiWatch: RBXScriptConnection? = nil
local partySig, inviteSig = "", ""
local blockedIds: { [number]: boolean } = {}
local friendCache: { [number]: boolean } = {}
local thumbCache: { [number]: string } = {}
local mainAction: (() -> ())? = nil
local sideAction: (() -> ())? = nil
local rideAction: (() -> ())? = nil
local sentAt = -math.huge
local noticeToken = 0

local function send(action: string, arg: any)
	LobbyAction:FireServer(action, arg)
end

--------------------------------------------------------------------------------------------------
-- Small builders (work with the old and the restyled UI module)
--------------------------------------------------------------------------------------------------

local function glass(props: { [string]: any }): Frame
	if UI.glass then
		return UI.glass(props, AMBER)
	end
	local merged = { BackgroundColor3 = C.Panel, BackgroundTransparency = 0.12, BorderSizePixel = 0 }
	for key, value in props do
		merged[key] = value
	end
	local frame = UI.new("Frame", merged)
	UI.corner(14).Parent = frame
	UI.panel(frame, AMBER)
	return frame
end

local function text(props: { [string]: any }): TextLabel
	local merged = { TextScaled = false, Font = BODY_FONT, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd }
	for key, value in props do
		merged[key] = value
	end
	return UI.label(merged)
end

local function chip(label: string, color: Color3, textColor: Color3?): TextLabel
	local c = UI.label({
		Text = label,
		TextScaled = false,
		TextSize = math.max(10, S.sub),
		Font = BODY_FONT,
		TextColor3 = textColor or C.Ink,
		BackgroundColor3 = color,
		BackgroundTransparency = 0,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, math.floor(S.row * 0.44)),
	})
	UI.new("UICorner", { CornerRadius = UDim.new(1, 0), Parent = c })
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = c })
	return c
end

local function button(label: string, color: Color3, size: UDim2, onClick: () -> ()): TextButton
	local b = UI.button({ Text = label, BackgroundColor3 = color, Size = size, TextScaled = false, TextSize = math.max(11, S.sub + 3) })
	b.Activated:Connect(onClick)
	return b
end

-- The canvas from the restyle (one design-pixel layer that scales with the screen), or a simple
-- stand-in with the same idea when the UI module doesn't have it yet.
local function canvas(screenGui: ScreenGui): Frame
	if UI.canvas then
		return UI.canvas(screenGui, "LobbyCanvas")
	end
	local frame = UI.new("Frame", { Name = "LobbyCanvas", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Parent = screenGui })
	local scale = UI.new("UIScale", { Parent = frame })
	local function rescale()
		local size = screenGui.AbsoluteSize
		if size.X < 1 or size.Y < 1 then
			return
		end
		local designHeight = if isTouch then 400 else 760
		local s = math.clamp(math.min(size.X / (designHeight * 16 / 9), size.Y / designHeight), 0.72, 1.3)
		scale.Scale = s
		frame.Size = UDim2.fromScale(1 / s, 1 / s)
	end
	screenGui:GetPropertyChangedSignal("AbsoluteSize"):Connect(rescale)
	rescale()
	return frame
end

local function avatar(userId: number, size: number): Frame
	local holder = UI.new("Frame", {
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = STEEL,
		BorderSizePixel = 0,
	})
	UI.new("UICorner", { CornerRadius = UDim.new(1, 0), Parent = holder })
	local image = UI.new("ImageLabel", {
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		Image = thumbCache[userId] or "",
		Parent = holder,
	})
	UI.new("UICorner", { CornerRadius = UDim.new(1, 0), Parent = image })
	if not thumbCache[userId] and userId > 0 then
		task.spawn(function()
			local ok, content = pcall(function()
				return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size48x48)
			end)
			if ok and typeof(content) == "string" then
				thumbCache[userId] = content
				image.Image = content
			end
		end)
	end
	return holder
end

local function isFriend(userId: number): boolean
	if friendCache[userId] == nil and userId > 0 and userId ~= player.UserId then
		friendCache[userId] = false -- asked once; the answer arrives with the next refresh
		task.spawn(function()
			local ok, result = pcall(function()
				return player:IsFriendsWith(userId)
			end)
			if ok then
				friendCache[userId] = result == true
				inviteSig = "" -- re-sort on the next refresh
				partySig = ""
			end
		end)
	end
	return friendCache[userId] == true
end

--------------------------------------------------------------------------------------------------
-- Blocks (people you blocked never show here, and their invites are turned down quietly)
--------------------------------------------------------------------------------------------------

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

local function watchBlocks()
	local function refresh()
		local list = getCoreWithRetry("GetBlockedUserIds")
		if typeof(list) == "table" then
			for _, id in list do
				if typeof(id) == "number" then
					blockedIds[id] = true
				end
			end
			inviteSig = ""
		end
	end
	task.spawn(refresh)
	Players.PlayerAdded:Connect(function()
		task.delay(3, refresh)
	end)
	for name, blocked in { PlayerBlockedEvent = true, PlayerUnblockedEvent = false } do
		task.spawn(function()
			local event = getCoreWithRetry(name)
			if typeof(event) == "Instance" and event:IsA("BindableEvent") then
				event.Event:Connect(function(who)
					local id = if typeof(who) == "Instance" and who:IsA("Player") then who.UserId elseif typeof(who) == "number" then who else nil
					if id then
						blockedIds[id] = if blocked then true else nil
						inviteSig = ""
					end
				end)
			end
		end)
	end
end

--------------------------------------------------------------------------------------------------
-- Notices, invites, emotes
--------------------------------------------------------------------------------------------------

local function showNotice(message: string)
	noticeToken += 1
	local token = noticeToken
	noticeLabel.Text = message
	noticeLabel.Visible = true
	task.delay(3.5, function()
		if noticeToken == token then
			noticeLabel.Visible = false
		end
	end)
end

local function showInvite(data)
	if typeof(data) ~= "table" or typeof(data.userId) ~= "number" then
		return
	end
	if blockedIds[data.userId] then
		send("decline", data.userId)
		return
	end
	local old = toasts:FindFirstChild("Invite" .. data.userId)
	if old then
		old:Destroy()
	end
	local card = glass({
		Name = "Invite" .. data.userId,
		Size = UDim2.fromOffset(if isTouch then 330 else 520, if isTouch then 52 else 70),
		LayoutOrder = math.floor(os.clock() * 10) % 1000000,
		Parent = toasts,
	})
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10), Parent = card })
	local face = avatar(data.userId, if isTouch then 34 else 44)
	face.AnchorPoint = Vector2.new(0, 0.5)
	face.Position = UDim2.new(0, 0, 0.5, 0)
	face.Parent = card
	local buttonWidth = if isTouch then 56 else 76
	local name = tostring(data.name or "Someone")
	text({
		Text = name .. " invited you to their party",
		TextSize = S.name,
		Font = UI.Font,
		Position = UDim2.new(0, (if isTouch then 42 else 56), 0, if isTouch then 6 else 10),
		Size = UDim2.new(1, -((if isTouch then 42 else 56) + buttonWidth * 2 + 20), 0, S.name + 4),
		Parent = card,
	})
	text({
		Text = if showing then "Your car moves to their garage" else "Join their party",
		TextSize = S.sub,
		TextColor3 = C.Muted,
		Position = UDim2.new(0, (if isTouch then 42 else 56), 0, if isTouch then 26 else 36),
		Size = UDim2.new(1, -((if isTouch then 42 else 56) + buttonWidth * 2 + 20), 0, S.sub + 4),
		Parent = card,
	})
	local height = if isTouch then 34 else 44
	local join = button("Join", C.Cash, UDim2.fromOffset(buttonWidth, height), function()
		send("accept", data.userId)
		card:Destroy()
	end)
	join.TextColor3 = C.Ink
	join.AnchorPoint = Vector2.new(1, 0.5)
	join.Position = UDim2.new(1, -(buttonWidth + 8), 0.5, 0)
	join.Parent = card
	local no = button("No", STEEL, UDim2.fromOffset(buttonWidth, height), function()
		send("decline", data.userId)
		card:Destroy()
	end)
	no.AnchorPoint = Vector2.new(1, 0.5)
	no.Position = UDim2.new(1, 0, 0.5, 0)
	no.Parent = card
	local seconds = if typeof(data.seconds) == "number" then math.clamp(data.seconds, 5, 60) else 30
	task.delay(seconds, function()
		if card.Parent then
			card:Destroy()
		end
	end)
end

local function carRootOf(userId: number): BasePart?
	local cars = workspace:FindFirstChild("RageCars")
	if cars then
		for _, model in cars:GetChildren() do
			if model:IsA("Model") and model:GetAttribute("DriverId") == userId and model.PrimaryPart then
				return model.PrimaryPart
			end
		end
	end
	local who = Players:GetPlayerByUserId(userId)
	local character = who and who.Character
	local hrp = character and character:FindFirstChild("HumanoidRootPart")
	return if hrp and hrp:IsA("BasePart") then hrp else nil
end

local function showEmote(data)
	if typeof(data) ~= "table" or typeof(data.userId) ~= "number" or typeof(data.emoji) ~= "string" then
		return
	end
	if blockedIds[data.userId] then
		return
	end
	local adornee = carRootOf(data.userId)
	if not adornee then
		return
	end
	local billboard = UI.new("BillboardGui", {
		Name = "LobbyEmote",
		Adornee = adornee,
		Size = UDim2.fromOffset(64, 64),
		StudsOffset = Vector3.new(0, 7, 0),
		AlwaysOnTop = true,
		MaxDistance = 200,
		Parent = player:FindFirstChildOfClass("PlayerGui"),
	})
	local bubble = UI.label({
		Text = data.emoji,
		TextScaled = true,
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = billboard,
	})
	UI.corner(16).Parent = bubble
	UI.stroke(C.Ink, 3).Parent = bubble
	task.delay(LC.EmoteSeconds, function()
		billboard:Destroy()
	end)
end

--------------------------------------------------------------------------------------------------
-- Entering and leaving the lobby view
--------------------------------------------------------------------------------------------------

-- Panels the lobby's GARAGE button opens on top of it, never hidden: the paint shop builds its
-- ScreenGui on first use and switches it on in the same frame, before a deferred hide would run.
-- The loading screen (ReplicatedFirst) covers the lobby while it builds and removes itself.
local KEEP_GUIS = { RoadRageCustomize = true, RoadRageLoading = true }

local function hideGui(child: Instance)
	if child:IsA("ScreenGui") and child ~= gui and child.Enabled and not KEEP_GUIS[child.Name] then
		hiddenGuis[child] = true
		child.Enabled = false
	end
end

-- Opens the collection book over the lobby (the GARAGE button). The host's HUD script makes the
-- RoadRageOpenGarage event; the book's ScreenGui is RoadRageGarage.
local garageWatch: RBXScriptConnection? = nil
local function openGarage()
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	local open = player:FindFirstChild("RoadRageOpenGarage")
	local layer = playerGui and playerGui:FindFirstChild("RoadRageGarage")
	local book = layer and layer:FindFirstChild("CollectionBook")
	if not open or not open:IsA("BindableEvent") or not layer or not layer:IsA("ScreenGui") or not book or not book:IsA("GuiObject") then
		showNotice("The garage is still loading…")
		return
	end
	layer.Enabled = true -- the lobby hid it on the way in; exitLobby turns it on again anyway
	open:Fire()
	if not book.Visible then
		return
	end
	screen.Visible = false
	if garageWatch then
		garageWatch:Disconnect()
	end
	garageWatch = book:GetPropertyChangedSignal("Visible"):Connect(function()
		if book.Visible then
			return
		end
		if garageWatch then
			garageWatch:Disconnect()
			garageWatch = nil
		end
		if showing then
			screen.Visible = true
		end
	end)
end

local function enterLobby()
	if showing then
		return
	end
	showing = true
	screen.Visible = true
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if playerGui then
		for _, child in playerGui:GetChildren() do
			hideGui(child)
		end
		-- HUDs made while we're in the lobby (the host's, a respawned one) stay hidden too.
		guiWatch = playerGui.ChildAdded:Connect(function(child)
			task.defer(hideGui, child)
		end)
	end
	Lighting:SetAttribute("RoadRageLobbyView", true) -- CarFxController's depth of field on the bay
	RunService:BindToRenderStep("RoadRageLobbyCamera", Enum.RenderPriority.Camera.Value + 2, function()
		local camera = workspace.CurrentCamera
		if not camera or not bayCFrame then
			return
		end
		camera.CameraType = Enum.CameraType.Scriptable
		local sway = math.sin(os.clock() * 0.25) * LC.CameraSway
		local eye = (bayCFrame * CFrame.new(LC.CameraOffset + Vector3.new(sway, 0, 0))).Position
		local target = (bayCFrame * CFrame.new(0, 3, 0)).Position
		camera.CFrame = CFrame.lookAt(eye, target)
		-- Roblox draws and updates lights near Camera.Focus first ("PointLights may not render at
		-- distances far from the focus"), and a Scriptable camera has to set it itself every frame.
		camera.Focus = CFrame.new(target)
	end)
end

local function exitLobby()
	if not showing then
		return
	end
	showing = false
	screen.Visible = false
	RunService:UnbindFromRenderStep("RoadRageLobbyCamera")
	Lighting:SetAttribute("RoadRageLobbyView", false)
	local camera = workspace.CurrentCamera
	if camera then
		camera.CameraType = Enum.CameraType.Custom -- the host's chase camera takes over next frame
	end
	if guiWatch then
		guiWatch:Disconnect()
		guiWatch = nil
	end
	for screenGui in hiddenGuis do
		if screenGui.Parent then
			screenGui.Enabled = true
		end
	end
	table.clear(hiddenGuis)
end

--------------------------------------------------------------------------------------------------
-- Drawing the party and invite lists
--------------------------------------------------------------------------------------------------

local function clearRows(container: Instance)
	for _, child in container:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function row(parent: Instance, order: number): Frame
	local r = UI.new("Frame", {
		Size = UDim2.new(1, 0, 0, S.row),
		BackgroundColor3 = C.PanelLight,
		BackgroundTransparency = 0.15,
		BorderSizePixel = 0,
		LayoutOrder = order,
		Parent = parent,
	})
	UI.corner(10).Parent = r
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = r })
	return r
end

local function rowText(r: Frame, title: string, subtitle: string, rightSpace: number)
	local left = S.avatar + 8
	text({
		Text = title,
		TextSize = S.name,
		Font = UI.Font,
		Position = UDim2.new(0, left, 0.5, -(S.name + 1)),
		Size = UDim2.new(1, -(left + rightSpace), 0, S.name + 2),
		Parent = r,
	})
	text({
		Text = subtitle,
		TextSize = S.sub,
		TextColor3 = C.Muted,
		Position = UDim2.new(0, left, 0.5, 2),
		Size = UDim2.new(1, -(left + rightSpace), 0, S.sub + 3),
		Parent = r,
	})
end

local function drawParty(state)
	local sig = state.leader .. "|" .. state.max .. "|" .. tostring(state.canRide)
	for _, m in state.members do
		sig ..= string.format("|%d:%s:%s:%s:%s:%s", m.userId, m.name, tostring(m.lobby), tostring(m.ready), tostring(m.car), tostring(m.ride))
	end
	if sig == partySig then
		return
	end
	partySig = sig
	clearRows(partyList)
	local me = player.UserId
	local iLead = state.leader == me
	for i, m in state.members do
		local r = row(partyList, i)
		local face = avatar(m.userId, S.avatar)
		face.AnchorPoint = Vector2.new(0, 0.5)
		face.Position = UDim2.new(0, 0, 0.5, 0)
		face.Parent = r
		local bits = {}
		if m.userId == state.leader then
			table.insert(bits, "👑 Leader")
		end
		if m.userId == me then
			table.insert(bits, "you")
		elseif isFriend(m.userId) then
			table.insert(bits, "Friend")
		end
		if m.car then
			table.insert(bits, m.car)
		end
		local canKick = iLead and m.userId ~= me
		rowText(r, (if m.userId == state.leader then "👑 " else "") .. m.name, table.concat(bits, " · "), if canKick then 130 else 100)
		local status
		if not m.lobby then
			status = chip("IN TRAFFIC", C.Good)
		elseif m.userId == state.leader then
			status = chip("LEADER", AMBER)
		elseif m.ride then
			status = chip(if m.ready then "RIDING ✅" else "RIDING", if m.ready then C.Cash else STEEL, if m.ready then C.Ink else C.Muted)
		elseif m.ready then
			status = chip("READY", C.Cash)
		else
			status = chip("NOT READY", STEEL, C.Muted)
		end
		status.AnchorPoint = Vector2.new(1, 0.5)
		status.Position = UDim2.new(1, if canKick then -34 else 0, 0.5, 0)
		status.Parent = r
		if canKick then
			local kick = button("X", C.Rage, UDim2.fromOffset(26, 26), function()
				send("kick", m.userId)
			end)
			kick.AnchorPoint = Vector2.new(1, 0.5)
			kick.Position = UDim2.new(1, 0, 0.5, 0)
			kick.Parent = r
		end
	end
	for i = #state.members + 1, state.max do
		local r = row(partyList, i)
		r.BackgroundTransparency = 1
		UI.stroke(C.Muted, 1.5).Parent = r
		local s = r:FindFirstChildOfClass("UIStroke")
		if s then
			s.Transparency = 0.6
		end
		UI.label({ Text = "+ open seat", TextScaled = false, TextSize = S.sub + 2, TextColor3 = C.Muted, Font = BODY_FONT, Size = UDim2.fromScale(1, 1), Parent = r })
	end
	partyTitleCount.Text = #state.members .. " / " .. state.max
	leaveButton.Visible = #state.members > 1
end

local function drawInvites(state)
	local others = {}
	for _, o in state.others or {} do
		if not blockedIds[o.userId] then
			table.insert(others, o)
		end
	end
	local full = #state.members >= state.max
	-- Friend answers first, then sort on that snapshot (the cache can change while a lookup runs).
	local friendOf = {}
	for _, o in others do
		friendOf[o.userId] = isFriend(o.userId)
	end
	table.sort(others, function(a, b)
		local fa, fb = friendOf[a.userId], friendOf[b.userId]
		if fa ~= fb then
			return fa
		end
		if a.lobby ~= b.lobby then
			return a.lobby
		end
		return a.name < b.name
	end)
	local sig = tostring(full)
	for _, o in others do
		sig ..= string.format("|%d:%s:%s:%s:%s:%s", o.userId, o.name, tostring(o.lobby), tostring(o.invited), tostring(o.cooling), tostring(friendCache[o.userId]))
	end
	if sig == inviteSig then
		return
	end
	inviteSig = sig
	clearRows(inviteList)
	if #others == 0 then
		local empty = text({
			Text = "Nobody else here yet. Invite your Roblox friends!",
			TextSize = S.sub + 1,
			TextColor3 = C.Muted,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Center,
			Size = UDim2.new(1, 0, 0, S.row),
			LayoutOrder = 1,
			Parent = inviteList,
		})
		empty.TextTruncate = Enum.TextTruncate.None
	end
	for i, o in others do
		local r = row(inviteList, i)
		local face = avatar(o.userId, S.avatar)
		face.AnchorPoint = Vector2.new(0, 0.5)
		face.Position = UDim2.new(0, 0, 0.5, 0)
		face.Parent = r
		local friend = friendOf[o.userId]
		rowText(r, o.name, (if friend then "Friend · " else "") .. (if o.lobby then "In a garage" else "In traffic"), 74)
		if o.invited then
			local sent = chip("SENT", STEEL, C.Muted)
			sent.AnchorPoint = Vector2.new(1, 0.5)
			sent.Position = UDim2.new(1, 0, 0.5, 0)
			sent.Parent = r
		elseif not full then
			local b = button(if o.cooling then "..." else "Invite", C.Blue, UDim2.fromOffset(64, math.floor(S.row * 0.62)), function()
				send("invite", o.userId)
			end)
			b.AnchorPoint = Vector2.new(1, 0.5)
			b.Position = UDim2.new(1, 0, 0.5, 0)
			b.Active = not o.cooling
			b.Parent = r
		end
	end
	inviteList.CanvasSize = UDim2.fromOffset(0, math.max(1, #others) * (S.row + 6))
end

local function setMain(title: string, sub: string, color: Color3, dim: boolean, action: (() -> ())?)
	mainTitle.Text = title
	mainSub.Text = sub
	mainButton.BackgroundColor3 = if dim then UI.darken and UI.darken(color, 0.35) or color:Lerp(Color3.new(), 0.35) else color
	mainAction = action
end

local function drawButtons(state)
	local me = player.UserId
	local mine, leader = nil, nil
	local lobbyCount, readyCount = 0, 0
	for _, m in state.members do
		if m.userId == me then
			mine = m
		end
		if m.userId == state.leader then
			leader = m
		end
		if m.lobby then
			lobbyCount += 1
			if m.userId ~= state.leader and m.ready then
				readyCount += 1
			end
		end
	end
	if not mine then
		return
	end
	local iLead = state.leader == me
	rideButton.Visible = false
	-- 🔍 FIND SOMEONE (Config.Match): drives you out on your own, already looking, and the queue drops you
	-- into your match's traffic room. In a party it takes you out of it, like Drive solo.
	findButton.Visible = Config.Match.Enabled and state.parked and not state.driving
	if not state.parked then
		setMain("DRIVE", "Getting your car ready...", ORANGE, true, nil)
	elseif state.driving then
		setMain("HERE WE GO", "Pulling into traffic...", ORANGE, true, nil)
	elseif iLead then
		if lobbyCount <= 1 then
			setMain("DRIVE", if state.anchorInJam then "Join your party in traffic" else "Into the jam", ORANGE, false, function()
				send("drive")
			end)
		else
			local need = lobbyCount - 1
			setMain("DRIVE TOGETHER", readyCount .. " of " .. need .. " ready", ORANGE, readyCount < need, function()
				send("drive")
			end)
		end
	elseif leader and leader.lobby then
		local name = leader.name
		if mine.ready then
			setMain("READY ✅", "Waiting for 👑 " .. name .. " to drive", C.Cash, false, function()
				send("ready", false)
			end)
		else
			setMain("READY", "Tap when you're set", C.Cash, false, function()
				send("ready", true)
			end)
		end
		if state.canRide then
			rideButton.Visible = true
			-- Above 🔍 FIND SOMEONE when that shows, in its place otherwise.
			local findTop = findButton.Position.Y.Offset
			rideButton.Position = UDim2.new(0.5, 0, 1, if findButton.Visible then findTop - findButton.Size.Y.Offset - 8 else findTop)
			rideButton.Text = if mine.ride
				then "🚗 Riding in " .. name .. "'s car"
				elseif LC.OwnCarsTogether then "🚙 Driving my own car"
				else "🚙 Own car: you'll have to find them"
			rideAction = function()
				send("ride", not mine.ride)
			end
		end
	else
		setMain("JOIN PARTY", "Your party is in traffic", ORANGE, false, function()
			send("drive")
		end)
	end
	mainTitle.TextColor3 = if mainButton.BackgroundColor3 == C.Cash then C.Ink else C.Text
	local inParty = #state.members > 1
	sideButton.Visible = inParty and not state.driving
	sideAction = function()
		send("solo")
	end
end

local function refresh(state)
	lobby = state
	if not state or not state.inLobby then
		exitLobby()
		return
	end
	if typeof(state.bay) == "CFrame" then
		bayCFrame = state.bay
	end
	enterLobby()
	drawParty(state)
	drawInvites(state)
	drawButtons(state)
end

--------------------------------------------------------------------------------------------------
-- Building the screen
--------------------------------------------------------------------------------------------------

local function build()
	gui = UI.new("ScreenGui", {
		Name = "RoadRageLobby",
		ResetOnSpawn = false,
		IgnoreGuiInset = false,
		DisplayOrder = 30,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Parent = player:WaitForChild("PlayerGui"),
	})
	root = canvas(gui)
	screen = UI.new("Frame", { Name = "Lobby", BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Visible = false, Parent = root })
	local m = S.margin

	-- Brand and privacy line
	local brand = UI.label({
		Text = "ROAD RAGE",
		Font = DISPLAY_FONT,
		TextScaled = false,
		TextSize = if isTouch then 22 else 40,
		TextColor3 = AMBER,
		TextXAlignment = Enum.TextXAlignment.Left,
		Position = UDim2.fromOffset(m, if isTouch then 4 else 18),
		Size = UDim2.fromOffset(300, if isTouch then 24 else 44),
		Parent = screen,
	})
	if UI.textStroke then
		UI.textStroke(brand, 2, 0)
	end
	text({
		Text = "Gather your crew, then hit the jam together",
		TextSize = if isTouch then 11 else 16,
		TextColor3 = C.Muted,
		Position = UDim2.fromOffset(m + 2, if isTouch then 28 else 64),
		Size = UDim2.fromOffset(if isTouch then 260 else 420, 20),
		Parent = screen,
	})
	privacyLabel = text({
		Text = "🔒 Private garage: only your party can hear you",
		TextSize = if isTouch then 11 else 15,
		TextColor3 = C.Muted,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -m, 0, if isTouch then 8 else 30),
		Size = UDim2.fromOffset(if isTouch then 230 else 420, 20),
		Parent = screen,
	})

	-- 🏆 TOP DRIVERS: the miles-driven boards (Config.Miles), top centre between the brand and the
	-- privacy line, the one free spot that fits on phones too.
	if Config.Miles and Config.Miles.Enabled then
		local board = button("🏆 TOP DRIVERS", STEEL, UDim2.fromOffset(if isTouch then 130 else 210, if isTouch then 30 else 46), function()
			MilesBoardView.toggle(screen)
		end)
		board.Name = "TopDrivers"
		board.AnchorPoint = Vector2.new(0.5, 0)
		board.Position = UDim2.new(0.5, 0, 0, if isTouch then 4 else 20)
		board.Parent = screen
	end

	-- YOUR PARTY
	local party = glass({
		Name = "Party",
		Position = UDim2.fromOffset(m, S.top),
		Size = UDim2.fromOffset(S.panel, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = screen,
	})
	UI.new("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 10), PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10), Parent = party })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = party })
	local header = UI.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, S.title + 6), LayoutOrder = 1, Parent = party })
	UI.label({ Text = "YOUR PARTY", Font = DISPLAY_FONT, TextScaled = false, TextSize = S.title, TextColor3 = AMBER, TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.fromScale(1, 1), Parent = header })
	partyTitleCount = UI.label({ Text = "1 / 4", Font = BODY_FONT, TextScaled = false, TextSize = S.name, TextColor3 = C.Muted, TextXAlignment = Enum.TextXAlignment.Right, Size = UDim2.fromScale(1, 1), Parent = header })
	partyList = UI.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = 2, Parent = party })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = partyList })
	leaveButton = button("Leave party", STEEL, UDim2.new(1, 0, 0, math.floor(S.row * 0.8)), function()
		send("leave")
	end)
	leaveButton.LayoutOrder = 3
	leaveButton.Visible = false
	leaveButton.Parent = party

	-- INVITE
	local invitePanel = glass({
		Name = "Invite",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -m, 0, S.top),
		Size = UDim2.fromOffset(S.panel, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = screen,
	})
	UI.new("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 10), PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10), Parent = invitePanel })
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = invitePanel })
	local inviteHeader = UI.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, S.title + 6), LayoutOrder = 1, Parent = invitePanel })
	UI.label({ Text = "INVITE", Font = DISPLAY_FONT, TextScaled = false, TextSize = S.title, TextColor3 = AMBER, TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.fromScale(1, 1), Parent = inviteHeader })
	UI.label({ Text = "in this server", Font = BODY_FONT, TextScaled = false, TextSize = S.sub + 2, TextColor3 = C.Muted, TextXAlignment = Enum.TextXAlignment.Right, Size = UDim2.fromScale(1, 1), Parent = inviteHeader })
	inviteList = UI.new("ScrollingFrame", {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, S.list),
		CanvasSize = UDim2.new(),
		ScrollBarThickness = 4,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		LayoutOrder = 2,
		Parent = invitePanel,
	})
	UI.new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = inviteList })
	inviteFriends = button("📨 Invite Roblox friends", STEEL, UDim2.new(1, 0, 0, math.floor(S.row * 0.85)), function()
		send("prompted") -- the server only honours "party:<you>" invite joins for a few minutes after this
		local ok = pcall(function()
			local options = Instance.new("ExperienceInviteOptions")
			options.PromptMessage = "Join my party in Road Rage!"
			options.LaunchData = "party:" .. player.UserId
			SocialService:PromptGameInvite(player, options)
		end)
		if not ok then
			pcall(SocialService.PromptGameInvite, SocialService, player)
		end
	end)
	inviteFriends.LayoutOrder = 3
	inviteFriends.Visible = false
	inviteFriends.Parent = invitePanel
	task.spawn(function()
		local ok, can = pcall(SocialService.CanSendGameInviteAsync, SocialService, player)
		inviteFriends.Visible = ok and can == true
	end)

	-- The big button, Drive solo, and the ride toggle
	local bottom = S.margin + (if isTouch then 4 else 12)
	mainButton = UI.button({
		Name = "Drive",
		Text = "",
		BackgroundColor3 = ORANGE,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -bottom),
		Size = UDim2.fromOffset(S.main.X, S.main.Y),
		Parent = screen,
	})
	mainTitle = UI.label({
		Text = "DRIVE",
		Font = DISPLAY_FONT,
		TextScaled = false,
		TextSize = if isTouch then 24 else 38,
		Position = UDim2.fromScale(0, 0.08),
		Size = UDim2.fromScale(1, 0.58),
		Parent = mainButton,
	})
	mainSub = UI.label({
		Text = "",
		Font = BODY_FONT,
		TextScaled = false,
		TextSize = if isTouch then 10 else 14,
		TextColor3 = C.Text,
		Position = UDim2.fromScale(0, 0.64),
		Size = UDim2.fromScale(1, 0.28),
		Parent = mainButton,
	})
	mainButton.Activated:Connect(function()
		local now = os.clock()
		if mainAction and now - sentAt > 0.4 then
			sentAt = now
			mainAction()
		end
	end)
	sideButton = button("Drive solo", STEEL, UDim2.fromOffset(S.side.X, S.side.Y), function()
		if sideAction then
			sideAction()
		end
	end)
	sideButton.AnchorPoint = Vector2.new(0, 1)
	sideButton.Position = UDim2.new(0.5, S.main.X / 2 + 12, 1, -bottom - (S.main.Y - S.side.Y) / 2)
	sideButton.Visible = false
	sideButton.Parent = screen
	rideButton = button("", STEEL, UDim2.fromOffset(S.main.X, math.floor(S.side.Y * 0.62)), function()
		if rideAction then
			rideAction()
		end
	end)
	rideButton.AnchorPoint = Vector2.new(0.5, 1)
	rideButton.Position = UDim2.new(0.5, 0, 1, -(bottom + S.main.Y + 8))
	rideButton.Visible = false
	rideButton.Parent = screen
	-- 🔍 FIND SOMEONE sits right above the big button (the ride toggle goes above it when it shows).
	findButton = button(if isTouch then "🔍 FIND SOMEONE" else "🔍 FIND SOMEONE TO TALK TO", C.Good, UDim2.fromOffset(S.main.X, math.floor(S.side.Y * 0.7)), function()
		local now = os.clock()
		if now - sentAt > 0.4 then
			sentAt = now
			send("find")
		end
	end)
	findButton.Name = "FindSomeone"
	findButton.TextColor3 = C.Ink
	findButton.AnchorPoint = Vector2.new(0.5, 1)
	findButton.Position = UDim2.new(0.5, 0, 1, -(bottom + S.main.Y + 8))
	findButton.Visible = false
	findButton.Parent = screen

	-- GARAGE: the bay already shows your car, so this is where you pick one, open crates and
	-- customize before driving. The book belongs to the host HUD, which the lobby hides, so its
	-- layer is switched back on and the lobby steps aside until the book closes.
	local garageButton = button("🚗 GARAGE", STEEL, UDim2.fromOffset(S.side.X, S.side.Y), openGarage)
	garageButton.Name = "Garage"
	garageButton.AnchorPoint = Vector2.new(1, 1)
	garageButton.Position = UDim2.new(1, -m, 1, -bottom - (S.main.Y - S.side.Y) / 2)
	garageButton.Parent = screen

	-- Emotes
	local emotes = UI.new("Frame", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, m, 1, -bottom),
		Size = UDim2.fromOffset((S.emote + 8) * #LC.Emotes, S.emote),
		Parent = screen,
	})
	UI.new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), Parent = emotes })
	if isTouch then
		-- Phones: two rows of three, so the emotes stay clear of the big button.
		emotes.Size = UDim2.fromOffset((S.emote + 6) * 3, S.emote * 2 + 6)
		local layout = emotes:FindFirstChildOfClass("UIListLayout")
		if layout then
			layout:Destroy()
		end
		UI.new("UIGridLayout", { CellSize = UDim2.fromOffset(S.emote, S.emote), CellPadding = UDim2.fromOffset(6, 6), Parent = emotes })
	end
	for i, emoji in LC.Emotes do
		local b = UI.button({ Text = emoji, BackgroundColor3 = C.Panel, Size = UDim2.fromOffset(S.emote, S.emote), LayoutOrder = i, Parent = emotes })
		b.Activated:Connect(function()
			send("emote", i)
		end)
	end

	-- Invite cards and notices (shown in the lobby and out driving)
	toasts = UI.new("Frame", {
		Name = "Invites",
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, if isTouch then 6 else 16),
		Size = UDim2.fromOffset(if isTouch then 330 else 520, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Parent = root,
	})
	UI.new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder, HorizontalAlignment = Enum.HorizontalAlignment.Center, Parent = toasts })
	noticeLabel = UI.label({
		Name = "Notice",
		Text = "",
		TextScaled = false,
		TextSize = if isTouch then 12 else 16,
		Font = UI.Font,
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.2,
		AutomaticSize = Enum.AutomaticSize.X,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -(bottom + S.main.Y + (if isTouch then 40 else 58))),
		Size = UDim2.fromOffset(0, if isTouch then 26 else 34),
		Visible = false,
		Parent = root,
	})
	UI.corner(10).Parent = noticeLabel
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12), Parent = noticeLabel })
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function Lobby.isShowing(): boolean
	return showing
end

function Lobby.start(_controllers)
	if not LC.Enabled then
		return
	end
	LobbyAction = Remotes.event("LobbyAction")
	build()
	watchBlocks()
	Remotes.event("State").OnClientEvent:Connect(function(state)
		if typeof(state) == "table" then
			refresh(state.lobby)
		end
	end)
	Remotes.event("LobbyEvent").OnClientEvent:Connect(function(kind, data)
		if kind == "Invite" then
			showInvite(data)
		elseif kind == "Emote" then
			showEmote(data)
		elseif kind == "Notice" and typeof(data) == "table" and typeof(data.text) == "string" then
			showNotice(data.text)
		end
	end)
	-- The voice line only makes sense with a mic; everyone gets the privacy.
	task.spawn(function()
		local ok, enabled = pcall(function()
			return game:GetService("VoiceChatService"):IsVoiceEnabledForUserIdAsync(player.UserId)
		end)
		if not (ok and enabled) then
			privacyLabel.Text = "🔒 Private garage: just you and your party"
		end
	end)
end

return Lobby
