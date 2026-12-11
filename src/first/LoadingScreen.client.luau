--[[
	LoadingScreen (ReplicatedFirst.RoadRage.LoadingScreen): the first thing a player sees.

	Roblox's default loading screen goes the moment the place file has arrived, but Road Rage
	builds most of itself after that: the server paves the map and the scenery (WorldService sets
	`ReplicatedStorage.RoadRageWorld.Built`), NPC traffic fills `Workspace.RoadRage.TrafficCars`,
	the add-on's client controllers start (Main.client sets the local `RoadRageClientReady`
	attribute), and the host script spawns your car into your lobby bay (LobbyController turns the
	camera there and sets Lighting's `RoadRageLobbyView`). Without this screen a new player watched
	all of that pop in, which was one of the first playtest complaints.

	Last, "Turning on the lights": it downloads the sky and your garage's textures (ContentProvider),
	waits for WorldController's first sky and colour grade (Lighting's local `RoadRageGraded`), then
	keeps the camera on the garage for `SettleTime` under the screen, because the showroom's many
	lights and shadows take a moment to catch up after the camera arrives and Roblox has no signal for
	that. (Studio's test play starts at a low graphics level when Studio Settings > Rendering >
	Quality Level is Automatic and switches to full lighting 20-45 s later, so there the garage lights
	can still come on after this screen; set it to a fixed level to judge the lights. Measured
	2026-12-10: no game script turns the garage lights on late.) It waits for those five stages in
	order, with a progress bar that always creeps (a stage that takes a while still looks alive),
	rotating tips from shared `LoadingTips`, and a clock running
	towards 9:00 AM, because you're late for work. Then it fills the bar and fades out.

	It must never trap anyone, so there are three ways out besides "ready":
	  - a SKIP button (from the start; `Config.Loading.SkipAfter`) that shows the game as it is,
	  - `Config.Loading.MaxWait`: it goes after this, ready or not,
	  - HARD_CAP below: a failsafe timer that destroys the screen even if this script errors or
	    Config never arrives.
	It shows before ReplicatedStorage has arrived, so it can't use the UI module (that lives in
	StarterPlayerScripts and comes later): the colours and fonts below copy UI.luau's tokens. Keep
	them in step if the design system changes. Config is read once it arrives; DEFAULTS are only
	used until then.

	LobbyController leaves this ScreenGui alone (KEEP_GUIS) when it hides every other screen.
	Nothing here touches server state; it only reads attributes and the workspace.
]]

local ContentProvider = game:GetService("ContentProvider")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local GUI_NAME = "RoadRageLoading" -- LobbyController's KEEP_GUIS uses this name
local HARD_CAP = 120 -- seconds: the screen is destroyed after this whatever else happens

-- Used until ReplicatedStorage.RoadRage.Config arrives (the same values as Config.Loading).
local DEFAULTS = {
	Enabled = true,
	MaxWait = 45,
	SkipAfter = 0,
	MinShow = 2.5,
	TrafficCars = 12,
	TrafficWait = 8,
	LobbyWait = 6,
	LightsWait = 10,
	SettleTime = 2,
	TipSeconds = 5,
	FadeTime = 0.6,
}
local cfg = table.clone(DEFAULTS)
local lobbyEnabled = true
local rootFolderName = "RoadRage"
local tips: { string } = {}

-- UI.luau's tokens (see the header).
local C = {
	Ink = Color3.fromRGB(7, 10, 17),
	Panel = Color3.fromRGB(17, 22, 33),
	PanelLight = Color3.fromRGB(36, 45, 63),
	Steel = Color3.fromRGB(58, 70, 92),
	Text = Color3.fromRGB(246, 248, 252),
	Muted = Color3.fromRGB(150, 163, 186),
	Accent = Color3.fromRGB(255, 196, 46),
	Rage = Color3.fromRGB(255, 70, 64),
	Good = Color3.fromRGB(64, 200, 255),
}
local DISPLAY_FONT = Enum.Font.LuckiestGuy
local FONT = Enum.Font.BuilderSansExtraBold
local BODY_FONT = Enum.Font.BuilderSansBold

local isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

-- Where things sit (design pixels; Y as a share of the screen). Phones are wider than 16:9 and
-- shorter in design pixels, so everything is packed tighter there.
local L = if isTouch
	then { designHeight = 520, column = 0.37, band = 0.765, bandHeight = 96, tipBottom = 10, tipWidth = 620 }
	else { designHeight = 760, column = 0.36, band = 0.72, bandHeight = 120, tipBottom = 30, tipWidth = 640 }

local function new(className: string, props: { [string]: any }, children: { Instance }?): any
	local inst = Instance.new(className)
	local parent = props.Parent
	for key, value in props do
		if key ~= "Parent" then
			inst[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	inst.Parent = parent
	return inst
end

local function corner(radius: number): UICorner
	return new("UICorner", { CornerRadius = UDim.new(0, radius) })
end

local function round(): UICorner
	return new("UICorner", { CornerRadius = UDim.new(1, 0) })
end

local function stroke(color: Color3, thickness: number, transparency: number?): UIStroke
	return new("UIStroke", {
		Color = color,
		Thickness = thickness,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

local function textStroke(thickness: number): UIStroke
	return new("UIStroke", {
		Color = C.Ink,
		Thickness = thickness,
		Transparency = 0.1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
		LineJoinMode = Enum.LineJoinMode.Round,
	})
end

--------------------------------------------------------------------------------------------------
-- The screen
--------------------------------------------------------------------------------------------------

local gui = new("ScreenGui", {
	Name = GUI_NAME,
	DisplayOrder = 1000, -- over every HUD, the lobby and the garage
	IgnoreGuiInset = true,
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	Parent = playerGui,
})

-- The backdrop. (Not a CanvasGroup: on big screens those render text soft. `fadeOut` fades every
-- piece itself instead.)
local root = new("Frame", {
	Name = "Root",
	BackgroundColor3 = Color3.new(1, 1, 1),
	BorderSizePixel = 0,
	Size = UDim2.fromScale(1, 1),
	Parent = gui,
}, {
	new("UIGradient", {
		Rotation = 90,
		Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(22, 28, 48)),
			ColorSequenceKeypoint.new(0.6, C.Ink),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(4, 6, 10)),
		}),
	}),
})

-- Catches every click and tap, so nothing behind the screen (the lobby's buttons) can be pressed.
new("TextButton", {
	Name = "InputSink",
	Text = "",
	AutoButtonColor = false,
	BackgroundTransparency = 1,
	Size = UDim2.fromScale(1, 1),
	Parent = root,
})

-- Laid out in design pixels and scaled as one piece, like UI.canvas (a phone's design height is
-- lower, so text stays readable there).
local canvas = new("Frame", {
	Name = "Canvas",
	BackgroundTransparency = 1,
	Size = UDim2.fromScale(1, 1),
	Parent = root,
})
local uiScale = new("UIScale", { Parent = canvas })
local function rescale()
	local size = gui.AbsoluteSize
	if size.X < 1 or size.Y < 1 then
		return
	end
	local s = math.clamp(math.min(size.X / (L.designHeight * 16 / 9), size.Y / L.designHeight), 0.5, 1.4)
	uiScale.Scale = s
	canvas.Size = UDim2.fromScale(1 / s, 1 / s)
end
gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(rescale)
rescale()

-- The jam in the background: cars seen side on, crawling right in stop-and-go waves with their
-- brake lights flaring, while the other side of the road flows freely to the left.
local band = new("Frame", {
	Name = "Road",
	AnchorPoint = Vector2.new(0, 0.5),
	Position = UDim2.fromScale(0, L.band),
	Size = UDim2.new(1, 0, 0, L.bandHeight),
	BackgroundColor3 = Color3.fromRGB(14, 17, 25),
	BorderSizePixel = 0,
	Parent = canvas,
})
for i = 0, 23 do
	new("Frame", {
		Name = "Dash",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(i / 24, 0, 0.5, 0),
		Size = UDim2.new(1 / 48, 0, 0, 3),
		BackgroundColor3 = C.Accent,
		BackgroundTransparency = 0.75,
		BorderSizePixel = 0,
		Parent = band,
	})
end
for _, y in { 0, 1 } do
	new("Frame", {
		Name = "Edge",
		AnchorPoint = Vector2.new(0, y),
		Position = UDim2.fromScale(0, y),
		Size = UDim2.new(1, 0, 0, 2),
		BackgroundColor3 = C.Muted,
		BackgroundTransparency = 0.7,
		BorderSizePixel = 0,
		Parent = band,
	})
end

local CAR_COLORS = {
	Color3.fromRGB(70, 92, 132),
	Color3.fromRGB(104, 78, 112),
	Color3.fromRGB(58, 104, 112),
	Color3.fromRGB(116, 100, 70),
	Color3.fromRGB(88, 94, 106),
}

-- A side-on car silhouette, facing right. Returns the car and its rear (brake) light.
local function silhouette(parent: Instance, color: Color3, facingLeft: boolean): (Frame, Frame)
	local car = new("Frame", {
		Name = "Car",
		AnchorPoint = Vector2.new(0.5, 1),
		Size = UDim2.fromOffset(64, 26),
		BackgroundTransparency = 1,
		Parent = parent,
	})
	new("Frame", { -- body
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -5),
		Size = UDim2.fromOffset(64, 13),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Parent = car,
	}, { corner(5) })
	new("Frame", { -- cabin
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(if facingLeft then 0.56 else 0.44, 0, 1, -16),
		Size = UDim2.fromOffset(32, 10),
		BackgroundColor3 = color:Lerp(Color3.new(0, 0, 0), 0.25),
		BorderSizePixel = 0,
		Parent = car,
	}, { corner(5) })
	for _, x in { 0.22, 0.78 } do
		new("Frame", { -- wheel
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.fromScale(x, 1),
			Size = UDim2.fromOffset(12, 12),
			BackgroundColor3 = Color3.fromRGB(8, 9, 12),
			BorderSizePixel = 0,
			Parent = car,
		}, { round() })
	end
	new("Frame", { -- headlight
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(if facingLeft then 0.02 else 0.98, 0, 1, -12),
		Size = UDim2.fromOffset(5, 5),
		BackgroundColor3 = Color3.fromRGB(255, 236, 170),
		BorderSizePixel = 0,
		Parent = car,
	}, { round() })
	local brake = new("Frame", {
		Name = "Brake",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(if facingLeft then 0.98 else 0.02, 0, 1, -12),
		Size = UDim2.fromOffset(6, 6),
		BackgroundColor3 = C.Rage,
		BorderSizePixel = 0,
		Parent = car,
	}, { round() })
	return car, brake
end

-- The near lane is placed in design pixels, a fixed distance apart, so cars never overlap however
-- narrow the screen is: each car is 80 wide (64 x 1.25) and JAM_SPACING leaves at least 12 px
-- between bumpers after the jitter. JAM_CARS x JAM_SPACING is wider than any screen (an
-- ultrawide at the 1.4 scale cap is about 2,460 design px).
type Mover = { car: Frame, brake: Frame?, x: number, gap: number }
local JAM_CARS, FLOW_CARS = 24, 7
local JAM_SPACING, JAM_JITTER = 108, 8
local JAM_SPAN = JAM_CARS * JAM_SPACING
local jam: { Mover } = {}
local flow: { Mover } = {}
local rng = Random.new()
for i = 1, JAM_CARS do
	local car, brake = silhouette(band, CAR_COLORS[(i - 1) % #CAR_COLORS + 1], false)
	car.Position = UDim2.new(0, 0, 1, -8)
	new("UIScale", { Scale = 1.25, Parent = car }) -- the near lane, a little bigger
	table.insert(jam, { car = car, brake = brake, x = (i - 1) * JAM_SPACING - JAM_SPACING, gap = rng:NextNumber(-JAM_JITTER, JAM_JITTER) })
end
for i = 1, FLOW_CARS do
	local car = silhouette(band, CAR_COLORS[(i + 2) % #CAR_COLORS + 1], true)
	car.Position = UDim2.new(0, 0, 0.5, -8)
	car.BackgroundTransparency = 1
	for _, part in car:GetChildren() do
		if part:IsA("Frame") then
			part.BackgroundTransparency = 0.45 -- the far lane, a little faded
		end
	end
	table.insert(flow, { car = car, x = (i - 1) / FLOW_CARS * 1.2 - 0.1, gap = 0 })
end

-- The middle column: logo, tagline, the clock, and the progress bar.
local column = new("Frame", {
	Name = "Column",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, L.column),
	Size = UDim2.fromOffset(900, 292),
	BackgroundTransparency = 1,
	Parent = canvas,
})
new("TextLabel", {
	Name = "Logo",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.fromScale(0.5, 0),
	Size = UDim2.fromOffset(900, 110),
	BackgroundTransparency = 1,
	Font = DISPLAY_FONT,
	Text = "ROAD RAGE",
	TextColor3 = C.Accent,
	TextSize = 104,
	Rotation = -2,
	Parent = column,
}, { textStroke(5) })
new("TextLabel", {
	Name = "V2",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.5, 300, 0, 22),
	Size = UDim2.fromOffset(64, 34),
	BackgroundColor3 = C.Rage,
	Font = DISPLAY_FONT,
	Text = "V2",
	TextColor3 = C.Text,
	TextSize = 26,
	Rotation = 8,
	Parent = column,
}, { corner(8), stroke(C.Ink, 3) })
new("TextLabel", {
	Name = "Tagline",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 118),
	Size = UDim2.fromOffset(900, 30),
	BackgroundTransparency = 1,
	Font = FONT,
	Text = "You're late for work. The highway is a parking lot.",
	TextColor3 = C.Text,
	TextSize = 24,
	Parent = column,
}, { textStroke(2) })

-- The clock: it runs toward 9:00 and goes red once you're late.
local clock = new("TextLabel", {
	Name = "Clock",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 160),
	Size = UDim2.fromOffset(0, 36),
	AutomaticSize = Enum.AutomaticSize.X,
	BackgroundColor3 = C.Panel,
	BackgroundTransparency = 0.15,
	Font = FONT,
	Text = "",
	TextColor3 = C.Text,
	TextSize = 20,
	Parent = column,
}, { round(), stroke(C.Accent, 2, 0.4), new("UIPadding", { PaddingLeft = UDim.new(0, 16), PaddingRight = UDim.new(0, 16) }) })

-- Progress: a little road with your car driving along it.
local barWidth = 560
local progressBlock = new("Frame", {
	Name = "Progress",
	AnchorPoint = Vector2.new(0.5, 1),
	Position = UDim2.fromScale(0.5, 1),
	Size = UDim2.fromOffset(barWidth, 72),
	BackgroundTransparency = 1,
	Parent = column,
})
local track = new("Frame", {
	Name = "Track",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 22),
	Size = UDim2.fromOffset(barWidth, 18),
	BackgroundColor3 = C.PanelLight,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	Parent = progressBlock,
}, { round(), stroke(C.Ink, 3) })
local fill = new("Frame", {
	Name = "Fill",
	Size = UDim2.fromScale(0, 1),
	BackgroundColor3 = C.Accent,
	BorderSizePixel = 0,
	Parent = track,
}, {
	round(),
	new("UIGradient", {
		Color = ColorSequence.new(Color3.fromRGB(255, 150, 40), C.Accent),
	}),
})
for i = 0, 13 do
	new("Frame", {
		Name = "Dash",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(i / 14, 6, 0.5, 0),
		Size = UDim2.fromOffset(16, 2),
		BackgroundColor3 = C.Text,
		BackgroundTransparency = 0.6,
		BorderSizePixel = 0,
		ZIndex = 2,
		Parent = track,
	})
end
local myCar = silhouette(progressBlock, C.Accent, false)
myCar.Size = UDim2.fromOffset(64, 26)
myCar.Position = UDim2.new(0, 0, 0, 24)
myCar.ZIndex = 3
for _, part in myCar:GetDescendants() do
	if part:IsA("GuiObject") then
		part.ZIndex = 3
	end
end
local status = new("TextLabel", {
	Name = "Status",
	AnchorPoint = Vector2.new(0, 0),
	Position = UDim2.new(0, 0, 0, 48),
	Size = UDim2.new(1, -70, 0, 24),
	BackgroundTransparency = 1,
	Font = BODY_FONT,
	Text = "Merging onto the server…",
	TextColor3 = C.Muted,
	TextSize = 19,
	TextXAlignment = Enum.TextXAlignment.Left,
	Parent = progressBlock,
})
local percent = new("TextLabel", {
	Name = "Percent",
	AnchorPoint = Vector2.new(1, 0),
	Position = UDim2.new(1, 0, 0, 48),
	Size = UDim2.fromOffset(70, 24),
	BackgroundTransparency = 1,
	Font = FONT,
	Text = "0%",
	TextColor3 = C.Accent,
	TextSize = 19,
	TextXAlignment = Enum.TextXAlignment.Right,
	Parent = progressBlock,
})

-- Tip card along the bottom.
local tipCard = new("Frame", {
	Name = "Tip",
	AnchorPoint = Vector2.new(0.5, 1),
	Position = UDim2.new(0.5, 0, 1, -L.tipBottom),
	Size = UDim2.fromOffset(L.tipWidth, 64),
	BackgroundColor3 = C.Panel,
	BackgroundTransparency = 0.1,
	Visible = false,
	Parent = canvas,
}, { corner(16), stroke(Color3.new(1, 1, 1), 1, 0.85) })
new("TextLabel", {
	Name = "Chip",
	AnchorPoint = Vector2.new(0, 0.5),
	Position = UDim2.new(0, 14, 0.5, 0),
	Size = UDim2.fromOffset(52, 28),
	BackgroundColor3 = C.Accent,
	Font = FONT,
	Text = "TIP",
	TextColor3 = C.Ink,
	TextSize = 16,
	Parent = tipCard,
}, { round() })
local tipText = new("TextLabel", {
	Name = "Text",
	AnchorPoint = Vector2.new(0, 0.5),
	Position = UDim2.new(0, 80, 0.5, 0),
	Size = UDim2.new(1, -96, 1, -12),
	BackgroundTransparency = 1,
	Font = BODY_FONT,
	Text = "",
	TextColor3 = C.Text,
	TextSize = 19,
	TextWrapped = true,
	TextXAlignment = Enum.TextXAlignment.Left,
	Parent = tipCard,
})

local skipButton = new("TextButton", {
	Name = "Skip",
	AnchorPoint = Vector2.new(1, 1),
	Position = UDim2.new(1, -28, 1, -L.tipBottom),
	Size = UDim2.fromOffset(110, 46),
	BackgroundColor3 = C.Steel,
	AutoButtonColor = true,
	Font = FONT,
	Text = "SKIP",
	TextColor3 = C.Text,
	TextSize = 20,
	Visible = false,
	ZIndex = 5,
	Parent = canvas,
}, { round(), stroke(C.Ink, 3) })
-- On narrow screens the tip card and SKIP would touch: lift SKIP above the card.
local function placeSkip()
	local width = canvas.AbsoluteSize.X / math.max(uiScale.Scale, 0.01)
	local tight = width < L.tipWidth + 2 * (110 + 40)
	skipButton.Position = UDim2.new(1, -28, 1, if tight then -(L.tipBottom + 80) else -L.tipBottom)
end
canvas:GetPropertyChangedSignal("AbsoluteSize"):Connect(placeSkip)
placeSkip()

-- The default Roblox screen goes only once ours is up, so there's never a gap.
pcall(function()
	ReplicatedFirst:RemoveDefaultLoadingScreen()
end)

--------------------------------------------------------------------------------------------------
-- What "ready" means
--------------------------------------------------------------------------------------------------

local function worldReady(): boolean
	local data = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	if not data then
		return false
	end
	-- WorldService sets Built even when the scenery fails, and never when the world is off.
	return data:GetAttribute("Built") == true or data:GetAttribute("Enabled") == false
end

local function trafficCount(): number
	local rootFolder = workspace:FindFirstChild(rootFolderName)
	local cars = rootFolder and rootFolder:FindFirstChild("TrafficCars")
	return if cars then #cars:GetChildren() else 0
end

local function myCarModel(): Instance?
	local cars = workspace:FindFirstChild("RageCars")
	if not cars then
		return nil
	end
	local byName = cars:FindFirstChild(player.Name .. "_Car")
	if byName then
		return byName
	end
	for _, model in cars:GetChildren() do
		if model:GetAttribute("DriverId") == player.UserId then
			return model
		end
	end
	return nil
end

local carSeenAt: number? = nil

-- Your garage bay (LobbyService builds one per party in Workspace.RoadRageLobby): the one nearest
-- your car.
local function myBay(): Instance?
	local folder = workspace:FindFirstChild("RoadRageLobby")
	local car = myCarModel()
	if not folder or not car or not car:IsA("Model") then
		return nil
	end
	local carAt = car:GetPivot().Position
	local best, bestDistance = nil, 400
	for _, bay in folder:GetChildren() do
		if bay:IsA("Model") then
			local distance = (bay:GetPivot().Position - carAt).Magnitude
			if distance < bestDistance then
				best, bestDistance = bay, distance
			end
		end
	end
	return best
end

-- Downloads the sky, the post effects and your garage's textures, meshes and signs before the screen
-- goes. PreloadAsync only waits; anything slow is cut off by LightsWait.
local lightsStarted = false
local lightsLoaded = false
local settleFrom: number? = nil

-- True once the lobby camera is in your garage (it can be set a frame or two after the lobby
-- says it's showing), or when there's no garage to be in.
local function cameraInBay(): boolean
	if not lobbyEnabled or player:GetAttribute("RideIn") ~= nil then
		return true
	end
	local bay = myBay()
	local camera = workspace.CurrentCamera
	if not bay or not camera then
		return false
	end
	return (camera.CFrame.Position - bay:GetPivot().Position).Magnitude < 150
end
local function preloadLights()
	local list: { Instance } = { Lighting }
	local bay = myBay()
	if bay then
		table.insert(list, bay)
	end
	local car = myCarModel()
	if car then
		table.insert(list, car)
	end
	pcall(function()
		ContentProvider:PreloadAsync(list)
	end)
	lightsLoaded = true
end

-- Each check gets the seconds spent on its stage.
type Stage = { text: string, check: (number) -> boolean }
local STAGES: { Stage } = {
	{
		text = "Merging onto the server",
		check = function()
			return game:IsLoaded()
		end,
	},
	{
		text = "Paving the highway",
		check = function()
			return worldReady()
		end,
	},
	{
		text = "Filling it with terrible drivers",
		check = function(spent)
			if player:GetAttribute("RoadRageClientReady") ~= true then
				return false -- the HUD, the lobby screen and the world's lights aren't up yet
			end
			return trafficCount() >= cfg.TrafficCars or spent >= cfg.TrafficWait
		end,
	},
	{
		text = "Finding your parking spot",
		check = function()
			if player:GetAttribute("RideIn") ~= nil then
				return true -- riding in a friend's car: there's no car of your own to wait for
			end
			if not myCarModel() then
				return false
			end
			carSeenAt = carSeenAt or os.clock()
			if not lobbyEnabled or Lighting:GetAttribute("RoadRageLobbyView") == true then
				return true
			end
			return os.clock() - (carSeenAt :: number) >= cfg.LobbyWait
		end,
	},
	{
		text = "Turning on the lights",
		check = function(spent)
			if spent >= cfg.LightsWait then
				return true -- a texture that never loads mustn't hold anyone here
			end
			if not lightsStarted then
				lightsStarted = true
				task.spawn(preloadLights)
			end
			local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
			local graded = Lighting:GetAttribute("RoadRageGraded") == true
				or not world
				or world:GetAttribute("Enabled") == false
			-- The engine has no "lighting is done" signal: once the textures are in, the day's look is
			-- applied and the camera really is in the garage, it sits there for SettleTime under the
			-- screen, so the showroom's lights and shadows have caught up before anyone sees them.
			if not (lightsLoaded and graded and cameraInBay()) then
				settleFrom = nil
				return false
			end
			settleFrom = settleFrom or os.clock()
			return os.clock() - (settleFrom :: number) >= cfg.SettleTime
		end,
	},
}

--------------------------------------------------------------------------------------------------
-- Running it
--------------------------------------------------------------------------------------------------

local startedAt = os.clock()
local finished = false
local skipped = false
local stageIndex = 1
local stageStartedAt = startedAt
local shown = 0 -- the bar as drawn, 0..1; it only ever moves forward
local tipIndex = 0
local tipShownAt = -math.huge
local clockMinutes = 8 * 60 + 51
local clockTickAt = startedAt

local function formatClock(minutes: number): string
	local h = math.floor(minutes / 60)
	local m = minutes % 60
	local suffix = if h >= 12 then "PM" else "AM"
	local h12 = if h % 12 == 0 then 12 else h % 12
	return string.format("%d:%02d %s", h12, m, suffix)
end

local function drawClock()
	local late = clockMinutes > 9 * 60
	clock.Text = (if late then "⏰ " else "🕘 ") .. formatClock(clockMinutes) .. (if late then "  LATE" else "  work starts at 9:00")
	clock.TextColor3 = if late then C.Rage else C.Text
end
drawClock()

local function nextTip()
	if #tips == 0 then
		return
	end
	tipIndex = tipIndex % #tips + 1
	tipText.Text = tips[tipIndex]
	tipCard.Visible = true
	tipShownAt = os.clock()
end

local function drawProgress(value: number)
	fill.Size = UDim2.fromScale(value, 1)
	myCar.Position = UDim2.new(0, math.clamp(value * barWidth, 30, barWidth - 30), 0, 24)
	percent.Text = string.format("%d%%", math.floor(value * 100 + 0.5))
end

skipButton.Activated:Connect(function()
	skipped = true
end)

-- Read Config and the tips once ReplicatedStorage has them. Until then DEFAULTS hold.
task.spawn(function()
	local shared = ReplicatedStorage:WaitForChild("RoadRage", 30)
	if not shared then
		return
	end
	local configModule = shared:WaitForChild("Config", 15)
	local ok, Config = pcall(function()
		return require(configModule :: ModuleScript)
	end)
	if ok and type(Config) == "table" then
		local loading = Config.Loading
		if type(loading) == "table" then
			for key, fallback in DEFAULTS do
				if type(loading[key]) == type(fallback) then
					cfg[key] = loading[key]
				end
			end
		end
		cfg.MaxWait = math.clamp(cfg.MaxWait, 5, HARD_CAP - 5)
		cfg.SkipAfter = math.clamp(cfg.SkipAfter, 0, cfg.MaxWait)
		if type(Config.Lobby) == "table" then
			lobbyEnabled = Config.Lobby.Enabled ~= false
		end
		if type(Config.Map) == "table" and type(Config.Map.RootFolderName) == "string" then
			rootFolderName = Config.Map.RootFolderName
		end
	end
	local tipsModule = shared:WaitForChild("LoadingTips", 15)
	local okTips, LoadingTips = pcall(function()
		return require(tipsModule :: ModuleScript)
	end)
	if okTips and type(LoadingTips) == "table" and type(LoadingTips.Tips) == "table" then
		local list = table.clone(LoadingTips.Tips)
		-- A random order, so a player who loads often doesn't read the same first tip every time.
		for i = #list, 2, -1 do
			local j = rng:NextInteger(1, i)
			list[i], list[j] = list[j], list[i]
		end
		tips = list
		nextTip()
	end
end)

-- Fades every piece of the screen from what it looks like now to invisible, together.
local function fadeOut(seconds: number)
	local tweens = {}
	local info = TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
	for _, inst in gui:GetDescendants() do
		local goal = nil
		if inst:IsA("TextLabel") or inst:IsA("TextButton") then
			goal = { BackgroundTransparency = 1, TextTransparency = 1 }
		elseif inst:IsA("GuiObject") then
			goal = { BackgroundTransparency = 1 }
		elseif inst:IsA("UIStroke") then
			goal = { Transparency = 1 }
		end
		if goal then
			table.insert(tweens, TweenService:Create(inst, info, goal))
		end
	end
	for _, tween in tweens do
		tween:Play()
	end
	task.wait(seconds)
end

local animation: RBXScriptConnection
local function finish()
	if finished then
		return
	end
	finished = true
	status.Text = "Clocking in…"
	skipButton.Visible = false
	task.spawn(function()
		-- Fill the bar, then fade the whole screen out.
		local from = shown
		local t0 = os.clock()
		while os.clock() - t0 < 0.35 do
			drawProgress(from + (1 - from) * ((os.clock() - t0) / 0.35))
			task.wait()
		end
		drawProgress(1)
		fadeOut(math.clamp(cfg.FadeTime, 0, 3))
		if animation then
			animation:Disconnect()
		end
		player:SetAttribute("RoadRageLoaded", true)
		gui:Destroy()
	end)
end

-- The failsafe: no matter what goes wrong above or below, the screen is gone after HARD_CAP.
task.delay(HARD_CAP, function()
	if gui.Parent then
		if animation then
			animation:Disconnect()
		end
		player:SetAttribute("RoadRageLoaded", true)
		gui:Destroy()
	end
end)

local function step(dt: number)
	local now = os.clock()
	local t = now - startedAt

	-- The jam: everyone moves together in stop-and-go waves; brake lights flare as it stops.
	local wave = math.max(0, math.sin(t * 0.9))
	local jamSpeed = 16 + 66 * wave * wave -- design px per second
	local braking = wave < 0.35
	for _, mover in jam do
		mover.x += jamSpeed * dt
		if mover.x > JAM_SPAN - JAM_SPACING then
			mover.x -= JAM_SPAN
		end
		mover.car.Position = UDim2.new(0, mover.x + mover.gap, 1, -8)
		if mover.brake then
			mover.brake.BackgroundTransparency = if braking then 0 else 0.55
			mover.brake.Size = if braking then UDim2.fromOffset(8, 8) else UDim2.fromOffset(6, 6)
		end
	end
	for _, mover in flow do
		mover.x -= 0.22 * dt
		if mover.x < -0.1 then
			mover.x += 1.2
		end
		mover.car.Position = UDim2.new(mover.x, 0, 0.5, -8)
	end

	if finished then
		return
	end

	-- Stages: move through every one that's already true.
	while stageIndex <= #STAGES do
		local ok, ready = pcall(STAGES[stageIndex].check, now - stageStartedAt)
		if ok and not ready then
			break
		end
		-- A check that errors counts as done: a broken check must never hold anyone here.
		stageIndex += 1
		stageStartedAt = now
	end

	-- The bar: finished stages, plus a creep through the current one that slows but never stops.
	local done = stageIndex - 1
	local creep = if done < #STAGES then 0.9 * (1 - math.exp(-(now - stageStartedAt) / 6)) else 0
	local target = math.min(1, (done + creep) / #STAGES)
	shown = math.max(shown, shown + (target - shown) * math.min(1, dt * 3))
	drawProgress(shown)
	if done < #STAGES then
		status.Text = STAGES[stageIndex].text .. "…"
	end

	if now - clockTickAt >= 1.6 then
		clockTickAt = now
		clockMinutes += 1
		drawClock()
	end
	if now - tipShownAt >= math.max(cfg.TipSeconds, 1) then
		nextTip()
	end
	if not skipButton.Visible and t >= cfg.SkipAfter then
		skipButton.Visible = true
	end

	local ready = done >= #STAGES and t >= cfg.MinShow
	local disabled = cfg.Enabled == false and game:IsLoaded()
	if ready or disabled or skipped or t >= cfg.MaxWait then
		finish()
	end
end

animation = RunService.RenderStepped:Connect(function(dt)
	local ok, err = pcall(step, dt)
	if not ok and not finished then
		warn("[RoadRage] Loading screen: " .. tostring(err))
		finish()
	end
end)
