--[[
	PhoneController: the in-car phone's shell (brief: docs/PHONE_AND_FIRST_PERSON.md, section 2).

	The rule that defines it: no driving penalty. Opening the phone never changes handling, speed or
	input. It binds no actions (only listens for its own key, like InputController) and never touches
	the mouse. The one exception is typing: while one of HonkGram's text boxes (Phone/Composer: a
	caption or a comment) has focus, it binds W A S D and the arrows at a priority above the host's
	driving keys and sinks them, so letters go into the box and a key held as typing starts can't
	stay stuck "held" for the host; the binding goes as soon as the box lets go (Enter, a tap away,
	Config.Phone.Text.TypeIdleSeconds without a keystroke, or the phone closing).
	The camera moves to first person while it's open (FirstPersonController.request("phone"),
	Config.FirstPerson.WithPhone), GTA-style: a view only, with a 3D hand under this 2D phone
	(Phone.frameRect tells it where), and no handling change. In first person the hand can hold a 3D
	handset with this very UI on its screen (Controllers/HeldPhone, Config.FirstPerson.PhoneModel):
	Phone.mount moves the phone's Frame into HeldPhone's SurfaceGui and back, never a copy, so every
	connection and ref stays; an invisible stand-in keeps frameRect on the screen rect meanwhile. It takes the gamepad's UI selection only when it was opened
	with the gamepad's button, and gives it back when it closes. It sits in a corner
	(UI.Hud.phone: bottom left on computers, over the menu column on phones) and never covers the road
	ahead. The only cost is split attention, which is the skill.

	What's here
	  - The 📱 button (UI.Hud.phone.button), P on a keyboard, LB on a gamepad (Config.Phone). While a
	    "📸 Post this?" pops up beside the closed phone, LB posts it (the popup says so).
	  - The phone: a status bar with the game clock (WorldClock), the home screen of app icons
	    (PhoneCatalog.Apps), each app's screen and the home bar. The Feed (Controllers/Phone/Feed), the
	    Camera (Phone/Camera), Texts (Controllers/Phone/Texts: private chats that Roblox's TextChannelWindow draws, so an open
	    chat also holds the driving keys through Composer) and the 🕹️ Arcade (Phone/Arcade: skill games
	    that pay Bolts, Config.Arcade) work; the other apps show "coming soon".
	  - While the phone is closed: the "📸 Post this?" draft pops up where the phone would be (one tap
	    posts it), notifications show as small banners there, and the button shakes and shows an
	    unread badge. On a phone screen a banner never stacks under the draft (it would reach the
	    revenge pill): it goes to the HUD's toast instead.
	  - Hidden in the party lobby. On computers it moves up above RideController's ride card while
	    that's showing, so the two never overlap.

	Network: PhoneEvent (server -> here -> Feed.handle, or Texts.handle for kind "texts") and
	PhoneAction intents (Feed, Texts). Chat messages never use them: they're TextChatService's. Opening and
	closing sends PhoneAction "up" (true / false) so everyone's DriverAvatarController can put a
	phone in your avatar's hand (PhoneService sets the Player attribute PhoneUp). It's re-sent when the
	attribute disagrees (a dropped message, a respawn) and refreshed while open
	(Config.DriverAvatar.UpResendSeconds / UpRefreshSeconds), never faster than UpPerSecond.
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))
local UI = require(script.Parent:WaitForChild("UI"))
local Sfx = require(Shared:WaitForChild("Sfx"))
local Feed = require(script.Parent:WaitForChild("Phone"):WaitForChild("Feed"))
local Camera = require(script.Parent:WaitForChild("Phone"):WaitForChild("Camera"))
local Texts = require(script.Parent:WaitForChild("Phone"):WaitForChild("Texts"))
local Arcade = require(script.Parent:WaitForChild("Phone"):WaitForChild("Arcade"))

local Phone = {}

local player = Players.LocalPlayer
local C = UI.Colors
local PC = Config.Phone
local SLOT = UI.Hud.phone
local COMPACT = SLOT.compact
local BEZEL = if COMPACT then 5 else 7
local STATUS_HEIGHT = if COMPACT then 14 else 18
local HOME_BAR = if COMPACT then 12 else 16
local ARCADE_ON = Config.Arcade.Enabled == true
-- How near the face the phone is held (Config.Phone.HoldZoom): the phone and its stand-in sit in a
-- frame with a UIScale of this (refs.hold), so the flat phone is drawn bigger and frameRect, which
-- HeldPhone's handset and first person's hand cover, grows with it. The phone's own design pixels
-- (SLOT.panel.size, what HeldPhone's canvas is made from) don't change.
local ZOOM = math.clamp(tonumber(if COMPACT then PC.HoldZoomTouch else PC.HoldZoom) or 1, 1, 1.5)

local controllers = nil
local refs = {}
local isOpen = false
local app = "Home" -- the screen showing: "Home", or an app id from PhoneCatalog.Apps
local lift = 0 -- design pixels the phone is raised by (above the ride card)
local unread = 0
local textsUnread = 0 -- unread chat messages (Texts counts them from TextChatService, names only)
local bannerQueue = {}
local bannerBusy = false
local bannerToken = 0 -- bumped when the banners are cleared, so an old banner's timer doesn't start the next
local upSent = false -- the phone state last sent as PhoneAction "up"
local upSentAt = -math.huge
local mountedIn = nil -- HeldPhone's holder while the phone's UI is on the 3D handset (Phone.mount)
local gamepadOpen = false -- opened with the gamepad's button (HeldPhone keeps it flat then)

--------------------------------------------------------------------------------------------------
-- Small pieces
--------------------------------------------------------------------------------------------------

local function clockText(): string
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	local hours
	if typeof(epoch) == "number" then
		hours = WorldClock.at(workspace:GetServerTimeNow(), epoch)
	else
		local now = os.date("*t")
		hours = now.hour + now.min / 60
	end
	local h = math.floor(hours) % 24
	local m = math.floor((hours - math.floor(hours)) * 60)
	return string.format("%d:%02d", (h - 1) % 12 + 1, m)
end

local function phaseText(): string
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	if typeof(epoch) ~= "number" then
		return ""
	end
	local _, index = WorldClock.at(workspace:GetServerTimeNow(), epoch)
	local phase = Config.World.DayCycle[index]
	return if phase then phase.emoji .. " " .. phase.name else ""
end

local function offsetBy(position: UDim2, dy: number): UDim2
	return UDim2.new(position.X.Scale, position.X.Offset, position.Y.Scale, position.Y.Offset - dy)
end

-- A slot position for a child of refs.hold: its UIScale multiplies offsets too, so they are divided
-- first and the phone's corner stays where UI.Hud.phone puts it.
local function held(position: UDim2): UDim2
	return UDim2.new(position.X.Scale, position.X.Offset / ZOOM, position.Y.Scale, position.Y.Offset / ZOOM)
end

local function hudToast(text: string)
	local hud = controllers and controllers.HudController
	if hud and hud.toast then
		hud.toast(text)
	end
end

-- The red count on the 📱 button and the Feed icon ("📸" while a draft is waiting).
local function refreshBadges()
	local feed = if Feed.hasDraft() then "📸" elseif unread > 0 then tostring(math.min(unread, 99)) else ""
	local total = unread + textsUnread
	local text = if Feed.hasDraft() then "📸" elseif total > 0 then tostring(math.min(total, 99)) else ""
	refs.badge.Text = text
	refs.badge.Visible = text ~= "" and not isOpen
	if refs.feedBadge then
		refs.feedBadge.Text = feed
		refs.feedBadge.Visible = feed ~= ""
	end
	if refs.textsBadge then
		refs.textsBadge.Text = tostring(math.min(textsUnread, 99))
		refs.textsBadge.Visible = textsUnread > 0
	end
end

-- A little shake of the button: something happened on the phone.
local function buzz()
	local button = refs.button
	task.spawn(function()
		for _, angle in { -10, 9, -7, 5, 0 } do
			TweenService:Create(button, TweenInfo.new(0.06), { Rotation = angle }):Play()
			task.wait(0.06)
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Banners and the draft popup (while the phone is closed)
--------------------------------------------------------------------------------------------------

-- The new-player coach cards are up (TutorialController, set on this device only): banners queue and
-- the "Post this?" popup waits until they're done (playtest 2026-12-10: the first minute was a pile-up).
local function tutorialOn(): boolean
	return player:GetAttribute("RoadRageTutorialOn") == true
end

local function nextBanner()
	if bannerBusy or #bannerQueue == 0 or isOpen or tutorialOn() then
		return
	end
	bannerBusy = true
	local token = bannerToken
	local text = table.remove(bannerQueue, 1)
	local banner = UI.label({
		Name = "Banner",
		Text = text,
		TextScaled = false,
		TextWrapped = true,
		TextSize = if COMPACT then 12 else 14,
		Font = UI.BodyFont,
		TextXAlignment = Enum.TextXAlignment.Left,
		BackgroundColor3 = C.Panel,
		BackgroundTransparency = 0.05,
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		LayoutOrder = 1,
		Parent = refs.popup,
	})
	UI.corner(UI.Radius.M).Parent = banner
	UI.padding(8, 10).Parent = banner
	UI.stroke(C.Good, 1.5, 0.3).Parent = banner
	UI.pop(banner, 0.9)
	buzz()
	task.delay(PC.BannerSeconds, function()
		banner:Destroy()
		if token == bannerToken then
			bannerBusy = false
			nextBanner()
		end
	end)
end

-- Opening the phone drops the banners: they'd draw over it, and the 🔔 list has them all anyway.
local function clearBanners()
	bannerToken += 1
	bannerBusy = false
	table.clear(bannerQueue)
	for _, child in refs.popup:GetChildren() do
		if child.Name == "Banner" then
			child:Destroy()
		end
	end
end

-- A notification while the phone is closed, or a short toast inside it while it's open.
local function banner(text: string)
	if isOpen then
		local toast = refs.toast
		toast.Text = text
		toast.Visible = true
		UI.pop(toast, 0.9)
		local id = (refs.toastId or 0) + 1
		refs.toastId = id
		task.delay(PC.ToastSeconds, function()
			if refs.toastId == id then
				toast.Visible = false
			end
		end)
		return
	end
	if COMPACT and refs.popup:FindFirstChild("Draft") and not tutorialOn() then
		-- A phone screen: under the draft, a banner would reach the revenge pill.
		hudToast(text)
		buzz()
		return
	end
	if #bannerQueue >= PC.BannersQueued then
		table.remove(bannerQueue, 1) -- a flood: only the latest few matter
	end
	table.insert(bannerQueue, text)
	nextBanner()
end

local function refreshPopup()
	if isOpen or not refs.gui.Enabled or tutorialOn() then
		Feed.clearPopup(refs.popup)
	elseif Feed.hasDraft() and not refs.popup:FindFirstChild("Draft") then
		if Feed.renderPopup(refs.popup, SLOT.panel.size.X) then
			local card = refs.popup:FindFirstChild("Draft")
			if card then
				UI.pop(card, 0.85)
			end
			buzz()
		end
	elseif not Feed.hasDraft() then
		Feed.clearPopup(refs.popup)
	end
	refreshBadges()
end

--------------------------------------------------------------------------------------------------
-- Screens
--------------------------------------------------------------------------------------------------

local function showScreen(which: string)
	app = which
	refs.home.Visible = which == "Home"
	refs.feed.Visible = which == "Feed"
	refs.texts.Visible = which == "Texts"
	refs.camera.Visible = which == "Camera"
	local arcade = which == "Arcade" and ARCADE_ON -- switched off, its icon opens "coming soon"
	refs.arcade.Visible = arcade
	refs.soon.Visible = which ~= "Home" and which ~= "Feed" and which ~= "Texts" and which ~= "Camera" and not arcade
	if which == "Feed" and isOpen then
		Feed.show()
	else
		Feed.hide()
	end
	if which == "Camera" and isOpen then
		Camera.show()
	else
		Camera.hide()
	end
	if which == "Texts" and isOpen then
		Texts.show()
	else
		Texts.hide() -- an open chat gives the driving keys back
	end
	if arcade and isOpen then
		Arcade.show()
	else
		Arcade.hide() -- a run in progress ends and is scored as it stands
	end
	if refs.soon.Visible then
		for _, entry in PhoneCatalog.Apps do
			if entry.id == which then
				refs.soonIcon.Text = entry.emoji
				refs.soonName.Text = entry.name
				refs.soonBlurb.Text = entry.blurb
			end
		end
	end
end

local function buildHome(area: Frame, width: number)
	local home = UI.new("Frame", { Name = "Home", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = area })
	local gridTop = 0
	if not COMPACT then
		-- A lock-screen clock: the game's own time of day.
		refs.bigClock = UI.label({
			Text = clockText(),
			Font = UI.DisplayFont,
			TextScaled = false,
			TextSize = 40,
			Size = UDim2.new(1, 0, 0, 44),
			Position = UDim2.fromOffset(0, 6),
			Parent = home,
		})
		refs.phase = UI.label({
			Text = phaseText(),
			TextScaled = false,
			TextSize = 13,
			Font = UI.BodyFont,
			TextColor3 = C.Muted,
			Size = UDim2.new(1, 0, 0, 16),
			Position = UDim2.fromOffset(0, 50),
			Parent = home,
		})
		gridTop = 80
	end
	-- Three columns on computers until a fourth row wouldn't fit under the clock, then four.
	local columns = if COMPACT then 5 elseif #PhoneCatalog.Apps > 9 then 4 else 3
	local gap = if COMPACT then 4 elseif columns == 4 then 8 else 10
	local cell = math.floor((width - gap * (columns - 1)) / columns)
	local nameHeight = if COMPACT then 11 else 15
	local grid = UI.new("Frame", {
		Name = "Apps",
		Position = UDim2.fromOffset(0, gridTop),
		Size = UDim2.new(1, 0, 1, -gridTop),
		BackgroundTransparency = 1,
		Parent = home,
	}, {
		UI.new("UIGridLayout", {
			CellSize = UDim2.fromOffset(cell, cell + nameHeight),
			CellPadding = UDim2.fromOffset(gap, gap),
			SortOrder = Enum.SortOrder.LayoutOrder,
			HorizontalAlignment = Enum.HorizontalAlignment.Center,
		}),
	})
	for order, entry in PhoneCatalog.Apps do
		if entry.id == "Ride" and not Config.Ride.Enabled then
			continue -- riding along is switched off (Config.Ride.Enabled): no tile for it
		end
		local slot = UI.new("Frame", { Name = entry.id, BackgroundTransparency = 1, LayoutOrder = order, Parent = grid })
		local icon = UI.button({
			Name = "Icon",
			Text = "",
			Size = UDim2.fromOffset(cell, cell),
			BackgroundColor3 = if entry.ready then entry.color else UI.darken(entry.color, 0.35),
			Parent = slot,
		})
		icon:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, math.floor(cell * 0.26))
		UI.label({
			Text = entry.emoji,
			Size = UDim2.fromScale(0.62, 0.62),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			TextTransparency = if entry.ready then 0 else 0.3,
			Parent = icon,
		})
		UI.label({
			Text = entry.name,
			TextScaled = false,
			TextSize = if COMPACT then 9 elseif columns == 4 then 11 else 12,
			Font = UI.BodyFont,
			TextColor3 = if entry.ready then C.Text else C.Muted,
			TextTruncate = Enum.TextTruncate.AtEnd,
			-- As wide as the icon plus the gaps beside it, so "HonkGram" fits under a small icon.
			Position = UDim2.fromOffset(-math.floor(gap / 2), cell),
			Size = UDim2.new(1, gap, 0, nameHeight),
			Parent = slot,
		})
		if entry.id == "Feed" or entry.id == "Texts" then
			local chip = UI.chip({
				Text = "",
				BackgroundColor3 = C.Rage,
				BackgroundTransparency = 0,
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.new(1, 4, 0, -4),
				TextSize = if COMPACT then 9 else 11,
				Size = UDim2.fromOffset(0, if COMPACT then 14 else 18),
				Visible = false,
				ZIndex = 3,
				Parent = icon,
			})
			if entry.id == "Feed" then
				refs.feedBadge = chip
			else
				refs.textsBadge = chip
			end
		end
		icon.Activated:Connect(function()
			showScreen(entry.id)
		end)
	end
	return home
end

local function buildComingSoon(area: Frame)
	local soon = UI.new("Frame", { Name = "ComingSoon", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = area })
	local back = UI.button({
		Text = "‹ Home",
		TextScaled = false,
		TextSize = if COMPACT then 11 else 13,
		Size = UDim2.fromOffset(if COMPACT then 56 else 70, if COMPACT then 20 else 24),
		BackgroundColor3 = C.Steel,
		Parent = soon,
	})
	back.Activated:Connect(function()
		showScreen("Home")
	end)
	refs.soonIcon = UI.label({
		Text = "",
		Size = UDim2.fromOffset(if COMPACT then 44 else 72, if COMPACT then 44 else 72),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, if COMPACT then 24 else 60),
		Parent = soon,
	})
	refs.soonName = UI.label({
		Text = "",
		Font = UI.DisplayFont,
		TextScaled = false,
		TextSize = if COMPACT then 16 else 24,
		Size = UDim2.new(1, 0, 0, if COMPACT then 18 else 28),
		Position = UDim2.fromOffset(0, if COMPACT then 70 else 140),
		Parent = soon,
	})
	refs.soonBlurb = UI.label({
		Text = "",
		TextScaled = false,
		TextWrapped = true,
		TextSize = if COMPACT then 11 else 14,
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		Size = UDim2.new(1, -12, 0, if COMPACT then 28 else 40),
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, if COMPACT then 90 else 172),
		Parent = soon,
	})
	UI.chip({
		Text = "🚧 Coming soon",
		TextSize = if COMPACT then 11 else 13,
		BackgroundColor3 = C.Accent,
		BackgroundTransparency = 0,
		TextColor3 = C.Ink,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, if COMPACT then 122 else 222),
		Size = UDim2.fromOffset(0, if COMPACT then 18 else 24),
		Parent = soon,
	})
	return soon
end

--------------------------------------------------------------------------------------------------
-- Open / close
--------------------------------------------------------------------------------------------------

function Phone.isOpen(): boolean
	return isOpen
end

-- The open phone's rect in viewport pixels (what Camera:ViewportPointToRay takes), or nil while it's
-- closed or hidden. FirstPersonController puts the hand holding it just under its bottom edge.
function Phone.frameRect(): Rect?
	local phone = refs.phone
	if not isOpen or not phone or not phone.Visible or not refs.gui or not refs.gui.Enabled then
		return nil
	end
	-- On the 3D handset its AbsolutePosition is in canvas pixels: measure the stand-in left in its spot.
	local measured = if mountedIn then refs.slot else phone
	local position, size = measured.AbsolutePosition, measured.AbsoluteSize
	if size.X <= 0 or size.Y <= 0 then
		return nil
	end
	if not refs.gui.IgnoreGuiInset then
		position += (GuiService:GetGuiInset()) -- the top-left inset only: AbsolutePosition starts under it
	end
	return Rect.new(position, position + size)
end

-- For HeldPhone (the 3D handset in first person): the phone's device Frame, the screen showing
-- ("Home" or an app id), and whether it was opened with the gamepad's button.
function Phone.frame(): Frame?
	return refs.phone
end

function Phone.screen(): string
	return app
end

function Phone.openedWithGamepad(): boolean
	return isOpen and gamepadOpen
end

-- Moves the phone's UI into `holder` (a Frame in HeldPhone's SurfaceGui, sized like the phone) or,
-- with nil, back to its corner of the screen. Only the parent and placement change: never a copy or
-- a Destroy, so every connection, ref and open app survives. Clears the gamepad's selection first if
-- it was inside (selection doesn't reach SurfaceGuis). Returns true when it's where it was asked to be.
function Phone.mount(holder: GuiObject?): boolean
	local phone = refs.phone
	if not phone then
		return false
	end
	if holder == mountedIn then
		return true
	end
	local selected = GuiService.SelectedObject
	if selected and selected:IsDescendantOf(phone) then
		GuiService.SelectedObject = nil
	end
	local p = SLOT.panel
	phone.AnchorPoint = p.anchor -- kept, so UI.pop still grows it from the same corner
	if holder then
		phone.Position = UDim2.fromScale(p.anchor.X, p.anchor.Y)
		phone.Parent = holder
	else
		phone.Position = held(offsetBy(p.position, lift))
		phone.Parent = refs.hold
	end
	mountedIn = holder
	return true
end

-- Tells the server the phone is up or down (for everyone's view of your avatar) when that changed,
-- when the PhoneUp attribute still disagrees after a while, and now and then while it's open.
local function sendUp()
	local DA = Config.DriverAvatar
	if not DA or not DA.Enabled then
		return
	end
	local want = isOpen
	local now = os.clock()
	local shown = player:GetAttribute("PhoneUp") == true
	local due = want ~= upSent
		or (want ~= shown and now - upSentAt >= DA.UpResendSeconds)
		or (want and now - upSentAt >= DA.UpRefreshSeconds)
	if due and now - upSentAt >= 1 / math.max(DA.UpPerSecond, 0.1) then
		upSent, upSentAt = want, now
		Remotes.event("PhoneAction"):FireServer("up", want)
	end
end

-- The camera goes into the driver's seat while the phone is open (a view only).
local function firstPerson(on: boolean)
	local view = controllers and controllers.FirstPersonController
	if Config.FirstPerson and Config.FirstPerson.WithPhone and view and view.request then
		view.request("phone", on)
	end
end

-- `gamepad`: opened with the gamepad's button, so the gamepad gets the phone's UI selection (its
-- buttons are otherwise out of reach). Nothing else here ever takes the selection.
function Phone.open(which: string?, gamepad: boolean?)
	if not refs.gui or not refs.gui.Enabled then
		return
	end
	gamepadOpen = (isOpen and gamepadOpen) or gamepad == true
	if not isOpen then
		Sfx.play("PhoneOpen") -- the side-button click as it comes up (in the player's interface volume)
	end
	isOpen = true
	firstPerson(true)
	sendUp()
	clearBanners()
	refs.phone.Visible = true
	UI.pop(refs.phone, 0.9)
	-- A waiting draft opens straight on the Feed, where it's pinned on top.
	showScreen(which or (if Feed.hasDraft() then "Feed" else app))
	refreshPopup()
	if gamepad then
		local feedSlot = refs.home:FindFirstChild("Feed", true)
		local target = if app == "Feed" then Feed.firstButton() else feedSlot and feedSlot:FindFirstChild("Icon")
		if target then
			GuiService.SelectedObject = target
		end
	end
end

function Phone.close()
	isOpen = false
	firstPerson(false)
	sendUp()
	if refs.phone then
		local selected = GuiService.SelectedObject
		if selected and selected:IsDescendantOf(refs.phone) then
			GuiService.SelectedObject = nil -- give the gamepad back
		end
		refs.phone.Visible = false
		refs.toast.Visible = false
		Feed.hide()
		Camera.hide()
		Texts.hide()
		Arcade.hide()
		refreshPopup()
	end
end

function Phone.toggle(gamepad: boolean?)
	if isOpen then
		-- Only a close the player asked for clicks: the lobby putting the phone away stays silent.
		Sfx.play("PhoneClose")
		Phone.close()
	else
		Phone.open(nil, gamepad)
	end
end

--------------------------------------------------------------------------------------------------
-- Build
--------------------------------------------------------------------------------------------------

local function build()
	local gui = UI.new("ScreenGui", {
		Name = "RoadRagePhone",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 6, -- over the HUD and the splash overlay (5), under the shop (25) and the lobby (30)
		Parent = player:WaitForChild("PlayerGui"),
	})
	refs.gui = gui
	local root = UI.canvas(gui, "PhoneCanvas")
	refs.root = root
	refs.canvasScale = root:FindFirstChild("ScreenScale")

	-- The 📱 button
	local b = SLOT.button
	local action = UI.actionButton({
		name = "PhoneButton",
		icon = "📱",
		caption = if COMPACT then "" else "PHONE",
		key = PC.Key.Name,
		size = b.size,
		anchor = b.anchor,
		position = b.position,
		color = C.Steel,
		parent = root,
	})
	refs.button = action.button
	if COMPACT then
		action.icon.Size = UDim2.fromScale(0.72, 0.72)
		action.icon.Position = UDim2.fromScale(0.5, 0.14)
	end
	action.button.Activated:Connect(function()
		Phone.toggle()
	end)
	refs.badge = UI.chip({
		Name = "Badge",
		Text = "",
		BackgroundColor3 = C.Rage,
		BackgroundTransparency = 0,
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(0, -4, 0, -4),
		Size = UDim2.fromOffset(0, if COMPACT then 14 else 18),
		TextSize = if COMPACT then 9 else 11,
		Visible = false,
		ZIndex = 4,
		Parent = action.button,
	})

	-- The phone
	local p = SLOT.panel
	-- Laid out at (canvas / ZOOM) and drawn at ZOOM from the phone's corner, so it fills the canvas
	-- (like UI.canvas itself). See-through and not Active: it takes no input.
	local hold = UI.new("Frame", {
		Name = "PhoneHold",
		AnchorPoint = p.anchor,
		Position = UDim2.fromScale(p.anchor.X, p.anchor.Y),
		Size = UDim2.fromScale(1 / ZOOM, 1 / ZOOM),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		Parent = root,
	}, { UI.new("UIScale", { Name = "HoldZoom", Scale = ZOOM }) })
	refs.hold = hold
	local phone = UI.new("Frame", {
		Name = "Phone",
		Size = UDim2.fromOffset(p.size.X, p.size.Y),
		AnchorPoint = p.anchor,
		Position = held(p.position),
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		Visible = false,
		Parent = hold,
	}, { UI.corner(UI.Radius.XL + 4) })
	UI.stroke(C.Steel, 3, 0).Parent = phone
	refs.phone = phone
	-- The phone's spot while its UI is on HeldPhone's 3D handset (frameRect measures this then). Empty
	-- and see-through, not Active: it takes no input, like the full-screen canvas it sits on.
	refs.slot = UI.new("Frame", {
		Name = "PhoneSlot",
		Size = UDim2.fromOffset(p.size.X, p.size.Y),
		AnchorPoint = p.anchor,
		Position = held(p.position),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Active = false,
		Parent = hold,
	})
	local screen = UI.new("Frame", {
		Name = "Screen",
		Position = UDim2.fromOffset(BEZEL, BEZEL),
		Size = UDim2.new(1, -2 * BEZEL, 1, -2 * BEZEL),
		-- White under the gradient: a UIGradient multiplies the background colour, so the gradient's
		-- own colours are what shows.
		BackgroundColor3 = Color3.new(1, 1, 1),
		BorderSizePixel = 0,
		ClipsDescendants = true,
		Parent = phone,
	}, { UI.corner(UI.Radius.L), UI.gradient(UI.lighten(C.Panel, 0.08), UI.darken(C.Panel, 0.25)) })

	-- Status bar: the game clock, a notch, and a close button for touch screens.
	local status = UI.new("Frame", { Name = "Status", Size = UDim2.new(1, 0, 0, STATUS_HEIGHT), BackgroundTransparency = 1, Parent = screen })
	refs.clock = UI.label({
		Text = clockText(),
		TextScaled = false,
		TextSize = if COMPACT then 10 else 12,
		Font = UI.Font,
		TextXAlignment = Enum.TextXAlignment.Left,
		Position = UDim2.fromOffset(10, 0),
		Size = UDim2.new(0.35, 0, 1, 0),
		Parent = status,
	})
	UI.new("Frame", {
		Name = "Notch",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 2),
		Size = UDim2.fromOffset(if COMPACT then 44 else 64, STATUS_HEIGHT - 6),
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		Parent = status,
	}, { UI.round() })
	UI.label({
		Text = "📶🔋",
		TextScaled = false,
		TextSize = if COMPACT then 9 else 11,
		TextXAlignment = Enum.TextXAlignment.Right,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -(STATUS_HEIGHT + 8), 0, 0),
		Size = UDim2.new(0.3, 0, 1, 0),
		Parent = status,
	})
	local close = UI.new("TextButton", {
		Name = "Close",
		Text = "X", -- not ✕: Roblox fonts have no glyph for it
		Font = UI.Font,
		TextSize = if COMPACT then 11 else 13,
		TextColor3 = C.Muted,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -4, 0, 0),
		Size = UDim2.fromOffset(STATUS_HEIGHT + 2, STATUS_HEIGHT),
		Parent = status,
	})
	close.Activated:Connect(Phone.close)

	-- The app area between the status bar and the home bar.
	local padding = if COMPACT then 5 else 7
	local area = UI.new("Frame", {
		Name = "Apps",
		Position = UDim2.fromOffset(padding, STATUS_HEIGHT + 2),
		Size = UDim2.new(1, -2 * padding, 1, -(STATUS_HEIGHT + 2 + HOME_BAR)),
		BackgroundTransparency = 1,
		Parent = screen,
	})
	local areaWidth = p.size.X - 2 * BEZEL - 2 * padding
	refs.home = buildHome(area, areaWidth)
	refs.feed = UI.new("Frame", { Name = "Feed", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = area })
	refs.texts = UI.new("Frame", { Name = "Texts", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = area })
	refs.soon = buildComingSoon(area)
	-- 📷 The Camera app (Phone/Camera): snap the jam, then the draft opens on the Feed to add text.
	refs.camera = UI.new("Frame", { Name = "Camera", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = area })
	Camera.build(refs.camera, areaWidth, p.size.Y - 2 * BEZEL - (STATUS_HEIGHT + 2 + HOME_BAR), { compact = COMPACT })
	-- 🕹️ The Arcade (Phone/Arcade): built below, once the in-phone toast exists.
	refs.arcade = UI.new("Frame", { Name = "Arcade", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = area })

	-- Home bar: back to the home screen.
	local homeBar = UI.new("TextButton", {
		Name = "HomeBar",
		Text = "",
		AutoButtonColor = false,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.fromScale(0.5, 1),
		Size = UDim2.new(0.6, 0, 0, HOME_BAR),
		Parent = screen,
	})
	UI.new("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.new(0.6, 0, 0, 4),
		BackgroundColor3 = C.Muted,
		BorderSizePixel = 0,
		Parent = homeBar,
	}, { UI.round() })
	homeBar.Activated:Connect(function()
		showScreen("Home")
	end)

	-- A toast inside the phone (notices, and notifications while it's open).
	refs.toast = UI.chip({
		Name = "Toast",
		Text = "",
		TextWrapped = true,
		TextSize = if COMPACT then 10 else 12,
		Font = UI.BodyFont,
		BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.05,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, STATUS_HEIGHT + 4),
		Size = UDim2.fromOffset(0, 0),
		AutomaticSize = Enum.AutomaticSize.XY,
		Visible = false,
		ZIndex = 10,
		Parent = screen,
	})
	UI.new("UISizeConstraint", { MaxSize = Vector2.new(areaWidth, math.huge), Parent = refs.toast })

	-- Where the draft and banners pop up while the phone is closed: the phone's own spot.
	refs.popup = UI.new("Frame", {
		Name = "Popup",
		AnchorPoint = p.anchor,
		Position = p.position,
		Size = UDim2.fromOffset(p.size.X, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Parent = root,
	}, { UI.list(Enum.FillDirection.Vertical, 6, { VerticalAlignment = Enum.VerticalAlignment.Bottom }) })

	local function toast(text: string)
		if isOpen then
			banner(text)
		else
			hudToast(text)
		end
	end
	Feed.build(refs.feed, areaWidth, {
		compact = COMPACT,
		draftChanged = refreshPopup,
		badge = function(count: number)
			unread = count
			refreshBadges()
		end,
		banner = banner,
		toast = toast,
		-- A comment's "↩️ Text": a private chat with its writer in Texts (never a reply under it).
		openTexts = function(userId: number, postId: number?)
			Phone.open("Texts")
			Texts.openWith(userId, postId)
		end,
	})
	Texts.build(refs.texts, areaWidth, {
		compact = COMPACT,
		badge = function(count: number)
			textsUnread = count
			refreshBadges()
		end,
		banner = banner,
		toast = toast,
	})
	if ARCADE_ON then
		Arcade.build(refs.arcade, areaWidth, p.size.Y - 2 * BEZEL - (STATUS_HEIGHT + 2 + HOME_BAR), { compact = COMPACT, toast = toast })
	end
end

-- Every few tenths of a second: hide in the party lobby, keep clear of the ride card, tick the clock.
local function watch()
	local baseButton, basePanel = SLOT.button.position, SLOT.panel.position
	while true do
		local state = controllers.HudController and controllers.HudController.state
		local lobby = controllers.LobbyController
		local inLobby = (state and state.lobby and state.lobby.inLobby == true)
			or (lobby ~= nil and lobby.isShowing ~= nil and lobby.isShowing() == true)
		-- Close it on the way into the lobby whatever the gui's Enabled says: LobbyController hides
		-- every ScreenGui (this one too) the moment it shows, so the toggle below never sees the change,
		-- and a phone left open would bring first person back the moment the player drives off.
		if inLobby and isOpen then
			Phone.close()
		end
		if refs.gui.Enabled == inLobby then
			refs.gui.Enabled = not inLobby
			if not inLobby then
				refreshPopup()
			end
		end

		-- Computers: RideController's card shares the bottom-left corner.
		local raise = 0
		if not COMPACT then
			local rideGui = player.PlayerGui:FindFirstChild("RoadRageRide")
			local card = rideGui and rideGui:FindFirstChild("RideCard", true)
			local scale = refs.canvasScale and refs.canvasScale.Scale or 1
			if card and card:IsA("GuiObject") and card.Visible and rideGui.Enabled then
				raise = math.ceil(card.AbsoluteSize.Y / math.max(scale, 0.01)) + 10
			end
		end
		if raise ~= lift then
			lift = raise
			refs.button.Position = offsetBy(baseButton, lift)
			if not mountedIn then -- on the handset it fills the canvas; Phone.mount(nil) puts it here
				refs.phone.Position = held(offsetBy(basePanel, lift))
			end
			refs.slot.Position = held(offsetBy(basePanel, lift))
			refs.popup.Position = offsetBy(basePanel, lift)
		end

		sendUp() -- catches up a change that came too soon after the last one, and heals a dropped one
		if isOpen then
			refs.clock.Text = clockText()
			if refs.bigClock and app == "Home" then
				refs.bigClock.Text = refs.clock.Text
				refs.phase.Text = phaseText()
			end
		end
		task.wait(0.4)
	end
end

function Phone.start(ctx)
	controllers = ctx
	if not PC.Enabled then
		return
	end
	build()
	-- The coach cards finished: the held "Post this?" popup and queued banners come out now.
	player:GetAttributeChangedSignal("RoadRageTutorialOn"):Connect(function()
		refreshPopup()
		nextBanner()
	end)
	Remotes.event("PhoneEvent").OnClientEvent:Connect(function(kind: any, data: any)
		if kind == "texts" then
			Texts.handle(data)
		elseif typeof(kind) == "string" then
			Feed.handle(kind, data)
			-- Your own 📷 snap came back as a draft: over to the Feed, where it waits for your text.
			if kind == "draft" and type(data) == "table" and data.kind == "snap" and isOpen and app == "Camera" then
				showScreen("Feed")
				Feed.showDraft() -- the feed tab, even if the 🔔 tab was the last one open
			end
		end
	end)
	Remotes.event("PhoneAction"):FireServer("sync")

	-- Its own key only. Holding the phone never changes how the car drives.
	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed then
			return -- typing in chat, a focused text box...
		end
		if input.KeyCode == PC.GamepadKey then
			-- The draft popup's buttons can't be reached with a gamepad, so its button posts it.
			if not isOpen and refs.popup:FindFirstChild("Draft") then
				Feed.post()
			else
				Phone.toggle(true)
			end
		elseif input.KeyCode == PC.Key then
			Phone.toggle()
		end
	end)
	task.spawn(watch)
end

return Phone
