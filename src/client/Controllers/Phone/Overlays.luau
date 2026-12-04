--[[
	Phone/Overlays: the 2D layer of a HonkGram still, drawn over Phone/Stage's ViewportFrame
	(docs/PHONE_AND_FIRST_PERSON.md, "Looks"). It is what makes a still look like an app picture:
	  - always: a vignette, a haze band on the horizon (depth), an evening/morning grade
	  - the filter the post's look names (post.look.t, PhoneCatalog.Filters): VHS, instant camera,
	    CCTV, 1987, night vision
	  - the HUD a camera shot forces (PhoneCatalog.Shots[...].hud): dashcam, 30x zoom, news
	    chopper, reverse camera, truck cab door, bus window
	  - weather (post.look.w): rain and storm streaks, a thicker haze in fog. Weather adds no 3D parts.
	  - the SundayDriver's thumb over the lens (PhoneCatalog.NpcLooks[...].thumb)

	Everything is UI under the still's "StageRoot" frame (info.root from Stage.build), except the
	instant camera's white border, which is a "StageBack" frame behind it. Stage.clear removes both.
	Only two things move (the REC blink and, in Phone/Formats, the news ticker); their tweens are
	registered through info.track (Stage.track) so clearing a still cancels them.

	Every choice inside an overlay (camera number, timestamps, streak positions, grain) comes from
	PhoneCatalog.roll(post.seed, salt, n), never Random, so every phone draws the same picture.
	Picture text is ASCII, emoji, "·" and "—" only, and never names a player.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))

local Overlays = {}

local PC = Config.Phone
local rgb = Color3.fromRGB
local roll = PhoneCatalog.roll
local DESIGN_WIDTH = 220
local CODE = Enum.Font.Code
local BOLD = Enum.Font.BuilderSansExtraBold

local WEATHER_SKY = {
	Cloudy = { rgb(150, 165, 185), rgb(200, 208, 220) },
	Rain = { rgb(110, 118, 130), rgb(160, 168, 178) },
	Storm = { rgb(60, 64, 76), rgb(110, 114, 126) },
}
local WEATHER_TINT = {
	Rain = rgb(200, 210, 225),
	Storm = rgb(170, 178, 196),
}
local STREAKS = { Rain = { 18, 8 }, Storm = { 26, 12 } } -- full, compact

-- The sky gradient a weather paints instead of the time of day's (nil: keep the time of day's).
-- Night keeps the night sky (Stage doesn't ask at night).
function Overlays.weatherSky(weather: string?): (Color3?, Color3?)
	local sky = weather and WEATHER_SKY[weather]
	if sky then
		return sky[1], sky[2]
	end
	return nil, nil
end

-- roll() for the index-th of many things (streaks, grain): neighbouring salts give nearly the same
-- roll (salt only adds salt * 12345 before the // 65536), so a loop over salts would pile every
-- streak into one spot. Stepping the seed by a large prime per index spreads them; give each
-- coordinate its own prime, or x and y would move together.
local function scatter(seed: number, index: number, step: number, salt: number, n: number): number
	return roll(seed + index * step, salt, n)
end

local function multiply(a: Color3, b: Color3): Color3
	return Color3.new(a.R * b.R, a.G * b.G, a.B * b.B)
end

-- The viewport's ImageColor3 for a look: the weather's tint times the filter's.
function Overlays.tint(look): Color3
	local color = Color3.new(1, 1, 1)
	if type(look) ~= "table" then
		return color
	end
	local weather = WEATHER_TINT[look.w]
	if weather then
		color = multiply(color, weather)
	end
	local filter = PhoneCatalog.Filters[look.t]
	if filter and filter.tint then
		color = multiply(color, filter.tint)
	end
	return color
end

--------------------------------------------------------------------------------------------------
-- Small builders
--------------------------------------------------------------------------------------------------

local function frame(parent: Instance, props: { [string]: any }): Frame
	local f = Instance.new("Frame")
	f.BorderSizePixel = 0
	f.BackgroundColor3 = Color3.new(0, 0, 0)
	for key, value in props do
		(f :: any)[key] = value
	end
	f.Parent = parent
	return f
end

local function corner(parent: Instance, scale: number?, offset: number?)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(scale or 0, offset or 0)
	c.Parent = parent
end

local function stroke(parent: Instance, color: Color3, thickness: number, border: boolean?, transparency: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.LineJoinMode = Enum.LineJoinMode.Round
	if border then
		s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	end
	s.Parent = parent
	return s
end

local function vgradient(parent: Instance, transparency: NumberSequence, rotation: number?)
	local g = Instance.new("UIGradient")
	g.Rotation = rotation or 90
	g.Transparency = transparency
	g.Parent = parent
	return g
end

-- A scaled text label whose text size follows the still's width (base is the size at 220 px).
local function text(ctx, props: { [string]: any }, base: number): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.TextScaled = true
	label.Font = CODE
	label.TextColor3 = Color3.new(1, 1, 1)
	label.ZIndex = ctx.z + 3
	for key, value in props do
		(label :: any)[key] = value
	end
	local constraint = Instance.new("UITextSizeConstraint")
	constraint.MaxTextSize = math.max(7, math.floor(base * ctx.w / DESIGN_WIDTH))
	constraint.MinTextSize = 7
	constraint.Parent = label
	if not ctx.quiet then -- quiet: a filter's corner texts are left out (the meme format)
		label.Parent = ctx.root
	end
	return label
end

-- A pill: rounded background with text, sized by its text.
local function pill(ctx, label: string, position: UDim2, anchor: Vector2, background: Color3, color: Color3, base: number, font: Enum.Font?)
	local height = math.max(10, math.floor(base * ctx.w / DESIGN_WIDTH) + 4)
	local box = frame(ctx.root, {
		Name = "Pill",
		AnchorPoint = anchor,
		Position = position,
		Size = UDim2.fromOffset(0, height),
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundColor3 = background,
		BackgroundTransparency = 0.1,
		ZIndex = ctx.z + 3,
	})
	corner(box, 0, math.floor(height / 2))
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 4)
	pad.PaddingRight = UDim.new(0, 4)
	pad.Parent = box
	local t = Instance.new("TextLabel")
	t.BackgroundTransparency = 1
	t.AutomaticSize = Enum.AutomaticSize.X
	t.Size = UDim2.new(0, 0, 1, 0)
	t.Font = font or BOLD
	t.Text = label
	t.TextColor3 = color
	t.TextSize = math.max(7, height - 4)
	t.ZIndex = ctx.z + 4
	t.Parent = box
	return box
end

-- Game time "hh:mm:ss" from the clock hours the post was made at (seconds from the seed).
local function clockText(info, seed: number): string
	local hours = info.hours
	if type(hours) ~= "number" then
		hours = 7 + (roll(seed, 25, 12) - 1)
	end
	local h = math.floor(hours) % 24
	local m = math.floor((hours % 1) * 60)
	return string.format("%02d:%02d:%02d", h, m, roll(seed, 26, 60) - 1)
end

--------------------------------------------------------------------------------------------------
-- Always-on layers
--------------------------------------------------------------------------------------------------

local function vignette(ctx, strength: number)
	local edge = NumberSequence.new({
		NumberSequenceKeypoint.new(0, strength),
		NumberSequenceKeypoint.new(0.18, 1),
		NumberSequenceKeypoint.new(0.82, 1),
		NumberSequenceKeypoint.new(1, strength),
	})
	for _, rotation in { 0, 90 } do
		local f = frame(ctx.root, { Name = "Vignette", Size = UDim2.fromScale(1, 1), ZIndex = ctx.z + 2 })
		vgradient(f, edge, rotation)
	end
end

local function haze(ctx, info, fog: boolean)
	local y = info.horizonY
	if type(y) ~= "number" or y < -0.3 or y > 1.3 then
		return
	end
	local height = if fog then 0.45 else 0.18
	local deepest = if fog then 0.1 else 0.35
	local band = frame(ctx.root, {
		Name = "Haze",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, y),
		Size = UDim2.fromScale(1.6, height), -- wider than the still so a Dutch tilt doesn't show its ends
		Rotation = info.roll or 0,
		BackgroundColor3 = info.sky.bottom,
		ZIndex = ctx.z + 1,
	})
	vgradient(band, NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.5, deepest),
		NumberSequenceKeypoint.new(1, 1),
	}))
end

local function grade(ctx, info)
	if info.phase == 1 or info.phase == 3 then
		frame(ctx.root, {
			Name = "Grade",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = rgb(255, 150, 60),
			BackgroundTransparency = 0.9,
			ZIndex = ctx.z + 1,
		})
	end
end

local function weatherStreaks(ctx, look, seed: number)
	local counts = STREAKS[look.w]
	if not counts then
		return
	end
	local count = if ctx.compact then counts[2] else counts[1]
	for index = 1, count do
		local x = (scatter(seed, index, 7919, 40, 1000) - 1) / 1000
		local y = (scatter(seed, index, 104729, 80, 1000) - 1) / 1000
		frame(ctx.root, {
			Name = "Streak",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(x, y),
			Size = UDim2.new(0, 1, 0.1, 0),
			Rotation = 15,
			BackgroundColor3 = Color3.new(1, 1, 1),
			BackgroundTransparency = 0.6,
			ZIndex = ctx.z + 2,
		})
	end
end

--------------------------------------------------------------------------------------------------
-- Filters
--------------------------------------------------------------------------------------------------

local FILTERS = {}

function FILTERS.vhs(ctx, info, post, seed: number)
	if ctx.fine then
		for index = 1, 14 do
			frame(ctx.root, {
				Name = "Scanline",
				Position = UDim2.fromScale(0, (index - 0.5) / 14),
				Size = UDim2.new(1, 0, 0, 1),
				BackgroundTransparency = 0.75,
				ZIndex = ctx.z + 2,
			})
		end
	end
	frame(ctx.root, { Name = "Chroma", Size = UDim2.new(0, 2, 1, 0), BackgroundColor3 = rgb(0, 255, 255), BackgroundTransparency = 0.6, ZIndex = ctx.z + 2 })
	frame(ctx.root, { Name = "Chroma", AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(1, 0), Size = UDim2.new(0, 2, 1, 0), BackgroundColor3 = rgb(255, 0, 255), BackgroundTransparency = 0.6, ZIndex = ctx.z + 2 })
	text(ctx, { Name = "Play", Text = "PLAY ▶️", Position = UDim2.fromScale(0.04, 0.04), Size = UDim2.fromScale(0.4, 0.1), TextXAlignment = Enum.TextXAlignment.Left }, 12)
	if ctx.fine then
		text(ctx, {
			Name = "Counter",
			Text = string.format("SP 0:%02d:%02d", roll(seed, 20, 60) - 1, scatter(seed, 1, 7919, 21, 60) - 1),
			AnchorPoint = Vector2.new(1, 1),
			Position = UDim2.fromScale(0.96, ctx.bottom - 0.03),
			Size = UDim2.fromScale(0.45, 0.09),
			TextXAlignment = Enum.TextXAlignment.Right,
		}, 10)
	end
end

-- The instant camera: a white border (the "StageBack" frame behind the inset StageRoot) with a
-- handwritten line under the picture.
function FILTERS.polaroid(ctx, info, post, seed: number)
	local holder = ctx.holder
	local inset = info.inset
	if not inset then
		return
	end
	local back = frame(holder, {
		Name = "StageBack",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = rgb(250, 248, 242),
		ZIndex = holder.ZIndex,
	})
	local lines = PhoneCatalog.PolaroidLines
	local top = inset.y + inset.h
	-- The room under the picture that the Feed's caption shade doesn't cover (none on a phone's
	-- compact card: the white border still reads as an instant photo there).
	local room = math.min(1 - top - 0.05, (1 - ctx.safeHolder) - (top + 0.02))
	if #lines > 0 and room >= 0.06 then
		local label = Instance.new("TextLabel")
		label.Name = "Line"
		label.BackgroundTransparency = 1
		label.Position = UDim2.fromScale(0.06, top + 0.02)
		label.Size = UDim2.fromScale(0.88, room)
		label.Font = Enum.Font.PermanentMarker
		label.Text = lines[roll(seed, 22, #lines)]
		label.TextColor3 = rgb(40, 40, 60)
		label.TextScaled = true
		label.ZIndex = holder.ZIndex + 1
		local constraint = Instance.new("UITextSizeConstraint")
		constraint.MaxTextSize = math.max(7, math.floor(14 * ctx.holderW / DESIGN_WIDTH))
		constraint.MinTextSize = 7
		constraint.Parent = label
		label.Parent = back
	end
end

function FILTERS.cctv(ctx, info, post, seed: number)
	text(ctx, {
		Name = "Cam",
		Text = string.format("CAM %02d · LANE %d", roll(seed, 27, 24), roll(seed, 28, 3)),
		Position = UDim2.fromScale(0.04, 0.04),
		Size = UDim2.fromScale(0.5, 0.09),
		TextXAlignment = Enum.TextXAlignment.Left,
	}, 10)
	if ctx.fine then
		text(ctx, {
			Name = "Time",
			Text = clockText(info, seed),
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(0.96, 0.04),
			Size = UDim2.fromScale(0.35, 0.09),
			TextXAlignment = Enum.TextXAlignment.Right,
		}, 10)
	end
end

function FILTERS.retro(ctx, info, post, seed: number)
	if ctx.fine then
		for index = 1, 20 do
			local size = scatter(seed, index, 15485863, 120, 2)
			frame(ctx.root, {
				Name = "Grain",
				Position = UDim2.fromScale((scatter(seed, index, 7919, 140, 1000) - 1) / 1000, (scatter(seed, index, 104729, 160, 1000) - 1) / 1000),
				Size = UDim2.fromOffset(size, size),
				BackgroundColor3 = if index % 2 == 0 then Color3.new(1, 1, 1) else Color3.new(0, 0, 0),
				BackgroundTransparency = 0.5,
				ZIndex = ctx.z + 2,
			})
		end
	end
	text(ctx, {
		Name = "Stamp",
		Text = string.format("'87 %02d %02d", roll(seed, 23, 12), roll(seed, 24, 28)),
		TextColor3 = rgb(255, 140, 30),
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.fromScale(0.96, ctx.bottom - 0.03),
		Size = UDim2.fromScale(0.4, 0.1),
		TextXAlignment = Enum.TextXAlignment.Right,
	}, 12)
end

function FILTERS.nightvision(ctx, info, post, seed: number)
	local green = rgb(120, 255, 140)
	frame(ctx.root, { Name = "Cross", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(0.18, 0, 0, 1), BackgroundColor3 = green, BackgroundTransparency = 0.3, ZIndex = ctx.z + 2 })
	frame(ctx.root, { Name = "Cross", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(0, 1, 0.3, 0), BackgroundColor3 = green, BackgroundTransparency = 0.3, ZIndex = ctx.z + 2 })
	text(ctx, { Name = "NV", Text = "NV ON", TextColor3 = green, Position = UDim2.fromScale(0.04, 0.04), Size = UDim2.fromScale(0.3, 0.09), TextXAlignment = Enum.TextXAlignment.Left }, 10)
end

--------------------------------------------------------------------------------------------------
-- Shot HUDs
--------------------------------------------------------------------------------------------------

local HUDS = {}

function HUDS.dashcam(ctx, info, post, seed: number)
	local dark = rgb(12, 12, 14)
	for _, side in { -1, 1 } do
		frame(ctx.root, {
			Name = "Pillar",
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.fromScale(0.5 + side * 0.46, 1.05),
			Size = UDim2.fromScale(0.07, 1.4),
			Rotation = side * 18,
			BackgroundColor3 = dark,
			ZIndex = ctx.z + 2,
		})
	end
	local dash = frame(ctx.root, {
		Name = "Dashboard",
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0, 1),
		Size = UDim2.fromScale(1, 0.16),
		BackgroundColor3 = Color3.new(1, 1, 1),
		ZIndex = ctx.z + 2,
	})
	local g = Instance.new("UIGradient")
	g.Rotation = 90
	g.Color = ColorSequence.new(rgb(30, 30, 34), rgb(10, 10, 12))
	g.Parent = dash
	local mirror = frame(ctx.root, {
		Name = "Mirror",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.fromScale(0.5, 0.02),
		Size = UDim2.fromScale(0.22, 0.09),
		BackgroundColor3 = rgb(70, 76, 90),
		ZIndex = ctx.z + 2,
	})
	corner(mirror, 0.3)
	stroke(mirror, dark, 2, true)
	for _, x in { 0.35, 0.65 } do
		frame(mirror, { Name = "Tail", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(x, 0.6), Size = UDim2.fromScale(0.08, 0.18), BackgroundColor3 = rgb(255, 50, 40), ZIndex = ctx.z + 3 })
	end

	local textBottom = math.min(ctx.bottom, 0.84) - 0.02
	local rec = text(ctx, { Name = "Rec", Text = "🔴 REC", TextColor3 = rgb(255, 70, 60), Position = UDim2.fromScale(0.08, 0.04), Size = UDim2.fromScale(0.26, 0.1), TextXAlignment = Enum.TextXAlignment.Left }, 12)
	local blink = TweenService:Create(rec, TweenInfo.new(0.6, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1, true), { TextTransparency = 0.8 })
	blink:Play()
	if ctx.track then
		ctx.track(blink)
	end
	local lane = roll(seed, 28, 3)
	text(ctx, {
		Name = "Speed",
		Text = if ctx.compact then "0 MPH" else string.format("LANE %d · 4 -> 0 MPH", lane),
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.fromScale(0.1, textBottom),
		Size = UDim2.fromScale(if ctx.compact then 0.3 else 0.5, 0.09),
		TextXAlignment = Enum.TextXAlignment.Left,
	}, 10)
	if not ctx.compact and ctx.fine then
		text(ctx, {
			Name = "Sensor",
			Text = "G-SENSOR TRIGGERED ⚠️",
			TextColor3 = rgb(255, 214, 0),
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.fromScale(0.5, 0.14),
			Size = UDim2.fromScale(0.6, 0.08),
		}, 9)
		text(ctx, {
			Name = "Time",
			Text = clockText(info, seed),
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.fromScale(0.92, 0.04),
			Size = UDim2.fromScale(0.3, 0.09),
			TextXAlignment = Enum.TextXAlignment.Right,
		}, 10)
	end
end

function HUDS.zoom(ctx, info, post, seed: number)
	pill(ctx, "30x", UDim2.fromScale(0.04, 0.05), Vector2.zero, Color3.new(0, 0, 0), rgb(255, 214, 0), 10)
	local spot = info.subject or Vector2.new(0.5, 0.5)
	local cx = math.clamp(spot.X, 0.15, 0.85)
	local cy = math.clamp(spot.Y, 0.15, ctx.bottom - 0.15)
	local half = 0.11 -- of the still's height
	local arm = 0.05
	local aspect = info.aspect or 1.5
	local hx, hy = half / aspect, half
	local ax, ay = arm / aspect, arm
	local yellow = rgb(255, 214, 0)
	for _, corner2 in { { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } } do
		local sx, sy = corner2[1], corner2[2]
		local x, y = cx + sx * hx, cy + sy * hy
		-- Each L: a horizontal and a vertical arm, pointing in toward the centre.
		frame(ctx.root, { Name = "Bracket", AnchorPoint = Vector2.new(if sx < 0 then 0 else 1, 0.5), Position = UDim2.fromScale(x, y), Size = UDim2.new(ax, 0, 0, 2), BackgroundColor3 = yellow, ZIndex = ctx.z + 3 })
		frame(ctx.root, { Name = "Bracket", AnchorPoint = Vector2.new(0.5, if sy < 0 then 0 else 1), Position = UDim2.fromScale(x, y), Size = UDim2.new(0, 2, ay, 0), BackgroundColor3 = yellow, ZIndex = ctx.z + 3 })
	end
	if not ctx.compact then
		frame(ctx.root, { Name = "Slider", AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.fromScale(0.95, 0.45), Size = UDim2.new(0, 2, 0.5, 0), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.3, ZIndex = ctx.z + 3 })
		local knob = frame(ctx.root, { Name = "Knob", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.95, -1, 0.26, 0), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = yellow, ZIndex = ctx.z + 4 })
		corner(knob, 1)
		text(ctx, {
			Name = "Detected",
			Text = "Rubbernecking 👀 detected",
			Font = BOLD,
			AnchorPoint = Vector2.new(0.5, 1),
			Position = UDim2.fromScale(0.5, ctx.bottom - 0.03),
			Size = UDim2.fromScale(0.8, 0.1),
		}, 11)
	end
end

function HUDS.copter(ctx, info, post, seed: number)
	text(ctx, { Name = "Chopper", Text = "🚁 CHOPPER 4 · LIVE", Font = BOLD, Position = UDim2.fromScale(0.04, 0.04), Size = UDim2.fromScale(0.55, 0.1), TextXAlignment = Enum.TextXAlignment.Left }, 11)
	if ctx.fine then
		text(ctx, { Name = "Alt", Text = "ALT 1,200 FT", AnchorPoint = Vector2.new(1, 0), Position = UDim2.fromScale(0.96, 0.04), Size = UDim2.fromScale(0.3, 0.09), TextXAlignment = Enum.TextXAlignment.Right }, 10)
	end
	local spot = (info.screen and info.screen.me) or info.subject or Vector2.new(0.5, 0.5)
	local size = math.floor(0.22 * ctx.h)
	local ring = frame(ctx.root, {
		Name = "Reticle",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(math.clamp(spot.X, 0.1, 0.9), math.clamp(spot.Y, 0.1, ctx.bottom - 0.1)),
		Size = UDim2.fromOffset(size, size),
		BackgroundTransparency = 1,
		ZIndex = ctx.z + 3,
	})
	corner(ring, 1)
	stroke(ring, rgb(255, 214, 0), 2, true)
	pill(ctx, "TRAFFIC: SEVERE", UDim2.fromScale(0.04, ctx.bottom - 0.04), Vector2.new(0, 1), rgb(210, 30, 30), Color3.new(1, 1, 1), 9)
end

function HUDS.reverseCam(ctx, info, post, seed: number)
	local colors = { rgb(255, 60, 60), rgb(255, 210, 0), rgb(60, 220, 90) } -- near (bottom) to far
	for index, color in colors do
		local y = ctx.bottom - 0.08 - (index - 1) * 0.16
		local spread = 0.3 - (index - 1) * 0.07
		for _, side in { -1, 1 } do
			frame(ctx.root, {
				Name = "Guide",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5 + side * spread, y),
				Size = UDim2.new(0, 2, 0.15, 0),
				Rotation = side * 20,
				BackgroundColor3 = color,
				ZIndex = ctx.z + 3,
			})
		end
	end
	text(ctx, { Name = "Reverse", Text = "REVERSE", Font = BOLD, AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(0.5, 0.04), Size = UDim2.fromScale(0.4, 0.1) }, 12)
end

function HUDS.cabDoor(ctx, info, post, seed: number)
	local door = frame(ctx.root, {
		Name = "Door",
		Position = UDim2.fromScale(-0.05, 0),
		Size = UDim2.fromScale(0.17, 1),
		BackgroundColor3 = rgb(24, 26, 30),
		ZIndex = ctx.z + 2,
	})
	corner(door, 0.4)
	local mirror = frame(ctx.root, {
		Name = "Mirror",
		Position = UDim2.fromScale(0.08, 0.3),
		Size = UDim2.fromScale(0.08, 0.22),
		BackgroundColor3 = rgb(90, 100, 116),
		ZIndex = ctx.z + 3,
	})
	corner(mirror, 0.2)
	stroke(mirror, rgb(24, 26, 30), 2, true)
end

function HUDS.busWindow(ctx, info, post, seed: number)
	for _, x in { 0.3, 0.7 } do
		frame(ctx.root, { Name = "Pillar", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromScale(x, 0), Size = UDim2.fromScale(0.06, 1), BackgroundColor3 = rgb(28, 30, 34), ZIndex = ctx.z + 2 })
	end
	frame(ctx.root, { Name = "Strip", Size = UDim2.fromScale(1, 0.1), ZIndex = ctx.z + 2 })
	text(ctx, { Name = "Stop", Text = "STOP REQUESTED", TextColor3 = rgb(255, 176, 0), Position = UDim2.fromScale(0, 0.01), Size = UDim2.fromScale(1, 0.08) }, 10)
end

-- The SundayDriver's thumb over the instant camera's lens.
local function thumb(ctx)
	local size = math.floor(0.5 * ctx.h)
	local t = frame(ctx.root, {
		Name = "Thumb",
		AnchorPoint = Vector2.new(0.6, 0.6),
		Position = UDim2.fromScale(1, 1),
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = rgb(232, 190, 160),
		ZIndex = ctx.z + 3,
	})
	corner(t, 1)
	stroke(t, rgb(190, 140, 110), 2, true)
end

--------------------------------------------------------------------------------------------------

-- Builds every overlay of a still under info.root (StageRoot). `w` x `h` is the holder's size in
-- design pixels (info.w x info.h is the root's, which is smaller when inset). opts (Stage.build's):
--   compact      the phone's small feed: fewer HUD texts, fewer streaks
--   safeBottom   fraction of the root's height at the bottom that's covered (the caption shade):
--                bottom-anchored HUD text sits above it
--   safeHolder   the same cover as a fraction of the holder's height (Stage passes both; the
--                instant camera's handwritten line sits in the holder, under the root)
--   pill         false: no filter label pill (default: only on the photo format)
--   filterText   false: the filter draws its tint, grain and lines but none of its texts (the meme
--                format, whose lines sit where "PLAY" or "CAM 03" would)
function Overlays.decorate(holder: Frame, info, post, w: number, h: number, opts)
	opts = opts or {}
	local look = info.look or {}
	local shot = PhoneCatalog.Shots[look.s] or {}
	local seed = if type(post) == "table" and type(post.seed) == "number" then post.seed else 1
	local safe = math.clamp(tonumber(opts.safeBottom) or 0, 0, 0.6)
	local ctx = {
		holder = holder,
		root = info.root,
		holderW = w,
		w = info.w or w,
		h = info.h or h,
		z = info.root.ZIndex,
		fine = (info.w or w) >= PC.FineDetailMinWidth,
		compact = opts.compact == true,
		bottom = 1 - safe,
		safe = safe,
		safeHolder = math.clamp(tonumber(opts.safeHolder) or safe, 0, 0.6),
		track = info.track,
		quiet = false, -- true while a filter draws for opts.filterText == false
	}

	grade(ctx, info)
	haze(ctx, info, look.w == "Fog")
	vignette(ctx, if look.t == "cctv" then 0.4 else 0.55)
	weatherStreaks(ctx, look, seed)

	local filter = FILTERS[look.t]
	if filter then
		ctx.quiet = opts.filterText == false
		filter(ctx, info, post, seed)
		ctx.quiet = false
		local spec = PhoneCatalog.Filters[look.t]
		local showPill = if opts.pill == nil then look.f == "photo" else opts.pill == true
		if showPill and spec and spec.label ~= "" and not shot.hud then
			pill(ctx, spec.label, UDim2.fromScale(0.96, 0.05), Vector2.new(1, 0), Color3.new(0, 0, 0), Color3.new(1, 1, 1), 9)
		end
		if look.t == "polaroid" then
			local key = type(post) == "table" and PhoneCatalog.captionKey(post) or nil
			local signature = PhoneCatalog.npcLookFor(if type(post) == "table" then post.kind else "", key)
			if signature and signature.thumb then
				thumb(ctx)
			end
		end
	end

	local hud = shot.hud and HUDS[shot.hud]
	if hud then
		hud(ctx, info, post, seed)
	end
end

return Overlays
