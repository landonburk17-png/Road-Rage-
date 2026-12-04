--[[
	Phone/Camera: the 📷 Camera app (brief: docs/PHONE_AND_FIRST_PERSON.md, "Camera"). Frame the jam,
	snap it, add text, post it to HonkGram.

	What's on screen
	  - The viewfinder: a live HonkGram still of what the camera would catch, rebuilt every
	    Config.PhoneCamera.PreviewSeconds from the cars this phone can see (shared/PhoneSnap.capture,
	    the same maths the server runs; Config.PhoneCamera.PreviewCars full cars, so it stays cheap).
	    It's a drawing built from game data like every HonkGram picture, never a screenshot.
	  - 📷 Back / 🤳 Selfie, the zoom (1x 2x 4x), the filter (Normal, VHS, Instant, 1987, CCTV, and
	    Night Vision only at night), and on the back camera where it looks (ahead, left, right,
	    behind: the rival in the next lane).
	  - 📸 SNAP: sends PhoneAction "snap" { m, a, z, f } (ids only, never a position). The server
	    measures the moment itself (PhoneCamera) and offers it as your own draft; PhoneController
	    then switches to the Feed, where the draft is pinned with its text box open: the words you add
	    are the HonkGram caption (filtered by Roblox, one a minute) and go on the photo
	    (Phone/SnapText). POST puts it up; X throws it away.

	No driving penalty: nothing here binds a key, touches the mouse or changes the car. The preview
	only runs while this screen is showing in an open phone.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local PhoneSnap = require(Shared:WaitForChild("PhoneSnap"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))
local UI = require(script.Parent.Parent:WaitForChild("UI"))
local CarCabin = require(script.Parent.Parent:WaitForChild("CarCabin"))
local Formats = require(script.Parent:WaitForChild("Formats"))

local Camera = {}

local player = Players.LocalPlayer
local C = UI.Colors
local CAM = Config.PhoneCamera
local PhoneAction = Remotes.event("PhoneAction")

local refs = {}
local shell = nil -- { compact, toast }
local choice = { m = "back", a = "ahead", z = "x1", f = "none" }
local showing = false
local previewToken = 0
local snapReadyAt = 0
local stillW, stillH = 0, 0

--------------------------------------------------------------------------------------------------
-- What the camera sees (this phone's view of the world, for the viewfinder only)
--------------------------------------------------------------------------------------------------

local function isNight(): boolean
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	if typeof(epoch) ~= "number" or epoch ~= epoch then
		return false
	end
	local _, index = WorldClock.at(workspace:GetServerTimeNow(), epoch)
	return index == 4
end

local function weather(): string
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	if world then
		for _, name in { "WeatherOverride", "Weather" } do
			local value = world:GetAttribute(name)
			if typeof(value) == "string" and table.find(PhoneCatalog.Weathers, value) then
				return value
			end
		end
	end
	return "Clear"
end

local function playerActor(userId: number, model: Model?)
	local who = Players:GetPlayerByUserId(userId)
	local carId = model and model:GetAttribute("CarId")
	return { k = "p", u = userId, n = if who then who.DisplayName else "", c = if typeof(carId) == "string" then carId else nil }
end

-- The preview post: the snap PhoneSnap.capture makes from what this phone sees, or nil (no car).
local function previewPost()
	local car, riding = CarCabin.viewCar(player)
	if not car or not car.PrimaryPart then
		return nil
	end
	local ref = car.PrimaryPart.CFrame
	local origin = ref.Position
	local me = playerActor(player.UserId, CarCabin.carOf(player.UserId))
	local driverId = car:GetAttribute("DriverId")
	local carActor = if riding and typeof(driverId) == "number" then playerActor(driverId, car) else me
	local far = 0
	for _, zoom in CAM.Zooms do
		far = math.max(far, zoom.range)
	end
	far += 20

	local candidates = {}
	local folder = workspace:FindFirstChild("RageCars")
	if folder then
		for _, model in folder:GetChildren() do
			local id = model:GetAttribute("DriverId")
			if model ~= car and model:IsA("Model") and model.PrimaryPart and typeof(id) == "number" then
				local cf = model.PrimaryPart.CFrame
				if (cf.Position - origin).Magnitude <= far then
					table.insert(candidates, { cf = cf, actor = playerActor(id, model) })
				end
			end
		end
	end
	local root = workspace:FindFirstChild(Config.Map.RootFolderName)
	local traffic = root and root:FindFirstChild("TrafficCars")
	if traffic then
		for _, model in traffic:GetChildren() do
			local id = model:IsA("Model") and model:GetAttribute("Personality")
			if typeof(id) == "string" and DriverPersonalities.ById[id] then
				local pivot = model:GetPivot()
				if (pivot.Position - origin).Magnitude <= far then
					table.insert(candidates, { cf = pivot, actor = { k = "n", p = id } })
				end
			end
		end
	end

	local spec = PhoneSnap.capture(ref, me, carActor, candidates, choice, CAM.PreviewCars)
	return {
		id = 0,
		kind = PhoneSnap.KIND,
		at = workspace:GetServerTimeNow(),
		actors = spec.actors,
		roles = spec.roles,
		x = spec.x,
		seed = 1,
		cap = 1,
		tags = {},
		-- The scenery set is the server's to pick (from the road you're on): the viewfinder shows the open road.
		look = { f = "photo", s = PhoneSnap.shotFor(choice.z), t = choice.f, c = "open", w = weather() },
	}
end

local function refreshPreview()
	local holder = refs.still
	if not holder then
		return
	end
	local post = previewPost()
	refs.noCar.Visible = post == nil
	if not post then
		Formats.clear(holder)
		return
	end
	Formats.build(holder, post, stillW, stillH, { compact = shell.compact, stickers = false, burst = false, pill = true })
end

local function runPreview()
	previewToken += 1
	local token = previewToken
	task.spawn(function()
		while showing and token == previewToken do
			local ok, err = pcall(refreshPreview)
			if not ok then
				warn("[RoadRage] Camera preview: " .. tostring(err))
			end
			task.wait(CAM.PreviewSeconds)
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Controls
--------------------------------------------------------------------------------------------------

local FILTER_NAMES = { none = "Normal" }
local AIM_EMOJI = { ahead = "⬆️", left = "⬅️", right = "➡️", behind = "⬇️" }

local function filterName(id: string): string
	local spec = PhoneCatalog.Filters[id]
	return FILTER_NAMES[id] or (spec and spec.label) or id
end

local function filtersNow(): { string }
	local list = {}
	local night = isNight()
	for _, id in PhoneSnap.FILTERS do
		if id ~= "nightvision" or night then
			table.insert(list, id)
		end
	end
	return list
end

local function cycle(list: { string }, current: string): string
	local index = table.find(list, current) or 0
	return list[index % #list + 1]
end

local function paintControls()
	if not refs.mode then
		return
	end
	if choice.f == "nightvision" and not isNight() then
		choice.f = "none"
	end
	refs.mode.Text = if choice.m == "selfie" then "🤳 Selfie" else "📷 Back"
	refs.zoom.Text = "🔍 " .. CAM.Zooms[choice.z].label
	refs.filter.Text = "🎨 " .. filterName(choice.f)
	for id, button in refs.aims do
		local on = choice.m == "back" and choice.a == id
		button.BackgroundColor3 = if on then C.Accent else C.Steel
		button.TextTransparency = if choice.m == "back" then 0 else 0.6
		button.AutoButtonColor = choice.m == "back"
	end
	local busy = snapReadyAt > os.clock()
	refs.shutter.Text = if busy then "📸 ..." else "📸 SNAP"
	refs.shutter.BackgroundColor3 = if busy then C.Steel else C.Rage
end

-- The shutter's flash over the viewfinder (the clip moment).
local function flash()
	local white = UI.new("Frame", {
		Name = "Flash",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		ZIndex = refs.still.ZIndex + 30,
		Parent = refs.still,
	})
	local tween = TweenService:Create(white, TweenInfo.new(0.35), { BackgroundTransparency = 1 })
	tween.Completed:Connect(function()
		white:Destroy()
	end)
	tween:Play()
end

local function snap()
	local now = os.clock()
	if now < snapReadyAt then
		return
	end
	snapReadyAt = now + CAM.SnapGap
	flash()
	PhoneAction:FireServer("snap", { m = choice.m, a = choice.a, z = choice.z, f = choice.f })
	paintControls()
	task.delay(CAM.SnapGap + 0.05, paintControls)
end

--------------------------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------------------------

-- Builds the app into `screen` (the phone's app area, `width` x `height` design pixels).
-- shellOpts = { compact = boolean }
function Camera.build(screen: Frame, width: number, height: number, shellOpts)
	shell = shellOpts
	local compact = shell.compact == true
	local gap = 4
	local row = if compact then 20 else 26
	local shutterH = if compact then 22 else 34
	local hintH = if compact then 0 else 28 + gap
	local textSize = if compact then 10 else 13
	stillW = width
	-- The viewfinder takes what the controls leave (a phone's app area is only ~174 px tall).
	local room = height - 2 * row - shutterH - 3 * gap - hintH - 2
	stillH = math.max(40, math.min(math.floor(width * (if compact then 0.5 else Config.Phone.CompactStillRatio)), room))

	UI.new("UIListLayout", {
		FillDirection = Enum.FillDirection.Vertical,
		Padding = UDim.new(0, gap),
		SortOrder = Enum.SortOrder.LayoutOrder,
		Parent = screen,
	})
	refs.still = UI.new("Frame", {
		Name = "Still",
		Size = UDim2.fromOffset(stillW, stillH),
		BackgroundColor3 = C.Ink,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		LayoutOrder = 1,
		Parent = screen,
	}, { UI.corner(UI.Radius.S) })
	refs.noCar = UI.label({
		Name = "NoCar",
		Text = "🚗 Get in a car to snap the jam",
		TextScaled = false,
		TextWrapped = true,
		TextSize = textSize,
		Font = UI.BodyFont,
		TextColor3 = C.Muted,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		ZIndex = refs.still.ZIndex + 40,
		Parent = refs.still,
	})

	local function rowFrame(order: number, height: number): Frame
		return UI.new("Frame", {
			Size = UDim2.fromOffset(width, height),
			BackgroundTransparency = 1,
			LayoutOrder = order,
			Parent = screen,
		}, { UI.list(Enum.FillDirection.Horizontal, gap) })
	end
	local function button(parent: Instance, text: string, w: number, h: number, order: number): TextButton
		-- Scaled down to fit ("🎨 Night Vision" in a third of a phone's width), never above textSize.
		local b = UI.button({
			Text = text,
			TextScaled = true,
			Size = UDim2.fromOffset(w, h),
			LayoutOrder = order,
			Parent = parent,
		})
		local limit = b:FindFirstChildOfClass("UITextSizeConstraint") or Instance.new("UITextSizeConstraint")
		limit.MaxTextSize = textSize
		limit.Parent = b
		return b
	end

	-- Mode, zoom, filter: each tap steps to the next.
	local settings = rowFrame(2, row)
	local third = math.floor((width - 2 * gap) / 3)
	refs.mode = button(settings, "", third, row, 1)
	refs.zoom = button(settings, "", third, row, 2)
	refs.filter = button(settings, "", width - 2 * third - 2 * gap, row, 3)
	refs.mode.Activated:Connect(function()
		choice.m = if choice.m == "back" then "selfie" else "back"
		paintControls()
	end)
	refs.zoom.Activated:Connect(function()
		choice.z = cycle(CAM.ZoomOrder, choice.z)
		paintControls()
	end)
	refs.filter.Activated:Connect(function()
		choice.f = cycle(filtersNow(), choice.f)
		paintControls()
	end)

	-- Where the back camera looks.
	local aims = rowFrame(3, row)
	local quarter = math.floor((width - 3 * gap) / #CAM.AimOrder)
	refs.aims = {}
	for order, id in CAM.AimOrder do
		local b = button(aims, AIM_EMOJI[id] or id, quarter, row, order)
		refs.aims[id] = b
		b.Activated:Connect(function()
			if choice.m == "back" then
				choice.a = id
				paintControls()
			end
		end)
	end

	refs.shutter = UI.button({
		Name = "Shutter",
		Text = "📸 SNAP",
		TextScaled = false,
		TextSize = if compact then 12 else 16,
		BackgroundColor3 = C.Rage,
		Size = UDim2.fromOffset(width, shutterH),
		LayoutOrder = 4,
		Parent = screen,
	})
	refs.shutter.Activated:Connect(snap)

	if not compact then
		UI.label({
			Name = "Hint",
			Text = "Snap it, add text, post it to HonkGram.",
			TextScaled = false,
			TextWrapped = true,
			TextSize = 11,
			Font = UI.BodyFont,
			TextColor3 = C.Muted,
			Size = UDim2.fromOffset(width, 28),
			LayoutOrder = 5,
			Parent = screen,
		})
	end
	paintControls()
end

-- The screen is showing in an open phone: start the viewfinder.
function Camera.show()
	if showing or not refs.still then
		return
	end
	showing = true
	paintControls()
	runPreview()
end

-- Hidden or the phone closed: stop the viewfinder and free its parts.
function Camera.hide()
	if not showing then
		return
	end
	showing = false
	previewToken += 1
	if refs.still then
		Formats.clear(refs.still)
	end
end

function Camera.isShowing(): boolean
	return showing
end

return Camera
