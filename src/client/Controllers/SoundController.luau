--[[
	SoundController: what the game sounds like on this device, and the 🔊 SOUND panel.

	Every sound plays in one of four SoundGroups (shared/Sfx): effects, ambience, music, interface.
	This controller sets each group's volume from the player's settings (master x group, 0 when
	muted), so a horn the server plays on someone's car follows this player's sliders too.

	What it plays (all local to this device, nothing is sent anywhere):
	  * One-off events the server already sends: the Effect remote (sabotage effects, Rage Mode,
	    toasts...), JamEvent (fender bender, honk chorus cleared, match found, snacks...), lobby and
	    ride invites, and customize purchases. Config.Audio.On maps each event to a Config.Sounds key.
	  * A click for every button on screen (except driving pedals, which are held, not clicked).
	  * Ambience while you're on the road: a quiet highway bed, and now and then an impatient horn
	    from a real NPC car near you (traffic is the villain).
	  * 📻 Music: a chill track in the party lobby and a shuffled radio in the jam, turned down in
	    Rage Mode so the roar lands.

	Settings: the SOUND tile in the menu bar (or K to mute) opens sliders for master, effects,
	ambience, music and interface, a radio on/off switch and mute. They are sent to SettingsService
	a few seconds after the last change and come back in the Player attribute RoadRageAudio on the
	next visit. Every sound has a visual twin elsewhere, so muted play loses nothing.
]]

local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local Sfx = require(Shared:WaitForChild("Sfx"))

local UI = require(script.Parent:WaitForChild("UI"))

local SoundController = {}

local A = Config.Audio
local player = Players.LocalPlayer
local C = UI.Colors

local ATTRIBUTE = "RoadRageAudio"
local NPC_TAG = "RoadRageNPC"
local SLIDERS = {
	{ key = "master", label = "Master", icon = "🔊" },
	{ key = "effects", label = "Horns & effects", icon = "📯" },
	{ key = "ambience", label = "Traffic & weather", icon = "🚗" },
	{ key = "music", label = "Radio", icon = "📻" },
	{ key = "interface", label = "Buttons", icon = "👆" },
}
-- Buttons that are held (driving pedals) and the round driving buttons ("Action": HONK, RAGE,
-- CHAT, AWAY, which make their own sounds) get no click.
-- PhoneButton plays its own PhoneOpen / PhoneClose (PhoneController), not the generic click on top.
local NO_CLICK = { GAS = true, BRAKE = true, LEFT = true, RIGHT = true, Backdrop = true, Action = true, PhoneButton = true }

local settings = table.clone(A.Defaults)
local groups: { [string]: SoundGroup } = {}
local ui = {} -- panel pieces
local context = "none" -- "lobby" | "jam" | "none", from the State packet
local onRoad = false
local raging = false
local saveToken = 0

--------------------------------------------------------------------------------------------------
-- Volumes
--------------------------------------------------------------------------------------------------

local function groupVolume(name: string): number
	if settings.muted then
		return 0
	end
	local v = settings.master * (settings[name] or 1)
	if name == "music" then
		if not settings.musicOn then
			return 0
		end
		if raging then
			v *= A.Music.RageDuck
		end
	end
	return v
end

local function applyVolumes()
	for name, group in groups do
		TweenService:Create(group, TweenInfo.new(0.3), { Volume = groupVolume(name) }):Play()
	end
end

local function readSaved()
	local raw = player:GetAttribute(ATTRIBUTE)
	if typeof(raw) ~= "string" then
		return
	end
	local ok, data = pcall(HttpService.JSONDecode, HttpService, raw)
	if not ok or type(data) ~= "table" then
		return
	end
	for key, default in A.Defaults do
		if type(data[key]) == type(default) then
			settings[key] = data[key]
		end
	end
end

-- Sent a few seconds after the last change, so dragging a slider is one message, not fifty.
local function scheduleSave()
	saveToken += 1
	local token = saveToken
	task.delay(A.SaveDelay, function()
		if token == saveToken then
			Remotes.event("Settings"):FireServer("audio", settings)
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- 📻 Music
--------------------------------------------------------------------------------------------------

local music: Sound? = nil
local musicList: { string }? = nil
local lastTrack = ""

local function fadeOut(sound: Sound)
	local tween = TweenService:Create(sound, TweenInfo.new(A.Music.FadeSeconds), { Volume = 0 })
	tween.Completed:Once(function()
		sound:Destroy()
	end)
	tween:Play()
end

local playNext -- forward: a finished track starts the next one

local function startTrack(list: { string })
	if #list == 0 then
		return
	end
	local id = list[math.random(1, #list)]
	if #list > 1 and id == lastTrack then
		id = list[(table.find(list, id) :: number) % #list + 1]
	end
	lastTrack = id
	local sound = Sfx.make(id, { group = "music", volume = 0 })
	if not sound then
		return
	end
	sound.Name = "RoadRageRadio"
	sound.Looped = #list == 1
	sound.Parent = SoundService
	sound:Play()
	local volume = if list == A.Music.Lobby then A.Music.LobbyVolume else A.Music.TrackVolume
	TweenService:Create(sound, TweenInfo.new(A.Music.FadeSeconds), { Volume = volume }):Play()
	sound.Ended:Once(function()
		if music == sound then
			music = nil
			sound:Destroy()
			playNext()
		end
	end)
	music = sound
end

function playNext()
	local list = if context == "lobby" then A.Music.Lobby elseif context == "jam" then A.Music.Jam else nil
	if not settings.musicOn or settings.muted or not list then
		if music then
			fadeOut(music)
			music = nil
		end
		musicList = nil
		return
	end
	if music and musicList == list then
		return -- already playing the right list
	end
	if music then
		fadeOut(music)
		music = nil
	end
	musicList = list
	startTrack(list)
end

--------------------------------------------------------------------------------------------------
-- Ambience: the highway bed and impatient NPC horns
--------------------------------------------------------------------------------------------------

local bed: Sound? = nil

local function updateBed()
	local want = context ~= "lobby" and (onRoad or not A.TrafficBedOnRoadOnly)
	if want and not bed then
		bed = Sfx.loop("TrafficBed", SoundService, { volume = 0 })
	end
	if bed then
		TweenService:Create(bed, TweenInfo.new(2), { Volume = if want then Sfx.volume("TrafficBed") else 0 }):Play()
	end
end

local function hornLoop()
	local gap = A.CityHornGap
	while true do
		task.wait(gap[1] + math.random() * (gap[2] - gap[1]))
		local camera = workspace.CurrentCamera
		if onRoad and context ~= "lobby" and camera then
			local here = camera.Focus.Position
			local near = {}
			for _, model in CollectionService:GetTagged(NPC_TAG) do
				local root = if model:IsA("Model") then model.PrimaryPart else nil
				if root and (root.Position - here).Magnitude < A.CityHornRadius then
					table.insert(near, root)
				end
			end
			if #near > 0 then
				Sfx.play("CityHorns", near[math.random(1, #near)], { pitch = 0.92 + math.random() * 0.16, range = 220 })
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Clicks
--------------------------------------------------------------------------------------------------

local lastClick = 0

local function click()
	local now = os.clock()
	if now - lastClick < A.ClickGap then
		return
	end
	lastClick = now
	Sfx.play("Click")
end

local function hookButton(inst: Instance)
	-- Roblox's own touch controls (thumbstick, ContextActionService buttons) are held for driving.
	if inst:IsA("GuiButton") and not NO_CLICK[inst.Name] and not inst:FindFirstAncestor("ContextActionGui") and not inst:FindFirstAncestor("TouchGui") then
		inst.Activated:Connect(click)
	end
end

--------------------------------------------------------------------------------------------------
-- 🔊 SOUND panel
--------------------------------------------------------------------------------------------------

local function refreshPanel()
	if ui.tileIcon then
		ui.tileIcon.Text = if settings.muted then "🔇" else "🔊"
	end
	if not ui.panel then
		return
	end
	for _, row in ui.rows do
		local v = settings[row.key]
		row.fill.Size = UDim2.fromScale(v, 1)
		row.value.Text = math.floor(v * 100 + 0.5) .. "%"
	end
	ui.radio.Text = if settings.musicOn then "📻 RADIO ON" else "📻 RADIO OFF"
	ui.radio.BackgroundColor3 = if settings.musicOn then C.Good else C.Steel
	ui.mute.Text = if settings.muted then "🔇 MUTED" else "🔊 SOUND ON"
	ui.mute.BackgroundColor3 = if settings.muted then C.Rage else C.Cash
end

-- Any change by the player: from now on the saved-settings echo mustn't overwrite what they set.
local function changed()
	ui.touched = true
	applyVolumes()
	playNext()
	refreshPanel()
	scheduleSave()
end

local function slider(parent: Instance, spec, order: number)
	local row = UI.new("Frame", { Name = spec.key, BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 44), LayoutOrder = order, Parent = parent })
	UI.label({ Text = spec.icon .. "  " .. spec.label, TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.new(0.75, 0, 0, 18), Font = UI.BodyFont, Parent = row })
	local value = UI.label({ Text = "", TextXAlignment = Enum.TextXAlignment.Right, AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0.25, 0, 0, 18), TextColor3 = C.Muted, Parent = row })
	local track, fill = UI.bar({ Position = UDim2.fromOffset(0, 24), Size = UDim2.new(1, 0, 0, 14), Active = true, Parent = row }, C.Accent)
	local function setFrom(x: number)
		local f = math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
		settings[spec.key] = math.floor(f * 20 + 0.5) / 20 -- steps of 5%
		changed()
	end
	track.InputBegan:Connect(function(input)
		local t = input.UserInputType
		if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then
			return
		end
		setFrom(input.Position.X)
		local move, finish
		move = UserInputService.InputChanged:Connect(function(changedInput)
			if changedInput.UserInputType == Enum.UserInputType.MouseMovement or changedInput == input then
				setFrom(changedInput.Position.X)
			end
		end)
		finish = input:GetPropertyChangedSignal("UserInputState"):Connect(function()
			if input.UserInputState == Enum.UserInputState.End or input.UserInputState == Enum.UserInputState.Cancel then
				move:Disconnect()
				finish:Disconnect()
			end
		end)
	end)
	return { key = spec.key, fill = fill, value = value }
end

local function buildPanel()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRageSound",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 35, -- over the shop (25) and the lobby (30)
		Parent = player:WaitForChild("PlayerGui"),
	})
	local canvas = UI.canvas(gui)
	local backdrop = UI.backdrop(canvas, function()
		SoundController.close()
	end)
	local panel = UI.glass({
		Name = "SoundPanel",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(340, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		Visible = false,
		Parent = canvas,
	}, C.Accent)
	UI.padding(16).Parent = panel
	UI.list(Enum.FillDirection.Vertical, 8).Parent = panel
	UI.label({ Text = "🔊 SOUND", Font = UI.DisplayFont, TextColor3 = C.Accent, Size = UDim2.new(1, 0, 0, 30), LayoutOrder = 0, Parent = panel })
	ui.rows = {}
	for i, spec in SLIDERS do
		table.insert(ui.rows, slider(panel, spec, i))
	end
	local buttons = UI.new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 20, Parent = panel })
	UI.list(Enum.FillDirection.Horizontal, 8).Parent = buttons
	ui.radio = UI.button({ Name = "Radio", Text = "", Size = UDim2.new(0.5, -4, 1, 0), Parent = buttons })
	ui.radio.Activated:Connect(function()
		settings.musicOn = not settings.musicOn
		changed()
	end)
	ui.mute = UI.button({ Name = "Mute", Text = "", Size = UDim2.new(0.5, -4, 1, 0), Parent = buttons })
	ui.mute.Activated:Connect(function()
		settings.muted = not settings.muted
		changed()
	end)
	local hint = if UI.isTouch then "Music: Roblox-licensed APM tracks" else "K mutes the game  •  Music: Roblox-licensed APM tracks"
	UI.label({ Text = hint, Font = UI.LightFont, TextColor3 = C.Muted, Size = UDim2.new(1, 0, 0, 14), LayoutOrder = 25, Parent = panel })
	local close = UI.button({ Name = "Close", Text = "DONE", BackgroundColor3 = C.Blue, Size = UDim2.new(1, 0, 0, 40), LayoutOrder = 30, Parent = panel })
	close.Activated:Connect(function()
		SoundController.close()
	end)
	ui.panel, ui.backdrop = panel, backdrop
	refreshPanel()
end

function SoundController.open()
	if not ui.panel then
		buildPanel()
	end
	refreshPanel()
	UI.openModal(ui.panel, ui.backdrop)
end

function SoundController.close()
	if ui.panel then
		UI.closeModal(ui.panel, ui.backdrop)
	end
end

function SoundController.toggle()
	if ui.panel and ui.panel.Visible then
		SoundController.close()
	else
		SoundController.open()
	end
end

-- A SOUND tile in the host game's menu bar (its UIGridLayout lays it out). Without the host HUD,
-- a small button of our own under the wallet.
local function addTile()
	local hud = player:WaitForChild("PlayerGui"):WaitForChild("RoadRageHUD", 20)
	local dock = hud and hud:FindFirstChild("Dock", true)
	local button
	if dock and dock:FindFirstChildOfClass("UIGridLayout") then
		local size = UI.Hud.menu.tile
		button = UI.button({ Name = "SOUND", Text = "", BackgroundColor3 = C.Steel, LayoutOrder = 50, Parent = dock })
		UI.dressTile(button, size, "🔊", "SOUND", if A.MuteKey then A.MuteKey.Name else nil)
	else
		local gui = UI.new("ScreenGui", { Name = "RoadRageSoundButton", ResetOnSpawn = false, DisplayOrder = 29, Parent = player:WaitForChild("PlayerGui") })
		local canvas = UI.canvas(gui)
		local w = UI.Hud.wallet
		button = UI.button({
			Name = "SOUND",
			Text = "",
			Position = UDim2.fromOffset(UI.Hud.margin, w.position.Y.Offset + w.height + 8),
			BackgroundColor3 = C.Steel,
			Parent = canvas,
		})
		UI.dressTile(button, 48, "🔊", "SOUND")
	end
	ui.tileIcon = button:FindFirstChild("Icon")
	button.Activated:Connect(SoundController.toggle)
	refreshPanel()
end

--------------------------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------------------------

local function onEvent(map: { [string]: string }?, kind: any)
	if typeof(kind) ~= "string" or not map then
		return
	end
	local key = map[kind]
	if key then
		Sfx.play(key)
	end
end

function SoundController.start()
	if not A.Enabled then
		return
	end
	task.spawn(function()
		local folder = Sfx.waitForGroups(15)
		if folder then
			for _, name in Sfx.GROUPS do
				local group = folder:FindFirstChild(name)
				if group and group:IsA("SoundGroup") then
					groups[name] = group
				end
			end
		end
		-- Sounds made before the groups reached this device (the rain loop starts early) join theirs now.
		local byId = {}
		for key, value in Config.Sounds :: any do
			if type(value) == "string" and value ~= "" then
				byId[value] = Sfx.groupFor(key)
			end
		end
		for _, inst in SoundService:GetDescendants() do
			if inst:IsA("Sound") and not inst.SoundGroup and byId[inst.SoundId] then
				inst.SoundGroup = groups[byId[inst.SoundId]]
			end
		end
		if not ui.touched then
			readSaved()
		end
		applyVolumes()
		updateBed()
	end)
	player:GetAttributeChangedSignal(ATTRIBUTE):Connect(function()
		-- The saved settings arrive a moment after joining; after that the panel is the source.
		if not ui.touched then
			readSaved()
			applyVolumes()
			playNext()
			refreshPanel()
		end
	end)

	local on = A.On or {}
	Remotes.event("Effect").OnClientEvent:Connect(function(kind)
		onEvent(on.Effect, kind)
	end)
	Remotes.event("JamEvent").OnClientEvent:Connect(function(kind)
		onEvent(on.JamEvent, kind)
	end)
	Remotes.event("LobbyEvent").OnClientEvent:Connect(function(kind)
		onEvent(on.LobbyEvent, kind)
	end)
	Remotes.event("RideEvent").OnClientEvent:Connect(function(kind)
		onEvent(on.RideEvent, kind)
	end)
	Remotes.event("Customize").OnClientEvent:Connect(function(kind, ok)
		if kind == "result" then
			Sfx.play(if ok == true then "Buy" else "Error")
		end
	end)

	Remotes.event("State").OnClientEvent:Connect(function(packet)
		if type(packet) ~= "table" then
			return
		end
		local lobby = type(packet.lobby) == "table" and packet.lobby.inLobby == true
		local newContext = if lobby then "lobby" else "jam"
		local newRaging = packet.raging == true
		local newRoad = packet.onRoad == true
		if newContext ~= context or newRoad ~= onRoad then
			context, onRoad = newContext, newRoad
			playNext()
			updateBed()
		end
		if newRaging ~= raging then
			raging = newRaging
			applyVolumes()
		end
	end)

	-- Clicks for every button, now and later.
	local playerGui = player:WaitForChild("PlayerGui")
	for _, inst in playerGui:GetDescendants() do
		hookButton(inst)
	end
	playerGui.DescendantAdded:Connect(hookButton)

	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and A.MuteKey and input.KeyCode == A.MuteKey then
			settings.muted = not settings.muted
			changed()
		end
	end)

	task.spawn(addTile)
	task.spawn(hornLoop)
end

return SoundController
