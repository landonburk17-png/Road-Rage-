--[[
	UI: the one design system for every Road Rage screen (the add-on's HUD, shop, jam panels and
	garage, and the host game's HUD through `host/RoadRageClient`).

	Look: "rush hour at night". Dark asphalt glass panels, traffic-signal accents (amber, red,
	green), chunky outlined arcade buttons, and one display font for the big moments.

	Change the look here, not in each controller:
	- `UI.Colors`  semantic colors (the old keys keep working; new code should use the names).
	- `UI.Font` / `UI.BodyFont` / `UI.DisplayFont` / `UI.NumberFont`  type scale.
	- `UI.Radius`, `UI.TextSize`, `UI.Motion`  corner, text and animation tokens.

	Builders return plain instances, so controllers can still set any property afterwards.
	Parent is applied last. Buttons keep the caller's Activated callbacks; all motion here is
	cosmetic only (no purchases, no server state).

	Phone and window sizes: `UI.canvas(screenGui)` returns a full-screen root frame whose
	contents are laid out in design pixels and scaled as one piece (see `UI.scale`), so offsets
	between panels scale with the panels and nothing drifts into its neighbour.
]]

local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UI = {}

--------------------------------------------------------------------------------------------------
-- Tokens
--------------------------------------------------------------------------------------------------

UI.Colors = {
	-- Surfaces
	Ink = Color3.fromRGB(7, 10, 17), -- outlines, the darkest backdrop
	Panel = Color3.fromRGB(17, 22, 33), -- glass panels
	PanelLight = Color3.fromRGB(36, 45, 63), -- rows, tracks, idle buttons
	Steel = Color3.fromRGB(58, 70, 92), -- neutral buttons
	Line = Color3.fromRGB(255, 255, 255), -- hairline edges (used with high transparency)
	-- Text
	Text = Color3.fromRGB(246, 248, 252),
	Muted = Color3.fromRGB(150, 163, 186),
	-- Signals (each has one job, so a color always means the same thing)
	Accent = Color3.fromRGB(255, 196, 46), -- brand amber: titles, highlights, "you"
	Warning = Color3.fromRGB(255, 196, 46), -- same amber (older code calls it Warning)
	Rage = Color3.fromRGB(255, 70, 64), -- rage, danger, sabotage hits
	Cash = Color3.fromRGB(56, 224, 138), -- money, success
	Good = Color3.fromRGB(64, 200, 255), -- info, chat, friendly
	Blue = Color3.fromRGB(46, 112, 255), -- primary action
	Purple = Color3.fromRGB(142, 86, 255), -- the shop, sabotage
	Revenge = Color3.fromRGB(196, 62, 222), -- free revenge
	Orange = Color3.fromRGB(255, 122, 30), -- escape: Drive Away, join the jam
	Teal = Color3.fromRGB(22, 184, 166), -- defense, insurance
	Robux = Color3.fromRGB(0, 162, 104), -- Robux prices only
}
UI.Theme = UI.Colors -- alias for readers who look for a "theme"

-- Builder Sans is Roblox's own UI typeface: crisp at small sizes on phones. Luckiest Guy is the
-- loud display face for banners and titles, the text that ends up in clips.
UI.Font = Enum.Font.BuilderSansExtraBold
UI.BodyFont = Enum.Font.BuilderSansBold
UI.LightFont = Enum.Font.BuilderSansMedium
UI.DisplayFont = Enum.Font.LuckiestGuy
UI.NumberFont = Enum.Font.BuilderSansExtraBold

UI.Radius = { S = 8, M = 12, L = 16, XL = 22 }
UI.TextSize = { Caption = 12, Body = 15, Label = 17, Title = 22, Hero = 34 }
UI.Motion = {
	Fast = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
	Base = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
	Pop = TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
	Slow = TweenInfo.new(0.45, Enum.EasingStyle.Quint, Enum.EasingDirection.Out),
}

UI.isTouch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

--------------------------------------------------------------------------------------------------
-- Color helpers
--------------------------------------------------------------------------------------------------

function UI.lighten(color: Color3, amount: number): Color3
	return color:Lerp(Color3.new(1, 1, 1), amount)
end

function UI.darken(color: Color3, amount: number): Color3
	return color:Lerp(Color3.new(0, 0, 0), amount)
end

function UI.hex(color: Color3): string
	return string.format("#%02X%02X%02X", math.round(color.R * 255), math.round(color.G * 255), math.round(color.B * 255))
end

--------------------------------------------------------------------------------------------------
-- Instance builders
--------------------------------------------------------------------------------------------------

function UI.new(className: string, props: { [string]: any }?, children: { Instance }?): any
	local inst = Instance.new(className)
	local parent = nil
	for key, value in props or {} do
		if key == "Parent" then
			parent = value
		else
			inst[key] = value
		end
	end
	for _, child in children or {} do
		child.Parent = inst
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

function UI.corner(radius: number?): UICorner
	return UI.new("UICorner", { CornerRadius = UDim.new(0, radius or UI.Radius.S) })
end

-- Fully round ends (pills, circles).
function UI.round(): UICorner
	return UI.new("UICorner", { CornerRadius = UDim.new(1, 0) })
end

function UI.stroke(color: Color3?, thickness: number?, transparency: number?): UIStroke
	return UI.new("UIStroke", {
		Color = color or UI.Colors.Ink,
		Thickness = thickness or 2,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
end

-- An outline around the text itself: keeps labels readable over the bright 3D road.
function UI.textStroke(label: GuiObject, thickness: number?, transparency: number?): UIStroke
	local stroke = UI.new("UIStroke", {
		Color = UI.Colors.Ink,
		Thickness = thickness or 2,
		Transparency = transparency or 0.2,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
		LineJoinMode = Enum.LineJoinMode.Round,
		Parent = label,
	})
	return stroke
end

function UI.gradient(top: Color3, bottom: Color3, rotation: number?): UIGradient
	return UI.new("UIGradient", {
		Color = ColorSequence.new(top, bottom),
		Rotation = rotation or 90,
	})
end

function UI.padding(all: number, horizontal: number?): UIPadding
	local h = UDim.new(0, horizontal or all)
	local v = UDim.new(0, all)
	return UI.new("UIPadding", { PaddingLeft = h, PaddingRight = h, PaddingTop = v, PaddingBottom = v })
end

function UI.list(direction: Enum.FillDirection?, gap: number?, props: { [string]: any }?): UIListLayout
	local merged = {
		FillDirection = direction or Enum.FillDirection.Vertical,
		Padding = UDim.new(0, gap or 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}
	for key, value in props or {} do
		merged[key] = value
	end
	return UI.new("UIListLayout", merged)
end

-- Top-lit shading for a solid surface: the color is multiplied from 100% at the top to ~80% at
-- the bottom, so any BackgroundColor3 set later keeps the same 3D feel.
local function shade(strength: number): UIGradient
	local low = 1 - strength
	return UI.new("UIGradient", {
		Name = "Shade",
		Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.new(low, low, low)),
		Rotation = 90,
	})
end
UI.shade = shade

-- Glass edge: a hairline that is brighter at the top (and tinted with the accent, if given),
-- fading toward the bottom. A UIGradient inside a UIStroke colors only the stroke, so this
-- never adds a child that a UIListLayout would try to place.
local function glassEdge(accent: Color3?, thickness: number?): UIStroke
	local stroke = UI.new("UIStroke", {
		Name = "Edge",
		Color = Color3.new(1, 1, 1),
		Thickness = thickness or 1.5,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	})
	local top = accent or UI.Colors.Line
	UI.new("UIGradient", {
		Color = ColorSequence.new(top, if accent then UI.darken(accent, 0.35) else UI.Colors.Line),
		Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, if accent then 0.05 else 0.72),
			NumberSequenceKeypoint.new(1, if accent then 0.7 else 0.92),
		}),
		Rotation = 90,
		Parent = stroke,
	})
	return stroke
end

-- Turns an existing frame into a glass panel. `accent` tints the top edge (the panel's color
-- coding: amber for you, red for rage, cyan for chat...).
function UI.panel(frame: GuiObject, accent: Color3?)
	frame.BorderSizePixel = 0
	if not frame:FindFirstChildOfClass("UICorner") then
		UI.corner(UI.Radius.M).Parent = frame
	end
	if not frame:FindFirstChildOfClass("UIGradient") then
		shade(0.28).Parent = frame
	end
	local edge = glassEdge(accent)
	edge.Parent = frame
	return edge
end

-- New glass panel frame in one call.
function UI.glass(props: { [string]: any }, accent: Color3?): Frame
	local merged = {
		BackgroundColor3 = UI.Colors.Panel,
		BackgroundTransparency = 0.12,
		BorderSizePixel = 0,
	}
	for key, value in props do
		merged[key] = value
	end
	local frame = UI.new("Frame", merged)
	UI.corner(UI.Radius.M).Parent = frame
	UI.panel(frame, accent)
	return frame
end

local function applyTextDefaults(inst: TextLabel | TextButton, maxSize: number)
	if inst.TextScaled then
		UI.new("UITextSizeConstraint", { MinTextSize = 8, MaxTextSize = maxSize, Parent = inst })
	end
end

function UI.label(props: { [string]: any }): TextLabel
	local merged = {
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
	}
	for key, value in props do
		merged[key] = value
	end
	local label = UI.new("TextLabel", merged)
	applyTextDefaults(label, 44)
	return label
end

-- Small rounded chip: key hints, counters, status tags.
function UI.chip(props: { [string]: any }): TextLabel
	local merged = {
		BackgroundColor3 = UI.Colors.Ink,
		BackgroundTransparency = 0.25,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = false,
		TextSize = UI.TextSize.Caption,
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.fromOffset(0, 18),
	}
	for key, value in props do
		merged[key] = value
	end
	local chip = UI.label(merged)
	UI.round().Parent = chip
	UI.new("UIPadding", { PaddingLeft = UDim.new(0, 7), PaddingRight = UDim.new(0, 7), Parent = chip })
	return chip
end

--------------------------------------------------------------------------------------------------
-- Motion
--------------------------------------------------------------------------------------------------

function UI.tween(inst: Instance, info: TweenInfo | number, goals: { [string]: any }): Tween
	local tweenInfo = if typeof(info) == "number" then TweenInfo.new(info, Enum.EasingStyle.Quad, Enum.EasingDirection.Out) else info
	local tween = TweenService:Create(inst, tweenInfo, goals)
	tween:Play()
	return tween
end

-- The UIScale a GuiObject animates with (made once, reused). Separate from UI.canvas's scale.
function UI.motionScale(obj: GuiObject): UIScale
	local existing = obj:FindFirstChild("MotionScale")
	if existing and existing:IsA("UIScale") then
		return existing
	end
	return UI.new("UIScale", { Name = "MotionScale", Scale = 1, Parent = obj })
end

-- Pop something onto the screen: it shows, then springs from `from` (default 0.85) to full size.
function UI.pop(obj: GuiObject, from: number?)
	local scale = UI.motionScale(obj)
	obj.Visible = true
	scale.Scale = from or 0.85
	UI.tween(scale, UI.Motion.Pop, { Scale = 1 })
end

-- Modal open / close: scale and fade a panel's own background together.
function UI.openModal(obj: GuiObject, backdrop: GuiObject?)
	UI.pop(obj, 0.9)
	if backdrop then
		backdrop.Visible = true
		backdrop.BackgroundTransparency = 1
		UI.tween(backdrop, UI.Motion.Base, { BackgroundTransparency = 0.45 })
	end
end

function UI.closeModal(obj: GuiObject, backdrop: GuiObject?)
	obj.Visible = false
	if backdrop then
		backdrop.Visible = false
	end
end

-- Slow breathing glow on a stroke, for "ready" states. Returns a function that stops it.
function UI.pulse(stroke: UIStroke, low: number?, high: number?): () -> ()
	local tween = TweenService:Create(
		stroke,
		TweenInfo.new(0.55, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Transparency = high or 0.75 }
	)
	stroke.Transparency = low or 0
	tween:Play()
	return function()
		tween:Cancel()
		stroke.Transparency = low or 0
	end
end

--------------------------------------------------------------------------------------------------
-- Buttons
--------------------------------------------------------------------------------------------------

local function wireMotion(button: GuiButton)
	local scale = UI.motionScale(button)
	local current = nil
	local function animate(value: number)
		if current then
			current:Cancel()
		end
		current = TweenService:Create(scale, UI.Motion.Fast, { Scale = value })
		current:Play()
	end
	button.MouseEnter:Connect(function()
		animate(1.04)
	end)
	button.MouseLeave:Connect(function()
		animate(1)
	end)
	button.MouseButton1Down:Connect(function()
		animate(0.93)
	end)
	button.MouseButton1Up:Connect(function()
		animate(1)
	end)
	button.SelectionGained:Connect(function()
		animate(1.04)
	end)
	button.SelectionLost:Connect(function()
		animate(1)
	end)
	button:GetPropertyChangedSignal("Visible"):Connect(function()
		if not button.Visible then
			animate(1)
		end
	end)
end

-- Chunky arcade button: solid color, top-lit shade, dark outline, bold white text.
function UI.button(props: { [string]: any }): TextButton
	local merged = {
		BackgroundColor3 = UI.Colors.Steel,
		BorderSizePixel = 0,
		TextColor3 = UI.Colors.Text,
		Font = UI.Font,
		TextScaled = true,
		AutoButtonColor = true,
		TextStrokeColor3 = UI.Colors.Ink,
		TextStrokeTransparency = 0.75,
	}
	for key, value in props do
		merged[key] = value
	end
	local button = UI.new("TextButton", merged, {
		UI.corner(UI.Radius.M - 2),
		UI.stroke(UI.Colors.Ink, 2, 0.15),
		shade(0.26),
	})
	applyTextDefaults(button, 24)
	wireMotion(button)
	return button
end

-- Round HUD action button: big icon, small caption, and (on keyboards) a key chip in the corner.
-- Returns the button plus a setter, because callers relabel these live ("💨 4s", "READY!").
export type ActionButton = {
	button: TextButton,
	icon: TextLabel,
	caption: TextLabel,
	key: TextLabel?,
	set: (icon: string?, caption: string?, color: Color3?) -> (),
}

function UI.actionButton(opts: { [string]: any }): ActionButton
	local size = opts.size or 68
	local button = UI.button({
		Name = opts.name or "Action",
		Text = "",
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = opts.color or UI.Colors.Steel,
		LayoutOrder = opts.order or 0,
		AnchorPoint = opts.anchor or Vector2.new(0, 0),
		Position = opts.position or UDim2.new(),
		Parent = opts.parent,
	})
	button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
	local stroke = button:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Thickness = 2.5
	end
	local icon = UI.label({
		Name = "Icon",
		Text = opts.icon or "",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0.12, 0),
		Size = UDim2.fromScale(0.62, 0.46),
		Parent = button,
	})
	local caption = UI.label({
		Name = "Caption",
		Text = opts.caption or "",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 0.88, 0),
		Size = UDim2.fromScale(0.86, 0.24),
		TextScaled = true,
		Font = UI.Font,
		Parent = button,
	})
	UI.textStroke(caption, 1.5, 0.35)
	local key = nil
	if opts.key and not UI.isTouch then
		key = UI.chip({
			Name = "Key",
			Text = opts.key,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 4, 0, -4),
			BackgroundColor3 = UI.Colors.Ink,
			BackgroundTransparency = 0.05,
			TextColor3 = UI.Colors.Accent,
			TextSize = 11,
			ZIndex = 3,
			Parent = button,
		})
	end
	local action = {
		button = button,
		icon = icon,
		caption = caption,
		key = key,
	}
	function action.set(newIcon: string?, newCaption: string?, color: Color3?)
		if newIcon then
			icon.Text = newIcon
		end
		if newCaption then
			caption.Text = newCaption
		end
		if color then
			button.BackgroundColor3 = color
		end
	end
	return action :: any
end

-- Square menu tile (the left menu bar): an action button with rounded-square corners, so menus
-- read differently from the round driving buttons.
function UI.tile(opts: { [string]: any }): ActionButton
	local action = UI.actionButton(opts)
	action.button:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, UI.Radius.M)
	local stroke = action.button:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Thickness = 2
	end
	return action
end

-- Turns an existing text button (one the host game's script made) into a menu tile in place:
-- its click handler stays, it gets an icon, a caption and (on keyboards) a key chip.
function UI.dressTile(button: TextButton, size: number, icon: string, caption: string, key: string?)
	button.Text = ""
	button.Size = UDim2.fromOffset(size, size)
	local corner = button:FindFirstChildOfClass("UICorner") or UI.corner()
	corner.CornerRadius = UDim.new(0, UI.Radius.M)
	corner.Parent = button
	UI.label({
		Name = "Icon",
		Text = icon,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0.1, 0),
		Size = UDim2.fromScale(0.6, 0.5),
		Parent = button,
	})
	local label = UI.label({
		Name = "Caption",
		Text = caption,
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 0.92, 0),
		Size = UDim2.fromScale(0.92, 0.24),
		Parent = button,
	})
	UI.textStroke(label, 1.5, 0.35)
	if key and not UI.isTouch then
		UI.chip({
			Name = "Key",
			Text = key,
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 4, 0, -4),
			BackgroundColor3 = UI.Colors.Ink,
			BackgroundTransparency = 0.05,
			TextColor3 = UI.Colors.Accent,
			TextSize = 11,
			ZIndex = 3,
			Parent = button,
		})
	end
end

-- Liquid fill for a round button: the bottom `fraction` of a full-size overlay is opaque, the rest
-- see-through. Done with a UIGradient (not a clipped child frame), because Roblox clips children to
-- a frame's rectangle, not to its rounded corners.
function UI.fillSequence(fraction: number): NumberSequence
	local f = math.clamp(fraction, 0, 1)
	if f <= 0.001 then
		return NumberSequence.new(1)
	elseif f >= 0.999 then
		return NumberSequence.new(0)
	end
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(f, 0),
		NumberSequenceKeypoint.new(math.min(f + 0.002, 0.999), 1),
		NumberSequenceKeypoint.new(1, 1),
	})
end

-- Progress bar: a dark track with a shaded fill. Returns track, fill.
function UI.bar(props: { [string]: any }, fillColor: Color3?): (Frame, Frame)
	local merged = {
		BackgroundColor3 = UI.Colors.Ink,
		BackgroundTransparency = 0.35,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}
	for key, value in props do
		merged[key] = value
	end
	local track = UI.new("Frame", merged, { UI.round() })
	local fill = UI.new("Frame", {
		Name = "Fill",
		Size = UDim2.fromScale(0, 1),
		BackgroundColor3 = fillColor or UI.Colors.Good,
		BorderSizePixel = 0,
		Parent = track,
	}, { UI.round(), shade(0.3) })
	return track, fill
end

--------------------------------------------------------------------------------------------------
-- Screen scaling
--------------------------------------------------------------------------------------------------

-- Every screen is designed at about 1280 x 760 design pixels on a computer (and at phone size for
-- the touch layout, which already uses bigger buttons). The scale follows the screen height,
-- clamped so text never gets unreadably small or comically big. Numbers live in Config.UI.
local uiConfig = nil
local function settings()
	if not uiConfig then
		local ok, config = pcall(function()
			return require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))
		end)
		uiConfig = (ok and config.UI) or {}
	end
	return uiConfig
end

-- `area` is the space the layer draws in (a ScreenGui's AbsoluteSize, which leaves out Roblox's
-- top bar); without it, the camera's whole viewport.
function UI.scale(area: Vector2?): number
	local camera = workspace.CurrentCamera
	local viewport = area or (if camera then camera.ViewportSize else Vector2.new(1280, 760))
	if viewport.X < 1 or viewport.Y < 1 then
		return 1 -- not laid out yet
	end
	local cfg = settings()
	local designHeight = if UI.isTouch then (cfg.TouchDesignHeight or 400) else (cfg.DesignHeight or 760)
	local designWidth = designHeight * 16 / 9
	local s = math.min(viewport.X / designWidth, viewport.Y / designHeight)
	return math.clamp(s, cfg.MinScale or 0.72, cfg.MaxScale or 1.3)
end

-- A full-screen root inside `screenGui`. Parent HUD pieces to it and position them in design
-- pixels; the whole layer scales with the screen as one piece. The scale is measured on the
-- ScreenGui itself, so it follows window resizes, rotation and the top-bar inset.
function UI.canvas(screenGui: LayerCollector, name: string?): Frame
	local root = UI.new("Frame", {
		Name = name or "Canvas",
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Parent = screenGui,
	})
	local uiScale = UI.new("UIScale", { Name = "ScreenScale", Scale = 1, Parent = root })
	local function rescale()
		local s = UI.scale(screenGui.AbsoluteSize)
		uiScale.Scale = s
		-- Laid out at (screen / s) and drawn at s, so it exactly fills the screen.
		root.Size = UDim2.fromScale(1 / s, 1 / s)
	end
	screenGui:GetPropertyChangedSignal("AbsoluteSize"):Connect(rescale)
	rescale()
	return root
end

-- Dims everything behind a modal; clicks on it call `onClick` (usually close).
--------------------------------------------------------------------------------------------------
-- HUD layout
--------------------------------------------------------------------------------------------------

-- Where each piece of the driving HUD sits, in design pixels on a UI.canvas. Three controllers
-- and the host game's script share one screen, so they all ask here instead of guessing where
-- the others put things. Computer layout first, phone layout (UI.isTouch) second:
--
--   wallet + menu bar (left)      banners, then the feed         quick chat (top right)
--                                 (top centre)                   👥 button + panel (right edge; phones top right)
--   steering (phones)             speed pill + AUTO (bottom)      CHAT / AWAY / HONK around RAGE
--                                                                 gas + brake under them (phones)
local function buildLayout()
	local touch = UI.isTouch
	local margin = if touch then 12 else 16
	local big = if touch then 84 else 96 -- RAGE
	local small = if touch then 66 else 72 -- HONK, AWAY, CHAT
	local radius = if touch then 106 else 124 -- centre of RAGE to the centre of the others (room for captions and key chips)
	local pedalHeight = 100
	local cx = -(margin + big / 2)
	-- Phones: the gas and brake pedals take the bottom-right corner, so the cluster sits above them.
	local cy = if touch then -(margin + pedalHeight + 14 + big / 2) else -(margin + big / 2)
	local diagonal = radius * 1.1 * math.sqrt(0.5) -- CHAT sits a little further out, so it clears HONK and AWAY
	local centre = Vector2.new(0.5, 0.5)
	local clusterLeft = cx - radius - small / 2 -- left edge of HONK
	return {
		margin = margin,
		rage = { size = big, anchor = centre, position = UDim2.new(1, cx, 1, cy) },
		honk = { size = small, anchor = centre, position = UDim2.new(1, cx - radius, 1, cy) },
		away = { size = small, anchor = centre, position = UDim2.new(1, cx, 1, cy - radius) },
		chat = { size = small, anchor = centre, position = UDim2.new(1, cx - diagonal, 1, cy - diagonal) },
		-- ⚡ The power slot (PowerSlot): ONE round button for the power you have equipped (LASER, BOMB,
		-- OIL or FIELD; changed only in the POWERS shop). Computers: straight above AWAY, so RAGE, AWAY and
		-- the slot stack up the right edge, under the 👥 button and clear of the neighbours panel
		-- (left of HONK it met AUTO on 16:10 and 4:3 screens, and CHAT's diagonal ran into a full
		-- panel). Phones: left of HONK on RAGE's row, above the speed pill (above AWAY would reach
		-- the 👥 button). `laser` is the same spot (LaserController's offer card is placed from it).
		power = if touch
			then { size = small, anchor = centre, position = UDim2.new(1, cx - radius * 2, 1, cy) }
			else { size = small, anchor = centre, position = UDim2.new(1, cx, 1, cy - radius * 2) },
		-- 👀 Free look (LookController): a small round button. Computers: left of the speed pill,
		-- mirroring AUTO on its right. Phones: left of the power slot on RAGE's row.
		look = if touch
			then { size = 54, anchor = centre, position = UDim2.new(1, cx - radius * 3, 1, cy) }
			else { size = 52, anchor = Vector2.new(1, 1), position = UDim2.new(0.5, -(125 + 10), 1, -(margin + 2)) },
		-- The 👥 button opens and closes the neighbours panel. Computers: halfway down the right edge
		-- (Landon: mirrors the menu tab on the left), with the panel opening beside it. Phones: top
		-- right, with the panel just left of the driving buttons (the right edge of a phone is theirs).
		-- The panel and quick chat share one slot. Computers start open, phones closed.
		people = if touch
			then { size = Vector2.new(92, 34), anchor = Vector2.new(1, 0), position = UDim2.new(1, -margin, 0, 8), side = false }
			else { size = Vector2.new(108, 40), anchor = Vector2.new(1, 0.5), position = UDim2.new(1, -margin, 0.5, 0), side = true },
		panel = if touch
			then { width = 270, anchor = Vector2.new(1, 0), position = UDim2.new(1, clusterLeft - 12, 0, 50), startOpen = false }
			else { width = 330, anchor = Vector2.new(1, 0.5), position = UDim2.new(1, -(margin + 108 + 10), 0.5, 0), startOpen = true },
		-- Quick chat: top right on computers, out of the way of the 👥 panel and the player's HUD
		-- (Landon). Phones keep it in the panel's slot.
		quickChat = if touch
			then { anchor = Vector2.new(1, 0), position = UDim2.new(1, clusterLeft - 12, 0, 50) }
			else { anchor = Vector2.new(1, 0), position = UDim2.new(1, -margin, 0, margin) },
		wallet = { height = if touch then 34 else 40, position = UDim2.fromOffset(margin, if touch then 8 else 12) },
		-- Top centre: the 🚨 fender bender banner or JOIN THE JAM, with the kill feed under it. (The host
		-- game's own notice box, used only without the add-on, sits at `notice`.)
		top = UDim2.new(0.5, 0, 0, margin),
		notice = if touch then 48 else 66,
		feed = { position = UDim2.new(0.5, 0, 0, if touch then 54 else 66), entries = if touch then 2 else 4, width = if touch then 300 else 440 },
		menu = {
			tile = if touch then 44 else 56,
			columns = if touch then 2 else 1,
			handle = if touch then Vector2.new(30, 40) else Vector2.new(26, 48), -- the collapse tab
			startOpen = not touch, -- phones start with the menu tucked away (screen space)
			anchor = if touch then Vector2.new(0, 0) else Vector2.new(0, 0.5),
			position = if touch then UDim2.fromOffset(margin, 50) else UDim2.new(0, margin, 0.5, 0),
		},
		-- Host game pieces: the speed pill (bottom centre), and on phones its pedals and steering.
		speed = { size = if touch then Vector2.new(210, 48) else Vector2.new(250, 56), anchor = Vector2.new(0.5, 1), position = UDim2.new(0.5, 0, 1, -margin) },
		-- Phones: AUTO sits just above the steering buttons, so the neighbours panel and quick chat have
		-- the right side down to the speed pill to themselves.
		auto = if touch
			then { size = Vector2.new(130, 34), anchor = Vector2.new(0, 1), position = UDim2.new(0, margin, 1, -(margin + 80 + 10)) }
			else { size = Vector2.new(164, 44), anchor = Vector2.new(0, 1), position = UDim2.new(0.5, 125 + 10, 1, -(margin + 6)) },
		gas = { size = Vector2.new(76, pedalHeight), anchor = Vector2.new(1, 1), position = UDim2.new(1, -margin, 1, -margin) },
		brake = { size = Vector2.new(72, 72), anchor = Vector2.new(1, 1), position = UDim2.new(1, -(margin + 76 + 10), 1, -margin) },
		left = { size = Vector2.new(80, 80), anchor = Vector2.new(0, 1), position = UDim2.new(0, margin, 1, -margin) },
		right = { size = Vector2.new(80, 80), anchor = Vector2.new(0, 1), position = UDim2.new(0, margin + 80 + 12, 1, -margin) },
		-- Toasts above the speed pill. The revenge pill above the toasts on computers, and on phones
		-- under the menu (its two columns end at y 206), clear of the toasts.
		toast = UDim2.new(0.5, 0, 1, if touch then -(margin + 48 + 10) else -(margin + 56 + 14)),
		revenge = if touch
			then { anchor = Vector2.new(0, 0), position = UDim2.fromOffset(margin, 214) }
			else { anchor = Vector2.new(0.5, 1), position = UDim2.new(0.5, 0, 1, -(margin + 56 + 14 + 44 + 10)) },
		-- 📱 The phone (PhoneController). Computers: the button in the bottom-left corner and the phone
		-- beside it, right of the menu bar and its handle (110 design px), so it covers neither the menu
		-- nor the road ahead. Phones: the steering buttons own the bottom-left corner, so the button sits
		-- right of AUTO and the phone opens over the menu column, between the wallet and AUTO.
		-- `compact` = side-by-side cards (still left, caption right) for the smaller phone.
		phone = if touch
			then {
				button = { size = 36, anchor = Vector2.new(0, 1), position = UDim2.new(0, margin + 130 + 8, 1, -(margin + 80 + 10)) },
				panel = { size = Vector2.new(220, 212), anchor = Vector2.new(0, 0), position = UDim2.fromOffset(margin, 44) },
				compact = true,
			}
			else {
				button = { size = 56, anchor = Vector2.new(0, 1), position = UDim2.new(0, margin, 1, -margin) },
				panel = { size = Vector2.new(250, 440), anchor = Vector2.new(0, 1), position = UDim2.new(0, margin + 110, 1, -margin) },
				compact = false,
			},
	}
end
UI.Hud = buildLayout()
UI.Hud.laser = UI.Hud.power -- the Laser Blaster's button is the power slot

function UI.backdrop(parent: Instance, onClick: (() -> ())?): TextButton
	local backdrop = UI.new("TextButton", {
		Name = "Backdrop",
		Text = "",
		AutoButtonColor = false,
		BackgroundColor3 = UI.Colors.Ink,
		BackgroundTransparency = 0.45,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(1, 1),
		Visible = false,
		Parent = parent,
	})
	if onClick then
		backdrop.Activated:Connect(onClick)
	end
	return backdrop
end

return UI
